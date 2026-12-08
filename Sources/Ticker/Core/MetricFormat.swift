import Foundation

enum MetricFormat {
    private static let rawCatalog = """
    cpu.usage\tCPU\tCPU 使用率\t24
    cpu.usage.s\tS-CPU\t超级核占用\t32
    cpu.usage.p\tP-CPU\t性能核占用\t28
    cpu.usage.e\tE-CPU\t能效核占用\t22
    cpu.user\tUSR\tCPU 用户态\t18
    cpu.system\tSYS\tCPU 系统态\t6
    cpu.load1\tLOAD\t1 分钟负载\t2.35
    cpu.load5\tLD5\t5 分钟负载\t2.15
    cpu.load15\tLD15\t15 分钟负载\t1.98
    cpu.freq\tFREQ\tCPU 频率\t2420
    cpu.freq.e\tE-FREQ\t能效核频率\t1380
    cpu.freq.p\tP-FREQ\t性能核频率\t2840
    cpu.freq.s\tS-FREQ\t超级核频率\t4200
    cpu.power\tCPU PWR\tCPU 功耗\t3850
    gpu.usage\tGPU\tGPU 使用率\t18
    gpu.freq\tGPU FQ\tGPU 频率\t528
    gpu.power\tGPU PWR\tGPU 功耗\t1420
    ane.power\tANE PWR\t神经引擎功耗\t180
    power.total\tPWR\t计算功耗\t6.45
    temp.cpu\tSEN\tCPU 温度\t48.2
    temp.gpu\tGPU °C\tGPU 温度\t45.6
    temp.soc\tSOC °C\tSoC 温度\t44
    temp.ane\tANE °C\t神经引擎温度\t41.5
    mem.pct\tMEM\t内存使用率\t62
    mem.used\tUSED\t已用内存\t10.6e9
    mem.app\tAPP\t应用内存\t6.4e9
    mem.physicalUsed\tPHYS\t已用物理内存\t11.2e9
    mem.wired\tWIRED\t固定内存\t2.4e9
    mem.compressed\tCOMP\t压缩内存\t1.8e9
    mem.total\tMEM MAX\t总内存\t16e9
    mem.pressure\tPRESS\t内存压力\t1
    swap.used\tSWAP\t已用交换空间\t420e6
    swap.total\tSWAP MAX\t交换空间总量\t2e9
    net.up\tUP\t↑ 上行网速\t148000
    net.down\tDOWN\t↓ 下行网速\t2450000
    net.sessionDown\tΣ↓\t本次累计下行\t1.42e9
    net.sessionUp\tΣ↑\t本次累计上行\t268e6
    fan.rpm\tFAN\t风扇转速\t1850
    fan.min\tFAN MIN\t最低风扇转速\t1200
    fan.max\tFAN MAX\t最高风扇转速\t5800
    fan.target\tFAN SET\t目标风扇转速\t2000
    disk.free\tFREE\t可用磁盘空间\t186.4e9
    disk.physicalFree\tRAW\t直接剩余空间\t142e9
    disk.purgeable\tPURGE\t可释放空间\t44.4e9
    disk.total\tDISK\t磁盘总容量\t494.4e9
    disk.io\tI/O\t磁盘读写速率\t12.5e6
    disk.read\tREAD\t磁盘读取速率\t8.2e6
    disk.write\tWRITE\t磁盘写入速率\t4.3e6
    battery.pct\tBAT\t电池电量\t84
    battery.watt\tBAT PWR\t电池功率\t-7.2
    battery.inputPower\tIN PWR\t输入功率\t32.5
    battery.inputVoltage\tIN V\t输入电压\t20.0
    battery.inputCurrent\tIN A\t输入电流\t1.62
    battery.systemLoad\tSYS W\t整机功耗\t8.4
    battery.adapter\tAC W\t充电器功率\t65
    battery.health\tHEALTH\t电池健康度\t91.5
    battery.cycles\tCYCLES\t循环次数\t142
    battery.temp\tBAT °C\t电池温度\t30.2
    battery.time\tBAT TM\t预计时间\t245
    battery.maxCap\tMAX CAP\t当前最大容量\t4010
    battery.designCap\tDESIGN\t设计容量\t4382
    battery.state\tBAT ST\t供电状态\t0
    """

