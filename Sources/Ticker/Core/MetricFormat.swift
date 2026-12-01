import Foundation

enum MetricFormat {
    static func parts(_ key: String, _ value: Double) -> (String, String) {
        var number = value, unit = "", digits = 0
        switch key {
        case "mem.pressure": return ([1: "normal", 2: "warning", 4: "critical"][Int(value)] ?? "unknown", "")
        case "power.total", "battery.watt": unit = "W"; digits = 2
        case "cpu.power", "gpu.power", "ane.power": unit = "mW"
        case "battery.pct", "cpu.usage", "gpu.usage": unit = "%"
        case let id where id.hasPrefix("cpu.core."): unit = "%"
        case let id where id.hasPrefix("temp."): unit = "°C"; digits = 1
        case let id where id.hasPrefix("cpu.freq"): unit = "MHz"
        case let id where id.hasPrefix("fan."): unit = "RPM"
        default:
            let rate = key.hasPrefix("net.") || ["disk.io", "disk.read", "disk.write"].contains(key)
            let units = ["B", "KB", "MB", "GB", "TB"]
            var i = 0
            while abs(number) >= 1000, i + 1 < units.count { number /= 1000; i += 1 }
            unit = units[i] + (rate ? "/s" : "")
            digits = i > 0 ? 1 : 0
        }
        let factor = digits == 0 ? 1 : digits == 1 ? 10 : 100
        let magnitude = (abs(number) * Double(factor)).rounded()
        guard magnitude < Double(Int.max) else { return (String(number), unit) }
        let scaled = Int(magnitude), remainder = scaled % factor
        var text = (number < 0 && scaled != 0 ? "−" : "") + String(scaled / factor)
        if digits > 0 {
            text += (digits == 2 && remainder < 10 ? ".0" : ".") + String(remainder)
        }
        return (text, unit)
    }
    static func display(_ key: String, _ value: Double) -> String {
        let (text, unit) = parts(key, value)
        return unit.isEmpty ? text : text + " " + unit
    }
}
