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

        var code: String {
            switch self {
            case .zhHans: return "zh-Hans"
            case .zhHant: return "zh-Hant"
            case .en: return "en"
            }
        }

        func localized(from names: [String: String]) -> String? {
            names[code] ?? names["en"]
        }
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

    private struct Entry {
        let hash: UInt32
        let keyOffset: UInt32
        let keyLen: UInt16
        let valLen: UInt16
    }

    private struct FlatTable {
        let bytes: ContiguousArray<UInt8>
        let entries: [Entry]

        func lookup(_ query: UnsafeBufferPointer<UInt8>) -> String? {
            guard !query.isEmpty, !entries.isEmpty else { return nil }
            let h = L10n.fnv1a(query)
            var low = 0, high = entries.count
            while low < high {
                let mid = (low + high) >> 1
                if entries[mid].hash < h { low = mid + 1 }
                else { high = mid }
            }
            var idx = low
            while idx < entries.count && entries[idx].hash == h {
                let e = entries[idx]
                if Int(e.keyLen) == query.count {
                    let ks = Int(e.keyOffset)
                    let vs = ks + query.count
                    let matches = bytes.withUnsafeBufferPointer {
                        memcmp($0.baseAddress! + ks, query.baseAddress!, query.count) == 0
                    }
                    if matches {
                        return String(decoding: bytes[vs..<(vs + Int(e.valLen))], as: UTF8.self)
                    }
                }
                idx += 1
            }
            return nil
        }
    }

    private static var lock = os_unfair_lock()
    private static var currentResolved: AppLanguage.Resolved = AppLanguage.system.resolved
    private static var isSimplifiedChinese: Bool = AppLanguage.system.resolved == .zhHans
    private static var activeTable: FlatTable?

    @MainActor @Published private(set) var language: AppLanguage = .system
    @MainActor @Published private(set) var revision: Int = 0

    static var resolved: AppLanguage.Resolved {
        if isSimplifiedChinese { return .zhHans }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return currentResolved
    }

    /// Pre-loads the translation table off the main thread during cold startup so the
    /// subsequent `@MainActor` `setLanguage` + `installMainMenu` never stalls on LZMA decode.
    static func prewarm(_ spec: String) {
        let nextResolved = (AppLanguage(rawValue: spec) ?? .system).resolved
        guard nextResolved != .zhHans else { return }
        os_unfair_lock_lock(&lock)
        let alreadyReady = currentResolved == nextResolved && activeTable != nil
        os_unfair_lock_unlock(&lock)
        if alreadyReady { return }
        let parsed = parseTranslations(lang: nextResolved)
        os_unfair_lock_lock(&lock)
        currentResolved = nextResolved
        isSimplifiedChinese = false
        activeTable = parsed
        os_unfair_lock_unlock(&lock)
    }

    @MainActor @discardableResult
    func setLanguage(_ spec: String) -> Bool {
        let next = AppLanguage(rawValue: spec) ?? .system
        let nextResolved = next.resolved
        os_unfair_lock_lock(&Self.lock)
        let changed = Self.currentResolved != nextResolved
        Self.currentResolved = nextResolved
        Self.isSimplifiedChinese = (nextResolved == .zhHans)
        if changed { Self.activeTable = nil }
        os_unfair_lock_unlock(&Self.lock)
        if language != next { language = next }
        if changed { revision &+= 1 }
        return changed
    }

    private static func translationTable() -> FlatTable? {
        if isSimplifiedChinese { return nil }
        os_unfair_lock_lock(&lock)
        if let activeTable {
            os_unfair_lock_unlock(&lock)
            return activeTable
        }
        let lang = currentResolved
        os_unfair_lock_unlock(&lock)
        guard lang != .zhHans else { return nil }

        let parsed = parseTranslations(lang: lang)
        os_unfair_lock_lock(&lock)
        if currentResolved == lang {
            activeTable = parsed
        }
        os_unfair_lock_unlock(&lock)
        return parsed
    }

    static func string(_ key: String) -> String {
        guard let table = translationTable() else { return key }
        var copy = key
        return copy.withUTF8 { table.lookup($0) } ?? key
    }

    static func cString(_ key: UnsafePointer<CChar>) -> String {
        guard let table = translationTable() else { return String(cString: key) }
        let len = strlen(key)
        let buf = UnsafeBufferPointer(start: UnsafeRawPointer(key).assumingMemoryBound(to: UInt8.self), count: len)
        return table.lookup(buf) ?? String(cString: key)
    }

    @inline(__always)
    private static func fnv1a(_ buf: UnsafeBufferPointer<UInt8>) -> UInt32 {
        var h: UInt32 = 0x811c9dc5
        for b in buf { h = (h ^ UInt32(b)) &* 0x01000193 }
        return h
    }

    static func formatCString(_ key: UnsafePointer<CChar>, _ args: [CVarArg]) -> String {
        String(format: cString(key), arguments: args)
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

    @inline(never)
    private static func axisTicks(
        _ v0: Double, _ l0: String,
        _ v1: Double, _ l1: String,
        _ v2: Double, _ l2: String
    ) -> [(Double, String)] {
        [(v0, l0), (v1, l1), (v2, l2)]
    }

    static func pressureAxisTicks() -> [(Double, String)] {
        switch resolved {
        case .en: return axisTicks(1, "Norm", 2, "Warn", 4, "Crit")
        case .zhHant: return axisTicks(1, "正常", 2, "警告", 4, "嚴重")
        case .zhHans: return axisTicks(1, "正常", 2, "警告", 4, "严重")
        }
    }

    static func batteryStateAxisTicks() -> [(Double, String)] {
        switch resolved {
        case .en: return axisTicks(0, "Battery", 1, "Charge", 2, "AC")
        case .zhHant: return axisTicks(0, "使用電池", 1, "充電中", 2, "電源供電")
        case .zhHans: return axisTicks(0, "使用电池", 1, "充电中", 2, "电源供电")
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
        var capacity = max(96_000, source.count * 5)
        for _ in 0..<4 {
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
            let written = source.withUnsafeBytes { src in
                compression_decode_buffer(
                    buf, capacity,
                    src.bindMemory(to: UInt8.self).baseAddress!, source.count,
                    nil, COMPRESSION_LZMA
                )
            }
            if written > 0 && written < capacity {
                return Data(bytesNoCopy: buf, count: written, deallocator: .custom { ptr, _ in
                    ptr.deallocate()
                })
            }
            buf.deallocate()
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

    private static func parseTranslations(lang: AppLanguage.Resolved) -> FlatTable {
        let traditional = lang == .zhHant
        guard let data = loadRawTranslationBytes(), !data.isEmpty else {
            return FlatTable(bytes: [], entries: [])
        }
        var packed = ContiguousArray<UInt8>()
        var list: [Entry] = []
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var entryCount = 0
            var byteCount = 0
            forEachEntry(in: bytes, traditional: traditional) { keyRange, valRange in
                entryCount += 1
                byteCount += keyRange.count + valRange.count
            }
            packed.reserveCapacity(byteCount)
            list.reserveCapacity(entryCount)
            forEachEntry(in: bytes, traditional: traditional) { keyRange, valRange in
                guard let keyLen = UInt16(exactly: keyRange.count),
                      let valLen = UInt16(exactly: valRange.count),
                      let keyOff = UInt32(exactly: packed.count) else { return }
                let keyBuf = UnsafeBufferPointer(rebasing: bytes[keyRange])
                packed.append(contentsOf: keyBuf)
                packed.append(contentsOf: bytes[valRange])
                list.append(Entry(hash: fnv1a(keyBuf), keyOffset: keyOff, keyLen: keyLen, valLen: valLen))
            }
        }
        list.withUnsafeMutableBufferPointer { entries in
            guard let base = entries.baseAddress else { return }
            qsort(base, entries.count, MemoryLayout<Entry>.stride) { lhs, rhs in
                let a = lhs!.load(as: Entry.self)
                let b = rhs!.load(as: Entry.self)
                if a.hash != b.hash { return a.hash < b.hash ? -1 : 1 }
                // Keep file order for colliding hashes, including duplicate keys.
                if a.keyOffset == b.keyOffset { return 0 }
                return a.keyOffset < b.keyOffset ? -1 : 1
            }
        }
        malloc_zone_pressure_relief(nil, 0)
        return FlatTable(bytes: packed, entries: list)
    }
}

@inline(never)
func L(_ key: UnsafePointer<CChar>) -> String {
    L10n.cString(key)
}

// Build common format argument arrays here, once per signature.
@inline(never)
func L(_ key: UnsafePointer<CChar>, _ value: String) -> String {
    L10n.formatCString(key, [value])
}

@inline(never)
func L(_ key: UnsafePointer<CChar>, _ value: Int) -> String {
    L10n.formatCString(key, [value])
}

@inline(never)
func L<First: CVarArg, Second: CVarArg>(_ key: UnsafePointer<CChar>, _ first: First, _ second: Second) -> String {
    L10n.formatCString(key, [first, second])
}

@inline(never)
func L(_ key: UnsafePointer<CChar>, _ args: CVarArg...) -> String {
    L10n.formatCString(key, args)
}