    static let labels: [String: (caption: String, name: String)] = {
        var lbls: [String: (caption: String, name: String)] = [:]
        lbls.reserveCapacity(64)
        for line in rawCatalog.split(separator: "\n") {
            let cols = line.split(separator: "\t")
            guard cols.count >= 3 else { continue }
            lbls[String(cols[0])] = (String(cols[1]), String(cols[2]))
        }
        return lbls
    }()

    // Parsed lazily once via Swift dispatch_once when Settings preview needs synthetic values.
    static let previewSamples: [String: Double] = {
        var smps: [String: Double] = [:]
        smps.reserveCapacity(64)
        for line in rawCatalog.split(separator: "\n") {
            let cols = line.split(separator: "\t")
            guard cols.count == 4, let v = Double(cols[3]) else { continue }
            smps[String(cols[0])] = v
        }
        return smps
    }()
    static func label(_ key: String) -> (caption: String, name: String) {
        if let label = labels[key] { return (label.caption, L10n.string(label.name)) }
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
        case "power.total", "battery.watt", "battery.inputPower", "battery.systemLoad": return ["W", "mW"]
        case "battery.inputCurrent": return ["A", "mA"]
        case "cpu.freq", "cpu.freq.e", "cpu.freq.p", "cpu.freq.s", "gpu.freq": return ["MHz", "GHz"]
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
            var divisor = 1000.0
            var index = 0
            let magnitude = abs(rateScaleValue ?? value)
            while magnitude >= 999.5 * divisor, index < 5 {
                divisor *= 1000
                index += 1
            }
            number /= divisor
            switch index {
            case 0: unit = "K/s"
            case 1: unit = "M/s"
            case 2: unit = "G/s"
            case 3: unit = "T/s"
            case 4: unit = "P/s"
            default: unit = "E/s"
            }
            digits = abs(value) < 99.95 * divisor ? 1 : 0
        case "power.total", "battery.watt", "battery.inputPower", "battery.systemLoad", "cpu.power", "gpu.power", "ane.power":
            let native = (key == "power.total" || key == "battery.watt" || key == "battery.inputPower" || key == "battery.systemLoad") ? "W" : "mW"
            unit = displayUnit ?? native
            if native != unit { number *= unit == "W" ? 0.001 : 1000 }
            digits = unit == "W" ? 2 : 0
        case "battery.inputVoltage":
            unit = "V"; digits = 2
        case "battery.inputCurrent":
            unit = displayUnit ?? "A"
            if unit == "mA" { number *= 1000; digits = 0 }
            else { digits = 2 }
        case "battery.adapter": unit = "W"; digits = 0
        case "battery.maxCap", "battery.designCap": unit = "mAh"; digits = 0
        case "cpu.load1", "cpu.load5", "cpu.load15": unit = ""; digits = 2
        case "mem.pct", "battery.pct", "cpu.usage", "cpu.usage.s", "cpu.usage.p", "cpu.usage.e", "cpu.user", "cpu.system", "gpu.usage": unit = "%"
        case let id where id.hasPrefix("cpu.core."): unit = "%"
        case let id where id.hasPrefix("temp."): unit = "°C"; digits = wholeDegrees ? 0 : 1
        case let id where id.hasPrefix("cpu.freq") || id == "gpu.freq":
            unit = displayUnit ?? "MHz"
            if unit == "GHz" { number /= 1000; digits = 2 }
        case let id where id.hasPrefix("fan."): unit = "RPM"
        default:
            let rate = key == "disk.io" || key == "disk.read" || key == "disk.write"
            var i = 0
            while abs(number) >= 1000, i < 4 { number /= 1000; i += 1 }
            switch (i, rate) {
            case (0, false): unit = "B"
            case (1, false): unit = "KB"
            case (2, false): unit = "MB"
            case (3, false): unit = "GB"
            case (_, false): unit = "TB"
            case (0, true): unit = "B/s"
            case (1, true): unit = "KB/s"
            case (2, true): unit = "MB/s"
            case (3, true): unit = "GB/s"
            case (_, true): unit = "TB/s"
            }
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
