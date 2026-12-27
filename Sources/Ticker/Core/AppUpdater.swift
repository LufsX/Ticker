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
    private static let releasesPageURL = URL(string: "https://github.com/\(repo)/releases")

    struct ReleaseInfo: Sendable {
        let version: String
        let htmlURL: URL
        let assetName: String
        let assetURL: URL
        let assetSize: Int64?
        let sha256: String
        let notes: [String]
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
    var onWillRelaunch: (() -> Void)?
    var onRelaunchFailed: (() -> Void)?

    private static let lastCheckKey = "TickerLastUpdateCheck"
    private static let retryAfterKey = "TickerUpdateRetryAfter"
    private static let lastNotifiedKey = "TickerNotifiedUpdateVersion"
    private static let skippedVersionKey = "TickerSkippedUpdateVersion"
    private static let justInstalledVersionKey = "TickerJustAutoUpdatedVersion"
    private static let autoCheckInterval: TimeInterval = 24 * 60 * 60
    private static let autoRetryDelay: TimeInterval = 60 * 60

    private struct PendingInstall {
        let channel: UpdateChannel
        let version: String
        let stagedApp: URL
        let stagingRoot: URL
    }

    private var config = Config.Updates()
    private var nextAutoCheckAt: TimeInterval = .greatestFiniteMagnitude
    private var activeTask: Task<Void, Never>?
    private var activeChannel: UpdateChannel?
    private var operationID = 0
    private var pendingInstall: PendingInstall?
    private var isRelaunching = false
    private var cleanedOrphans = false

    private var configuredChannel: UpdateChannel {
        UpdateChannel(rawValue: config.channel.lowercased()) ?? .stable
    }

    private var configuredMirror: UpdateMirror {
        UpdateMirror(rawValue: config.mirror.lowercased()) ?? .direct
    }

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
        let previousChannel = configuredChannel
        config = updates
        let nextChannel = configuredChannel
        if previousChannel != nextChannel {
            handleSavedChannelChange(to: nextChannel)
        }
        guard updates.autoCheck else {
            nextAutoCheckAt = .greatestFiniteMagnitude
            return
        }
        cleanupOrphansIfNeeded()
        if enabledChanged || nextAutoCheckAt == .greatestFiniteMagnitude {
            let now = Date().timeIntervalSinceReferenceDate
            let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
            let due = last > 0 ? last + Self.autoCheckInterval : 0
            let retryAfter = UserDefaults.standard.double(forKey: Self.retryAfterKey)
            // Delay at least 10s after launch so cold startup stays untouched.
            nextAutoCheckAt = max(now + 10, max(due, retryAfter))
        }
    }

    /// Called opportunistically from the existing Sampler tick; adds no timer.
    func maybeAutoCheck() {
        guard config.autoCheck, activeTask == nil, pendingInstall == nil else { return }
        let now = Date().timeIntervalSinceReferenceDate
        guard now >= nextAutoCheckAt else { return }
        let retryAt = now + Self.autoRetryDelay
        UserDefaults.standard.set(retryAt, forKey: Self.retryAfterKey)
        nextAutoCheckAt = retryAt
        check(channel: configuredChannel, silent: true)
    }

    func skip(_ release: ReleaseInfo) {
        UserDefaults.standard.set(release.version, forKey: Self.skippedVersionKey)
        if case .available(let current) = state, current.version == release.version {
            state = .idle
        }
    }

    func cancel() {
        let cancelledChannel = activeChannel
        cancelActiveTask()
        if case .downloading(let release, _, _) = state {
            restoreState(for: release.isNightly ? .nightly : .stable, fallback: .available(release))
        } else if isBusy {
            restoreState(for: cancelledChannel)
        }
    }

    /// Clears stale manual check results while editing draft channel without disturbing
    /// a verified pending install or an active transfer.
    func resetResult() {
        guard !isBusy else { return }
        switch state {
        case .idle, .readyToRelaunch: return
        default: state = .idle
        }
    }

    func applyPendingInstallIfReady() {
        guard let pending = pendingInstall, pending.channel == configuredChannel,
              canAutoRelaunch?() ?? true else { return }
        relaunchReadyUpdate(silent: true)
    }

    func applyPendingInstallOnQuit() {
        guard let pending = pendingInstall else { return }
        pendingInstall = nil
        if pending.channel == configuredChannel {
            let currentApp = Bundle.main.bundleURL
            _ = try? FileManager.default.replaceItemAt(currentApp, withItemAt: pending.stagedApp, backupItemName: nil, options: [])
        }
        Self.removeStagingDirectory(pending.stagingRoot)
    }

    static func deliverPostUpdateNotificationIfNeeded() {
        guard let version = UserDefaults.standard.string(forKey: justInstalledVersionKey) else { return }
        UserDefaults.standard.removeObject(forKey: justInstalledVersionKey)
        guard !version.isEmpty else { return }
        AlertNotifications.post(AlertEvent(
            title: L("Ticker 已自动更新"),
            body: L("已更新至 %@ 并重新启动。", version),
            sound: false,
            target: "updates.installed"
        ))
    }

    func relaunchReadyUpdate(silent: Bool = false) {
        guard !isRelaunching, let pending = pendingInstall else { return }
        if silent && pending.channel != configuredChannel {
            clearPendingInstall()
            if case .readyToRelaunch = state { state = .idle }
            return
        }
        pendingInstall = nil
        let currentApp = Bundle.main.bundleURL
        do {
            _ = try FileManager.default.replaceItemAt(currentApp, withItemAt: pending.stagedApp, backupItemName: nil, options: [])
            Self.removeStagingDirectory(pending.stagingRoot)
        } catch {
            Self.removeStagingDirectory(pending.stagingRoot)
            state = silent
                ? .idle
                : .failed(message: UpdateError.replaceFailed(error.localizedDescription).localizedDescription, releaseURL: Self.releasesPageURL)
            return
        }

        isRelaunching = true
        state = .installing(version: pending.version)
        if silent {
            UserDefaults.standard.set(pending.version, forKey: Self.justInstalledVersionKey)
        }
        onWillRelaunch?()
        Self.relaunchAndTerminate(appURL: currentApp) { [weak self] error in
            guard let self else { return }
            self.isRelaunching = false
            if silent {
                UserDefaults.standard.removeObject(forKey: Self.justInstalledVersionKey)
            }
            self.onRelaunchFailed?()
            self.state = .failed(
                message: UpdateError.relaunchFailed(error.localizedDescription).localizedDescription,
                releaseURL: nil
            )
        }
    }

    func checkIfIdle() {
        guard case .idle = state else { return }
        check(channel: configuredChannel, mirror: configuredMirror)
    }

    func check(channel: UpdateChannel, mirror: UpdateMirror? = nil, silent: Bool = false) {
        let opID = beginOperation(channel: channel)
        if !silent { state = .checking }
        let effectiveMirror = mirror ?? configuredMirror
        activeTask = Task { [weak self] in
            let outcome: Result<ReleaseInfo, Error>
            do {
                outcome = .success(try await Self.fetchRelease(channel: channel, mirror: effectiveMirror))
            } catch {
                outcome = .failure(error)
            }
            guard let self, self.finishOperation(opID), !Task.isCancelled else { return }
            if silent && channel != self.configuredChannel { return }
            switch outcome {
            case .success(let release):
                self.handleCheckSuccess(release, channel: channel, silent: silent)
            case .failure(let error):
                guard !(error is CancellationError), !silent else { return }
                self.restoreState(for: channel, fallback: .failed(message: error.localizedDescription, releaseURL: Self.releasesPageURL))
            }
        }
    }

    func install(_ release: ReleaseInfo, mirror: UpdateMirror, silent: Bool = false) {
        guard canInstallInPlace else {
            if !silent { NSWorkspace.shared.open(release.htmlURL) }
            return
        }
        cleanupOrphansIfNeeded()
        if UserDefaults.standard.string(forKey: Self.skippedVersionKey) == release.version {
            UserDefaults.standard.removeObject(forKey: Self.skippedVersionKey)
        }
        let releaseChannel: UpdateChannel = release.isNightly ? .nightly : .stable
        let opID = beginOperation(channel: releaseChannel)
        let initialMirror = Self.orderedCandidates(for: mirror).first?.title ?? mirror.title
        state = .downloading(release, mirror: initialMirror, progress: 0)
        let expectedBundleID = Bundle.main.bundleIdentifier ?? "com.ticker.app"

        activeTask = Task { [weak self] in
            var stagingRoot: URL?
            do {
                let root = try Self.makeStagingDirectory()
                stagingRoot = root
                let stagedApp = try await Self.runInstallPipeline(
                    release: release,
                    mirror: mirror,
                    stagingRoot: root,
                    expectedBundleID: expectedBundleID
                ) { nextState in
                    Task { @MainActor in
                        AppUpdater.shared.applyProgress(nextState, opID: opID)
                    }
                }
                guard let self, self.finishOperation(opID), !Task.isCancelled else {
                    Self.removeStagingDirectory(root)
                    return
                }
                if silent && releaseChannel != self.configuredChannel {
                    Self.removeStagingDirectory(root)
                    self.restoreState(for: self.configuredChannel)
                    return
                }
                self.clearPendingInstall()
                self.pendingInstall = PendingInstall(
                    channel: releaseChannel,
                    version: release.version,
                    stagedApp: stagedApp,
                    stagingRoot: root
                )
                if silent && !(self.canAutoRelaunch?() ?? true) {
                    self.state = .readyToRelaunch(version: release.version)
                } else {
                    self.relaunchReadyUpdate(silent: silent)
                }
            } catch {
                if let root = stagingRoot { Self.removeStagingDirectory(root) }
                guard let self, self.finishOperation(opID) else { return }
                if error is CancellationError || Task.isCancelled {
                    self.restoreState(for: releaseChannel, fallback: .available(release))
                } else if silent {
                    self.state = .available(release)
                    self.notifyUpdateAvailable(release)
                } else {
                    self.state = .failed(message: error.localizedDescription, releaseURL: release.htmlURL)
                }
            }
        }
    }

    // MARK: - Helpers

    private func beginOperation(channel: UpdateChannel) -> Int {
        cancelActiveTask()
        activeChannel = channel
        return operationID
    }

    private func cancelActiveTask() {
        operationID &+= 1
        activeTask?.cancel()
        activeTask = nil
        activeChannel = nil
    }

    private func finishOperation(_ opID: Int) -> Bool {
        guard operationID == opID else { return false }
        activeTask = nil
        activeChannel = nil
        return true
    }

    private func handleCheckSuccess(_ release: ReleaseInfo, channel: UpdateChannel, silent: Bool) {
        let now = Date().timeIntervalSinceReferenceDate
        UserDefaults.standard.set(now, forKey: Self.lastCheckKey)
        UserDefaults.standard.removeObject(forKey: Self.retryAfterKey)
        nextAutoCheckAt = now + Self.autoCheckInterval

        guard AppVersion.current.isOlder(than: release.version) else {
            if let pending = matchingPending(for: channel) {
                state = .readyToRelaunch(version: pending.version)
            } else if !silent {
                state = .upToDate(version: AppVersion.current.display)
            }
            return
        }
        if let pending = matchingPending(for: channel),
           !Self.isVersion(pending.version, olderThan: release.version) {
            state = .readyToRelaunch(version: pending.version)
            return
        }
        if silent && UserDefaults.standard.string(forKey: Self.skippedVersionKey) == release.version {
            return
        }
        if silent, config.autoInstall, canInstallInPlace {
            install(release, mirror: configuredMirror, silent: true)
        } else {
            state = .available(release)
            if silent { notifyUpdateAvailable(release) }
        }
    }

    private func handleSavedChannelChange(to nextChannel: UpdateChannel) {
        if activeTask != nil && activeChannel != nextChannel {
            cancelActiveTask()
        }
        if let pending = pendingInstall, pending.channel != nextChannel {
            clearPendingInstall()
        }
        if activeTask == nil {
            restoreState(for: nextChannel)
        }
    }

    private func applyProgress(_ nextState: State, opID: Int) {
        guard operationID == opID else { return }
        if case .downloading = nextState, case .installing = state { return }
        if case .downloading(_, let m, let p) = nextState,
           case .downloading(_, let curM, let curP) = state,
           curM == m, p <= curP, p > 0 {
            return
        }
        state = nextState
    }

    private func matchingPending(for channel: UpdateChannel?) -> PendingInstall? {
        guard let pending = pendingInstall else { return nil }
        if let channel, pending.channel != channel { return nil }
        return pending
    }

    private func restoreState(for channel: UpdateChannel?, fallback: State = .idle) {
        if let pending = matchingPending(for: channel) {
            state = .readyToRelaunch(version: pending.version)
        } else {
            state = fallback
        }
    }

    private func clearPendingInstall() {
        if let pending = pendingInstall {
            Self.removeStagingDirectory(pending.stagingRoot)
            pendingInstall = nil
        }
    }

    private func cleanupOrphansIfNeeded() {
        guard !cleanedOrphans else { return }
        cleanedOrphans = true
        let activeRoot = pendingInstall?.stagingRoot
        Task.detached(priority: .utility) {
            Self.cleanupStaleStagingDirectories(excluding: activeRoot)
        }
    }

    private func notifyUpdateAvailable(_ release: ReleaseInfo) {
        guard UserDefaults.standard.string(forKey: Self.lastNotifiedKey) != release.version else { return }
        UserDefaults.standard.set(release.version, forKey: Self.lastNotifiedKey)
        AlertNotifications.post(AlertEvent(
            title: L("发现 Ticker 新版本"),
            body: L("新版本 %@ 已发布，可在「设置 → 通用」一键更新。", release.version),
            sound: true,
            target: "updates.available"
        ))
    }

    private static func isVersion(_ current: String, olderThan remote: String) -> Bool {
        guard current != remote else { return false }
        if let cur = AppVersion.Parsed.parse(current), let next = AppVersion.Parsed.parse(remote) {
            return cur < next
        }
        return true
    }
}
