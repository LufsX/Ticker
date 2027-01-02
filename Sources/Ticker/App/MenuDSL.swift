import Foundation

/// Only visible output participates in image identity, not timestamps or raw samples.
struct MenuBarSegment: Hashable {
    var text: String
    var rgb: UInt32?
    var heights: [UInt8] = []    // 0...100, in drawing order (sparkline & histogram)
    var xs: [Int16] = []         // 0...1000 normalized X positions for time-aligned sparkline (<0 for left spline anchor)
    var barColors: [UInt32] = [] // per-point RGB when colorMode == .level (single entry for bar/ring)
    var level = 0                // 0...100, normalized fill for bar/ring
    var colorMode: MenuBarGraphColor = .mono
    var palette: [UInt32] = []   // [low, mid, high] RGB stops when colorMode != .mono
}

struct MenuDSL {
    private enum Token: String { case value = "{v}", unit = "{u}", low = "{min}", high = "{max}" }
    private enum Part { case literal(String), token(Token) }
    private struct CompiledThreshold {
        struct Stop {
            let value: Double
            let rgb: UInt32?
        }

        let direction: Config.Menu.Threshold.Direction
        let mode: Config.Menu.Threshold.BlendMode
        let baseRGB: UInt32?
        let stops: [Stop]

        init?(_ rule: Config.Menu.Threshold) {
            guard rule.isEnabled else { return nil }
            direction = rule.resolvedDirection
            mode = rule.resolvedMode
            baseRGB = MenuDSL.parseHex(rule.resolvedBaseColor)
            stops = rule.resolvedStops.map { Stop(value: $0.value, rgb: MenuDSL.parseHex($0.color)) }
        }

        func rgb(for value: Double) -> UInt32? {
            guard value.isFinite, !stops.isEmpty else { return nil }
            switch mode {
            case .step:
                var matched = baseRGB
                for stop in stops {
                    let hit = direction == .above ? (value >= stop.value) : (value <= stop.value)
                    if hit { matched = stop.rgb } else { break }
                }
                return matched

            case .smooth:
                let first = stops[0]
                let beforeFirst = direction == .above ? (value < first.value) : (value > first.value)
                if beforeFirst {
                    if stops.count == 1, direction == .above, first.value > 0, value > 0,
                       let c0 = baseRGB, let c1 = first.rgb {
                        let rawT = min(1, max(0, value / first.value))
                        let t = (rawT * 16).rounded() / 16
                        return MenuDSL.lerpRGB(c0, c1, t: t)
                    }
                    return baseRGB
                }
                if let last = stops.last {
                    let pastLast = direction == .above ? (value >= last.value) : (value <= last.value)
                    if pastLast { return last.rgb }
                }
                for i in 0..<(stops.count - 1) {
                    let a = stops[i], b = stops[i + 1]
                    let inSpan = direction == .above
                        ? (value >= a.value && value <= b.value)
                        : (value <= a.value && value >= b.value)
                    if inSpan {
                        let denom = b.value - a.value
                        guard abs(denom) > 1e-9 else { return b.rgb }
                        let rawT = min(1, max(0, (value - a.value) / denom))
                        guard let c0 = a.rgb, let c1 = b.rgb else {
                            return rawT >= 0.5 ? b.rgb : a.rgb
                        }
                        let t = (rawT * 16).rounded() / 16
                        return MenuDSL.lerpRGB(c0, c1, t: t)
                    }
                }
                return stops.last?.rgb
            }
        }

        var chartPalette: [UInt32] {
            var list: [UInt32] = []
            if let baseRGB { list.append(baseRGB) }
            for stop in stops {
                if let c = stop.rgb { list.append(c) }
            }
            guard var low = list.first, var high = list.last else { return [] }
            if direction == .below { swap(&low, &high) }
            let middle: UInt32
            if list.count == 2 {
                middle = MenuDSL.lerpRGB(low, high, t: 0.5)
            } else {
                let index = list.count / 2
                middle = list[direction == .below ? list.count - 1 - index : index]
            }
            return [low, middle, high]
        }
    }

