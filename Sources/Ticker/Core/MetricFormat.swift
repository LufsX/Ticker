import Foundation

enum MetricFormat {
    // The menu caption and the settings label describe the same selectable metric.
    static let labels: [String: (caption: String, name: String)] = [
        "cpu.usage": ("CPU", "CPU 使用率"), "cpu.user": ("USR", "CPU 用户态"), "cpu.system": ("SYS", "CPU 系统态"),
        "cpu.load1": ("LOAD", "1 分钟负载"), "cpu.load5": ("LD5", "5 分钟负载"), "cpu.load15": ("LD15", "15 分钟负载"),
        "cpu.freq": ("FREQ", "CPU 频率"),
        "cpu.freq.e": ("E-FREQ", "能效核频率"), "cpu.freq.p": ("P-FREQ", "性能核频率"),
        "cpu.power": ("CPU PWR", "CPU 功耗"), "gpu.usage": ("GPU", "GPU 使用率"), "gpu.freq": ("GPU FQ", "GPU 频率"),
        "gpu.power": ("GPU PWR", "GPU 功耗"), "ane.power": ("ANE PWR", "神经引擎功耗"), "power.total": ("PWR", "计算功耗"),
        "temp.cpu": ("SEN", "CPU 温度"), "temp.gpu": ("GPU °C", "GPU 温度"), "temp.soc": ("SOC °C", "SoC 温度"), "temp.ane": ("ANE °C", "神经引擎温度"),
        "mem.pct": ("MEM", "内存使用率"), "mem.used": ("USED", "已用内存"), "mem.app": ("APP", "应用内存"), "mem.physicalUsed": ("PHYS", "已用物理内存"),
        "mem.wired": ("WIRED", "固定内存"), "mem.compressed": ("COMP", "压缩内存"), "mem.total": ("MEM MAX", "总内存"), "mem.pressure": ("PRESS", "内存压力"),
        "swap.used": ("SWAP", "已用交换空间"), "swap.total": ("SWAP MAX", "交换空间总量"),
        "net.up": ("UP", "↑ 上行网速"), "net.down": ("DOWN", "↓ 下行网速"),
        "net.sessionDown": ("Σ↓", "本次累计下行"), "net.sessionUp": ("Σ↑", "本次累计上行"),
        "fan.rpm": ("FAN", "风扇转速"), "fan.min": ("FAN MIN", "最低风扇转速"), "fan.max": ("FAN MAX", "最高风扇转速"), "fan.target": ("FAN SET", "目标风扇转速"),
        "disk.free": ("FREE", "可用磁盘空间"), "disk.physicalFree": ("RAW", "直接剩余空间"), "disk.purgeable": ("PURGE", "可释放空间"), "disk.total": ("DISK", "磁盘总容量"),
        "disk.io": ("I/O", "磁盘读写速率"), "disk.read": ("READ", "磁盘读取速率"), "disk.write": ("WRITE", "磁盘写入速率"),
        "battery.pct": ("BAT", "电池电量"), "battery.watt": ("BAT PWR", "电池功率"), "battery.adapter": ("AC W", "充电器功率"),
        "battery.health": ("HEALTH", "电池健康度"), "battery.cycles": ("CYCLES", "循环次数"),
        "battery.temp": ("BAT °C", "电池温度"), "battery.time": ("BAT TM", "预计时间"),
        "battery.maxCap": ("MAX CAP", "当前最大容量"), "battery.designCap": ("DESIGN", "设计容量"),
        "battery.state": ("BAT ST", "供电状态")
    ]
    static func label(_ key: String) -> (caption: String, name: String) {
        if let label = labels[key] { return (label.caption, L(label.name)) }
        if key.hasPrefix("cpu.core.") {
            let id = key.dropFirst("cpu.core.".count)
            return ("C" + id, L10n.coreName(id))
        }
        return (key, key)
    }

    static func isNetworkRate(_ key: String) -> Bool { key == "net.up" || key == "net.down" }

    static func menuTemplate(for key: String) -> String {
        switch key {
        case "net.up": return "↑ {v} {u}"
        case "net.down": return "↓ {v} {u}"
        default: return "{v}{u}"
        }
    }

    static func unitChoices(for key: String) -> [String] {
        switch key {
        case "cpu.power", "gpu.power", "ane.power": return ["mW", "W"]
        case "power.total", "battery.watt": return ["W", "mW"]
        case "cpu.freq", "cpu.freq.e", "cpu.freq.p", "gpu.freq": return ["MHz", "GHz"]
        default: return []
        }
    }

    static func parts(_ key: String, _ value: Double, wholeDegrees: Bool = false,
                      displayUnit: String? = nil, rateScaleValue: Double? = nil) -> (String, String) {
        var number = value, unit = "", digits = 0
        switch key {
        case "mem.pressure":
            guard value.isFinite, value > 0 else { return (L("未知"), "") }
            if value < 1.5 { return (L("正常"), "") }
            if value < 3.0 { return (L("警告"), "") }
            return (L("严重"), "")
        case "battery.state":
            switch value.rounded() {
            case 0: return (L("使用电池"), "")
            case 1: return (L("充电中"), "")
            case 2: return (L("电源供电"), "")
            default: return (String(value), "")
            }
        case "battery.time":
            if let seconds = Int(exactly: (value * 60).rounded()) {
                return (L10n.duration(seconds), "")
            }
            return (String(value), L("分钟"))
        case "battery.cycles": unit = L("次")
        case "battery.health":
            unit = "%"; digits = 1
        case "battery.temp":
            unit = "°C"; digits = wholeDegrees ? 0 : 1
        case "net.up", "net.down":
            let units = ["K/s", "M/s", "G/s", "T/s", "P/s", "E/s"]
            var divisor = 1000.0
            var index = 0
            let magnitude = abs(rateScaleValue ?? value)
            while magnitude >= 999.5 * divisor, index < units.count - 1 {
                divisor *= 1000
                index += 1
            }
            number /= divisor
            unit = units[index]
            digits = abs(value) < 99.95 * divisor ? 1 : 0
        case "power.total", "battery.watt", "cpu.power", "gpu.power", "ane.power":
            let native = key == "power.total" || key == "battery.watt" ? "W" : "mW"
            unit = displayUnit ?? native
            if native != unit { number *= unit == "W" ? 0.001 : 1000 }
            digits = unit == "W" ? 2 : 0
        case "battery.adapter": unit = "W"; digits = 0
        case "battery.maxCap", "battery.designCap": unit = "mAh"; digits = 0
        case "cpu.load1", "cpu.load5", "cpu.load15": unit = ""; digits = 2
        case "mem.pct", "battery.pct", "cpu.usage", "cpu.user", "cpu.system", "gpu.usage": unit = "%"
        case let id where id.hasPrefix("cpu.core."): unit = "%"
        case let id where id.hasPrefix("temp."): unit = "°C"; digits = wholeDegrees ? 0 : 1
        case let id where id.hasPrefix("cpu.freq") || id == "gpu.freq":
            unit = displayUnit ?? "MHz"
            if unit == "GHz" { number /= 1000; digits = 2 }
        case let id where id.hasPrefix("fan."): unit = "RPM"
        default:
            let rate = ["disk.io", "disk.read", "disk.write"].contains(key)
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
