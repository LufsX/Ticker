import Foundation

/// Structured build version metadata (`<semver>-r<commitCount>-<shortHash>`)
/// read from `Info.plist` and designed for future update checks.
struct AppVersion: Equatable {
    private static func trimASCII(_ raw: String) -> String {
        let utf8 = raw.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end && utf8[start] <= 0x20 { utf8.formIndex(after: &start) }
        while end > start {
            let prev = utf8.index(before: end)
            if utf8[prev] <= 0x20 { end = prev } else { break }
        }
        return start == utf8.startIndex && end == utf8.endIndex ? raw : String(raw[start..<end])
    }

    struct Parsed: Equatable, Comparable {
        let major: Int
        let minor: Int
        let patch: Int
        let revision: Int?
        let commit: String?

        static func parse(_ raw: String) -> Parsed? {
            var s = trimASCII(raw)
            if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
            guard !s.isEmpty else { return nil }
            let parts = s.split(separator: "-", omittingEmptySubsequences: false)
            let nums = parts[0].split(separator: ".").compactMap { Int($0) }
            guard nums.count >= 2 else { return nil }
            let major = nums[0]
            let minor = nums[1]
            let patch = nums.count >= 3 ? nums[2] : 0
            var revision: Int?
            var commit: String?
            if parts.count >= 2 {
                let p1 = String(parts[1])
                if p1.hasPrefix("r"), let rev = Int(p1.dropFirst()) {
                    revision = rev
                    if parts.count >= 3, !parts[2].isEmpty { commit = String(parts[2]) }
                } else if !p1.isEmpty {
                    commit = p1
                }
            }
            return Parsed(major: major, minor: minor, patch: patch, revision: revision, commit: commit)
        }

        static func < (lhs: Parsed, rhs: Parsed) -> Bool {
            if lhs.major != rhs.major { return lhs.major < rhs.major }
            if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
            if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
            return (lhs.revision ?? 0) < (rhs.revision ?? 0)
        }
    }

    let short: String
    let revision: Int?
    let commit: String?
    let display: String

    static let current: AppVersion = {
        if let rawEnv = ProcessInfo.processInfo.environment["TICKER_VERSION_OVERRIDE"] {
            let rawOverride = trimASCII(rawEnv)
            if !rawOverride.isEmpty, let parsed = Parsed.parse(rawOverride) {
                let short = "\(parsed.major).\(parsed.minor).\(parsed.patch)"
                return AppVersion(short: short, revision: parsed.revision, commit: parsed.commit, display: rawOverride)
            }
        }
        let info = Bundle.main.infoDictionary ?? [:]
        let short = (info["CFBundleShortVersionString"] as? String).map(trimASCII) ?? "0.1.0"
        let rev = (info["CFBundleVersion"] as? String).flatMap { Int(trimASCII($0)) }
        let rawCommit = (info["TickerCommitHash"] as? String).map(trimASCII)
        let commit = (rawCommit?.isEmpty == false && rawCommit != "unknown") ? rawCommit : nil
        let stamped = (info["TickerFullVersion"] as? String).map(trimASCII)
        let display: String
        if let stamped, !stamped.isEmpty {
            display = stamped
        } else if let rev, let commit {
            display = "\(short)-r\(rev)-\(commit)"
        } else if let rev, rev > 0 {
            display = "\(short)-r\(rev)"
        } else {
            display = "\(short)-dev"
        }
        return AppVersion(short: short, revision: rev, commit: commit, display: display)
    }()

    /// Returns true when `remoteTagOrVersion` (e.g. `v0.2.0` or `0.1.0-r125-abcdef0`) is newer than `self`.
    func isOlder(than remoteTagOrVersion: String) -> Bool {
        guard let local = Parsed.parse(display) ?? Parsed.parse(short),
              let remote = Parsed.parse(remoteTagOrVersion) else { return false }
        return local < remote
    }
}
