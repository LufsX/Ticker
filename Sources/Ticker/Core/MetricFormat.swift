import Foundation

enum MetricFormat {
    private static let rawCatalog: StaticString = """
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
    cpu.busyMHz\tCPU M\tCPU M\t580
    cpu.busyMHz.e\tE-M\t能效核 M\t304
    cpu.busyMHz.p\tP-M\t性能核 M\t795
    cpu.busyMHz.s\tS-M\t超级核 M\t1344
    cpu.mPct\tCPU M%\tCPU 综合占用率\t14
    cpu.mPct.e\tE-M%\t能效核综合占用率\t13
    cpu.mPct.p\tP-M%\t性能核综合占用率\t19
    cpu.mPct.s\tS-M%\t超级核综合占用率\t29
    cpu.power\tCPU PWR\tCPU 功耗\t3850
    gpu.usage\tGPU\tGPU 使用率\t18
    gpu.renderer\tGPU RND\tGPU 渲染占用\t16
    gpu.tiler\tGPU TIL\tGPU 分块占用\t12
    gpu.freq\tGPU FQ\tGPU 频率\t528
    gpu.busyMHz\tGPU M\tGPU M\t95
    gpu.mPct\tGPU M%\tGPU 综合占用率\t6
    gpu.power\tGPU PWR\tGPU 功耗\t1420
    gpu.mem.inUse\tVRAM\tGPU 显存\t1.8e9
    gpu.mem.alloc\tVRAM AL\tGPU 分配显存\t2.4e9
    ane.power\tANE PWR\t神经引擎功耗\t180
    dram.power\tDRAM\t内存功耗\t850
    power.total\tPWR\t计算功耗\t6.45
    temp.cpu\tSEN\tCPU 温度\t48.2
    temp.gpu\tGPU °C\tGPU 温度\t45.6
    temp.soc\tSOC °C\tSoC 温度\t44
    temp.ane\tANE °C\t神经引擎温度\t41.5
    thermal.state\tTHERM\t热节流状态\t0
    mem.pct\tMEM\t内存使用率\t62
    mem.used\tUSED\t已用内存\t10.6e9
    mem.app\tAPP\t应用内存\t6.4e9
    mem.physicalUsed\tPHYS\t已用物理内存\t11.2e9
    mem.wired\tWIRED\t固定内存\t2.4e9
    mem.compressed\tCOMP\t压缩内存\t1.8e9
    mem.total\tMEM MAX\t总内存\t16e9
    mem.pressure\tPRESS\t内存压力\t1
    mem.pressurePct\tPRESS\t内存压力值\t18
    mem.bw\tMEM BW\t内存带宽（估算）\t24.5
    swap.used\tSWAP\t已用交换空间\t420e6
    swap.total\tSWAP MAX\t交换空间总量\t2e9
    net.up\tUP\t↑ 上传速率\t148000
    net.down\tDOWN\t↓ 下载速率\t2450000
    net.sessionDown\tΣ↓\t本次下载\t1.42e9
    net.sessionUp\tΣ↑\t本次上传\t268e6
    wifi.rssi\tWIFI\tWi-Fi 信号\t-58
    wifi.noise\tNOISE\tWi-Fi 底噪\t-96
    wifi.snr\tSNR\tWi-Fi 信噪比\t38
    wifi.rate\tLINK\tWi-Fi 速率\t864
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
    disk.smart.health\tSSD\tSSD 健康度\t99
    disk.smart.wear\tWEAR\tSSD 损耗\t1
    disk.smart.temp\tSSD °C\tSSD 温度\t34
    disk.smart.tbw\tTBW\tSSD 累计写入\t1.84e12
    battery.pct\tBAT\t电池电量\t84
    battery.watt\tBAT PWR\t电池功率\t-7.2
    battery.voltage\tBAT V\t电池电压\t12.48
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
        lbls.reserveCapacity(72)
        for line in rawCatalog.description.split(separator: "\n") {
            let cols = line.split(separator: "\t")
            guard cols.count >= 3 else { continue }
            lbls[String(cols[0])] = (String(cols[1]), String(cols[2]))
        }
        return lbls
    }()

    // Parsed lazily once via Swift dispatch_once when Settings preview needs synthetic values.
    static let previewSamples: [String: Double] = {
        var smps: [String: Double] = [:]
        smps.reserveCapacity(72)
        for line in rawCatalog.description.split(separator: "\n") {
            let cols = line.split(separator: "\t")
            guard cols.count == 4, let v = Double(cols[3]) else { continue }
            smps[String(cols[0])] = v
        }
        for (idx, slot) in FanMetricKeys.slots.enumerated() {
            smps[slot.rpm] = 1850 + Double(idx) * 120
            smps[slot.target] = 2000 + Double(idx) * 100
        }
        return smps
    }()
    static func label(_ key: String) -> (caption: String, name: String) {
        if let label = labels[key] { return (label.caption, L10n.string(label.name)) }
        if key.hasPrefix("cpu.core.") {
            let id = key.dropFirst("cpu.core.".count)
            return ("C" + id, L10n.coreName(id))
        }
        if let fan = FanMetricKeys.parsePerFanKey(key) {
            let n = fan.index + 1
            return fan.isTarget
                ? ("F\(n) SET", L("风扇 %d 目标转速", n))
                : ("FAN\(n)", L("风扇 %d 转速", n))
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
        case "cpu.power", "gpu.power", "ane.power", "dram.power",
             "power.total", "battery.watt", "battery.inputPower", "battery.systemLoad":
            return ["W", "mW"]
        case "battery.inputCurrent": return ["A", "mA"]
        case _ where formatKind(for: key) == .freq: return ["MHz", "GHz"]
        default: return []
        }
    }

    /// Scans `rawCatalog` UTF-8 bytes directly so config validation at cold launch
    /// does not materialize the full `labels` dictionary (~192 Strings).
    static func hasCatalogKey(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        var key = key
        return key.withUTF8 { target in
            rawCatalog.withUTF8Buffer { buf in
                var lineStart = 0
                while lineStart < buf.count {
                    var tab = lineStart
                    while tab < buf.count && buf[tab] != 0x09 { tab += 1 }
                    if tab - lineStart == target.count,
                       memcmp(buf.baseAddress! + lineStart, target.baseAddress!, target.count) == 0 {
                        return true
                    }
                    while tab < buf.count && buf[tab] != 0x0A { tab += 1 }
                    lineStart = tab + 1
                }
                return false
            }
        }
    }

    enum FormatKind: UInt8 {
        case memPressure, thermalState, batteryState, batteryTime, batteryCycles, batteryHealth, batteryTemp
        case netRate, powerW, powerMW, voltage, current, adapterW, mAh, load, percent, temp, freq, loadM, fan
        case bytes, byteRate, dBm, dB, mbps, gbps
    }

    static func formatKind(for key: String) -> FormatKind {
        switch key {
        case "mem.pressure": return .memPressure
        case "mem.bw": return .gbps
        case "thermal.state": return .thermalState
        case "battery.state": return .batteryState
        case "battery.time": return .batteryTime
        case "battery.cycles": return .batteryCycles
        case "battery.health": return .batteryHealth
        case "battery.temp": return .batteryTemp
        case "net.up", "net.down": return .netRate
        case "wifi.rssi", "wifi.noise": return .dBm
        case "wifi.snr": return .dB
        case "wifi.rate": return .mbps
        case "power.total", "battery.watt", "battery.inputPower", "battery.systemLoad": return .powerW
        case "cpu.power", "gpu.power", "ane.power", "dram.power": return .powerMW
        case "battery.inputVoltage", "battery.voltage": return .voltage
        case "battery.inputCurrent": return .current
        case "battery.adapter": return .adapterW
        case "battery.maxCap", "battery.designCap": return .mAh
        case "cpu.load1", "cpu.load5", "cpu.load15": return .load
        case "mem.pct", "mem.pressurePct", "battery.pct", "disk.smart.health", "disk.smart.wear",
             "cpu.usage", "cpu.usage.s", "cpu.usage.p", "cpu.usage.e", "cpu.user", "cpu.system", "gpu.usage", "gpu.renderer", "gpu.tiler": return .percent
        case "cpu.mPct", "cpu.mPct.s", "cpu.mPct.p", "cpu.mPct.e", "gpu.mPct": return .percent
        case "cpu.maxMHz.e", "cpu.maxMHz.p", "cpu.maxMHz.s", "gpu.maxMHz": return .freq
        case "disk.io", "disk.read", "disk.write": return .byteRate
        case "disk.smart.temp": return .temp
        case let id where id.hasPrefix("cpu.core."): return .percent
        case let id where id.hasPrefix("temp."): return .temp
        case let id where id.hasPrefix("cpu.freq") || id == "gpu.freq": return .freq
        // Preserve the original keys so saved configurations and history still match.
        case let id where id.hasPrefix("cpu.busyMHz") || id == "gpu.busyMHz": return .loadM
        case let id where id.hasPrefix("fan."): return .fan
        default: return .bytes
        }
    }

    static func parts(_ key: String, _ value: Double, wholeDegrees: Bool = false,
                      displayUnit: String? = nil, scaleValue: Double? = nil) -> (String, String) {
        parts(kind: formatKind(for: key), value, wholeDegrees: wholeDegrees, displayUnit: displayUnit, scaleValue: scaleValue)
    }

    static func parts(kind: FormatKind, _ value: Double, wholeDegrees: Bool = false,
                      displayUnit: String? = nil, scaleValue: Double? = nil) -> (String, String) {
        var number = value, unit = "", digits = 0
        switch kind {
        case .memPressure:
            let lang = L10n.resolved
            guard value.isFinite, value > 0 else {
                return (lang == .en ? "Unknown" : "未知", "")
            }
            if value < 1.5 { return (lang == .en ? "Normal" : "正常", "") }
            if value < 3.0 { return (lang == .en ? "Warning" : "警告", "") }
            return (lang == .en ? "Critical" : (lang == .zhHant ? "嚴重" : "严重"), "")
        case .thermalState:
            let lang = L10n.resolved
            guard value.isFinite, value >= 0 else {
                return (lang == .en ? "Unknown" : "未知", "")
            }
            switch Int(value.rounded()) {
            case 0: return (lang == .en ? "Nominal" : "正常", "")
            case 1: return (lang == .en ? "Fair" : (lang == .zhHant ? "輕度" : "轻度"), "")
            case 2: return (lang == .en ? "Serious" : (lang == .zhHant ? "嚴重" : "严重"), "")
            default: return (lang == .en ? "Critical" : (lang == .zhHant ? "臨界" : "临界"), "")
            }
        case .batteryState:
            let lang = L10n.resolved
            switch value.rounded() {
            case 0: return (lang == .en ? "Battery" : (lang == .zhHant ? "使用電池" : "使用电池"), "")
            case 1: return (lang == .en ? "Charging" : (lang == .zhHant ? "充電中" : "充电中"), "")
            case 2: return (lang == .en ? "AC Power" : (lang == .zhHant ? "電源供電" : "电源供电"), "")
            default: return (String(value), "")
            }
        case .batteryTime:
            if let seconds = Int(exactly: (value * 60).rounded()) {
                return (L10n.duration(seconds), "")
            }
            let lang = L10n.resolved
            return (String(value), lang == .en ? "min" : (lang == .zhHant ? "分鐘" : "分钟"))
        case .batteryCycles:
            unit = L10n.resolved == .en ? "cycles" : "次"
        case .batteryHealth:
            unit = "%"; digits = 1
        case .batteryTemp, .temp:
            unit = "°C"; digits = wholeDegrees ? 0 : 1
        case .netRate:
            var divisor = 1000.0
            var index = 0
            let magnitude = abs(scaleValue ?? value)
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
        case .powerW, .powerMW:
            if displayUnit == "mW" {
                return (decimal(kind == .powerW ? value * 1000 : value, digits: 0), "mW")
            }
            let divisor = kind == .powerMW ? 1000.0 : 1.0
            return wattParts(value / divisor, scaleValue: (scaleValue ?? value) / divisor)
        case .voltage:
            unit = "V"; digits = 2
        case .current:
            unit = displayUnit ?? "A"
            if unit == "mA" { number *= 1000; digits = 0 }
            else { digits = 2 }
        case .adapterW: return wattParts(value, scaleValue: scaleValue, wholeWatts: true)
        case .mAh: unit = "mAh"; digits = 0
        case .load: unit = ""; digits = 2
        case .percent: unit = "%"
        case .loadM: unit = "M"
        case .freq:
            unit = displayUnit ?? "MHz"
            if unit == "GHz" { number /= 1000; digits = 2 }
        case .fan: unit = "RPM"
        case .dBm: unit = "dBm"; digits = 0
        case .dB: unit = "dB"; digits = 0
        case .mbps: unit = "Mbps"; digits = 0
        case .gbps: unit = "GB/s"; digits = abs(value) < 10 ? 1 : 0
        case .bytes, .byteRate:
            let rate = kind == .byteRate
            var i = 0
            while abs(number) >= (i == 0 ? 1000 : 999.95), i < 4 { number /= 1000; i += 1 }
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
        return (decimal(number, digits: digits), unit)
    }

    private static let wattUnits = ["W", "kW", "MW", "GW", "TW", "PW", "EW", "ZW", "YW", "RW", "QW"]

    // Promote the unit before rounding would add a fourth digit. Only the label is scaled.
    static func wattParts(_ watts: Double, scaleValue: Double? = nil, wholeWatts: Bool = false) -> (String, String) {
        guard watts.isFinite else { return ("—", "W") }
        var value = watts
        var peak = max(abs(watts), abs(scaleValue ?? watts))
        var index = 0
        while peak.isFinite && peak >= 999.5 {
            value /= 1000
            peak /= 1000
            index += 1
        }
        let unit = index == 0 ? "W" : (index < wattUnits.count ? wattUnits[index] : "e\(index * 3)W")
        let digits = wholeWatts && index == 0 ? 0 : abs(value) < 9.995 ? 2 : abs(value) < 99.95 ? 1 : 0
        return (decimal(value, digits: digits), unit)
    }

    static func compactWatts(_ watts: Double) -> String {
        let (number, unit) = wattParts(watts)
        return number + unit
    }

    static func decimal(_ number: Double, digits: Int) -> String {
        let factor = digits == 0 ? 1 : digits == 1 ? 10 : 100
        let magnitude = (abs(number) * Double(factor)).rounded()
        guard magnitude < Double(Int.max) else { return String(number) }
        let scaled = Int(magnitude), remainder = scaled % factor
        var text = (number < 0 && scaled != 0 ? "−" : "") + String(scaled / factor)
        if digits > 0 {
            text += (digits == 2 && remainder < 10 ? ".0" : ".") + String(remainder)
        }
        return text
    }
    static func display(_ key: String, _ value: Double) -> String {
        let (text, unit) = parts(key, value)
        return unit.isEmpty || unit.hasSuffix("W") ? text + unit : text + " " + unit
    }
}
