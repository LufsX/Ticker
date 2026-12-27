import AppKit
import CryptoKit
import Darwin
import Foundation
import os

extension AppUpdater {
    // MARK: - Configuration & Errors

    private nonisolated static let manifestPublicKeyBase64 = "9cZ7CqGfo5a7FuG0yEEZAFRt1B1N4bB36P/4WDIfOFA="
    private nonisolated static let maxMetadataBytes = 256 * 1024
    private nonisolated static let maxDownloadBytes: Int64 = 64 * 1024 * 1024
    private nonisolated static let raceStaggerSeconds: TimeInterval = 1.2
    private nonisolated static let preferredMirrorLock = NSLock()
    private nonisolated(unsafe) static var preferredAutoMirror: UpdateMirror?

    nonisolated static func orderedCandidates(for mirror: UpdateMirror) -> [UpdateMirror] {
        guard mirror == .auto else { return mirror.downloadChain }
        let defaults = UpdateMirror.auto.downloadChain
        let preferred = preferredMirrorLock.withLock { preferredAutoMirror }
        guard let preferred, defaults.contains(preferred) else { return defaults }
        return [preferred] + defaults.filter { $0 != preferred }
    }

    private nonisolated static func rememberPreferredMirror(_ mirror: UpdateMirror) {
        guard mirror != .auto else { return }
        preferredMirrorLock.withLock { preferredAutoMirror = mirror }
    }

