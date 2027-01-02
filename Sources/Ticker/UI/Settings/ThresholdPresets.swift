import AppKit
import SwiftUI

// MARK: - Threshold Unit & Smart Defaults

struct ThresholdUnit {
    let scale: Double
    let label: String

    static func allowsNegative(_ key: String) -> Bool {
        key == "battery.watt" || key == "wifi.rssi" || key == "wifi.noise"
    }

    static func forMetric(_ key: String) -> ThresholdUnit {
        if key == "disk.smart.tbw" { return ThresholdUnit(scale: 1e12, label: "TB") }
        if tickerInDelimitedSet(key, "mem.used mem.app mem.physicalUsed mem.wired mem.compressed mem.total swap.used swap.total disk.free disk.physicalFree disk.purgeable disk.total net.sessionUp net.sessionDown gpu.mem.inUse gpu.mem.alloc") {
            return ThresholdUnit(scale: 1e9, label: "GB")
        }
        if tickerInDelimitedSet(key, "net.up net.down disk.io disk.read disk.write") {
            return ThresholdUnit(scale: 1e6, label: "MB/s")
        }
        if tickerInDelimitedSet(key, "cpu.power gpu.power ane.power dram.power") {
            return ThresholdUnit(scale: 1000, label: "W")
        }
        let unit = MetricFormat.parts(key, 0).1
        return ThresholdUnit(scale: 1, label: unit)
    }

    static func defaultRange(for key: String) -> (direction: Config.Menu.Threshold.Direction, low: Double, high: Double) {
        switch key {
        case "wifi.rssi": return (.below, -67, -78)
        case "wifi.noise": return (.above, -85, -75)
        case "wifi.snr": return (.below, 25, 15)
        case "wifi.rate": return (.below, 100, 25)
        case "mem.bw": return (.above, 80, 120)
        case "disk.smart.health": return (.below, 30, 10)
        case "disk.smart.wear": return (.above, 70, 90)
        case "disk.smart.temp": return (.above, 60, 75)
        case "disk.smart.tbw": return (.above, 100e12, 250e12)
        case "battery.voltage": return (.below, 11, 10)
        case "battery.pct": return (.below, 30, 15)
        case "battery.health": return (.below, 85, 75)
        case "battery.watt": return (.below, -8, -18)
        case "disk.free", "disk.physicalFree": return (.below, 30e9, 10e9)
        case "battery.temp": return (.above, 36, 43)
        case _ where key.hasPrefix("temp."): return (.above, 65, 85)
        case "net.up", "net.down": return (.above, 1e6, 10e6)
        case "disk.io", "disk.read", "disk.write": return (.above, 50e6, 200e6)
        case "power.total", "battery.systemLoad", "battery.inputPower": return (.above, 15, 30)
        case "cpu.power", "gpu.power", "ane.power": return (.above, 5000, 12000)
        case "dram.power": return (.above, 2000, 5000)
        case _ where key.hasPrefix("fan."): return (.above, 2500, 4500)
        case _ where key.hasPrefix("cpu.freq") || key.hasPrefix("cpu.busyMHz"): return (.above, 2000, 3200)
        case "gpu.freq", "gpu.busyMHz": return (.above, 700, 1200)
        case "mem.used", "mem.physicalUsed", "mem.app": return (.above, 10e9, 14e9)
        case "swap.used": return (.above, 1e9, 4e9)
        default: return (.above, 60, 85)
        }
    }

    static func defaultRule(for key: String) -> [String: Any] {
        let spec = defaultRange(for: key)
        var dict: [String: Any] = [:]
        if spec.direction == .below { dict["direction"] = "below" }
        if key.hasPrefix("temp.") {
            dict["mode"] = "smooth"
            dict["stops"] = [
                ["value": spec.low - 15, "color": "#34C759"],
                ["value": spec.low, "color": "#FF9F0A"],
                ["value": spec.high, "color": "#FF453A"],
            ]
        } else if key == "net.up" || key == "net.down" {
            dict["stops"] = [
                ["value": spec.low, "color": "#0A84FF"],
                ["value": spec.high, "color": "#BF5AF2"],
            ]
        } else {
            dict["stops"] = [
                ["value": spec.low, "color": "#FF9F0A"],
                ["value": spec.high, "color": "#FF453A"],
            ]
        }
        return dict
    }
}

// MARK: - Discrete Metric Metadata & Unified Threshold Rule Parsing

struct DiscreteMetricSpec {
    let pickerLabel: String
    let defaultOp: String
    let alertDefault: String
    let runnerDefault: String
    let segmented: Bool
    let choices: [(value: String, short: String, long: String)]

    var shortChoices: [(String, String)] { choices.map { ($0.value, $0.short) } }

