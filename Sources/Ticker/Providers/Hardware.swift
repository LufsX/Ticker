import Foundation
import os

/// Caches hardware capabilities detected on the first sample tick (no extra IOKit handles).
enum HardwareCapabilities {
    private struct State {
        var probedFan = false
        var hasFan = true
        var probedBattery = false
        var hasBattery = true
    }

    private static let lock = OSAllocatedUnfairLock(initialState: State())

    static func recordFan(_ present: Bool) {
        lock.withLock {
            $0.probedFan = true
            $0.hasFan = present
        }
    }

    static func recordBattery(_ present: Bool) {
        lock.withLock {
            $0.probedBattery = true
            $0.hasBattery = present
        }
    }

    static var hasFan: Bool { lock.withLock { $0.probedFan ? $0.hasFan : true } }
    static var hasBattery: Bool { lock.withLock { $0.probedBattery ? $0.hasBattery : true } }

    static func supports(_ id: String) -> Bool {
        switch id {
        case "fan": return hasFan
        case "battery": return hasBattery
        default: return true
        }
    }
}

/// Owns one IOReport subscription. All methods run on the sampling queue.
final class HardwareProvider {
    static let reportFlagGpuUsage: UInt32 = 1 << 0
    static let reportFlagEnergy: UInt32 = 1 << 1
    static let reportFlagFreq: UInt32 = 1 << 2
    static let reportFlagAll: UInt32 = reportFlagGpuUsage | reportFlagEnergy | reportFlagFreq

    static let thermalMaskCpu: UInt32 = 1 << 0
    static let thermalMaskGpu: UInt32 = 1 << 1
    static let thermalMaskSoc: UInt32 = 1 << 2
    static let thermalMaskAne: UInt32 = 1 << 3
    static let thermalMaskFan: UInt32 = 1 << 4
    static let thermalMaskAll: UInt32 = 0x1F

    private static let powerFlagCore: UInt32 = 1 << 0
    private static let powerFlagInput: UInt32 = 1 << 1
    private static let powerFlagTemp: UInt32 = 1 << 2
    private static let socPowerMaskCpu: UInt32 = 1 << 0
    private static let socPowerMaskDram: UInt32 = 1 << 1

    private let report: UnsafeMutableRawPointer?
    private let peakMHz: (efficiency: Double, performance: Double, superCore: Double, gpu: Double)

    init() {
        let handle = ticker_report_create()
        report = handle
        var peaks = (Double.nan, Double.nan, Double.nan, Double.nan)
        withUnsafeMutablePointer(to: &peaks) {
            $0.withMemoryRebound(to: Double.self, capacity: 4) { ticker_report_peak_mhz(handle, $0) }
        }
        peakMHz = peaks
    }

    private var thermal: UnsafeMutableRawPointer?
    private var storage = StoragePowerProvider()
    private var recordedBatteryCapability = false
    private var lastFastThermal = -Double.infinity, lastSlowThermal = -Double.infinity
    private var lastSlowReport = -Double.infinity, slowReportWarmup = 0
    private var lastStorage = -Double.infinity, lastPower = -Double.infinity
    private static let emptyReport = (
        Double.nan, Double.nan, Double.nan, Double.nan,
        Double.nan, Double.nan, Double.nan, Double.nan,
        Double.nan, Double.nan, Double.nan, Double.nan,
        Double.nan
    )
    private var reportValues = emptyReport
    private static let emptySensors = (Double.nan, Double.nan, Double.nan, Double.nan, Double.nan, Double.nan, Double.nan, Double.nan)
    private var sensors = emptySensors
    private var hasFans = false
    private var disks: [String: Double] = [:]
    private static let emptyPower = (Double.nan, Double.nan, Double.nan, Double.nan, Double.nan, Double.nan)
    private var power = emptyPower
    private var smcMask: UInt8 = 0

    deinit {
        ticker_report_destroy(report)
        ticker_thermal_destroy(thermal)
    }
    private func ensureThermal() -> UnsafeMutableRawPointer? {
        if thermal == nil {
            thermal = ticker_thermal_create()
        }
        return thermal
    }

