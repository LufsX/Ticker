import Foundation

/// Owns one IOReport subscription. All methods run on the sampling queue.
final class HardwareProvider {
    private let report = ticker_report_create()
    private let thermal = ticker_thermal_create()
    private var storage = StoragePowerProvider()
    private var lastThermal = -Double.infinity, lastStorage = -Double.infinity
    private var sensors: [String: Double] = [:], disks: [String: Double] = [:]

    deinit {
        ticker_report_destroy(report)
        ticker_thermal_destroy(thermal)
    }
    func reset() {
        ticker_report_reset(report)
        lastThermal = -.infinity
        lastStorage = -.infinity
        storage.resetDelta()
    }
    func sample(into values: inout [String: Double], at now: Double, cadence: Double = 1) {
        var r = (Double.nan, Double.nan, Double.nan, Double.nan, Double.nan, Double.nan, Double.nan)
        withUnsafeMutablePointer(to: &r) {
            $0.withMemoryRebound(to: Double.self, capacity: 7) { ticker_report_read(report, $0) }
        }
        if r.0.isFinite { values["cpu.power"] = r.0 }
        if r.1.isFinite { values["gpu.power"] = r.1 }
        if r.2.isFinite { values["ane.power"] = r.2 }
        if r.3.isFinite { values["cpu.freq.e"] = r.3 }
        if r.4.isFinite { values["cpu.freq.p"] = r.4 }
        if r.5.isFinite { values["gpu.usage"] = r.5 }
        if r.6.isFinite { values["gpu.freq"] = r.6 }
        // The short menu metric selects the performance cluster, falling back to efficiency.
        values["cpu.freq"] = values["cpu.freq.p"] ?? values["cpu.freq.e"]
        if r.0.isFinite, r.1.isFinite { values["power.total"] = (r.0 + r.1 + (r.2.isFinite ? r.2 : 0)) / 1000 }
        if now - lastThermal >= 2 * max(1, cadence) - 0.1 {
            lastThermal = now
            var t = (Double.nan, Double.nan, Double.nan, Double.nan, Double.nan, Double.nan, Double.nan, Double.nan)
            let fanCount = withUnsafeMutablePointer(to: &t) {
                $0.withMemoryRebound(to: Double.self, capacity: 8) { ticker_thermal_read(thermal, $0) }
            }
            sensors.removeAll(keepingCapacity: true)
            if t.0.isFinite { sensors["temp.cpu"] = t.0 }
            if t.1.isFinite { sensors["temp.gpu"] = t.1 }
            if t.2.isFinite { sensors["temp.soc"] = t.2 }
            if t.3.isFinite { sensors["temp.ane"] = t.3 }
            if fanCount > 0 {
                if t.4.isFinite { sensors["fan.rpm"] = t.4 }
                if t.5.isFinite { sensors["fan.min"] = t.5 }
                if t.6.isFinite { sensors["fan.max"] = t.6 }
                if t.7.isFinite { sensors["fan.target"] = t.7 }
            }
        }
        if now - lastStorage >= 5 * max(1, cadence) - 0.1 {
            lastStorage = now
            storage.sample(into: &disks)
        }
        for (k, v) in sensors { values[k] = v }
        for (k, v) in disks { values[k] = v }
    }
}
