import Foundation

/// Only visible output participates in image identity, not timestamps or raw samples.
struct MenuBarSegment: Hashable {
    var text: String
    var rgb: UInt32?
    var sparkWidth = 0
    var heights: [Int] = []  // 0...10, in drawing order
}

struct MenuDSL {
    private enum Token: String { case value = "{v}", unit = "{u}", low = "{min}", high = "{max}" }
    private enum Part { case literal(String), token(Token) }
    private struct Item {
        let key: String, parts: [Part], explicitUnit: Bool, implicitRateUnit: Bool, needsRange: Bool, width: Int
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
                        if explicitUnit, formatted.1 != current.1, let factor = MenuDSL.byteScale[current.1] {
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
            if width > 0 {
                segment.sparkWidth = width
                segment.heights = MenuDSL.spark(points, width: width)
            }
            return segment
        }
    }

    private static let byteScale: [String: Double] = ["K/s": 1e3, "M/s": 1e6, "G/s": 1e9, "T/s": 1e12,
                                                      "B": 1, "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12,
                                                      "B/s": 1, "KB/s": 1e3, "MB/s": 1e6, "GB/s": 1e9, "TB/s": 1e12]
    private enum RunnerColorMode {
        case threshold
        case system
        case fixed(UInt32)
    }

    private let stacked: Bool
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
        stacked = config.layout == "stacked"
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
            let w = spec.sparkWidth ?? 24
            return Item(key: key, parts: parts, explicitUnit: template.contains("{u}"),
                        implicitRateUnit: rate && !template.contains("{u}") && !template.contains("/s"),
                        needsRange: template.contains("{min}") || template.contains("{max}"),
                        width: spec.sparkline == true ? Int(min(256, max(2, w.isFinite ? w.rounded() : 24))) : 0,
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
                segment = items[i].segment(value, points: trends[key] ?? [], wholeDegrees: stacked)
            } else {
                segment = MenuBarSegment(text: "—", sparkWidth: items[i].width)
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