    func reset() {
        ticker_report_reset(report)
        ticker_thermal_destroy(thermal)
        thermal = nil
        sensors = Self.emptySensors
        hasFans = false
        smcMask = 0
        lastFastThermal = -.infinity
        lastSlowThermal = -.infinity
        lastSlowReport = -.infinity
        slowReportWarmup = 0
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
        reportFastFlags: UInt32 = HardwareProvider.reportFlagAll,
        thermalFastMask: UInt32 = HardwareProvider.thermalMaskAll,
        fastPower: Bool = true,
        fastStorage: Bool = true,
        queryPurgeable: Bool = true,
        fastBatteryTemp: Bool = false
    ) {
        let slowCadence = 10.0 * max(1, cadence)
        let slowReportDue = slowReportWarmup < 2 || (now - lastSlowReport >= slowCadence - 0.1)
        let reportMask = reportFastFlags | (slowReportDue ? Self.reportFlagAll : 0)
        if reportMask != 0 {
            var r = Self.emptyReport
            withUnsafeMutablePointer(to: &r) {
                $0.withMemoryRebound(to: Double.self, capacity: 13) { ticker_report_read_v2(report, reportMask, $0) }
            }
            if (reportMask & Self.reportFlagEnergy) != 0 {
                // Use AppleSMC only for missing readings after the counter baseline is ready.
                let energyWarmed = slowReportWarmup >= 1 || r.0.isFinite || r.1.isFinite || r.2.isFinite || r.8.isFinite
                let socMask: UInt32 = (r.0.isFinite ? 0 : Self.socPowerMaskCpu) | (r.8.isFinite ? 0 : Self.socPowerMaskDram)
                if energyWarmed && socMask != 0 {
                    var soc = (Double.nan, Double.nan, Double.nan)
                    let thermalHandle = ensureThermal()
                    let count = withUnsafeMutablePointer(to: &soc) {
                        $0.withMemoryRebound(to: Double.self, capacity: 3) { ticker_soc_power_read(thermalHandle, socMask, $0) }
                    }
                    if count > 0 {
                        if !r.0.isFinite {
                            if soc.1.isFinite {
                                r.0 = soc.1 * 1000.0
                            } else if soc.0.isFinite {
                                let gpuMW = r.1.isFinite ? r.1 : 0.0
                                r.0 = max(0.0, soc.0 * 1000.0 - gpuMW)
                            }
                        }
                        if !r.8.isFinite, soc.2.isFinite {
                            r.8 = soc.2 * 1000.0
                        }
                    }
                }
                reportValues.0 = r.0; reportValues.1 = r.1; reportValues.2 = r.2; reportValues.8 = r.8
            }
            if (reportMask & Self.reportFlagFreq) != 0 {
                reportValues.3 = r.3; reportValues.4 = r.4; reportValues.6 = r.6; reportValues.7 = r.7
            }
            if (reportMask & Self.reportFlagGpuUsage) != 0 {
                reportValues.5 = r.5; reportValues.9 = r.9; reportValues.10 = r.10; reportValues.11 = r.11; reportValues.12 = r.12
            }
            if slowReportDue {
                lastSlowReport = now
                if slowReportWarmup < 2 { slowReportWarmup += 1 }
            }
        }
        if peakMHz.efficiency.isFinite { values["cpu.maxMHz.e"] = peakMHz.efficiency }
        if peakMHz.performance.isFinite { values["cpu.maxMHz.p"] = peakMHz.performance }
        if peakMHz.superCore.isFinite { values["cpu.maxMHz.s"] = peakMHz.superCore }
        if peakMHz.gpu.isFinite { values["gpu.maxMHz"] = peakMHz.gpu }
        let r = reportValues
        if r.0.isFinite { values["cpu.power"] = r.0 }
        if r.1.isFinite { values["gpu.power"] = r.1 }
        if r.2.isFinite { values["ane.power"] = r.2 }
        if r.3.isFinite { values["cpu.freq.e"] = r.3 }
        if r.4.isFinite { values["cpu.freq.p"] = r.4 }
        if r.5.isFinite { values["gpu.usage"] = r.5 }
        if r.6.isFinite { values["gpu.freq"] = r.6 }
        if r.7.isFinite { values["cpu.freq.s"] = r.7 }
        if r.8.isFinite { values["dram.power"] = r.8 }
        if r.9.isFinite { values["gpu.mem.inUse"] = r.9 }
        if r.10.isFinite { values["gpu.mem.alloc"] = r.10 }
        if r.11.isFinite { values["gpu.renderer"] = r.11 }
        if r.12.isFinite { values["gpu.tiler"] = r.12 }
        // The short menu metric selects the highest available cluster (Super -> Performance -> Efficiency).
        if r.7.isFinite { values["cpu.freq"] = r.7 }
        else if r.4.isFinite { values["cpu.freq"] = r.4 }
        else if r.3.isFinite { values["cpu.freq"] = r.3 }
        if r.0.isFinite, r.1.isFinite { values["power.total"] = (r.0 + r.1 + (r.2.isFinite ? r.2 : 0)) / 1000 }

        let fastThermalDue = thermalFastMask != 0 && (now - lastFastThermal >= 3.0 * max(1, cadence) - 0.1)
        let slowThermalDue = now - lastSlowThermal >= slowCadence - 0.1
        var thermalMask: UInt32 = 0
        if fastThermalDue { thermalMask |= thermalFastMask }
        if slowThermalDue { thermalMask |= Self.thermalMaskAll }
        if thermalMask != 0 {
            // An all-sensor poll also fulfills the fast group's refresh.
            if fastThermalDue || slowThermalDue { lastFastThermal = now }
            if slowThermalDue { lastSlowThermal = now }
            var t = Self.emptySensors
            let thermalHandle = ensureThermal()
            let fanCount = withUnsafeMutablePointer(to: &t) {
                $0.withMemoryRebound(to: Double.self, capacity: 8) { ticker_thermal_read_masked(thermalHandle, thermalMask, $0) }
            }
            if (thermalMask & Self.thermalMaskCpu) != 0 { sensors.0 = t.0 }
            if (thermalMask & Self.thermalMaskGpu) != 0 { sensors.1 = t.1 }
            if (thermalMask & Self.thermalMaskSoc) != 0 { sensors.2 = t.2 }
            if (thermalMask & Self.thermalMaskAne) != 0 { sensors.3 = t.3 }
            if (thermalMask & Self.thermalMaskFan) != 0 {
                sensors.4 = t.4; sensors.5 = t.5; sensors.6 = t.6; sensors.7 = t.7
            }
            hasFans = fanCount > 0
            HardwareCapabilities.recordFan(hasFans)
        }
        let storageInterval = (fastStorage ? 5.0 : 10.0) * max(1, cadence)
        let storageDue = now - lastStorage >= storageInterval - 0.1 || (queryPurgeable && storage.needsPurgeableQuery)
        let hasBattery = storage.ensureServices(at: now)
        if !recordedBatteryCapability {
            recordedBatteryCapability = true
            HardwareCapabilities.recordBattery(hasBattery)
        }
        // AppleSmartBattery's IORegistry telemetry updates only ~every 30s; overlay live
        // AppleSMC readings with a minimal key mask (3 keys on battery, +3 on AC, temp on demand/slow cadence).
        // Run SMC before storage.sample so tick #1 populates smcMask before AppleSmartBattery fallback.
        if hasBattery {
            let powerInterval = fastPower ? max(1.0, cadence) : slowCadence
            let powerDue = now - lastPower >= powerInterval - 0.1
            let isFirstPower = lastPower == -.infinity
            let external = isFirstPower ? true : ((disks["battery.state"] ?? 0) > 0)
            let tempDue = (fastBatteryTemp ? (fastThermalDue || slowThermalDue) : storageDue) || isFirstPower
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
                let thermalHandle = ensureThermal()
                _ = withUnsafeMutablePointer(to: &p) {
                    $0.withMemoryRebound(to: Double.self, capacity: 6) { ticker_power_read(thermalHandle, flags, $0) }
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
        }
        if storageDue {
            lastStorage = now
            storage.sample(into: &disks, at: now, smcMask: smcMask, queryPurgeable: queryPurgeable)
        } else if queryPurgeable {
            storage.syncPurgeableIfReady(into: &disks)
        }
        if sensors.0.isFinite { values["temp.cpu"] = sensors.0 }
        if sensors.1.isFinite { values["temp.gpu"] = sensors.1 }
        if sensors.2.isFinite { values["temp.soc"] = sensors.2 }
        if sensors.3.isFinite { values["temp.ane"] = sensors.3 }
        if hasFans {
            if sensors.4.isFinite { values["fan.rpm"] = sensors.4 }
            if sensors.5.isFinite { values["fan.min"] = sensors.5 }
            if sensors.6.isFinite { values["fan.max"] = sensors.6 }
            if sensors.7.isFinite { values["fan.target"] = sensors.7 }
        }
        for (k, v) in disks { values[k] = v }
        if hasBattery {
            let external = (disks["battery.state"] ?? 0) > 0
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
