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
    nonisolated static let repo = "LufsX/Ticker"

    struct ReleaseInfo {
        let version: String
        let htmlURL: URL
        let assetName: String
        let assetURL: URL
        let sha256: String?
        let checksumsURL: URL?
        let isNightly: Bool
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

    private struct PendingInstall {
        let version: String
        let stagedApp: URL
        let stagingRoot: URL
    }

    private var config = Config.Updates()
    private var nextAutoCheckAt: TimeInterval = .greatestFiniteMagnitude
    private var activeTask: Task<Void, Never>?
    private var activeTaskID: UUID?
    private var pendingInstall: PendingInstall?
    private var downloadAttempt: UUID?
    private var cleanedOrphans = false

    private init() {}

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
        if !cleanedOrphans {
            cleanedOrphans = true
            Self.cleanupStaleStagingDirectories()
        }
        let enabledChanged = updates.autoCheck != config.autoCheck
        config = updates
        guard updates.autoCheck else {
            nextAutoCheckAt = .greatestFiniteMagnitude
            return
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
        guard config.autoCheck, activeTask == nil, pendingInstall == nil else { return }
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
        activeTask?.cancel()
        activeTask = nil
        activeTaskID = nil
        downloadAttempt = nil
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

    func check(channel: UpdateChannel, silent: Bool = false) {
        activeTask?.cancel()
        clearPendingInstall()
        if !silent { state = .checking }
        let taskID = UUID()
        activeTaskID = taskID
        activeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.activeTaskID == taskID {
                    self.activeTask = nil
                    self.activeTaskID = nil
                }
            }
            do {
                let release = try await Self.fetchRelease(channel: channel)
                guard !Task.isCancelled else { return }
                let now = Date().timeIntervalSinceReferenceDate
                UserDefaults.standard.set(now, forKey: Self.lastCheckKey)
                self.nextAutoCheckAt = now + Self.autoCheckInterval
                if AppVersion.current.isOlder(than: release.version) {
                    if silent, self.config.autoInstall, self.canInstallInPlace {
                        let mirror = UpdateMirror(rawValue: self.config.mirror.lowercased()) ?? .direct
                        self.install(release, mirror: mirror, silent: true)
                    } else {
                        self.state = .available(release)
                        if silent { self.notifyUpdateAvailable(release) }
                    }
                } else if !silent {
                    self.state = .upToDate(version: AppVersion.current.display)
                }
            } catch is CancellationError {
                return
            } catch {
                if !silent && !Task.isCancelled {
                    let page = URL(string: "https://github.com/\(Self.repo)/releases")
                    self.state = .failed(message: error.localizedDescription, releaseURL: page)
                }
            }
        }
    }

    func install(_ release: ReleaseInfo, mirror: UpdateMirror, silent: Bool = false) {
        guard canInstallInPlace else {
            if !silent { NSWorkspace.shared.open(release.htmlURL) }
            return
        }
        activeTask?.cancel()
        clearPendingInstall()
        downloadAttempt = nil
        state = .downloading(release, mirror: mirror.title, progress: 0)
        let taskID = UUID()
        activeTaskID = taskID
        activeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.activeTaskID == taskID {
                    self.activeTask = nil
                    self.activeTaskID = nil
                    self.downloadAttempt = nil
                }
            }
            let stagingRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("ticker-update-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
                let expectedHash = await Self.resolveSHA256(for: release)
                let zipURL = stagingRoot.appendingPathComponent("update.zip")

                var downloaded = false
                var lastError: Error?
                // An ad-hoc signature does not authenticate a mirror's content.
                for candidate in expectedHash == nil ? [.direct] : mirror.downloadChain {
                    try Task.checkCancellation()
                    let targetURL = candidate.rewrite(release.assetURL)
                    let label = candidate.title
                    let attempt = UUID()
                    self.downloadAttempt = attempt
                    if case .downloading(_, let curMirror, 0) = self.state, curMirror == label {} else {
                        self.state = .downloading(release, mirror: label, progress: 0)
                    }
                    do {
                        try await Self.downloadFile(from: targetURL, to: zipURL, expectedHash: expectedHash) { percent in
                            Task { @MainActor [weak self] in
                                guard let self, self.downloadAttempt == attempt,
                                      case .downloading(_, _, let current) = self.state, percent > current else { return }
                                self.state = .downloading(release, mirror: label, progress: percent)
                            }
                        }
                        downloaded = true
                        break
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        lastError = error
                    }
                }
                guard downloaded else {
                    throw lastError ?? UpdateError.downloadFailed
                }

                try Task.checkCancellation()
                self.state = .installing(version: release.version)

                let expectedBundleID = Bundle.main.bundleIdentifier ?? "com.ticker.app"
                let stagedApp = try await Task.detached(priority: .userInitiated) {
                    try Self.extractAndVerify(
                        zipURL: zipURL,
                        stagingRoot: stagingRoot,
                        expectedBundleID: expectedBundleID
                    )
                }.value

                try Task.checkCancellation()
                self.pendingInstall = PendingInstall(
                    version: release.version,
                    stagedApp: stagedApp,
                    stagingRoot: stagingRoot
                )
                if silent && !(self.canAutoRelaunch?() ?? true) {
                    // User has the popover open; wait until it closes or they click Relaunch Now.
                    self.state = .readyToRelaunch(version: release.version)
                } else {
                    self.relaunchReadyUpdate(silent: silent)
                }
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: stagingRoot)
                if !Task.isCancelled { self.state = .available(release) }
            } catch {
                try? FileManager.default.removeItem(at: stagingRoot)
                guard !Task.isCancelled else { return }
                if silent {
                    self.state = .available(release)
                    self.notifyUpdateAvailable(release)
                } else {
                    self.state = .failed(message: error.localizedDescription, releaseURL: release.htmlURL)
                }
            }
        }
    }
}
