import Compression
import Darwin
import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en

    var id: String { rawValue }

    enum Resolved: Equatable {
        case zhHans
        case zhHant
        case en
    }

    var resolved: Resolved {
        switch self {
        case .zhHans: return .zhHans
        case .zhHant: return .zhHant
        case .en: return .en
        case .system:
            for code in Locale.preferredLanguages {
                let lower = code.lowercased()
                if lower.hasPrefix("zh") {
                    if lower.contains("hant") || lower.contains("tw") || lower.contains("hk") || lower.contains("mo") {
                        return .zhHant
                    }
                    return .zhHans
                }
                if lower.hasPrefix("en") { return .en }
            }
            return .en
        }
    }

    var nativeTitle: String {
        switch self {
        case .system: return L("跟随系统")
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        }
    }
}

final class L10n: ObservableObject {
    static let shared = L10n()

    private static var lock = os_unfair_lock()
    private static var currentResolved: AppLanguage.Resolved = AppLanguage.system.resolved
    private static var activeTable: (lang: AppLanguage.Resolved, map: [String: String])?

    @MainActor @Published private(set) var language: AppLanguage = .system
    @MainActor @Published private(set) var revision: Int = 0

    static var resolved: AppLanguage.Resolved {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return currentResolved
    }

    @MainActor @discardableResult
    func setLanguage(_ spec: String) -> Bool {
        let next = AppLanguage(rawValue: spec) ?? .system
        let nextResolved = next.resolved
        os_unfair_lock_lock(&Self.lock)
        let changed = Self.currentResolved != nextResolved
        Self.currentResolved = nextResolved
        if nextResolved == .zhHans || Self.activeTable?.lang != nextResolved {
            Self.activeTable = nil
        }
        os_unfair_lock_unlock(&Self.lock)
        if language != next { language = next }
        if changed { revision &+= 1 }
        return changed
    }

    static func string(_ key: String) -> String {
        os_unfair_lock_lock(&lock)
        let lang = currentResolved
        if lang == .zhHans {
            os_unfair_lock_unlock(&lock)
            return key
        }
        if let loaded = activeTable, loaded.lang == lang {
            let result = loaded.map[key] ?? key
            os_unfair_lock_unlock(&lock)
            return result
        }
        os_unfair_lock_unlock(&lock)

        let parsed = parseTranslations(traditional: lang == .zhHant)
        os_unfair_lock_lock(&lock)
        if currentResolved == lang {
            activeTable = (lang, parsed)
        }
        os_unfair_lock_unlock(&lock)
        return parsed[key] ?? key
    }

    static func format(_ key: String, _ args: [CVarArg]) -> String {
        String(format: string(key), arguments: args)
    }

    // MARK: - Grammar-Aware Helpers

    static func duration(_ seconds: Int) -> String {
        let time = max(0, seconds)
        let language = resolved
        let english = language == .en
        let traditional = language == .zhHant
        let second = english ? "s" : " 秒"
        let minute = english ? "m" : " 分"
        let hour = english ? "h" : traditional ? " 小時" : " 小时"
        let day = english ? "d" : " 天"
        if time < 60 { return String(time) + second }
        if time >= 86400 {
            let days = String(time / 86400) + day
            let hours = time % 86400 / 3600
            let shortHour = english ? hour : traditional ? " 時" : " 时"
            return hours == 0 ? days : days + " " + String(hours) + shortHour
        }
        if time % 3600 == 0 { return String(time / 3600) + hour }
        if time % 60 == 0 {
            let wholeMinute = english ? minute : traditional ? " 分鐘" : " 分钟"
            return String(time / 60) + wholeMinute
        }
        if time >= 3600 {
            let hours = String(time / 3600) + hour
            let minutes = time % 3600 / 60
            return minutes == 0 ? hours : hours + " " + String(minutes) + minute
        }
        return String(time / 60) + minute + " " + String(time % 60) + second
    }

    static func ago(_ seconds: Int) -> String {
        let d = duration(seconds)
        switch resolved {
        case .en: return "\(d) ago"
        case .zhHant, .zhHans: return "\(d)前"
        }
    }

    static func relativeOffset(_ seconds: Int) -> String {
        switch resolved {
        case .en: return "−\(seconds)s"
        case .zhHant, .zhHans: return "−\(seconds)秒"
        }
    }

    static func todayPrefix(_ text: String) -> String {
        switch resolved {
        case .en: return "Today \(text)"
        case .zhHant, .zhHans: return "今天 \(text)"
        }
    }

    static func resolutionBadge(bucketSeconds: Double) -> String {
        if bucketSeconds >= 3600 { return string("1 小时均值") }
        if bucketSeconds >= 300 { return string("5 分钟均值") }
        return string("10 秒均值")
    }

