import AppKit
import SwiftUI

// MARK: - Threshold Unit & Smart Defaults

struct ThresholdUnit {
    let scale: Double
    let label: String

    static func forMetric(_ key: String) -> ThresholdUnit {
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
        case _ where key.hasPrefix("fan."): return (.above, 2500, 4500)
        case _ where key.hasPrefix("cpu.freq"): return (.above, 2000, 3200)
        case "gpu.freq": return (.above, 700, 1200)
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

enum ThresholdScheme: String, CaseIterable, Identifiable {
    case classic
    case trafficSmooth
    case thermalSmooth
    case neonSmooth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: return L("经典告警")
        case .trafficSmooth: return L("四档渐变")
        case .thermalSmooth: return L("冷暖温控")
        case .neonSmooth: return L("极客青紫")
        }
    }

    @inline(never)
    func apply(to rule: inout [String: Any], metric: String) {
        let spec = ThresholdUnit.defaultRange(for: metric)
        let dir = Config.Menu.Threshold.Direction(rawValue: (rule["direction"] as? String)?.lowercased() ?? "") ?? spec.direction
        let a = spec.low, b = spec.high
        let step = b - a // negative for `.below`
        let unit = ThresholdUnit.forMetric(metric)
        let allowsNegative = metric == "battery.watt"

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
        return Color.primary.opacity(0.22)
    }

    var body: some View {
        let palette: [Color] = {
            var list: [Color] = []
            if !smooth || baseHex != nil {
                list.append(resolvedColor(baseHex))
            }
            for hex in stopColors { list.append(resolvedColor(hex)) }
            return list.isEmpty ? [Color.primary.opacity(0.22)] : list
        }()

        Group {
            if smooth && palette.count >= 2 {
                LinearGradient(colors: palette, startPoint: .leading, endPoint: .trailing)
            } else {
                erasedHStack(spacing: 1) {
                    ForEach(Array(palette.enumerated()), id: \.offset) { _, color in
                        color
                    }
                }
            }
        }
        .frame(height: height)
        .clipShape(Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .animation(PanelMotion.standard(reduced: reduced), value: smooth)
    }
}
