import AppKit
import Foundation

enum SystemBrief {
    private static let machineHeader: String = {
        let p = ChipProfile.current
        let specs = [p.totalCores > 0 ? "\(p.totalCores)C" : nil, p.memoryGB > 0 ? "\(p.memoryGB) GB" : nil].compactMap { $0 }
        let chipText = specs.isEmpty ? p.brand : "\(p.brand) (\(specs.joined(separator: " / ")))"
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let osText = v.patchVersion > 0 ? "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" : "macOS \(v.majorVersion).\(v.minorVersion)"
        return "Ticker · \(chipText) · \(osText)"
    }()

    @inline(never)
    private static func val(_ values: [String: Double], _ key: String, min: Double = -.infinity) -> Double? {
        guard let v = values[key], v.isFinite, v > min else { return nil }
        return v
    }

    @inline(never)
    private static func disp(_ values: [String: Double], _ key: String, _ prefix: String = "", min: Double = -.infinity) -> String? {
        guard let v = val(values, key, min: min) else { return nil }
        let s = MetricFormat.display(key, v)
        return prefix.isEmpty ? s : prefix + " " + s
    }

    @inline(never)
    private static func fmtUnit(_ kind: MetricFormat.FormatKind, _ v: Double, _ hi: String, _ lo: String) -> String {
        let (n, u) = MetricFormat.parts(kind: kind, v, displayUnit: abs(v) >= 1000 ? hi : lo)
        return n + " " + u
    }

    @inline(never)
    private static func pair(_ values: [String: Double], _ k1: String, _ k2: String, _ prefix: String = "", min1: Double = -.infinity, gt1: Bool = false) -> String? {
        guard let v1 = val(values, k1, min: min1) else { return nil }
        let head = prefix.isEmpty ? MetricFormat.display(k1, v1) : prefix + " " + MetricFormat.display(k1, v1)
        guard let v2 = val(values, k2, min: gt1 ? v1 : 0) else { return head }
        return head + " / " + MetricFormat.display(k2, v2)
    }

    @inline(never)
    private static func usage(_ values: [String: Double], _ k: String, _ kA: String, _ kB: String, _ pA: String = "", _ pB: String = "") -> String? {
        guard let base = disp(values, k) else { return nil }
        guard let a = disp(values, kA), let b = disp(values, kB) else { return base }
        return base + " (" + pA + a + " / " + pB + b + ")"
    }

    @inline(never)
    private static func line(_ lines: inout [String], _ title: String, _ items: [String?]) {
        let kept = items.compactMap { $0 }
        if !kept.isEmpty { lines.append(title + ": " + kept.joined(separator: " · ")) }
    }

