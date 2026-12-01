import Foundation
import TickerHardware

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
        storage = StoragePowerProvider()
    }
    func sample(at now: Double, cadence: Double = 1) -> [String: Double] {
        let r = ticker_report_read(report)
        var values = ["cpu.power": r.cpuMW, "gpu.power": r.gpuMW, "ane.power": r.aneMW,
                      "cpu.freq.e": r.eMHz, "cpu.freq.p": r.pMHz, "gpu.usage": r.gpuPercent].filter { $0.value.isFinite }
        // The short menu metric selects the performance cluster, falling back to efficiency.
        values["cpu.freq"] = values["cpu.freq.p"] ?? values["cpu.freq.e"]
        if r.cpuMW.isFinite, r.gpuMW.isFinite { values["power.total"] = (r.cpuMW + r.gpuMW + (r.aneMW.isFinite ? r.aneMW : 0)) / 1000 }
        if now - lastThermal >= 2 * max(1, cadence) - 0.1 {
            lastThermal = now
            let t = ticker_thermal_read(thermal)
            sensors = ["temp.cpu": t.cpuC, "temp.gpu": t.gpuC, "temp.soc": t.socC, "temp.ane": t.aneC].filter { $0.value.isFinite }
            if t.fanCount > 0 {
                for (key, speed) in [("fan.rpm", t.fanRPM), ("fan.min", t.fanMin), ("fan.max", t.fanMax), ("fan.target", t.fanTarget)] where speed.isFinite { sensors[key] = speed }
            }
        }
        if now - lastStorage >= 5 * max(1, cadence) - 0.1 {
            lastStorage = now
            disks = storage.sample()
        }
        values.merge(sensors) { _, new in new }
        values.merge(disks) { _, new in new }
        return values
    }
}
