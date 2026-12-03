import Compression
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

    private static let lock = NSLock()
    private static var currentResolved: AppLanguage.Resolved = AppLanguage.system.resolved

    @MainActor @Published private(set) var language: AppLanguage = .system
    @MainActor @Published private(set) var revision: Int = 0

    static var resolved: AppLanguage.Resolved {
        lock.lock()
        defer { lock.unlock() }
        return currentResolved
    }

    @MainActor @discardableResult
    func setLanguage(_ spec: String) -> Bool {
        let next = AppLanguage(rawValue: spec) ?? .system
        let nextResolved = next.resolved
        let changed: Bool = Self.lock.withLock {
            let diff = Self.currentResolved != nextResolved
            Self.currentResolved = nextResolved
            return diff
        }
        if language != next { language = next }
        if changed { revision &+= 1 }
        return changed
    }

    static func string(_ key: String) -> String {
        switch resolved {
        case .zhHans: return key
        case .zhHant: return zhHantTable[key] ?? key
        case .en: return enTable[key] ?? key
        }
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

    static func resolutionBadge(bucketSeconds: Double, count: Int) -> String {
        if bucketSeconds >= 3600 { return string("1 小时均值") }
        if bucketSeconds >= 300 { return string("5 分钟均值") }
        if bucketSeconds >= 10 { return string("10 秒均值") }
        return format("%d 个采样", [count])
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

    private static let zhHantTable = parseTranslations(traditional: true)
    private static let enTable = parseTranslations(traditional: false)

    private static func loadRawTranslations() -> String {
        if let url = Bundle.main.url(forResource: "i18n", withExtension: "xz"),
           let compressed = try? Data(contentsOf: url),
           let decoded = decompressLZMA(compressed),
           let text = String(data: decoded, encoding: .utf8) {
            return text
        }
        // Fallback when running unbundled (e.g. .build/release/Ticker during development).
        let devURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/i18n.tsv")
        if let text = try? String(contentsOf: devURL, encoding: .utf8) {
            return text
        }
        return ""
    }

    private static func decompressLZMA(_ source: Data) -> Data? {
        guard !source.isEmpty else { return nil }
        var capacity = max(65_536, source.count * 5)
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

    private static func parseTranslations(traditional: Bool) -> [String: String] {
        let raw = loadRawTranslations()
        var table = [String: String](minimumCapacity: 520)
        for line in raw.split(separator: "\n") {
            guard let first = line.firstIndex(of: "\t"), let last = line.lastIndex(of: "\t"), last > first else { continue }
            let text = traditional ? line[line.index(after: first)..<last] : line[line.index(after: last)...]
            if !text.isEmpty { table[String(line[..<first])] = String(text) }
        }
        return table
    }
}

func L(_ key: String) -> String {
    L10n.string(key)
}

func L(_ key: String, _ args: CVarArg...) -> String {
    L10n.format(key, args)
}