    func label(for raw: String, long: Bool) -> String {
        let key = raw.lowercased()
        if let hit = choices.first(where: { $0.value == key }) { return long ? hit.long : hit.short }
        return raw
    }

    static func spec(for metric: String) -> DiscreteMetricSpec? {
        switch metric {
        case "mem.pressure":
            return DiscreteMetricSpec(
                pickerLabel: L("等级"), defaultOp: "==", alertDefault: "critical", runnerDefault: "critical", segmented: true,
                choices: [("normal", L("正常"), L("正常")), ("warning", L("警告"), L("警告")), ("critical", L("严重"), L("严重"))]
            )
        case "battery.state":
            return DiscreteMetricSpec(
                pickerLabel: L("状态"), defaultOp: "==", alertDefault: "battery", runnerDefault: "charging", segmented: true,
                choices: [("battery", L("电池"), L("使用电池")), ("charging", L("充电"), L("充电中")), ("ac", L("电源"), L("电源供电"))]
            )
        case "thermal.state":
            return DiscreteMetricSpec(
                pickerLabel: L("热节流"), defaultOp: ">=", alertDefault: "serious", runnerDefault: "serious", segmented: false,
                choices: [("nominal", L("正常"), L("正常")), ("fair", L("轻度"), L("轻度")), ("serious", L("严重"), L("严重")), ("critical", L("临界"), L("临界"))]
            )
        default:
            return nil
        }
    }

    static func formatValue(metric: String, rawValue: Any?, longLabels: Bool) -> String {
        if let text = rawValue as? String, let spec = spec(for: metric) {
            return spec.label(for: text, long: longLabels)
        }
        let unit = ThresholdUnit.forMetric(metric)
        if let num = (rawValue as? NSNumber)?.doubleValue {
            let text = cleanNumberString(num / unit.scale)
            return unit.label.isEmpty ? text : "\(text) \(unit.label)"
        }
        let fallback = rawValue.map { "\($0)" } ?? ""
        return unit.label.isEmpty || fallback.isEmpty ? fallback : "\(fallback) \(unit.label)"
    }

    static func defaultCondition(for metric: String, forRunner: Bool) -> (op: String, value: Any) {
        if let spec = spec(for: metric) {
            return (spec.defaultOp, forRunner ? spec.runnerDefault : spec.alertDefault)
        }
        let range = ThresholdUnit.defaultRange(for: metric)
        return forRunner
            ? (range.direction == .below ? "<=" : ">=", range.low)
            : (range.direction == .below ? "<" : ">", range.high)
    }
}

struct ThresholdDraftRule {
    var enabled: Bool
    var direction: Config.Menu.Threshold.Direction
    var mode: Config.Menu.Threshold.BlendMode
    var baseColor: String?
    var stops: [Config.Menu.Threshold.Stop]

    static func parse(_ entry: [String: Any]) -> ThresholdDraftRule {
        let enabled = entry.draftFlag("enabled") ?? true
        let direction = Config.Menu.Threshold.Direction(rawValue: entry.string("direction")?.lowercased() ?? "") ?? .above
        let mode = Config.Menu.Threshold.BlendMode(rawValue: entry.string("mode")?.lowercased() ?? "") ?? .step
        if let rawStops = entry["stops"] as? [[String: Any]], !rawStops.isEmpty {
            let stops = rawStops.compactMap { s -> Config.Menu.Threshold.Stop? in
                guard let v = s.draftNumber("value"), v.isFinite else { return nil }
                return Config.Menu.Threshold.Stop(value: v, color: s.string("color"))
            }
            return ThresholdDraftRule(enabled: enabled, direction: direction, mode: mode, baseColor: entry.string("baseColor"), stops: stops)
        }
        let colors = entry["colors"] as? [Any] ?? []
        let c0 = colors.count > 0 ? colors[0] as? String : nil
        let c1 = colors.count > 1 ? colors[1] as? String : nil
        let c2 = colors.count > 2 ? colors[2] as? String : nil
        let warn = entry.draftNumber("warn") ?? 60
        let crit = entry.draftNumber("crit") ?? 85
        return ThresholdDraftRule(
            enabled: enabled, direction: direction, mode: mode,
            baseColor: c0 ?? entry.string("baseColor"),
            stops: [.init(value: warn, color: c1), .init(value: crit, color: c2)]
        )
    }

    func toConfigThreshold() -> Config.Menu.Threshold {
        Config.Menu.Threshold(
            enabled: enabled, direction: direction.rawValue, mode: mode.rawValue,
            baseColor: baseColor, stops: stops
        )
    }

