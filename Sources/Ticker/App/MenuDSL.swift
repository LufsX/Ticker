import Foundation

/// Only visible output participates in image identity, not timestamps or raw samples.
struct MenuBarSegment: Hashable {
    var text: String
    var rgb: UInt32?
    var heights: [Int] = []  // 0...20, in drawing order
    var level = 0            // 0...100, normalized fill for bar/ring
    var gradient = false
    var palette: [UInt32] = [] // [low, mid, high] RGB stops when gradient is enabled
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
        let graph: MenuBarGraph, width: Int, gradient: Bool, palette: [UInt32]
        let threshold: CompiledThreshold?
        let unit: String?
        var previous: (Double, Double, Double)?
        var text = ""
        var sparkScratch: [Int] = []

        mutating func updateSegment(_ target: inout MenuBarSegment, value: Double, values: [String: Double], points: [MetricPoint], wholeDegrees: Bool) -> Bool {
            var low = value, high = value
            if needsRange {
                for p in points where p.value.isFinite {
                    low = min(low, p.value); high = max(high, p.value)
                }
            }
            let keyValues = (value, low, high)
            if previous.map({ $0 != keyValues }) ?? true {
                let scale = needsRange && explicitUnit && formatKind == .netRate ? max(abs(low), abs(high)) : nil
                func format(_ n: Double) -> (String, String) {
                    MetricFormat.parts(kind: formatKind, n, wholeDegrees: wholeDegrees, displayUnit: unit, rateScaleValue: scale)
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
            if target.gradient != gradient {
                target.gradient = gradient
                changed = true
            }
            if gradient {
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
                if target.level != 0 { target.level = 0; changed = true }
            case .sparkline:
                if target.level != 0 { target.level = 0; changed = true }
                if width > 0 {
                    MenuDSL.fillSpark(into: &sparkScratch, key: key, current: value, values: values, points: points, width: width)
                    if target.heights != sparkScratch {
                        target.heights.removeAll(keepingCapacity: true)
                        target.heights.append(contentsOf: sparkScratch)
                        changed = true
                    }
                } else if !target.heights.isEmpty {
                    target.heights.removeAll(keepingCapacity: true)
                    changed = true
                }
            case .bar, .ring:
                if !target.heights.isEmpty { target.heights.removeAll(keepingCapacity: true); changed = true }
                let nextLevel = MenuDSL.normalizedLevel(key: key, value: value, values: values)
                if target.level != nextLevel {
                    target.level = nextLevel
                    changed = true
                }
            }
            return changed
        }
    }

    private static let totalMemory = Double(ProcessInfo.processInfo.physicalMemory)

    private static func isPercentageMetric(_ key: String) -> Bool {
        key == "cpu.usage" || key == "cpu.usage.s" || key == "cpu.usage.p" || key == "cpu.usage.e"
            || key == "cpu.user" || key == "cpu.system"
            || key == "gpu.usage" || key == "gpu.renderer" || key == "gpu.tiler"
            || key == "mem.pct" || key == "battery.pct"
            || key == "battery.health" || key.hasPrefix("cpu.core.")
    }

    private static func isThroughputMetric(_ key: String) -> Bool {
        key == "net.up" || key == "net.down" || key == "disk.io" || key == "disk.read" || key == "disk.write"
    }

    private static func isHigherBetterMetric(_ key: String) -> Bool {
        key == "battery.pct" || key == "battery.health" || key == "disk.free" || key == "disk.physicalFree"
    }

    private static func gradientPalette(key: String, threshold: CompiledThreshold?) -> [UInt32] {
        if let custom = threshold?.chartPalette, custom.count == 3 {
            return custom
        }
        if isHigherBetterMetric(key) {
            return [0xFF453A, 0xFF9F0A, 0x34C759]
        } else if isThroughputMetric(key) {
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

    private static func normalizedLevel(key: String, value: Double, values: [String: Double]) -> Int {
        guard value.isFinite else { return 0 }
        let fraction: Double
        if isPercentageMetric(key) {
            fraction = value / 100
        } else if key == "net.up" || key == "net.down" {
            // Perceptual log10 scale: 0 -> 0%, 1 KB/s -> ~10%, 1 MB/s -> ~55%, 100 MB/s -> 100%.
            let mag = abs(value)
            if mag < 100 {
                fraction = 0
            } else if mag < 1_000 {
                fraction = 0.10 * (mag / 1_000)
            } else {
                fraction = 0.10 + 0.90 * ((log10(mag) - 3.0) / 5.0)
            }
        } else if key == "disk.io" || key == "disk.read" || key == "disk.write" {
            // Perceptual log10 scale: 100 KB/s -> ~10%, 50 MB/s -> ~60%, 2 GB/s -> 100%.
            let mag = abs(value)
            if mag < 10_000 {
                fraction = 0
            } else if mag < 100_000 {
                fraction = 0.10 * (mag / 100_000)
            } else {
                fraction = 0.10 + 0.90 * ((log10(mag) - 5.0) / 4.3)
            }
        } else if key.hasPrefix("temp.") || key == "battery.temp" {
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
        } else if key == "gpu.freq" {
            fraction = value / 1500
        } else if key.hasPrefix("cpu.freq") {
            fraction = value / 4000
        } else {
            let scale = MenuBarRunner.metricScale(for: key)
            let span = max(1e-6, scale.defaultMax - scale.defaultMin)
            fraction = (abs(value) - scale.defaultMin) / span
        }
        return Int((min(1, max(0, fraction)) * 100).rounded())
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
        guard let hex, hex.count == 7, hex.first == "#", hex.dropFirst().allSatisfy({ $0.isHexDigit }) else { return nil }
        return UInt32(hex.dropFirst(), radix: 16)
    }

    init(_ config: Config.Menu) {
        runnerMetric = config.runner.metric
        var compiled: [String: CompiledThreshold] = [:]
        if config.runner.enabled {
            compiled = config.thresholds.compactMapValues(CompiledThreshold.init)
        } else {
            for item in config.items where compiled[item.metric] == nil {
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
            let rate = ["net.down", "net.up", "disk.io", "disk.read", "disk.write"].contains(key)
            let graph = spec.resolvedGraph
            let w = spec.sparkWidth ?? 24
            let useGradient = spec.gradient == true
            return Item(key: key, formatKind: MetricFormat.formatKind(for: key), parts: parts, explicitUnit: template.contains("{u}"),
                        implicitRateUnit: rate && !template.contains("{u}") && !template.contains("/s"),
                        needsRange: template.contains("{min}") || template.contains("{max}"),
                        stacked: spec.resolvedStacked(defaultLayout: config.layout),
                        graph: graph,
                        width: graph == .sparkline ? Int(min(256, max(2, w.isFinite ? w.rounded() : 24))) : 0,
                        gradient: useGradient,
                        palette: useGradient ? Self.gradientPalette(key: key, threshold: threshold) : [],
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
        if items.isEmpty {
            let empty = MenuBarSegment(text: "--")
            guard result.count != 1 || result.first != empty else { return 0 }
            result = [empty]
            return UInt64.max
        }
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

    /// Do not connect across a sleep/resume. Quantize to 0...20 drawing coordinates with metric-aware scaling.
    private static func fillSpark(into out: inout [Int], key: String, current: Double, values: [String: Double], points: [MetricPoint], width: Int) {
        out.removeAll(keepingCapacity: true)
        guard let last = points.last else { return }
        var start = points.count - 1
        while start > 0, points[start - 1].segment == last.segment { start -= 1 }
        let samples = points[start...]
        guard samples.count >= 2 else { return }

        var rawLo = current, rawHi = current
        for p in samples where p.value.isFinite {
            rawLo = min(rawLo, p.value)
            rawHi = max(rawHi, p.value)
        }

        let loBound: Double
        let hiBound: Double
        if isPercentageMetric(key) {
            loBound = 0
            hiBound = 100
        } else if isThroughputMetric(key) || key == "power.total" || key == "battery.inputPower"
                    || key == "battery.systemLoad" || key == "cpu.power" || key == "gpu.power" || key == "ane.power" {
            // Zero-anchored baseline with sensible floor so idle traffic/power rests calmly at the bottom.
            loBound = 0
            let floorMax: Double
            if key == "net.up" || key == "net.down" { floorMax = 200_000 }        // 200 KB/s
            else if key.hasPrefix("disk.") { floorMax = 1_000_000 }               // 1 MB/s
            else if key == "cpu.power" || key == "gpu.power" || key == "ane.power" { floorMax = 2_000 } // 2 W
            else { floorMax = 5.0 }                                               // 5 W
            hiBound = max(floorMax, rawHi * 1.12)
        } else if key.hasPrefix("temp.") || key == "battery.temp" {
            let minSpan = 8.0
            let span = rawHi - rawLo
            if span < minSpan {
                let mid = (rawLo + rawHi) * 0.5
                loBound = max(0, mid - minSpan * 0.5)
                hiBound = loBound + minSpan
            } else {
                loBound = max(0, rawLo - span * 0.15)
                hiBound = rawHi + span * 0.15
            }
        } else if key == "mem.used" || key == "mem.app" || key == "mem.wired" || key == "mem.compressed", totalMemory > 0 {
            loBound = 0
            hiBound = totalMemory
        } else if key == "disk.free" || key == "disk.physicalFree", let total = values["disk.total"], total > 0 {
            loBound = 0
            hiBound = total
        } else {
            let scale = MenuBarRunner.metricScale(for: key)
            let minSpan = max(1e-6, (scale.defaultMax - scale.defaultMin) * 0.1)
            let span = rawHi - rawLo
            if span < minSpan {
                let mid = (rawLo + rawHi) * 0.5
                loBound = max(0, mid - minSpan * 0.5)
                hiBound = loBound + minSpan
            } else {
                loBound = rawLo - span * 0.12
                hiBound = rawHi + span * 0.12
            }
        }

        let span = max(1e-9, hiBound - loBound)
        let n = min(width, samples.count)
        guard n >= 2 else { return }
        if out.capacity < n { out.reserveCapacity(n) }
        for i in 0..<n {
            let sampleValue: Double
            if i == n - 1 {
                // Always pin the rightmost endpoint to the exact live value so the indicator matches the number.
                sampleValue = current
            } else {
                let from = start + i * samples.count / n
                let end = max(from + 1, start + (i + 1) * samples.count / n)
                var sum = 0.0
                var count = 0
                var peak = -Double.infinity
                for p in points[from..<end] where p.value.isFinite {
                    sum += p.value
                    count += 1
                    if p.value > peak { peak = p.value }
                }
                if count > 0 {
                    let mean = sum / Double(count)
                    // Blend mean and peak (65/35) to preserve brief spikes without exaggerating steady load.
                    sampleValue = mean * 0.65 + peak * 0.35
                } else {
                    sampleValue = loBound
                }
            }
            let frac = min(1, max(0, (sampleValue - loBound) / span))
            out.append(Int((frac * 20).rounded()))
        }
    }
}