    private struct Item {
        let key: String, formatKind: MetricFormat.FormatKind, parts: [Part], explicitUnit: Bool, implicitRateUnit: Bool, needsRange: Bool
        let stacked: Bool
        let graph: MenuBarGraph, graphScale: MenuBarGraphScale, graphMin: Double?, graphMax: Double?
        let width: Int, colorMode: MenuBarGraphColor, palette: [UInt32]
        let threshold: CompiledThreshold?
        let unit: String?
        var previous: (Double, Double, Double)?
        var text = ""
        var sparkScratch: [UInt8] = []
        var xScratch: [Int16] = []
        var colorScratch: [UInt32] = []
        var bucketScratch: [(ts: Double, value: Double)] = []

        mutating func updateSegment(_ target: inout MenuBarSegment, value: Double, values: [String: Double], points: [MetricPoint], wholeDegrees: Bool) -> Bool {
            var low = value, high = value
            if needsRange {
                for p in points where p.value.isFinite {
                    low = min(low, p.value); high = max(high, p.value)
                }
            }
            let keyValues = (value, low, high)
            if !parts.isEmpty, previous.map({ $0 != keyValues }) ?? true {
                let power = formatKind == .powerW || formatKind == .powerMW || formatKind == .adapterW
                let scale = needsRange && explicitUnit && (formatKind == .netRate || power) ? max(abs(low), abs(high)) : nil
                func format(_ n: Double) -> (String, String) {
                    MetricFormat.parts(kind: formatKind, n, wholeDegrees: wholeDegrees, displayUnit: unit, scaleValue: scale)
                }
                let current = format(value)
                text.removeAll(keepingCapacity: true)
                for part in parts {
                    switch part {
                    case .literal(let literal): text += literal
                    case .token(.unit): text += current.1
                    case .token(let token):
                        let number = token == .low ? low : token == .high ? high : value
                        let formatted = number == value ? current : format(number)
                        // A shared {u} denotes the current scale, including in "{min}–{max} {u}".
                        if explicitUnit, formatted.1 != current.1, let factor = MenuDSL.scaleForUnit(current.1) {
                            text += String(format: "%.*f", factor == 1 ? 0 : 1, number / factor)
                        } else { text += formatted.0 }
                        if implicitRateUnit { text += " "; text += formatted.1 }
                        // Keep the SI prefix for value-only templates and literal "W" suffixes.
                        if power && !explicitUnit && formatted.1 != "mW" {
                            text += formatted.1.dropLast()
                        }
                    }
                }
                previous = keyValues
            }
            var changed = false
            if target.text != text {
                target.text = text
                changed = true
            }
            let nextRGB = threshold?.rgb(for: value)
            if target.rgb != nextRGB {
                target.rgb = nextRGB
                changed = true
            }
            if target.colorMode != colorMode {
                target.colorMode = colorMode
                changed = true
            }
            if colorMode != .mono {
                if target.palette != palette {
                    target.palette = palette
                    changed = true
                }
            } else if !target.palette.isEmpty {
                target.palette.removeAll(keepingCapacity: true)
                changed = true
            }
            switch graph {
            case .none:
                if !target.heights.isEmpty { target.heights.removeAll(keepingCapacity: true); changed = true }
                if !target.xs.isEmpty { target.xs.removeAll(keepingCapacity: true); changed = true }
                if !target.barColors.isEmpty { target.barColors.removeAll(keepingCapacity: true); changed = true }
                if target.level != 0 { target.level = 0; changed = true }
            case .sparkline, .histogram:
                if target.level != 0 { target.level = 0; changed = true }
                if width > 0 {
                    MenuDSL.fillSeries(
                        heights: &sparkScratch,
                        xs: &xScratch,
                        colors: &colorScratch,
                        buckets: &bucketScratch,
                        graph: graph,
                        scale: graphScale,
                        customMin: graphMin,
                        customMax: graphMax,
                        colorMode: colorMode,
                        palette: palette,
                        threshold: threshold,
                        key: key,
                        kind: formatKind,
                        current: value,
                        values: values,
                        points: points,
                        width: width
                    )
                    if target.heights != sparkScratch {
                        swap(&target.heights, &sparkScratch)
                        changed = true
                    }
                    if target.xs != xScratch {
                        swap(&target.xs, &xScratch)
                        changed = true
                    }
                    if target.barColors != colorScratch {
                        swap(&target.barColors, &colorScratch)
                        changed = true
                    }
                } else {
                    if !target.heights.isEmpty { target.heights.removeAll(keepingCapacity: true); changed = true }
                    if !target.xs.isEmpty { target.xs.removeAll(keepingCapacity: true); changed = true }
                    if !target.barColors.isEmpty { target.barColors.removeAll(keepingCapacity: true); changed = true }
                }
            case .bar, .ring:
                if !target.heights.isEmpty { target.heights.removeAll(keepingCapacity: true); changed = true }
                if !target.xs.isEmpty { target.xs.removeAll(keepingCapacity: true); changed = true }
                let nextLevel = MenuDSL.normalizedLevel(key: key, kind: formatKind, value: value, values: values)
                if target.level != nextLevel {
                    target.level = nextLevel
                    changed = true
                }
                if colorMode == .level {
                    let c = MenuDSL.levelRGB(
                        rawValue: value, key: key, kind: formatKind, values: values,
                        threshold: threshold, palette: palette
                    )
                    if target.barColors.count != 1 || target.barColors[0] != c {
                        target.barColors.removeAll(keepingCapacity: true)
                        target.barColors.append(c)
                        changed = true
                    }
                } else if !target.barColors.isEmpty {
                    target.barColors.removeAll(keepingCapacity: true)
                    changed = true
                }
            }
            return changed
        }
    }