    func write(into entry: inout [String: Any]) {
        entry.removeValue(forKey: "warn")
        entry.removeValue(forKey: "crit")
        entry.removeValue(forKey: "colors")
        entry["enabled"] = enabled ? nil : false
        entry["direction"] = direction == .below ? "below" : nil
        entry["mode"] = mode == .smooth ? "smooth" : nil
        entry["baseColor"] = baseColor.flatMap { $0.isEmpty ? nil : $0 }
        entry["stops"] = stops.map { s -> [String: Any] in
            var obj: [String: Any] = ["value": s.value]
            if let c = s.color, !c.isEmpty { obj["color"] = c }
            return obj
        }
    }
}

enum ThresholdScheme: String, CaseIterable, Identifiable {
    case classic
    case trafficSmooth
    case thermalSmooth
    case neonSmooth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: return L("经典告警")
        case .trafficSmooth: return L("四色渐变")
        case .thermalSmooth: return L("冷暖渐变")
        case .neonSmooth: return L("青紫渐变")
        }
    }

    @inline(never)
    func apply(to rule: inout [String: Any], metric: String) {
        let spec = ThresholdUnit.defaultRange(for: metric)
        let dir = Config.Menu.Threshold.Direction(rawValue: rule.string("direction")?.lowercased() ?? "") ?? spec.direction
        let a = spec.low, b = spec.high
        let step = b - a // negative for `.below`
        let unit = ThresholdUnit.forMetric(metric)
        let allowsNegative = ThresholdUnit.allowsNegative(metric)

        func makeStops(_ pairs: [(Double, String)]) -> [[String: Any]] {
            pairs.map { raw, color in
                let display = (raw / unit.scale * 10).rounded() / 10
                let scaled = display * unit.scale
                return ["value": allowsNegative ? scaled : max(0, scaled), "color": color]
            }
        }

        rule.removeValue(forKey: "warn")
        rule.removeValue(forKey: "crit")
        rule.removeValue(forKey: "colors")
        if dir == .below { rule["direction"] = "below" } else { rule.removeValue(forKey: "direction") }

        switch self {
        case .classic:
            rule.removeValue(forKey: "mode")
            rule.removeValue(forKey: "baseColor")
            rule["stops"] = makeStops([(a, "#FF9F0A"), (b, "#FF453A")])
        case .trafficSmooth:
            rule["mode"] = "smooth"
            rule["baseColor"] = "#34C759"
            rule["stops"] = makeStops([
                (a - step * 0.5, "#34C759"),
                (a, "#FFD60A"),
                (a + step * 0.5, "#FF9F0A"),
                (b, "#FF453A"),
            ])
        case .thermalSmooth:
            rule["mode"] = "smooth"
            rule["baseColor"] = "#5AC8FA"
            rule["stops"] = makeStops([
                (a - step * 0.7, "#5AC8FA"),
                (a - step * 0.15, "#34C759"),
                (a + step * 0.45, "#FF9F0A"),
                (b, "#FF453A"),
            ])
        case .neonSmooth:
            rule["mode"] = "smooth"
            rule.removeValue(forKey: "baseColor")
            rule["stops"] = makeStops([
                (a - step * 0.4, "#5AC8FA"),
                (a + step * 0.25, "#0A84FF"),
                (b, "#BF5AF2"),
            ])
        }
    }
}

// MARK: - Live Color Ramp Preview Strip

struct ThresholdRampBar: View, Equatable {
    let baseHex: String?
    let stopColors: [String?]
    let smooth: Bool
    var height: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduced

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.baseHex == rhs.baseHex
            && lhs.stopColors == rhs.stopColors
            && lhs.smooth == rhs.smooth
            && lhs.height == rhs.height
    }

    private func resolvedColor(_ hex: String?) -> Color {
        if let hex, let color = Color(hex: hex) { return color }
        return primaryInk(0.22)
    }

    @inline(never)
    var body: AnyView {
        let palette: [Color] = {
            var list: [Color] = []
            if !smooth || baseHex != nil {
                list.append(resolvedColor(baseHex))
            }
            for hex in stopColors { list.append(resolvedColor(hex)) }
            return list.isEmpty ? [primaryInk(0.22)] : list
        }()

        return AnyView(erasedGroup {
            if smooth && palette.count >= 2 {
                LinearGradient(colors: palette, startPoint: .leading, endPoint: .trailing)
            } else {
                erasedHStack(spacing: 1) {
                    ForEach(palette.indices, id: \.self) { idx in
                        palette[idx]
                    }
                }
            }
        }
        .erasedFrame(height: height)
        .clipShape(Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).strokeBorder(primaryInk(0.12), lineWidth: 0.5))
        .erasedMotion(.standard, reduced: reduced, value: smooth))
    }
}