    @inline(never)
    static func format(values: [String: Double], topProcesses: [ProcessDisplayItem] = [], devPorts: [PortRow] = []) -> String {
        var lines = [machineHeader]
        lines.reserveCapacity(11)

        line(&lines, "CPU", [
            usage(values, "cpu.usage", "cpu.user", "cpu.system"),
            val(values, "cpu.freq", min: 0).map { fmtUnit(.freq, $0, "GHz", "MHz") },
            disp(values, "cpu.load1").map { "Load " + [$0, disp(values, "cpu.load5"), disp(values, "cpu.load15")].compactMap { $0 }.joined(separator: " / ") },
        ])
        line(&lines, "GPU", [
            usage(values, "gpu.usage", "gpu.renderer", "gpu.tiler", "R ", "T "),
            val(values, "gpu.freq", min: 0).map { fmtUnit(.freq, $0, "GHz", "MHz") },
            pair(values, "gpu.mem.inUse", "gpu.mem.alloc", "VRAM", min1: 0, gt1: true),
        ])
        let memMain = pair(values, "mem.used", "mem.total").map { m in disp(values, "mem.pct").map { "\(m) (\($0))" } ?? m } ?? disp(values, "mem.pct")
        line(&lines, L("内存"), [memMain, pair(values, "swap.used", "swap.total", "Swap", min1: 0), disp(values, "mem.pressure", L("内存压力"), min: 0)])
        let fanSummary: String? = {
            let count = Int((values["fan.count"] ?? 1).rounded())
            if count > 1 {
                let rpms = (0..<min(count, FanMetricKeys.maxFans)).compactMap { idx in
                    values[FanMetricKeys.slots[idx].rpm].map { "\(Int($0.rounded()))" }
                }
                if rpms.count > 1 { return "\(L("风扇")) \(rpms.joined(separator: " / ")) RPM" }
            }
            return disp(values, "fan.rpm", L("风扇"))
        }()
        line(&lines, L("温度"), [
            disp(values, "temp.cpu", "CPU"), disp(values, "temp.gpu", "GPU"), disp(values, "temp.soc", "SoC"),
            disp(values, "thermal.state", L("热节流")), fanSummary,
        ])

        let pwr: (String, String, Double) -> String? = { k, l, m in disp(values, k, l, min: m) }
        let sysLoad = disp(values, "battery.systemLoad", L("整机功耗"), min: 0)
        if let total = disp(values, "power.total", L("计算功耗")) {
            let bd = [pwr("cpu.power", "CPU", -.infinity), pwr("gpu.power", "GPU", -.infinity), pwr("ane.power", "ANE", 0), pwr("dram.power", "DRAM", 0)].compactMap { $0 }
            line(&lines, L("功耗"), [sysLoad, bd.isEmpty ? total : "\(total) (\(bd.joined(separator: " / ")))"])
        } else {
            line(&lines, L("功耗"), [sysLoad, pwr("cpu.power", "CPU", -.infinity), pwr("gpu.power", "GPU", -.infinity), pwr("dram.power", "DRAM", 0)])
        }

        if let pct = disp(values, "battery.pct") {
            let reasonLabel = BatteryChargeReason(rawValue: Int((values["battery.chargeReason"] ?? 0).rounded()))?.shortLabel
            line(&lines, L("电池"), [
                pct, reasonLabel ?? disp(values, "battery.state"),
                val(values, "battery.watt").flatMap { abs($0) >= 0.05 ? MetricFormat.display("battery.watt", $0) : nil },
                disp(values, "battery.voltage", min: 0),
                disp(values, "battery.time", min: 0), disp(values, "battery.health", L("健康度"), min: 0), disp(values, "battery.cycles", min: 0),
                TimelineTracker.shared.latestSleepDrain?.summaryText,
            ])
        }
        let wifiSummary: String? = {
            if let rate = val(values, "wifi.rate", min: 0), let rssi = val(values, "wifi.rssi") {
                return "Wi-Fi \(Int(rate.rounded())) Mbps (\(Int(rssi.rounded())) dBm)"
            }
            return nil
        }()
        line(&lines, L("网络"), [disp(values, "net.down", "↓"), disp(values, "net.up", "↑"), wifiSummary])
        let smartSummary: String? = {
            guard let h = val(values, "disk.smart.health", min: -1) else { return nil }
            var s = values["disk.smart.warning"] == 1 ? L("SSD 存在 SMART 警告") : L("SSD 健康 %d%%", Int(h.rounded()))
            if let tbw = val(values, "disk.smart.tbw", min: 0) { s += " · TBW \(MetricFormat.display("disk.smart.tbw", tbw))" }
            if let t = val(values, "disk.smart.temp", min: 0) { s += " · \(Int(t.rounded()))°C" }
            return s
        }()
        line(&lines, L("磁盘"), [pair(values, "disk.free", "disk.total", L("可用")), disp(values, "disk.io", "I/O", min: 0), smartSummary])

        if !topProcesses.isEmpty {
            line(&lines, L("高占用进程"), topProcesses.prefix(3).map { item in
                let label = item.memberCount > 1 ? "\(item.name) ×\(item.memberCount)" : item.name
                let t = Int((item.cpuPercent * 10).rounded())
                let cpu = t >= 1000 ? "\(t / 10)%" : "\(t / 10).\(abs(t % 10))%"
                return "\(label) (\(cpu) CPU, \(MetricFormat.display("mem.used", Double(item.memoryBytes))))"
            })
        }
        if !devPorts.isEmpty {
            var seen = Set<String>(), items: [String] = [], overflow = 0
            for r in devPorts where seen.insert("\(r.transport):\(r.localPort):\(r.pid)").inserted {
                if items.count < 8 { items.append(":\(r.localPort) (\(r.name), PID \(r.pid))") } else { overflow += 1 }
            }
            if !items.isEmpty {
                lines.append(L("开发端口") + ": " + items.joined(separator: " · ") + (overflow > 0 ? " (+\(overflow))" : ""))
            }
        }
        return lines.joined(separator: "\n")
    }

    @MainActor
    @discardableResult
    static func copyToPasteboard(values: [String: Double], topProcesses: [ProcessDisplayItem] = [], devPorts: [PortRow] = []) -> String {
        let text = format(values: values, topProcesses: topProcesses, devPorts: devPorts)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        return text
    }
}