    enum UpdateError: LocalizedError {
        case noRelease
        case invalidRelease
        case untrustedURL
        case httpStatus(Int)
        case downloadFailed
        case checksumMismatch
        case extractFailed
        case signatureInvalid
        case replaceFailed(String)
        case relaunchFailed(String)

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
            case .relaunchFailed(let msg): return L("重启应用失败，请手动重新打开 Ticker：%@", msg)
            }
        }
    }

    // MARK: - Staging

    nonisolated static var systemTemporaryDirectory: URL {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let len = confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count)
        if len > 0, len <= buf.count {
            let path = String(cString: buf)
            if !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return FileManager.default.temporaryDirectory
    }

    private nonisolated static var stagingBaseDirectory: URL {
        systemTemporaryDirectory.appendingPathComponent("com.ticker.updates", isDirectory: true)
    }

    nonisolated static func makeStagingDirectory() throws -> URL {
        let dir = stagingBaseDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated static func removeStagingDirectory(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    nonisolated static func cleanupStaleStagingDirectories(excluding activeRoot: URL? = nil) {
        let fm = FileManager.default
        let base = stagingBaseDirectory
        guard let entries = try? fm.contentsOfDirectory(
            at: base, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-3600)
        let activePath = activeRoot?.standardizedFileURL.path
        var remaining = 0
        for url in entries {
            if url.standardizedFileURL.path == activePath {
                remaining += 1
                continue
            }
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if mtime < cutoff {
                try? fm.removeItem(at: url)
            } else {
                remaining += 1
            }
        }
        if remaining == 0 {
            try? fm.removeItem(at: base)
        }
    }

    // MARK: - Manifest Fetch & Verification

    private nonisolated static func isSafePathToken(_ text: String, maxBytes: Int) -> Bool {
        !text.isEmpty && text != "." && text != ".." && text.utf8.count <= maxBytes
            && text.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                    || byte == 45 || byte == 46 || byte == 43 || byte == 95
            }
    }

    private nonisolated static func isStableReleaseTag(_ tag: String) -> Bool {
        guard isSafePathToken(tag, maxBytes: 128), !tag.contains("-") else { return false }
        let core = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3
            && parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }
            && AppVersion.Parsed.parse(core) != nil
    }

    private nonisolated static func isHexSHA256(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
        }
    }

    private nonisolated static func matchesSource(_ response: URLResponse, request: URL) -> Bool {
        guard let final = response.url, final.scheme == "https", final.port == nil,
              final.user == nil, final.password == nil else { return false }
        if final.host == request.host { return true }
        guard request.host == "github.com", let host = final.host?.lowercased() else { return false }
        return host == "github.com"
            || host == "objects.githubusercontent.com"
            || host == "release-assets.githubusercontent.com"
    }

    private nonisolated static func parseExactByteSize(_ raw: Any) -> Int64? {
        guard let num = raw as? NSNumber,
              CFGetTypeID(num) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(num as CFNumber) else { return nil }
        var bytes: Int64 = 0
        guard CFNumberGetValue(num as CFNumber, .sInt64Type, &bytes),
              bytes > 0, bytes <= maxDownloadBytes else { return nil }
        return bytes
    }

    private nonisolated static func normalizeNotes(_ raw: Any?) -> [String] {
        guard let items = raw as? [Any] else { return [] }
        return items.compactMap { ($0 as? String)?
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .filter { !$0.isEmpty }
        .prefix(4)
        .map { $0.count > 120 ? String($0.prefix(119)) + "…" : $0 }
    }

    private nonisolated static func verifyManifestSignature(
        _ sigBase64: String,
        channel: UpdateChannel,
        tag: String,
        version: String,
        assetName: String,
        sha256: String,
        size: Int64,
        notes: [String]
    ) -> Bool {
        guard let pubBytes = Data(base64Encoded: manifestPublicKeyBase64),
              let pubKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubBytes),
              let sigBytes = Data(base64Encoded: sigBase64),
              sigBytes.count == 64 else { return false }
        let ch = channel == .nightly ? "nightly" : "stable"
        var message = "ticker-update-v1\n\(ch)\n\(tag)\n\(version)\n\(assetName)\n\(sha256)\n\(size)\n\(notes.joined(separator: "\n"))"
        let payload = message.withUTF8 { buf in
            buf.baseAddress.map { Data(bytes: $0, count: buf.count) } ?? Data()
        }
        return pubKey.isValidSignature(sigBytes, for: payload)
    }

    private nonisolated static func parseManifest(_ data: Data, channel: UpdateChannel, source: UpdateMirror) -> ReleaseInfo? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = obj.string("version")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !version.isEmpty,
              let assetName = obj.string("asset"),
              assetName == "Ticker-\(version)-macos-arm64.zip",
              isSafePathToken(assetName, maxBytes: 255),
              let sha256 = obj.string("sha256")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              isHexSHA256(sha256) else { return nil }

        var tag: String?
        if let rawTag = obj["tag"] {
            guard let trimmed = (rawTag as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  channel == .nightly ? trimmed == "nightly" : isStableReleaseTag(trimmed) else { return nil }
            tag = trimmed
        }

        var assetSize: Int64?
        if let rawSize = obj["size"], !(rawSize is NSNull) {
            guard let parsed = parseExactByteSize(rawSize) else { return nil }
            assetSize = parsed
        }

        let notes = normalizeNotes(obj["notes"])
        if let rawSig = obj["sig"], !(rawSig is NSNull) {
            guard let sig = (rawSig as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !sig.isEmpty, let tag, let assetSize,
                  verifyManifestSignature(sig, channel: channel, tag: tag, version: version,
                                          assetName: assetName, sha256: sha256, size: assetSize, notes: notes) else {
                return nil
            }
        } else if source != .direct {
            // Mirrors must serve an Ed25519-signed manifest.
            return nil
        }

        let route = channel == .nightly ? "download/nightly" : (tag.map { "download/\($0)" } ?? "latest/download")
        let page = channel == .nightly ? "tag/nightly" : (tag.map { "tag/\($0)" } ?? "latest")
        let assetURL = URL(string: "https://github.com/\(repo)/releases/\(route)/")!.appendingPathComponent(assetName)
        let htmlURL = URL(string: "https://github.com/\(repo)/releases/\(page)")!

        return ReleaseInfo(
            version: version,
            htmlURL: htmlURL,
            assetName: assetName,
            assetURL: assetURL,
            assetSize: assetSize,
            sha256: sha256,
            notes: notes,
            isNightly: channel == .nightly
        )
    }

    private nonisolated static func fetchManifest(
        session: URLSession,
        from candidate: UpdateMirror,
        manifestURL: URL,
        channel: UpdateChannel
    ) async throws -> ReleaseInfo {
        let targetURL = candidate.rewrite(manifestURL)
        var req = URLRequest(url: targetURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        req.setValue("no-cache", forHTTPHeaderField: "Pragma")
        req.setValue("Ticker/\(AppVersion.current.display)", forHTTPHeaderField: "User-Agent")

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: req)
        } catch let err as URLError where err.code == .cancelled {
            throw CancellationError()
        }

        guard matchesSource(response, request: targetURL) else { throw UpdateError.untrustedURL }
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 { throw UpdateError.noRelease }
            guard (200..<300).contains(http.statusCode) else { throw UpdateError.httpStatus(http.statusCode) }
        }
        if response.expectedContentLength > Int64(maxMetadataBytes) {
            throw UpdateError.downloadFailed
        }

        var data = Data()
        data.reserveCapacity(min(max(Int(response.expectedContentLength), 512), maxMetadataBytes))
        do {
            for try await byte in bytes {
                guard data.count < maxMetadataBytes else { throw UpdateError.downloadFailed }
                data.append(byte)
            }
        } catch let err as URLError where err.code == .cancelled {
            throw CancellationError()
        }

        guard let release = parseManifest(data, channel: channel, source: candidate) else {
            throw UpdateError.invalidRelease
        }
        return release
    }

    private enum RaceEvent: Sendable {
        case attempt(UpdateMirror, Result<ReleaseInfo, Error>, fatal: Bool)
        case stagger(Int)
    }

    nonisolated static func fetchRelease(channel: UpdateChannel, mirror: UpdateMirror) async throws -> ReleaseInfo {
        let endpoint = channel == .nightly
            ? "https://github.com/\(repo)/releases/download/nightly/latest.json"
            : "https://github.com/\(repo)/releases/latest/download/latest.json"
        guard let manifestURL = URL(string: endpoint) else { throw UpdateError.invalidRelease }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 25
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let candidates = orderedCandidates(for: mirror)
        if candidates.count == 1 {
            return try await fetchManifest(session: session, from: candidates[0], manifestURL: manifestURL, channel: channel)
        }

        let winner: (UpdateMirror, ReleaseInfo) = try await withThrowingTaskGroup(of: RaceEvent.self) { group in
            var nextIndex = 0
            var active = 0
            var tickGen = 0
            var lastError: Error?

            func launchNext() {
                guard nextIndex < candidates.count else { return }
                let candidate = candidates[nextIndex]
                nextIndex += 1
                active += 1
                tickGen += 1
                let currentGen = tickGen
                group.addTask {
                    do {
                        let release = try await fetchManifest(session: session, from: candidate, manifestURL: manifestURL, channel: channel)
                        return .attempt(candidate, .success(release), fatal: false)
                    } catch {
                        let isDirect404: Bool
                        if candidate == .direct, case UpdateError.noRelease = error {
                            isDirect404 = true
                        } else {
                            isDirect404 = false
                        }
                        return .attempt(candidate, .failure(error), fatal: isDirect404)
                    }
                }
                if nextIndex < candidates.count {
                    group.addTask {
                        try? await Task.sleep(for: .seconds(raceStaggerSeconds))
                        return .stagger(currentGen)
                    }
                }
            }

            launchNext()

            while let event = try await group.next() {
                try Task.checkCancellation()
                switch event {
                case .stagger(let gen):
                    if gen == tickGen { launchNext() }
                case .attempt(let winnerMirror, .success(let release), _):
                    group.cancelAll()
                    return (winnerMirror, release)
                case .attempt(_, .failure(let error), let fatal):
                    active -= 1
                    if fatal {
                        group.cancelAll()
                        throw error
                    }
                    if !(error is CancellationError) { lastError = error }
                    if active == 0 && nextIndex < candidates.count {
                        launchNext()
                    } else if active == 0 && nextIndex == candidates.count {
                        group.cancelAll()
                        throw lastError ?? UpdateError.downloadFailed
                    }
                }
            }
            throw lastError ?? UpdateError.downloadFailed
        }

        if mirror == .auto { rememberPreferredMirror(winner.0) }
        return winner.1
    }

    // MARK: - Download & Hashing

    private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let destination: URL
        let expectedSize: Int64?
        let onProgress: @Sendable (Int) -> Void
        private let lock = NSLock()
        private var lastPercent = 0
        private var continuation: CheckedContinuation<Void, Error>?
        private var result: Result<Void, Error>?

        init(destination: URL, expectedSize: Int64?, onProgress: @escaping @Sendable (Int) -> Void) {
            self.destination = destination
            self.expectedSize = expectedSize
            self.onProgress = onProgress
        }

        func start(task: URLSessionDownloadTask, continuation: CheckedContinuation<Void, Error>) {
            let earlyResult: Result<Void, Error>? = lock.withLock {
                if let result { return result }
                self.continuation = continuation
                return nil
            }
            if let earlyResult {
                continuation.resume(with: earlyResult)
            } else {
                task.resume()
                if Task.isCancelled { task.cancel() }
            }
        }

        private func finish(_ next: Result<Void, Error>) {
            let cont: CheckedContinuation<Void, Error>? = lock.withLock {
                guard result == nil else { return nil }
                result = next
                let c = continuation
                continuation = nil
                return c
            }
            cont?.resume(with: next)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesWritten > AppUpdater.maxDownloadBytes
                || (expectedSize != nil && totalBytesWritten > expectedSize!) {
                finish(.failure(UpdateError.downloadFailed))
                downloadTask.cancel()
                return
            }
            let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : (expectedSize ?? 0)
            guard total > 0 else { return }
            let percent = min(99, Int((min(1, max(0, Double(totalBytesWritten) / Double(total))) * 100).rounded()))
            if percent > lastPercent {
                lastPercent = percent
                onProgress(percent)
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                finish(.failure(UpdateError.httpStatus(http.statusCode)))
                return
            }
            guard let fileSize = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber)?.int64Value,
                  fileSize > 0, fileSize <= AppUpdater.maxDownloadBytes else {
                finish(.failure(UpdateError.downloadFailed))
                return
            }
            if let expectedSize, fileSize != expectedSize {
                finish(.failure(UpdateError.checksumMismatch))
                return
            }
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
                onProgress(100)
                finish(.success(()))
            } catch {
                finish(.failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let urlErr = error as? URLError, urlErr.code == .cancelled {
                finish(.failure(CancellationError()))
            } else if let error {
                finish(.failure(error))
            } else {
                finish(.failure(UpdateError.downloadFailed))
            }
        }
    }

    private nonisolated static func sha256File(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let done = try autoreleasepool { () -> Bool in
                let chunk = try handle.read(upToCount: 65_536) ?? Data()
                guard !chunk.isEmpty else { return true }
                hasher.update(data: chunk)
                return false
            }
            if done { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func downloadFile(
        from url: URL,
        to destination: URL,
        expectedHash: String,
        expectedSize: Int64?,
        onProgress: @escaping @Sendable (Int) -> Void
    ) async throws {
        try Task.checkCancellation()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 180
        let delegate = DownloadDelegate(destination: destination, expectedSize: expectedSize, onProgress: onProgress)
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("Ticker/\(AppVersion.current.display)", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: req)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                delegate.start(task: task, continuation: cont)
            }
        } onCancel: {
            task.cancel()
        }

        try Task.checkCancellation()
        guard try sha256File(at: destination) == expectedHash else {
            throw UpdateError.checksumMismatch
        }
    }

    // MARK: - Extract, Verify & Relaunch

    private nonisolated static func runTool(_ path: String, _ arguments: [String]) async throws {
        struct RunState {
            var process: Process?
            var cancelled = false
        }
        let state = OSAllocatedUnfairLock(initialState: RunState())
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.currentDirectoryURL = URL(fileURLWithPath: "/")
                process.environment = [
                    "PATH": "/usr/bin:/bin",
                    "TMPDIR": systemTemporaryDirectory.path,
                ]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                let alreadyCancelled = state.withLock { s -> Bool in
                    if s.cancelled { return true }
                    s.process = process
                    return false
                }
                if alreadyCancelled {
                    cont.resume(throwing: CancellationError())
                    return
                }
                process.terminationHandler = { proc in
                    let wasCancelled = state.withLock { s -> Bool in
                        s.process = nil
                        return s.cancelled
                    }
                    if wasCancelled {
                        cont.resume(throwing: CancellationError())
                    } else if proc.terminationStatus == 0 {
                        cont.resume()
                    } else {
                        cont.resume(throwing: NSError(domain: "TickerUpdater", code: Int(proc.terminationStatus)))
                    }
                }
                do {
                    try process.run()
                } catch {
                    state.withLock { $0.process = nil }
                    process.terminationHandler = nil
                    cont.resume(throwing: error)
                }
            }
        } onCancel: {
            let proc = state.withLock { s -> Process? in
                s.cancelled = true
                return s.process
            }
            if let proc, proc.isRunning {
                proc.terminate()
            }
        }
    }

    private nonisolated static func extractAndVerify(
        zipURL: URL,
        stagingRoot: URL,
        expectedBundleID: String
    ) async throws -> URL {
        let extractDir = stagingRoot.appendingPathComponent("extract", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        do {
            try await runTool("/usr/bin/ditto", ["-x", "-k", zipURL.path, extractDir.path])
        } catch {
            throw UpdateError.extractFailed
        }

        let stagedApp = extractDir.appendingPathComponent("Ticker.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: stagedApp.path),
              Bundle(url: stagedApp)?.bundleIdentifier == expectedBundleID else {
            throw UpdateError.extractFailed
        }

        do {
            try await runTool("/usr/bin/codesign", ["--verify", "--strict", stagedApp.path])
        } catch {
            throw UpdateError.signatureInvalid
        }

        try? await runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", stagedApp.path])
        return stagedApp
    }

    static func relaunchAndTerminate(appURL: URL, onFailure: @escaping @MainActor (Error) -> Void) {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = false
        config.arguments = ["--allow-multiple"]
        config.environment = [
            "TICKER_WAIT_PID": String(ProcessInfo.processInfo.processIdentifier),
        ]
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { app, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if app != nil {
                        NSApp.terminate(nil)
                    } else {
                        onFailure(error ?? NSError(domain: "TickerUpdater", code: -1))
                    }
                }
            }
        }
    }

    nonisolated static func runInstallPipeline(
        release: ReleaseInfo,
        mirror: UpdateMirror,
        stagingRoot: URL,
        expectedBundleID: String,
        onState: @escaping @Sendable (State) -> Void
    ) async throws -> URL {
        let zipURL = stagingRoot.appendingPathComponent("update.zip")
        var lastError: Error?
        var downloaded = false

        for candidate in orderedCandidates(for: mirror) {
            try Task.checkCancellation()
            let label = candidate.title
            onState(.downloading(release, mirror: label, progress: 0))
            do {
                try await downloadFile(
                    from: candidate.rewrite(release.assetURL),
                    to: zipURL,
                    expectedHash: release.sha256,
                    expectedSize: release.assetSize
                ) { percent in
                    onState(.downloading(release, mirror: label, progress: percent))
                }
                if mirror == .auto { rememberPreferredMirror(candidate) }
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
        onState(.installing(version: release.version))
        let stagedApp = try await extractAndVerify(zipURL: zipURL, stagingRoot: stagingRoot, expectedBundleID: expectedBundleID)
        try Task.checkCancellation()
        return stagedApp
    }
}