    static func pressureAxisTicks() -> [(Double, String)] {
        switch resolved {
        case .en: return [(1, "Norm"), (2, "Warn"), (4, "Crit")]
        case .zhHant: return [(1, "正常"), (2, "警告"), (4, "嚴重")]
        case .zhHans: return [(1, "正常"), (2, "警告"), (4, "严重")]
        }
    }

    static func batteryStateAxisTicks() -> [(Double, String)] {
        switch resolved {
        case .en: return [(0, "Battery"), (1, "Charge"), (2, "AC")]
        case .zhHant: return [(0, "使用電池"), (1, "充電中"), (2, "電源供電")]
        case .zhHans: return [(0, "使用电池"), (1, "充电中"), (2, "电源供电")]
        }
    }

    static func alertSummary(metricName: String, op: String, value: String, durationSeconds: Int) -> String {
        switch resolved {
        case .en:
            let suffix = durationSeconds > 0 ? " for \(durationSeconds)s" : ""
            return "Notify when \(metricName) \(op) \(value)\(suffix)"
        case .zhHant:
            let suffix = durationSeconds > 0 ? " 持續 \(durationSeconds) 秒" : ""
            return "當 \(metricName) \(op) \(value)\(suffix)時通知"
        case .zhHans:
            let suffix = durationSeconds > 0 ? " 持续 \(durationSeconds) 秒" : ""
            return "当 \(metricName) \(op) \(value)\(suffix)时通知"
        }
    }

    static func coreName(_ id: Substring) -> String {
        switch resolved {
        case .en: return "CPU Core " + id
        case .zhHant, .zhHans: return "CPU 核心 " + id
        }
    }

    private static func loadRawTranslationBytes() -> Data? {
        if let url = Bundle.main.url(forResource: "i18n", withExtension: "xz"),
           let compressed = try? Data(contentsOf: url),
           let decoded = decompressLZMA(compressed) {
            return decoded
        }
        // Fallback when running unbundled (e.g. .build/release/Ticker during development).
        let devURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/i18n.tsv")
        return try? Data(contentsOf: devURL)
    }

    private static func decompressLZMA(_ source: Data) -> Data? {
        guard !source.isEmpty else { return nil }
        var capacity = max(65_536, source.count * 4)
        for _ in 0..<4 {
            var output = Data(count: capacity)
            let written = source.withUnsafeBytes { src in
                output.withUnsafeMutableBytes { dst in
                    compression_decode_buffer(
                        dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
                        src.bindMemory(to: UInt8.self).baseAddress!, source.count,
                        nil, COMPRESSION_LZMA
                    )
                }
            }
            if written > 0 && written < capacity {
                output.count = written
                return output
            }
            capacity *= 2
        }
        return nil
    }

    private static func forEachEntry(
        in bytes: UnsafeBufferPointer<UInt8>,
        traditional: Bool,
        _ visit: (_ keyRange: Range<Int>, _ valRange: Range<Int>) -> Void
    ) {
        var lineStart = 0
        let count = bytes.count
        while lineStart < count {
            var lineEnd = lineStart
            while lineEnd < count && bytes[lineEnd] != 0x0A { lineEnd += 1 }
            var trimEnd = lineEnd
            if trimEnd > lineStart && bytes[trimEnd - 1] == 0x0D { trimEnd -= 1 }
            if trimEnd > lineStart {
                var firstTab = -1
                var lastTab = -1
                for i in lineStart..<trimEnd where bytes[i] == 0x09 {
                    if firstTab < 0 { firstTab = i }
                    lastTab = i
                }
                if firstTab > lineStart && lastTab > firstTab {
                    let valStart = traditional ? (firstTab + 1) : (lastTab + 1)
                    let valEnd = traditional ? lastTab : trimEnd
                    if valEnd > valStart {
                        visit(lineStart..<firstTab, valStart..<valEnd)
                    }
                }
            }
            lineStart = lineEnd + 1
        }
    }

    private static func parseTranslations(traditional: Bool) -> [String: String] {
        guard let data = loadRawTranslationBytes(), !data.isEmpty else { return [:] }
        var table: [String: String] = [:]
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var entryCount = 0
            forEachEntry(in: bytes, traditional: traditional) { _, _ in
                entryCount += 1
            }
            table.reserveCapacity(entryCount)
            forEachEntry(in: bytes, traditional: traditional) { keyRange, valRange in
                let key = String(decoding: bytes[keyRange], as: UTF8.self)
                let val = String(decoding: bytes[valRange], as: UTF8.self)
                table[key] = val
            }
        }
        malloc_zone_pressure_relief(nil, 0)
        return table
    }
}

@inline(never)
func L(_ key: UnsafePointer<CChar>) -> String {
    L10n.string(String(cString: key))
}

@inline(never)
func L(_ key: UnsafePointer<CChar>, _ args: CVarArg...) -> String {
    L10n.format(String(cString: key), args)
}
