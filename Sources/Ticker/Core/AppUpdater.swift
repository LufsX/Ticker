import AppKit
import CommonCrypto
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

    struct ReleaseInfo: Equatable {
        let version: String
        let htmlURL: URL
        let assetName: String
        let assetURL: URL
        let sha256: String?
        let checksumsURL: URL?
        let isNightly: Bool
    }

    enum State: Equatable {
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
    private var pendingInstall: PendingInstall?
    private var downloadAttempt: UUID?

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
        if case .readyToRelaunch = state { return }
        if state != .idle { state = .idle }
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
            sound: false
        ))
    }

    func check(channel: UpdateChannel, silent: Bool = false) {
        activeTask?.cancel()
        clearPendingInstall()
        if !silent { state = .checking }
        activeTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.activeTask = nil } }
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
        activeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    self.activeTask = nil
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
                    let initial = State.downloading(release, mirror: label, progress: 0)
                    if self.state != initial { self.state = initial }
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

    // MARK: - Networking & Verification

    private enum UpdateError: LocalizedError {
        case noRelease
        case invalidRelease
        case untrustedURL
        case httpStatus(Int)
        case downloadFailed
        case checksumMismatch
        case extractFailed
        case signatureInvalid
        case replaceFailed(String)

        var errorDescription: String? {
            switch self {
            case .noRelease: return L("当前通道暂无已发布版本")
            case .invalidRelease: return L("未找到适配当前架构的安装包")
            case .untrustedURL: return L("下载地址不受信任")
            case .httpStatus(let code): return L("服务器返回错误（HTTP %d）", code)
            case .downloadFailed: return L("下载安装包失败，请切换下载线路或手动下载")
            case .checksumMismatch: return L("安装包校验失败，请重试或切换下载线路")
            case .extractFailed: return L("解压安装包失败")
            case .signatureInvalid: return L("安装包签名校验未通过")
            case .replaceFailed(let msg): return L("替换应用失败：%@", msg)
            }
        }
    }

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
            let digest: String?
        }
        let tag_name: String
        let html_url: String
        let body: String?
        let assets: [Asset]
    }

    private nonisolated static func isTrustedGitHubHost(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return host == "github.com"
            || host == "objects.githubusercontent.com"
            || host == "release-assets.githubusercontent.com"
    }

    private nonisolated static func fetchRelease(channel: UpdateChannel) async throws -> ReleaseInfo {
        let endpoint: String
        switch channel {
        case .stable: endpoint = "https://api.github.com/repos/\(repo)/releases/latest"
        case .nightly: endpoint = "https://api.github.com/repos/\(repo)/releases/tags/nightly"
        }
        guard let url = URL(string: endpoint) else { throw UpdateError.invalidRelease }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Ticker/\(AppVersion.current.display)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 { throw UpdateError.noRelease }
            guard (200..<300).contains(http.statusCode) else { throw UpdateError.httpStatus(http.statusCode) }
        }

        let decoded = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard let htmlURL = URL(string: decoded.html_url), isTrustedGitHubHost(htmlURL) else {
            throw UpdateError.untrustedURL
        }
        guard let asset = decoded.assets.first(where: {
            $0.name.hasPrefix("Ticker-") && $0.name.hasSuffix("-macos-arm64.zip")
        }), let assetURL = URL(string: asset.browser_download_url), isTrustedGitHubHost(assetURL) else {
            throw UpdateError.invalidRelease
        }

        let version = extractVersion(fromAssetName: asset.name) ?? decoded.tag_name
        let sha = extractSHA256(digest: asset.digest, body: decoded.body)
        let sumsURL = decoded.assets
            .first(where: { $0.name == "SHA256SUMS.txt" })
            .flatMap { URL(string: $0.browser_download_url) }
            .flatMap { isTrustedGitHubHost($0) ? $0 : nil }

        return ReleaseInfo(
            version: version,
            htmlURL: htmlURL,
            assetName: asset.name,
            assetURL: assetURL,
            sha256: sha,
            checksumsURL: sumsURL,
            isNightly: channel == .nightly
        )
    }

    private nonisolated static func extractVersion(fromAssetName name: String) -> String? {
        let prefix = "Ticker-"
        let suffix = "-macos-arm64.zip"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        let inner = String(name.dropFirst(prefix.count).dropLast(suffix.count))
        return AppVersion.Parsed.parse(inner) != nil ? inner : nil
    }

    private nonisolated static func isHexSHA256(_ s: String) -> Bool {
        s.count == 64 && s.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) || ($0 >= 65 && $0 <= 70)
        }
    }

    private nonisolated static func extractSHA256(digest: String?, body: String?) -> String? {
        if let digest {
            let trimmed = digest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.hasPrefix("sha256:") {
                let hex = String(trimmed.dropFirst(7))
                if isHexSHA256(hex) { return hex }
            }
        }
        if let body {
            for line in body.split(separator: "\n") where line.localizedCaseInsensitiveContains("sha-256") || line.localizedCaseInsensitiveContains("sha256") {
                for token in line.split(whereSeparator: { !($0.isASCII && ($0.isNumber || ("a"..."f").contains($0) || ("A"..."F").contains($0))) }) {
                    let candidate = String(token).lowercased()
                    if isHexSHA256(candidate) { return candidate }
                }
            }
        }
        return nil
    }

    private nonisolated static func resolveSHA256(for release: ReleaseInfo) async -> String? {
        if let sha = release.sha256 { return sha }
        guard let sumsURL = release.checksumsURL else { return nil }
        // Prefer direct GitHub for SHA256SUMS.txt so nightly never hits a stale mirror cache.
        var req = URLRequest(url: sumsURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("Ticker/\(AppVersion.current.display)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        for line in text.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            let hash = String(parts[0]).lowercased()
            let file = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            if file == release.assetName, isHexSHA256(hash) { return hash }
        }
        return nil
    }

    private nonisolated static func sha256File(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var ctx = CC_SHA256_CTX()
        CC_SHA256_Init(&ctx)
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            chunk.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress {
                    _ = CC_SHA256_Update(&ctx, base, CC_LONG(ptr.count))
                }
            }
        }
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&digest, &ctx)
        let hex = Array("0123456789abcdef".utf8)
        return String(unsafeUninitializedCapacity: digest.count * 2) { buffer in
            for (i, byte) in digest.enumerated() {
                buffer[2 * i] = hex[Int(byte >> 4)]
                buffer[2 * i + 1] = hex[Int(byte & 15)]
            }
            return buffer.count
        }
    }

    private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let destination: URL
        let requireGitHub: Bool
        let onProgress: @Sendable (Int) -> Void
        // URLSession invokes these callbacks on its serial delegate queue.
        private var lastPercent = 0
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Error>?
        private var finished = false

        init(destination: URL, requireGitHub: Bool, onProgress: @escaping @Sendable (Int) -> Void) {
            self.destination = destination
            self.requireGitHub = requireGitHub
            self.onProgress = onProgress
        }

        func setContinuation(_ cont: CheckedContinuation<Void, Error>) {
            lock.lock()
            // Cancellation may reach the delegate before the operation registers its continuation.
            if finished {
                lock.unlock()
                cont.resume(throwing: CancellationError())
                return
            }
            continuation = cont
            lock.unlock()
        }

        private func complete(_ result: Result<Void, Error>) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(with: result)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0 else { return }
            let fraction = min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            let percent = min(99, Int((fraction * 100).rounded()))
            if percent > lastPercent {
                lastPercent = percent
                onProgress(percent)
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                complete(.failure(UpdateError.httpStatus(http.statusCode)))
                return
            }
            if requireGitHub {
                guard let url = downloadTask.response?.url, AppUpdater.isTrustedGitHubHost(url) else {
                    complete(.failure(UpdateError.untrustedURL))
                    return
                }
            }
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
                onProgress(100)
                complete(.success(()))
            } catch {
                complete(.failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let urlErr = error as? URLError, urlErr.code == .cancelled {
                complete(.failure(CancellationError()))
            } else if let error {
                complete(.failure(error))
            } else {
                complete(.failure(UpdateError.downloadFailed))
            }
        }
    }

    private nonisolated static func downloadFile(from url: URL, to destination: URL, expectedHash: String?,
                                                  onProgress: @escaping @Sendable (Int) -> Void) async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 180
        let delegate = DownloadDelegate(destination: destination, requireGitHub: expectedHash == nil, onProgress: onProgress)
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("Ticker/\(AppVersion.current.display)", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: req)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                delegate.setContinuation(cont)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        if let expectedHash, try sha256File(at: destination) != expectedHash {
            throw UpdateError.checksumMismatch
        }
    }

    // MARK: - Extract, Verify, Replace & Relaunch

    private nonisolated static func runTool(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "TickerUpdater", code: Int(process.terminationStatus))
        }
    }

    private nonisolated static func extractAndVerify(
        zipURL: URL,
        stagingRoot: URL,
        expectedBundleID: String
    ) throws -> URL {
        let extractDir = stagingRoot.appendingPathComponent("extract", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        do {
            try runTool("/usr/bin/ditto", ["-x", "-k", zipURL.path, extractDir.path])
        } catch {
            throw UpdateError.extractFailed
        }

        let stagedApp = extractDir.appendingPathComponent("Ticker.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: stagedApp.path),
              Bundle(url: stagedApp)?.bundleIdentifier == expectedBundleID else {
            throw UpdateError.extractFailed
        }

        do {
            try runTool("/usr/bin/codesign", ["--verify", "--strict", stagedApp.path])
        } catch {
            throw UpdateError.signatureInvalid
        }

        // Ensure no quarantine attribute sneaks onto the staged bundle.
        try? runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", stagedApp.path])
        return stagedApp
    }

    private static func relaunchAndTerminate(appURL: URL) throws {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c",
            "pid=\"$1\"; app=\"$2\"; i=0; while kill -0 \"$pid\" 2>/dev/null && [ \"$i\" -lt 100 ]; do sleep 0.1; i=$((i+1)); done; open -n \"$app\"",
            "_",
            String(ProcessInfo.processInfo.processIdentifier),
            appURL.path
        ]
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
        NSApp.terminate(nil)
    }
}
