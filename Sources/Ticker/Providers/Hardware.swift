import Foundation

/// Owns one IOReport subscription. All methods run on the sampling queue.
final class HardwareProvider {
    private static let powerFlagCore: UInt32 = 1 << 0
    private static let powerFlagInput: UInt32 = 1 << 1
    private static let powerFlagTemp: UInt32 = 1 << 2

    private let report = ticker_report_create()
    private let thermal = ticker_thermal_create()
    private var storage = StoragePowerProvider()
    private var lastThermal = -Double.infinity, lastStorage = -Double.infinity, lastPower = -Double.infinity
    private var sensors: [String: Double] = [:], disks: [String: Double] = [:]
    private static let emptyPower = (Double.nan, Double.nan, Double.nan, Double.nan, Double.nan, Double.nan)
    private var power = emptyPower
    private var smcMask: UInt8 = 0

    deinit {
        ticker_report_destroy(report)
        ticker_thermal_destroy(thermal)
    }
    func reset() {
        ticker_report_reset(report)
        lastThermal = -.infinity
        lastStorage = -.infinity
        lastPower = -.infinity
        storage.resetDelta()
    }
    func invalidateStorage() {
        lastStorage = -.infinity
        lastPower = -.infinity
        storage.invalidateAdapterCache()
    }
    func sample(
        into values: inout [String: Double],
        at now: Double,
        cadence: Double = 1,
        fastPower: Bool = true,
        fastThermal: Bool = true,
        fastBatteryTemp: Bool = false
    ) {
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
        let thermalInterval = (fastThermal ? 2.0 : 4.0) * max(1, cadence)
        let thermalDue = now - lastThermal >= thermalInterval - 0.1
        if thermalDue {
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
        let storageDue = now - lastStorage >= 5 * max(1, cadence) - 0.1
        if storageDue {
            lastStorage = now
            storage.sample(into: &disks, smcMask: smcMask)
        }
        for (k, v) in sensors { values[k] = v }
        for (k, v) in disks { values[k] = v }
        // AppleSmartBattery's IORegistry telemetry updates only ~every 30s; overlay live
        // AppleSMC readings with a minimal key mask (3 keys on battery, +3 on AC, temp on demand/slow cadence).
        if storage.hasBattery {
            let powerDue = fastPower || (now - lastPower >= 3 * max(1, cadence) - 0.1)
            let external = (disks["battery.state"] ?? 0) > 0
            let tempDue = (fastBatteryTemp ? thermalDue : storageDue) || lastPower == -.infinity
            var flags: UInt32 = 0
            if powerDue {
                flags |= Self.powerFlagCore
                if external { flags |= Self.powerFlagInput }
            }
            if tempDue {
                flags |= Self.powerFlagTemp
            }
            if flags != 0 {
                var p = Self.emptyPower
                _ = withUnsafeMutablePointer(to: &p) {
                    $0.withMemoryRebound(to: Double.self, capacity: 6) { ticker_power_read(thermal, flags, $0) }
                }
                if powerDue {
                    lastPower = now
                    let temp = power.5
                    power = p
                    power.5 = temp
                }
                if flags & Self.powerFlagTemp != 0 { power.5 = p.5 }
                var mask: UInt8 = 0
                if power.0.isFinite { mask |= StoragePowerProvider.smcLoadBit }
                if power.1.isFinite { mask |= StoragePowerProvider.smcWattBit }
                if external {
                    if power.2.isFinite { mask |= StoragePowerProvider.smcInputPowerBit }
                    if power.3.isFinite, power.3 >= 1 { mask |= StoragePowerProvider.smcInputVoltageBit }
                    if power.4.isFinite { mask |= StoragePowerProvider.smcInputCurrentBit }
                }
                if power.5.isFinite { mask |= StoragePowerProvider.smcTempBit }
                smcMask = mask
            }
            if power.0.isFinite { values["battery.systemLoad"] = power.0 }
            if power.1.isFinite { values["battery.watt"] = power.1 }
            if external {
                if power.2.isFinite { values["battery.inputPower"] = power.2 }
                if power.3.isFinite, power.3 >= 1 { values["battery.inputVoltage"] = power.3 }
                if power.4.isFinite { values["battery.inputCurrent"] = power.4 }
            }
            if power.5.isFinite { values["battery.temp"] = power.5 }
        }
    }
}