    private static let totalMemory = Double(ProcessInfo.processInfo.physicalMemory)

    private static func isHigherBetterMetric(_ key: String) -> Bool {
        key == "battery.pct" || key == "battery.health" || key == "disk.free" || key == "disk.physicalFree"
    }

    private static func gradientPalette(key: String, kind: MetricFormat.FormatKind, threshold: CompiledThreshold?) -> [UInt32] {
        if let custom = threshold?.chartPalette, custom.count == 3 {
            return custom
        }
        if isHigherBetterMetric(key) {
            return [0xFF453A, 0xFF9F0A, 0x34C759]
        } else if kind == .netRate || kind == .byteRate {
            return [0x5AC8FA, 0x0A84FF, 0xBF5AF2]
        } else {
            return [0x34C759, 0xFF9F0A, 0xFF453A]
        }
    }

    private static func lerpRGB(_ c0: UInt32, _ c1: UInt32, t: Double) -> UInt32 {
        let r0 = Double((c0 >> 16) & 0xFF), g0 = Double((c0 >> 8) & 0xFF), b0 = Double(c0 & 0xFF)
        let r1 = Double((c1 >> 16) & 0xFF), g1 = Double((c1 >> 8) & 0xFF), b1 = Double(c1 & 0xFF)
        let r = UInt32((r0 + (r1 - r0) * t).rounded()) & 0xFF
        let g = UInt32((g0 + (g1 - g0) * t).rounded()) & 0xFF
        let b = UInt32((b0 + (b1 - b0) * t).rounded()) & 0xFF
        return (r << 16) | (g << 8) | b
    }

    private static func normalizedFraction(key: String, kind: MetricFormat.FormatKind, value: Double, values: [String: Double]) -> Double {
        guard value.isFinite else { return 0 }
        let fraction: Double
        if kind == .percent || kind == .batteryHealth {
            fraction = value / 100
        } else if kind == .netRate {
            // Perceptual log10 scale: 0 -> 0%, 1 KB/s -> ~10%, 1 MB/s -> ~55%, 100 MB/s -> 100%.
            let mag = abs(value)
            if mag < 100 {
                fraction = 0
            } else if mag < 1_000 {
                fraction = 0.10 * (mag / 1_000)
            } else {
                fraction = 0.10 + 0.90 * ((log10(mag) - 3.0) / 5.0)
            }
        } else if kind == .byteRate {
            // Perceptual log10 scale: 100 KB/s -> ~10%, 50 MB/s -> ~60%, 2 GB/s -> 100%.
            let mag = abs(value)
            if mag < 10_000 {
                fraction = 0
            } else if mag < 100_000 {
                fraction = 0.10 * (mag / 100_000)
            } else {
                fraction = 0.10 + 0.90 * ((log10(mag) - 5.0) / 4.3)
            }
        } else if kind == .temp || kind == .batteryTemp {
            let lo = key == "battery.temp" ? 20.0 : 30.0
            let hi = key == "battery.temp" ? 50.0 : 95.0
            fraction = (value - lo) / (hi - lo)
        } else if key == "mem.used" || key == "mem.app" || key == "mem.wired"
            || key == "mem.compressed" || key == "mem.physicalUsed" {
            fraction = totalMemory > 0 ? value / totalMemory : 0
        } else if key == "swap.used", let swapTotal = values["swap.total"], swapTotal > 0 {
            fraction = value / swapTotal
        } else if (key == "disk.free" || key == "disk.physicalFree" || key == "disk.purgeable"),
                  let diskTotal = values["disk.total"], diskTotal > 0 {
            fraction = value / diskTotal
        } else if key == "battery.inputPower" {
            let cap = max(15.0, values["battery.adapter"] ?? 65.0)
            fraction = abs(value) / cap
        } else if key == "gpu.freq" || key == "gpu.busyMHz" {
            fraction = value / 1500
        } else if kind == .freq || kind == .loadM {
            fraction = value / 4500
        } else {
            let scale = MenuBarRunner.metricScale(for: key)
            let span = max(1e-6, scale.defaultMax - scale.defaultMin)
            fraction = ((scale.defaultMin < 0 ? value : abs(value)) - scale.defaultMin) / span
        }
        return min(1, max(0, fraction))
    }

