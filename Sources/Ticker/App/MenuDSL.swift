import Foundation

/// Only visible output participates in image identity, not timestamps or raw samples.
struct MenuBarSegment: Hashable {
    var text: String
    var rgb: UInt32?
    var heights: [Int] = []  // 0...10, in drawing order
    var level = 0            // 0...100, normalized fill for bar/ring
}

struct MenuDSL {
    private enum Token: String { case value = "{v}", unit = "{u}", low = "{min}", high = "{max}" }
    private enum Part { case literal(String), token(Token) }
    private struct Item {
        let key: String, parts: [Part], explicitUnit: Bool, implicitRateUnit: Bool, needsRange: Bool
        let stacked: Bool
        let graph: MenuBarGraph, width: Int
        let threshold: Config.Menu.Threshold?, colors: [UInt32?]
        let unit: String?
        var previous: (Double, Double, Double)?
        var text = ""

        mutating func segment(_ value: Double, points: [MetricPoint], wholeDegrees: Bool) -> MenuBarSegment {
            var low = value, high = value
            if needsRange {
                for p in points where p.value.isFinite {
                    low = min(low, p.value); high = max(high, p.value)
                }
            }
            let keyValues = (value, low, high)
            if previous.map({ $0 != keyValues }) ?? true {
                let scale = needsRange && explicitUnit && MetricFormat.isNetworkRate(key) ? max(abs(low), abs(high)) : nil
                func format(_ n: Double) -> (String, String) {
                    MetricFormat.parts(key, n, wholeDegrees: wholeDegrees, displayUnit: unit, rateScaleValue: scale)
                }
                let current = format(value)
                text = ""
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
                        if implicitRateUnit { text += " " + formatted.1 }
                    }
                }
                previous = keyValues
            }
            var segment = MenuBarSegment(text: text)
            if let t = threshold {
                let band = value >= t.crit ? 2 : value >= t.warn ? 1 : 0
                if colors.indices.contains(band) { segment.rgb = colors[band] }
            }
            switch graph {
            case .none: break
            case .sparkline:
                if width > 0 {
                    segment.heights = MenuDSL.spark(points, width: width)
                }
            case .bar, .ring:
                segment.level = MenuDSL.normalizedLevel(key: key, value: value)
            }
            return segment
        }
    }

    private static let totalMemory = Double(ProcessInfo.processInfo.physicalMemory)

    private static func normalizedLevel(key: String, value: Double) -> Int {
        guard value.isFinite else { return 0 }
        let fraction: Double
        if key == "cpu.usage" || key == "cpu.user" || key == "cpu.system"
            || key == "gpu.usage" || key == "mem.pct" || key == "battery.pct"
            || key == "battery.health" || key.hasPrefix("cpu.core.") {
            fraction = value / 100
        } else if key.hasPrefix("temp.") || key == "battery.temp" {
            fraction = (value - 25) / 75
        } else if key == "mem.used" || key == "mem.app" || key == "mem.wired"
            || key == "mem.compressed" || key == "mem.physicalUsed" {
            fraction = totalMemory > 0 ? value / totalMemory : 0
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
    private let runnerThreshold: Config.Menu.Threshold?
    private let runnerColors: [UInt32?]
    private let runnerColorMode: RunnerColorMode
    private static var logged = Set<String>() // Menu configuration is main-thread confined.

    private static func parseHex(_ hex: String?) -> UInt32? {
        guard let hex, hex.count == 7, hex.first == "#", hex.dropFirst().allSatisfy({ $0.isHexDigit }) else { return nil }
        return UInt32(hex.dropFirst(), radix: 16)
    }

    private static func parseColors(_ threshold: Config.Menu.Threshold?) -> [UInt32?] {
        threshold?.colors.prefix(3).map(parseHex) ?? []
    }

    init(_ config: Config.Menu) {
        runnerMetric = config.runner.metric
        runnerThreshold = config.runner.enabled ? config.thresholds[config.runner.metric] : nil
        runnerColors = Self.parseColors(runnerThreshold)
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
            let threshold = config.thresholds[key]
            let colors = Self.parseColors(threshold)
            let rate = ["net.down", "net.up", "disk.io", "disk.read", "disk.write"].contains(key)
            let graph = spec.resolvedGraph
            let w = spec.sparkWidth ?? 24
            return Item(key: key, parts: parts, explicitUnit: template.contains("{u}"),
                        implicitRateUnit: rate && !template.contains("{u}") && !template.contains("/s"),
                        needsRange: template.contains("{min}") || template.contains("{max}"),
                        stacked: spec.resolvedStacked(defaultLayout: config.layout),
                        graph: graph,
                        width: graph == .sparkline ? Int(min(256, max(2, w.isFinite ? w.rounded() : 24))) : 0,
                        threshold: threshold, colors: colors, unit: spec.unit)
        }
    }

    func runnerRGB(values: [String: Double]) -> UInt32? {
        switch runnerColorMode {
        case .system: return nil
        case .fixed(let rgb): return rgb
        case .threshold:
            guard let t = runnerThreshold, let value = values[runnerMetric], value.isFinite else { return nil }
            let band = value >= t.crit ? 2 : value >= t.warn ? 1 : 0
            return runnerColors.indices.contains(band) ? runnerColors[band] : nil
        }
    }

    /// Update the drawing buffer in place. A stable frame neither replaces it nor requests a redraw.
    @discardableResult
    mutating func updateSegments(_ result: inout [MenuBarSegment], values: [String: Double],
                                 trends: [String: [MetricPoint]]) -> Bool {
        if items.isEmpty {
            let empty = MenuBarSegment(text: "--")
            guard result.count != 1 || result.first != empty else { return false }
            result = [empty]
            return true
        }
        var changed = false
        if result.count != items.count {
            result = Array(repeating: MenuBarSegment(text: ""), count: items.count)
            changed = true
        }
        for i in items.indices {
            let key = items[i].key
            let segment: MenuBarSegment
            if let value = values[key], value.isFinite {
                segment = items[i].segment(value, points: trends[key] ?? [], wholeDegrees: items[i].stacked)
            } else {
                segment = MenuBarSegment(text: "—")
            }
            if result[i] != segment {
                result[i] = segment
                changed = true
            }
        }
        return changed
    }

    /// Do not connect across a sleep/resume. Quantize to drawing coordinates before comparing frames.
    private static func spark(_ points: [MetricPoint], width: Int) -> [Int] {
        guard let last = points.last else { return [] }
        var start = points.count - 1
        while start > 0, points[start - 1].segment == last.segment { start -= 1 }
        let samples = points[start...]
        guard samples.count >= 2 else { return [] }
        var low = last.value, high = low
        for p in samples { low = min(low, p.value); high = max(high, p.value) }
        guard high > low, (high - low).isFinite else { return [5, 5] }
        let n = min(width, samples.count)
        return (0..<n).map { i in
            // Preserve brief peaks when a minute of samples is compressed to a few pixels.
            let from = start + i * samples.count / n, end = start + (i + 1) * samples.count / n
            var peak = low
            for p in points[from..<end] where p.value.isFinite { peak = max(peak, p.value) }
            return Int(((peak - low) / (high - low) * 10).rounded())
        }
    }
}
