import AppKit
import CommonCrypto
import Foundation

extension AppUpdater {
    // MARK: - Networking & Verification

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

    nonisolated static var stagingBaseDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("com.ticker.updates", isDirectory: true)
    }

    private nonisolated static func isTrustedGitHubHost(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return host == "github.com"
            || host == "objects.githubusercontent.com"
            || host == "release-assets.githubusercontent.com"
    }

    private nonisolated static func fetchData(for req: URLRequest, token: OperationToken) throws -> (Data, URLResponse) {
        if token.isCancelled { throw CancellationError() }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        let session = URLSession(configuration: cfg)
        defer {
            token.setCancel(nil)
            session.finishTasksAndInvalidate()
        }
        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            var result: Result<(Data, URLResponse), Error>?
        }
        let box = Box()
        let task = session.dataTask(with: req) { data, response, error in
            if let urlErr = error as? URLError, urlErr.code == .cancelled {
                box.result = .failure(CancellationError())
            } else if let error {
                box.result = .failure(error)
            } else if let data, let response {
                box.result = .success((data, response))
            } else {
                box.result = .failure(UpdateError.downloadFailed)
            }
            sem.signal()
        }
        token.setCancel { task.cancel() }
        task.resume()
        sem.wait()
        if token.isCancelled { throw CancellationError() }
        return try (box.result ?? .failure(UpdateError.downloadFailed)).get()
    }

    private nonisolated static func isTrustedRepoReleaseURL(_ url: URL) -> Bool {
        guard isTrustedGitHubHost(url) else { return false }
        if url.host?.lowercased() == "github.com" {
            return url.path.lowercased().hasPrefix("/\(repo.lowercased())/releases/")
        }
        return true
    }

    private nonisolated static func parseManifest(_ data: Data, channel: UpdateChannel, trustedOrigin: Bool) -> ReleaseInfo? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = (obj["version"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !version.isEmpty,
              let assetName = obj["asset"] as? String,
              assetName.hasPrefix("Ticker-"), assetName.hasSuffix("-macos-arm64.zip"),
              let urlStr = obj["url"] as? String,
              let assetURL = URL(string: urlStr),
              isTrustedRepoReleaseURL(assetURL) else {
            return nil
        }

        let fallbackPage = URL(string: "https://github.com/\(repo)/releases")!
        let htmlURL: URL
        if let pageStr = obj["page"] as? String,
           let parsed = URL(string: pageStr),
           isTrustedRepoReleaseURL(parsed) {
            htmlURL = parsed
        } else {
            htmlURL = fallbackPage
        }

        var sha: String?
        if let rawSHA = (obj["sha256"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           isHexSHA256(rawSHA) {
            sha = rawSHA
        }

        let checksumsURL = assetURL.deletingLastPathComponent().appendingPathComponent("SHA256SUMS.txt")
        let isNightly = (obj["channel"] as? String)?.lowercased() == "nightly" || channel == .nightly
        return ReleaseInfo(
            version: version,
            htmlURL: htmlURL,
            assetName: assetName,
            assetURL: assetURL,
            sha256: sha,
            checksumsURL: checksumsURL,
            isNightly: isNightly,
            trustedOrigin: trustedOrigin
        )
    }

    nonisolated static func fetchRelease(channel: UpdateChannel, mirror: UpdateMirror, token: OperationToken) throws -> ReleaseInfo {
        let manifestEndpoint: String
        switch channel {
        case .stable: manifestEndpoint = "https://github.com/\(repo)/releases/latest/download/latest.json"
        case .nightly: manifestEndpoint = "https://github.com/\(repo)/releases/download/nightly/latest.json"
        }
        guard let manifestURL = URL(string: manifestEndpoint) else { throw UpdateError.invalidRelease }

        var sawNotFound = false
        var lastError: Error?
        for candidate in mirror.downloadChain {
            if token.isCancelled { throw CancellationError() }
            let targetURL = candidate.rewrite(manifestURL)
            var req = URLRequest(url: targetURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            req.setValue("no-cache", forHTTPHeaderField: "Pragma")
            req.setValue("Ticker/\(AppVersion.current.display)", forHTTPHeaderField: "User-Agent")

            do {
                let (data, response) = try fetchData(for: req, token: token)
                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 404 {
                        sawNotFound = true
                        if candidate == .direct { break }
                        continue
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        lastError = UpdateError.httpStatus(http.statusCode)
                        continue
                    }
                }
                if let release = parseManifest(data, channel: channel, trustedOrigin: candidate == .direct) {
                    return release
                }
                lastError = UpdateError.invalidRelease
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        // Backward-compatible fallback for older releases published before latest.json existed.
        if sawNotFound {
            do {
                return try fetchReleaseFromGitHubAPI(channel: channel, token: token)
            } catch is CancellationError {
                throw CancellationError()
            } catch UpdateError.noRelease {
                throw UpdateError.noRelease
            } catch {
                throw lastError ?? UpdateError.noRelease
            }
        }

        throw lastError ?? UpdateError.downloadFailed
    }

    private nonisolated static func fetchReleaseFromGitHubAPI(channel: UpdateChannel, token: OperationToken) throws -> ReleaseInfo {
        let endpoint: String
        switch channel {
        case .stable: endpoint = "https://api.github.com/repos/\(repo)/releases/latest"
        case .nightly: endpoint = "https://api.github.com/repos/\(repo)/releases/tags/nightly"
        }
        guard let url = URL(string: endpoint) else { throw UpdateError.invalidRelease }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Ticker/\(AppVersion.current.display)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try fetchData(for: req, token: token)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 { throw UpdateError.noRelease }
            guard (200..<300).contains(http.statusCode) else { throw UpdateError.httpStatus(http.statusCode) }
        }

        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tagName = obj["tag_name"] as? String,
              let htmlStr = obj["html_url"] as? String,
              let assets = obj["assets"] as? [[String: Any]] else {
            throw UpdateError.invalidRelease
        }
        guard let htmlURL = URL(string: htmlStr), isTrustedGitHubHost(htmlURL) else {
            throw UpdateError.untrustedURL
        }
        var matchedAsset: (name: String, url: URL, digest: String?)?
        var sumsURL: URL?
        for item in assets {
            guard let name = item["name"] as? String,
                  let dlStr = item["browser_download_url"] as? String,
                  let dlURL = URL(string: dlStr) else { continue }
            if matchedAsset == nil, name.hasPrefix("Ticker-"), name.hasSuffix("-macos-arm64.zip"), isTrustedGitHubHost(dlURL) {
                matchedAsset = (name, dlURL, item["digest"] as? String)
            } else if sumsURL == nil, name == "SHA256SUMS.txt", isTrustedGitHubHost(dlURL) {
                sumsURL = dlURL
            }
        }
        guard let asset = matchedAsset else {
            throw UpdateError.invalidRelease
        }

        let version = extractVersion(fromAssetName: asset.name) ?? tagName
        let sha = extractSHA256(digest: asset.digest, body: obj["body"] as? String)

        return ReleaseInfo(
            version: version,
            htmlURL: htmlURL,
            assetName: asset.name,
            assetURL: asset.url,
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

    @inline(__always)
    private nonisolated static func isHexByte(_ b: UInt8) -> Bool {
        (b >= 48 && b <= 57) || (b >= 97 && b <= 102) || (b >= 65 && b <= 70)
    }

    private nonisolated static func isHexSHA256(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy(isHexByte)
    }

    private nonisolated static func extractSHA256(digest: String?, body: String?) -> String? {
        if let digest {
            let trimmed = digest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.hasPrefix("sha256:") {
                let hex = String(trimmed.dropFirst(7))
                if isHexSHA256(hex) { return hex }
            }
        }
        if var body {
            return body.withUTF8 { utf8 in
                var i = 0
                let n = utf8.count
                while i < n {
                    var lineEnd = i
                    while lineEnd < n && utf8[lineEnd] != 0x0A { lineEnd += 1 }
                    let lineSlice = utf8[i..<lineEnd]
                    let lineStr = String(decoding: lineSlice, as: UTF8.self).lowercased()
                    if lineStr.contains("sha-256") || lineStr.contains("sha256") {
                        var k = i
                        while k < lineEnd {
                            while k < lineEnd && !isHexByte(utf8[k]) { k += 1 }
                            let start = k
                            while k < lineEnd && isHexByte(utf8[k]) { k += 1 }
                            if k - start == 64 {
                                return String(decoding: utf8[start..<k], as: UTF8.self).lowercased()
                            }
                        }
                    }
                    i = lineEnd + 1
                }
                return nil
            }
        }
        return nil
    }

    private nonisolated static func fetchChecksumFromURL(_ url: URL, assetName: String, token: OperationToken) -> String? {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("Ticker/\(AppVersion.current.display)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? fetchData(for: req, token: token),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        for line in text.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            let hash = String(parts[0]).lowercased()
            let file = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            if file == assetName, isHexSHA256(hash) { return hash }
        }
        return nil
    }

    nonisolated static func resolveSHA256(for release: ReleaseInfo, mirror: UpdateMirror, token: OperationToken) throws -> String? {
        if release.trustedOrigin, let sha = release.sha256 { return sha }
        if let sumsURL = release.checksumsURL {
            // Prefer direct GitHub for SHA256SUMS.txt so mirror manifests cannot forge both payload and digest.
            if let directHash = fetchChecksumFromURL(sumsURL, assetName: release.assetName, token: token) {
                if let claimed = release.sha256, claimed != directHash {
                    throw UpdateError.checksumMismatch
                }
                return directHash
            }
            // When direct GitHub is unreachable, cross-verify mirror-claimed SHA-256 against an independent mirror.
            if let claimed = release.sha256 {
                let primaries = Set(mirror == .auto ? [] : [mirror])
                for peer in [UpdateMirror.ghproxy, .ghfast, .etc] where !primaries.contains(peer) {
                    if token.isCancelled { throw CancellationError() }
                    if let peerHash = fetchChecksumFromURL(peer.rewrite(sumsURL), assetName: release.assetName, token: token) {
                        guard peerHash == claimed else { throw UpdateError.checksumMismatch }
                        return claimed
                    }
                }
            }
        }
        return nil
    }

    nonisolated static func sha256File(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var ctx = CC_SHA256_CTX()
        CC_SHA256_Init(&ctx)
        while true {
            let empty = try autoreleasepool { () -> Bool in
                let chunk = try handle.read(upToCount: 65_536) ?? Data()
                if chunk.isEmpty { return true }
                chunk.withUnsafeBytes { ptr in
                    if let base = ptr.baseAddress {
                        _ = CC_SHA256_Update(&ctx, base, CC_LONG(ptr.count))
                    }
                }
                return false
            }
            if empty { break }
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
        private let sem = DispatchSemaphore(value: 0)
        private var result: Result<Void, Error>?

        init(destination: URL, requireGitHub: Bool, onProgress: @escaping @Sendable (Int) -> Void) {
            self.destination = destination
            self.requireGitHub = requireGitHub
            self.onProgress = onProgress
        }

        func wait() throws {
            sem.wait()
            lock.lock()
            let r = result ?? .failure(UpdateError.downloadFailed)
            lock.unlock()
            try r.get()
        }

        private func complete(_ next: Result<Void, Error>) {
            lock.lock()
            guard result == nil else {
                lock.unlock()
                return
            }
            result = next
            lock.unlock()
            sem.signal()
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

    nonisolated static func downloadFile(from url: URL, to destination: URL, expectedHash: String?,
                                         token: OperationToken,
                                         onProgress: @escaping @Sendable (Int) -> Void) throws {
        if token.isCancelled { throw CancellationError() }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 180
        let delegate = DownloadDelegate(destination: destination, requireGitHub: expectedHash == nil, onProgress: onProgress)
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer {
            token.setCancel(nil)
            session.finishTasksAndInvalidate()
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("Ticker/\(AppVersion.current.display)", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: req)
        token.setCancel { task.cancel() }
        task.resume()
        try delegate.wait()
        if token.isCancelled { throw CancellationError() }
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

    nonisolated static func extractAndVerify(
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

    static func relaunchAndTerminate(appURL: URL) throws {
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

    nonisolated static func runInstallPipeline(
        release: ReleaseInfo,
        mirror: UpdateMirror,
        stagingRoot: URL,
        expectedBundleID: String,
        token: OperationToken,
        onState: @escaping @Sendable (State) -> Void
    ) throws -> URL {
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let expectedHash = try resolveSHA256(for: release, mirror: mirror, token: token)
        let zipURL = stagingRoot.appendingPathComponent("update.zip")

        var downloaded = false
        var lastError: Error?
        // An ad-hoc signature does not authenticate a mirror's content.
        for candidate in expectedHash == nil ? [.direct] : mirror.downloadChain {
            if token.isCancelled { throw CancellationError() }
            let targetURL = candidate.rewrite(release.assetURL)
            let label = candidate.title
            onState(.downloading(release, mirror: label, progress: 0))
            do {
                try downloadFile(from: targetURL, to: zipURL, expectedHash: expectedHash, token: token) { percent in
                    onState(.downloading(release, mirror: label, progress: percent))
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

        if token.isCancelled { throw CancellationError() }
        onState(.installing(version: release.version))
        let stagedApp = try extractAndVerify(zipURL: zipURL, stagingRoot: stagingRoot, expectedBundleID: expectedBundleID)
        if token.isCancelled { throw CancellationError() }
        return stagedApp
    }

    nonisolated static func cleanupStaleStagingDirectories() {
        let base = stagingBaseDirectory
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: base.path, isDirectory: &isDir), isDir.boolValue else { return }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: base, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-3600)
        var remaining = 0
        for url in entries {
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
}
