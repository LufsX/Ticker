import AppKit
import Foundation

enum UpdateChannel: String, CaseIterable, Identifiable {
    case stable
    case nightly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stable: return L("稳定版")
        case .nightly: return L("每夜版")
        }
    }
}

enum UpdateMirror: String, CaseIterable, Identifiable {
    case auto
    case direct
    case ghproxy
    case ghfast
    case etc

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return L("自动")
        case .direct: return "GitHub"
        case .ghproxy: return "gh-proxy.com"
        case .ghfast: return "ghfast.top"
        case .etc: return "mirrors.etc.moe"
        }
    }

    private var prefix: String? {
        switch self {
        case .auto, .direct: return nil
        case .ghproxy: return "https://gh-proxy.com/"
        case .ghfast: return "https://ghfast.top/"
        case .etc: return "https://mirrors.etc.moe/"
        }
    }

    var downloadChain: [UpdateMirror] {
        switch self {
        case .auto: return [.direct, .ghproxy, .ghfast, .etc]
        case .direct: return [.direct]
        case .ghproxy: return [.ghproxy, .direct]
        case .ghfast: return [.ghfast, .direct]
        case .etc: return [.etc, .direct]
        }
    }

    func rewrite(_ url: URL) -> URL {
        guard let prefix else { return url }
        return URL(string: prefix + url.absoluteString) ?? url
    }
}