    private static func normalizedLevel(key: String, kind: MetricFormat.FormatKind, value: Double, values: [String: Double]) -> Int {
        Int((normalizedFraction(key: key, kind: kind, value: value, values: values) * 100).rounded())
    }

    static func defaultFixedBounds(key: String, kind: MetricFormat.FormatKind, values: [String: Double] = [:]) -> (lo: Double, hi: Double) {
        if kind == .percent || kind == .batteryHealth {
            return (0, 100)
        } else if kind == .batteryTemp {
            return (0, 60)
        } else if kind == .temp {
            return (0, 100)
        } else if key == "mem.used" || key == "mem.app" || key == "mem.wired"
            || key == "mem.compressed" || key == "mem.physicalUsed" || key == "mem.total" {
            return (0, max(1, totalMemory))
        } else if key == "swap.used" || key == "swap.total" {
            return (0, max(1_000_000_000, values["swap.total"] ?? 4_000_000_000))
        } else if key == "disk.free" || key == "disk.physicalFree" || key == "disk.purgeable" || key == "disk.total" {
            return (0, max(1, values["disk.total"] ?? 500_000_000_000))
        } else if key.hasPrefix("fan.") {
            return (0, max(3000, values["fan.max"] ?? 6000))
        } else if key == "gpu.freq" || key == "gpu.busyMHz" {
            return (0, 1500)
        } else if kind == .freq || kind == .loadM {
            return (0, 4500)
        } else if key == "battery.watt" {
            return (-25, 25)
        } else if key == "power.total" {
            return (0, 35)
        } else if key == "battery.systemLoad" {
            return (0, 45)
        } else if key == "battery.inputPower" {
            return (0, max(15, values["battery.adapter"] ?? 65))
        } else if key == "cpu.power" || key == "gpu.power" || key == "ane.power" || key == "dram.power" {
            return (0, 15_000)
        } else if kind == .netRate {
            return (0, 100_000_000)
        } else if kind == .byteRate {
            return (0, 2_000_000_000)
        } else if key == "mem.pressure" {
            return (0, 4)
        } else {
            let scale = MenuBarRunner.metricScale(for: key)
            return scale.defaultMin < 0 ? (scale.defaultMin, scale.defaultMax) : (0, max(1, scale.defaultMax))
        }
    }

    private static func levelRGB(
        rawValue: Double,
        key: String,
        kind: MetricFormat.FormatKind,
        values: [String: Double],
        threshold: CompiledThreshold?,
        palette: [UInt32]
    ) -> UInt32 {
        let lowColor = palette.first ?? 0x34C759
        let midColor = palette.count > 1 ? palette[1] : 0xFF9F0A
        let highColor = palette.count > 2 ? palette[2] : 0xFF453A
        if let threshold {
            if let hit = threshold.rgb(for: rawValue) { return hit }
            // A missing base color means the normal range, even if the first colored stop is a warning.
            return 0x34C759
        }
        // Color reflects actual occupancy, independent of the visible chart range.
        let occ = normalizedFraction(key: key, kind: kind, value: rawValue, values: values)
        if isHigherBetterMetric(key) {
            if occ <= 0.15 { return lowColor }
            if occ <= 0.35 { return midColor }
            return highColor
        } else {
            if occ >= 0.80 { return highColor }
            if occ >= 0.50 { return midColor }
            return lowColor
        }
    }

    private static func scaleForUnit(_ u: String) -> Double? {
        switch u {
        case "B", "B/s": return 1
        case "K/s", "KB", "KB/s": return 1e3
        case "M/s", "MB", "MB/s": return 1e6
        case "G/s", "GB", "GB/s": return 1e9
        case "T/s", "TB", "TB/s": return 1e12
        default: return nil
        }
    }
    private enum RunnerColorMode {
        case threshold
        case system
        case fixed(UInt32)
    }

    private var items: [Item]
    private let runnerMetric: String
    private let runnerColorMode: RunnerColorMode
    private let thresholdMap: [String: CompiledThreshold]
    private static var logged = Set<String>() // Menu configuration is main-thread confined.

    private static func parseHex(_ hex: String?) -> UInt32? {
        hex.flatMap(ConfigFile.parseHexColor)
    }

    init(_ config: Config.Menu) {
        runnerMetric = config.runner.metric
        var compiled: [String: CompiledThreshold] = [:]
        if config.runner.enabled {
            compiled = config.thresholds.compactMapValues(CompiledThreshold.init)
        } else {
            for item in config.items where !item.isRunner && compiled[item.metric] == nil {
                if let rule = config.thresholds[item.metric] { compiled[item.metric] = CompiledThreshold(rule) }
            }
        }
        thresholdMap = config.runner.enabled ? compiled : [:]
        if let raw = config.runner.color?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            if raw.lowercased() == "system" {
                runnerColorMode = .system
            } else if let rgb = Self.parseHex(raw) {
                runnerColorMode = .fixed(rgb)
            } else {
                runnerColorMode = .threshold
            }
        } else {
            runnerColorMode = .threshold
        }
        items = config.items.compactMap { spec in
            guard !spec.isRunner else { return nil }
            let key = spec.metric
            guard ConfigFile.isKnownMetric(key) else {
                if Self.logged.insert(key).inserted { NSLog("Ticker: ignoring unknown menu metric %@", key) }
                return nil
            }
            let template = spec.displayTemplate
            var parts: [Part] = [], literal = "", i = template.startIndex
            while i < template.endIndex {
                if template[i] == "{", let token = [Token.value, .unit, .low, .high].first(where: { template[i...].hasPrefix($0.rawValue) }) {
                    if !literal.isEmpty { parts.append(.literal(literal)); literal = "" }
                    parts.append(.token(token)); i = template.index(i, offsetBy: token.rawValue.count)
                } else { literal.append(template[i]); i = template.index(after: i) }
            }
            if !literal.isEmpty { parts.append(.literal(literal)) }
            let threshold = compiled[key]
            let formatKind = MetricFormat.formatKind(for: key)
            let rate = formatKind == .netRate || formatKind == .byteRate
            let graph = spec.resolvedGraph
            let graphScale = spec.resolvedGraphScale
            let colorMode: MenuBarGraphColor = graph == .none ? .mono : spec.resolvedGraphColor
            let w = spec.sparkWidth ?? (graph == .histogram ? 28 : 24)
            return Item(key: key, formatKind: formatKind, parts: parts, explicitUnit: template.contains("{u}"),
                        implicitRateUnit: rate && !template.contains("{u}") && !template.contains("/s"),
                        needsRange: template.contains("{min}") || template.contains("{max}"),
                        stacked: spec.resolvedStacked(defaultLayout: config.layout),
                        graph: graph,
                        graphScale: graphScale,
                        graphMin: spec.graphMin,
                        graphMax: spec.graphMax,
                        width: graph.hasWidth ? Int(min(256, max(2, w.isFinite ? w.rounded() : 24))) : 0,
                        colorMode: colorMode,
                        palette: colorMode != .mono ? Self.gradientPalette(key: key, kind: formatKind, threshold: threshold) : [],
                        threshold: threshold, unit: spec.unit)
        }
    }

    func runnerRGB(values: [String: Double], overrideColor: String? = nil, metric: String? = nil) -> UInt32? {
        if let raw = overrideColor?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            if raw.lowercased() == "system" { return nil }
            if let rgb = Self.parseHex(raw) { return rgb }
        }
        switch runnerColorMode {
        case .system: return nil
        case .fixed(let rgb): return rgb
        case .threshold:
            let key = (metric?.isEmpty == false) ? metric! : runnerMetric
            guard let t = thresholdMap[key], let value = values[key] else { return nil }
            return t.rgb(for: value)
        }
    }

    /// Update the drawing buffer in place. Returns a bitmask of changed segment indices (`0` = unchanged).
    @discardableResult
    mutating func updateSegmentsMask(_ result: inout [MenuBarSegment], values: [String: Double],
                                     trends: [String: [MetricPoint]]) -> UInt64 {
        var mask: UInt64 = 0
        if result.count != items.count {
            result = Array(repeating: MenuBarSegment(text: ""), count: items.count)
            mask = UInt64.max
        }
        for i in items.indices {
            let key = items[i].key
            let itemChanged: Bool
            if let value = values[key], value.isFinite {
                itemChanged = items[i].updateSegment(&result[i], value: value, values: values, points: trends[key] ?? [], wholeDegrees: items[i].stacked)
            } else {
                let fallback = MenuBarSegment(text: "—")
                if result[i] != fallback {
                    result[i] = fallback
                    itemChanged = true
                } else {
                    itemChanged = false
                }
            }
            if itemChanged {
                if i < 64 { mask |= (1 << UInt64(i)) }
                else { mask = UInt64.max }
            }
        }
        return mask
    }

    /// Update the drawing buffer in place. A stable frame neither replaces it nor requests a redraw.
    @discardableResult
    mutating func updateSegments(_ result: inout [MenuBarSegment], values: [String: Double],
                                 trends: [String: [MetricPoint]]) -> Bool {
        updateSegmentsMask(&result, values: values, trends: trends) != 0
    }

    /// Rounds visual bucket widths to fixed time grid steps (matching HistoryPlot) so historical
    /// buckets stay anchored to absolute timestamps as older samples scroll off.
    private static func stableBucketSpan(_ raw: Double) -> Double {
        let steps: [Double] = [1, 2, 3, 5, 10, 15, 20, 30, 60]
        for step in steps where step >= raw { return step }
        return ceil(raw / 60) * 60
    }

    private static func dynamicBounds(key: String, kind: MetricFormat.FormatKind, rawLo: Double, rawHi: Double) -> (lo: Double, hi: Double) {
        if kind == .netRate || kind == .byteRate || key == "power.total" || key == "battery.inputPower"
            || key == "battery.systemLoad" || key == "cpu.power" || key == "gpu.power" || key == "ane.power" || key == "dram.power" {
            let floorMax: Double
            if kind == .netRate { floorMax = 200_000 }
            else if kind == .byteRate { floorMax = 1_000_000 }
            else if key == "cpu.power" || key == "gpu.power" || key == "ane.power" || key == "dram.power" { floorMax = 2_000 }
            else { floorMax = 5.0 }
            return (0, max(floorMax, rawHi * 1.12))
        } else if kind == .percent || kind == .batteryHealth {
            let minSpan = 6.0
            let span = rawHi - rawLo
            if span < minSpan {
                let mid = (rawLo + rawHi) * 0.5
                let lo = max(0, min(100 - minSpan, mid - minSpan * 0.5))
                return (lo, min(100, lo + minSpan))
            } else {
                return (max(0, rawLo - span * 0.12), min(100, rawHi + span * 0.12))
            }
        } else if kind == .temp || kind == .batteryTemp {
            let minSpan = 6.0
            let span = rawHi - rawLo
            if span < minSpan {
                let mid = (rawLo + rawHi) * 0.5
                let lo = max(0, mid - minSpan * 0.5)
                return (lo, lo + minSpan)
            } else {
                return (max(0, rawLo - span * 0.15), rawHi + span * 0.15)
            }
        } else {
            let mScale = MenuBarRunner.metricScale(for: key)
            let minSpan = max(1e-6, (mScale.defaultMax - mScale.defaultMin) * 0.1)
            let span = rawHi - rawLo
            if span < minSpan {
                let mid = (rawLo + rawHi) * 0.5
                let lo = rawLo >= 0 ? max(0, mid - minSpan * 0.5) : (mid - minSpan * 0.5)
                return (lo, lo + minSpan)
            } else {
                let lo = rawLo >= 0 ? max(0, rawLo - span * 0.12) : (rawLo - span * 0.12)
                return (lo, rawHi + span * 0.12)
            }
        }
    }

    /// Do not connect across a sleep/resume. Quantize to 0...100 drawing percentages with fixed or dynamic bounds.
    /// Sparklines aggregate into fixed time-aligned visual buckets (like HistoryPlot) so historical curve
    /// segments remain completely rigid as older samples scroll off the left edge.
    private static func fillSeries(
        heights out: inout [UInt8],
        xs xOut: inout [Int16],
        colors colorOut: inout [UInt32],
        buckets bucketBuf: inout [(ts: Double, value: Double)],
        graph: MenuBarGraph,
        scale: MenuBarGraphScale,
        customMin: Double?,
        customMax: Double?,
        colorMode: MenuBarGraphColor,
        palette: [UInt32],
        threshold: CompiledThreshold?,
        key: String,
        kind: MetricFormat.FormatKind,
        current: Double,
        values: [String: Double],
        points: [MetricPoint],
        width: Int
    ) {
        out.removeAll(keepingCapacity: true)
        xOut.removeAll(keepingCapacity: true)
        colorOut.removeAll(keepingCapacity: true)

        let start: Int
        let sampleCount: Int
        if let last = points.last {
            var s = points.count - 1
            let earliest = graph == .histogram ? max(0, points.count - MenuBarRenderer.histogramBarCount(forWidth: CGFloat(width))) : 0
            while s > earliest, points[s - 1].segment == last.segment { s -= 1 }
            start = s
            sampleCount = points.count - s
        } else {
            start = 0
            sampleCount = 0
        }

        let usePerceptualFixed = scale == .fixed && customMin == nil && customMax == nil
            && (kind == .netRate || kind == .byteRate)
        let emitLevelColors = colorMode == .level

        if graph == .histogram {
            let targetCount = max(1, sampleCount)
            let loBound: Double
            let hiBound: Double
            if usePerceptualFixed {
                loBound = 0; hiBound = 1
            } else if scale == .fixed {
                let def = defaultFixedBounds(key: key, kind: kind, values: values)
                loBound = customMin ?? def.lo
                hiBound = max(loBound + 1e-9, customMax ?? max(loBound + 1e-6, def.hi))
            } else {
                var rawLo = current, rawHi = current
                if sampleCount > 0 {
                    rawLo = .infinity; rawHi = -.infinity
                    for p in points[start...] where p.value.isFinite {
                        rawLo = min(rawLo, p.value); rawHi = max(rawHi, p.value)
                    }
                    if !rawLo.isFinite { rawLo = current; rawHi = current }
                }
                let b = dynamicBounds(key: key, kind: kind, rawLo: rawLo, rawHi: rawHi)
                loBound = b.lo; hiBound = max(b.lo + 1e-9, b.hi)
            }

            let span = max(1e-9, hiBound - loBound)
            if out.capacity < targetCount { out.reserveCapacity(targetCount) }
            if emitLevelColors && colorOut.capacity < targetCount { colorOut.reserveCapacity(targetCount) }

            for i in 0..<targetCount {
                let sampleValue: Double
                if sampleCount == 0 {
                    sampleValue = current
                } else {
                    let p = points[start + i]
                    sampleValue = p.value.isFinite ? p.value : loBound
                }
                let frac = usePerceptualFixed
                    ? normalizedFraction(key: key, kind: kind, value: sampleValue, values: values)
                    : min(1, max(0, (sampleValue - loBound) / span))
                out.append(UInt8((frac * 100).rounded()))
                if emitLevelColors {
                    colorOut.append(levelRGB(
                        rawValue: sampleValue, key: key, kind: kind, values: values,
                        threshold: threshold, palette: palette
                    ))
                }
            }
            return
        }

        // Sparkline: fixed time-aligned visual buckets (matching HistoryPlot.prepareRenderSeries)
        guard sampleCount >= 2 else { return }
        let firstTs = points[start].timestamp
        let latestTs = points[points.count - 1].timestamp
        let dataSpan = max(0.0, latestTs - firstTs)
        let innerW = max(4.0, Double(width) - 5.0)
        let targetBuckets = max(12, Int((innerW / 1.8).rounded()))
        // MetricsStore always supplies a 60-second ring. Sampling jitter must never regrid it.
        let baseWindow = 60.0
        let bucketSpan = stableBucketSpan(max(1.0, baseWindow / Double(targetBuckets)))
        let visibleSpan = max(bucketSpan * 2.0, baseWindow - 2.0 - 2.0 * bucketSpan)
        let windowStart = latestTs - visibleSpan

        // Skip the oldest bucket when the 60s ring is full and bucketing > 1s, because its earliest
        // samples have already been evicted (and it lies well off-screen to the left of windowStart).
        let skipOldestBucket = bucketSpan > 1.0 && dataSpan >= baseWindow - 5.0
        let oldestBucket = Int64(floor(firstTs / bucketSpan))

        bucketBuf.removeAll(keepingCapacity: true)
        var currentBucket = Int64.min
        var sumVal = 0.0
        var sumTs = 0.0
        var count = 0

        func flushBucket() {
            guard count > 0 else { return }
            bucketBuf.append((ts: sumTs / Double(count), value: sumVal / Double(count)))
            sumVal = 0; sumTs = 0; count = 0
        }

        for idx in start..<points.count {
            let p = points[idx]
            guard p.value.isFinite else { continue }
            let bucket = Int64(floor(p.timestamp / bucketSpan))
            if skipOldestBucket && bucket == oldestBucket { continue }
            if bucket != currentBucket {
                flushBucket()
                currentBucket = bucket
            }
            sumVal += p.value
            sumTs += p.timestamp
            count += 1
        }
        flushBucket()

        guard bucketBuf.count >= 2 else { return }

        // Keep up to 2 off-screen anchor buckets left of windowStart so the monotone cubic spline
        // enters the left border with a completely rigid tangent.
        var firstVisible = 0
        while firstVisible < bucketBuf.count && bucketBuf[firstVisible].ts < windowStart {
            firstVisible += 1
        }
        let keepStart = max(0, firstVisible - 2)
        let emitCount = bucketBuf.count - keepStart
        guard emitCount >= 2 else { return }

        let loBound: Double
        let hiBound: Double
        if usePerceptualFixed {
            loBound = 0; hiBound = 1
        } else if scale == .fixed {
            let def = defaultFixedBounds(key: key, kind: kind, values: values)
            loBound = customMin ?? def.lo
            hiBound = max(loBound + 1e-9, customMax ?? max(loBound + 1e-6, def.hi))
        } else {
            let boundStart = max(keepStart, firstVisible > 0 ? firstVisible - 1 : 0)
            var rawLo = Double.infinity, rawHi = -Double.infinity
            for i in boundStart..<bucketBuf.count {
                let v = bucketBuf[i].value
                if v < rawLo { rawLo = v }
                if v > rawHi { rawHi = v }
            }
            if !rawLo.isFinite { rawLo = current; rawHi = current }
            let b = dynamicBounds(key: key, kind: kind, rawLo: rawLo, rawHi: rawHi)
            loBound = b.lo; hiBound = max(b.lo + 1e-9, b.hi)
        }

        let span = max(1e-9, hiBound - loBound)
        if out.capacity < emitCount { out.reserveCapacity(emitCount) }
        if xOut.capacity < emitCount { xOut.reserveCapacity(emitCount) }
        if emitLevelColors && colorOut.capacity < emitCount { colorOut.reserveCapacity(emitCount) }

        let pixelSteps = Double(max(20, min(1000, Int((Double(width) * 2.0).rounded()))))
        let quantScale = 1000.0 / pixelSteps
        var flat = true
        var firstH: UInt8 = 0
        var firstColor: UInt32 = 0
        for i in keepStart..<bucketBuf.count {
            let entry = bucketBuf[i]
            let xNorm = (entry.ts - windowStart) / visibleSpan
            let xPix = (xNorm * pixelSteps).rounded()
            let xQuant = Int16(min(1500.0, max(-1500.0, (xPix * quantScale).rounded())))
            let frac = usePerceptualFixed
                ? normalizedFraction(key: key, kind: kind, value: entry.value, values: values)
                : min(1, max(0, (entry.value - loBound) / span))
            let h = UInt8((frac * 100).rounded())
            out.append(h)
            xOut.append(xQuant)
            let rgb = emitLevelColors ? levelRGB(
                rawValue: entry.value, key: key, kind: kind, values: values,
                threshold: threshold, palette: palette
            ) : 0
            if emitLevelColors { colorOut.append(rgb) }
            if i == keepStart {
                firstH = h
                firstColor = rgb
            } else if h != firstH || (emitLevelColors && rgb != firstColor) {
                flat = false
            }
        }
        // Collapse flat lines to fixed endpoints so steady metrics trigger 0Hz redraws.
        if flat && out.count >= 2 && (xOut.first ?? 0) <= 0 && (xOut.last ?? 0) >= 990 {
            out.removeAll(keepingCapacity: true)
            xOut.removeAll(keepingCapacity: true)
            out.append(firstH)
            out.append(firstH)
            xOut.append(0)
            xOut.append(1000)
            if emitLevelColors {
                colorOut.removeAll(keepingCapacity: true)
                colorOut.append(firstColor)
                colorOut.append(firstColor)
            }
        }
    }
}