@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()
    private(set) static var isInitialized = false
    nonisolated static let repo = "LufsX/Ticker"

    final class ReleaseInfo: Sendable {
        let version: String
        let htmlURL: URL
        let assetName: String
        let assetURL: URL
        let sha256: String?
        let checksumsURL: URL?
        let isNightly: Bool
        let trustedOrigin: Bool

        init(version: String, htmlURL: URL, assetName: String, assetURL: URL,
             sha256: String?, checksumsURL: URL?, isNightly: Bool, trustedOrigin: Bool = true) {
            self.version = version
            self.htmlURL = htmlURL
            self.assetName = assetName
            self.assetURL = assetURL
            self.sha256 = sha256
            self.checksumsURL = checksumsURL
            self.isNightly = isNightly
            self.trustedOrigin = trustedOrigin
        }
    }

    enum State {
        case idle
        case checking
        case upToDate(version: String)
        case available(ReleaseInfo)
        case downloading(ReleaseInfo, mirror: String, progress: Int)
        case installing(version: String)
        case readyToRelaunch(version: String)
        case failed(message: String, releaseURL: URL?)
    }

    @Published private(set) var state: State = .idle
    var canAutoRelaunch: (() -> Bool)?

    private static let lastCheckKey = "TickerLastUpdateCheck"
    private static let lastNotifiedKey = "TickerNotifiedUpdateVersion"
    private static let autoCheckInterval: TimeInterval = 24 * 60 * 60

    final class OperationToken: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var onCancel: (() -> Void)?

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func setCancel(_ action: (() -> Void)?) {
            lock.lock()
            if cancelled {
                lock.unlock()
                action?()
                return
            }
            onCancel = action
            lock.unlock()
        }

        func cancel() {
            lock.lock()
            guard !cancelled else { lock.unlock(); return }
            cancelled = true
            let action = onCancel
            onCancel = nil
            lock.unlock()
            action?()
        }
    }

    private struct PendingInstall {
        let version: String
        let stagedApp: URL
        let stagingRoot: URL
    }

    private var config = Config.Updates()
    private var nextAutoCheckAt: TimeInterval = .greatestFiniteMagnitude
    private var activeOp: OperationToken?
    private var pendingInstall: PendingInstall?
    private var cleanedOrphans = false

    private init() {
        Self.isInitialized = true
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    var canInstallInPlace: Bool {
        let url = Bundle.main.bundleURL
        guard url.pathExtension == "app", !url.path.contains("/AppTranslocation/") else { return false }
        let fm = FileManager.default
        return fm.isWritableFile(atPath: url.path)
            && fm.isWritableFile(atPath: url.deletingLastPathComponent().path)
    }

    func configure(_ updates: Config.Updates) {
        let enabledChanged = updates.autoCheck != config.autoCheck
        config = updates
        guard updates.autoCheck else {
            nextAutoCheckAt = .greatestFiniteMagnitude
            return
        }
        if !cleanedOrphans {
            cleanedOrphans = true
            DispatchQueue.global(qos: .utility).async {
                Self.cleanupStaleStagingDirectories()
            }
        }
        if enabledChanged || nextAutoCheckAt == .greatestFiniteMagnitude {
            let now = Date().timeIntervalSinceReferenceDate
            let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
            let due = last > 0 ? last + Self.autoCheckInterval : 0
            // Delay at least 10s after launch so cold startup stays untouched.
            nextAutoCheckAt = max(now + 10, due)
        }
    }

    /// Called opportunistically from the existing Sampler tick; adds no timer.
    /// Persists the check timestamp immediately so background checks run at most once per 24h
    /// even if offline or across restarts.
    func maybeAutoCheck() {
        guard config.autoCheck, activeOp == nil, pendingInstall == nil else { return }
        let now = Date().timeIntervalSinceReferenceDate
        guard now >= nextAutoCheckAt else { return }
        UserDefaults.standard.set(now, forKey: Self.lastCheckKey)
        nextAutoCheckAt = now + Self.autoCheckInterval
        let channel = UpdateChannel(rawValue: config.channel.lowercased()) ?? .stable
        check(channel: channel, silent: true)
    }

    private func clearPendingInstall() {
        if let pending = pendingInstall {
            try? FileManager.default.removeItem(at: pending.stagingRoot)
            pendingInstall = nil
        }
    }

    func cancel() {
        activeOp?.cancel()
        activeOp = nil
        if case .downloading(let release, _, _) = state {
            state = .available(release)
        } else if isBusy {
            state = .idle
        }
    }

    /// Clears stale check results (e.g. when switching release channel) without interrupting active transfers.
    func resetResult() {
        guard !isBusy else { return }
        switch state {
        case .idle, .readyToRelaunch: return
        default: state = .idle
        }
    }

    func applyPendingInstallIfReady() {
        guard pendingInstall != nil, canAutoRelaunch?() ?? true else { return }
        relaunchReadyUpdate(silent: true)
    }

    func applyPendingInstallOnQuit() {
        guard let pending = pendingInstall else { return }
        pendingInstall = nil
        let currentApp = Bundle.main.bundleURL
        _ = try? FileManager.default.replaceItemAt(currentApp, withItemAt: pending.stagedApp, backupItemName: nil, options: [])
        try? FileManager.default.removeItem(at: pending.stagingRoot)
    }

    func relaunchReadyUpdate(silent: Bool = false) {
        guard let pending = pendingInstall else { return }
        pendingInstall = nil
        let currentApp = Bundle.main.bundleURL
        do {
            _ = try FileManager.default.replaceItemAt(currentApp, withItemAt: pending.stagedApp, backupItemName: nil, options: [])
            try? FileManager.default.removeItem(at: pending.stagingRoot)
            if silent {
                AlertNotifications.post(AlertEvent(
                    title: L("Ticker 已自动更新"),
                    body: L("已更新至 %@ 并重新启动。", pending.version),
                    sound: false
                ))
            }
            try Self.relaunchAndTerminate(appURL: currentApp)
        } catch {
            try? FileManager.default.removeItem(at: pending.stagingRoot)
            if !silent {
                let page = URL(string: "https://github.com/\(Self.repo)/releases")
                state = .failed(message: UpdateError.replaceFailed(error.localizedDescription).localizedDescription, releaseURL: page)
            } else {
                state = .idle
            }
        }
    }

    private func notifyUpdateAvailable(_ release: ReleaseInfo) {
        let notified = UserDefaults.standard.string(forKey: Self.lastNotifiedKey)
        guard notified != release.version else { return }
        UserDefaults.standard.set(release.version, forKey: Self.lastNotifiedKey)
        AlertNotifications.post(AlertEvent(
            title: L("发现 Ticker 新版本"),
            body: L("新版本 %@ 已发布，可在「设置 → 通用」一键更新。", release.version),
            sound: true
        ))
    }

    func check(channel: UpdateChannel, mirror: UpdateMirror? = nil, silent: Bool = false) {
        activeOp?.cancel()
        clearPendingInstall()
        if !silent { state = .checking }
        let effectiveMirror = mirror ?? UpdateMirror(rawValue: config.mirror.lowercased()) ?? .direct
        let op = OperationToken()
        activeOp = op
        DispatchQueue.global(qos: silent ? .utility : .userInitiated).async {
            let outcome: Result<ReleaseInfo, Error>
            do {
                outcome = .success(try Self.fetchRelease(channel: channel, mirror: effectiveMirror, token: op))
            } catch {
                outcome = .failure(error)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let owner = AppUpdater.shared
                    guard owner.activeOp === op else { return }
                    owner.activeOp = nil
                    guard !op.isCancelled else { return }
                    switch outcome {
                    case .success(let release):
                        let now = Date().timeIntervalSinceReferenceDate
                        UserDefaults.standard.set(now, forKey: Self.lastCheckKey)
                        owner.nextAutoCheckAt = now + Self.autoCheckInterval
                        if AppVersion.current.isOlder(than: release.version) {
                            if silent, owner.config.autoInstall, owner.canInstallInPlace {
                                let mirror = UpdateMirror(rawValue: owner.config.mirror.lowercased()) ?? .direct
                                owner.install(release, mirror: mirror, silent: true)
                            } else {
                                owner.state = .available(release)
                                if silent { owner.notifyUpdateAvailable(release) }
                            }
                        } else if !silent {
                            owner.state = .upToDate(version: AppVersion.current.display)
                        }
                    case .failure(let error):
                        if !(error is CancellationError), !silent {
                            let page = URL(string: "https://github.com/\(Self.repo)/releases")
                            owner.state = .failed(message: error.localizedDescription, releaseURL: page)
                        }
                    }
                }
            }
        }
    }

    func install(_ release: ReleaseInfo, mirror: UpdateMirror, silent: Bool = false) {
        guard canInstallInPlace else {
            if !silent { NSWorkspace.shared.open(release.htmlURL) }
            return
        }
        if !cleanedOrphans {
            cleanedOrphans = true
            DispatchQueue.global(qos: .utility).async {
                Self.cleanupStaleStagingDirectories()
            }
        }
        activeOp?.cancel()
        clearPendingInstall()
        state = .downloading(release, mirror: mirror.title, progress: 0)
        let op = OperationToken()
        activeOp = op
        let expectedBundleID = Bundle.main.bundleIdentifier ?? "com.ticker.app"
        let stagingRoot = Self.stagingBaseDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome: Result<URL, Error>
            do {
                let stagedApp = try Self.runInstallPipeline(
                    release: release,
                    mirror: mirror,
                    stagingRoot: stagingRoot,
                    expectedBundleID: expectedBundleID,
                    token: op
                ) { nextState in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            let owner = AppUpdater.shared
                            guard owner.activeOp === op else { return }
                            if case .downloading(_, let m, let p) = nextState,
                               case .downloading(_, let curM, let curP) = owner.state,
                               curM == m, p <= curP, p > 0 {
                                return
                            }
                            owner.state = nextState
                        }
                    }
                }
                outcome = .success(stagedApp)
            } catch {
                try? FileManager.default.removeItem(at: stagingRoot)
                outcome = .failure(error)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let owner = AppUpdater.shared
                    guard owner.activeOp === op else {
                        if case .success = outcome { try? FileManager.default.removeItem(at: stagingRoot) }
                        return
                    }
                    owner.activeOp = nil
                    switch outcome {
                    case .success(let stagedApp):
                        owner.pendingInstall = PendingInstall(
                            version: release.version,
                            stagedApp: stagedApp,
                            stagingRoot: stagingRoot
                        )
                        if silent && !(owner.canAutoRelaunch?() ?? true) {
                            owner.state = .readyToRelaunch(version: release.version)
                        } else {
                            owner.relaunchReadyUpdate(silent: silent)
                        }
                    case .failure(let error):
                        guard !op.isCancelled else { return }
                        if error is CancellationError {
                            owner.state = .available(release)
                        } else if silent {
                            owner.state = .available(release)
                            owner.notifyUpdateAvailable(release)
                        } else {
                            owner.state = .failed(message: error.localizedDescription, releaseURL: release.htmlURL)
                        }
                    }
                }
            }
        }
    }
}
