import Foundation
import os

/// Shared pre-allocated per-fan metric keys so sampling and UI layers never interpolate strings per tick.
enum FanMetricKeys {
    static let maxFans = 4
    static let slots: [(rpm: String, min: String, max: String, target: String, manual: String)] = (0..<maxFans).map {
        ("fan.\($0).rpm", "fan.\($0).min", "fan.\($0).max", "fan.\($0).target", "fan.\($0).manual")
    }
    static let tileWatchKeys: [String] = [
        "fan.rpm", "fan.min", "fan.max", "fan.target", "fan.count", "fan.manual", "fan.anyManual",
        "fan.0.rpm", "fan.1.rpm", "fan.2.rpm", "fan.3.rpm",
        "fan.0.target", "fan.1.target", "fan.2.target", "fan.3.target",
        "fan.0.manual", "fan.1.manual", "fan.2.manual", "fan.3.manual"
    ]

    static func parsePerFanKey(_ key: String) -> (index: Int, isTarget: Bool)? {
        for (idx, slot) in slots.enumerated() {
            if key == slot.rpm { return (idx, false) }
            if key == slot.target { return (idx, true) }
        }
        return nil
    }

    static func isHistorySeriesKey(_ key: String) -> Bool {
        parsePerFanKey(key) != nil
    }
}

/// Caches hardware capabilities detected on the first sample tick (no extra IOKit handles).
enum HardwareCapabilities {
    private struct State {
        var probedFan = false
        var hasFan = true
        var fanCount = 0
        var probedBattery = false
        var hasBattery = true
    }

    private static let lock = OSAllocatedUnfairLock(initialState: State())

    static func recordFan(_ present: Bool) {
        lock.withLock {
            $0.probedFan = true
            $0.hasFan = present
            if !present { $0.fanCount = 0 }
        }
    }

    static func recordFanCount(_ count: Int) {
        let clean = max(0, min(count, FanMetricKeys.maxFans))
        lock.withLock {
            $0.probedFan = true
            $0.hasFan = clean > 0
            $0.fanCount = clean
        }
    }

    static func recordBattery(_ present: Bool) {
        lock.withLock {
            $0.probedBattery = true
            $0.hasBattery = present
        }
    }

    static var hasFan: Bool { lock.withLock { $0.probedFan ? $0.hasFan : true } }
    static var fanCount: Int { lock.withLock { $0.probedFan ? $0.fanCount : 0 } }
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
    /// Strictly opt-in: never included in `reportFlagAll` so default users pay zero PMP DCS BW overhead.
    static let reportFlagMemBW: UInt32 = 1 << 3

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
    var lastPowerReadAt: Double { lastPower.isFinite ? lastPower : lastStorage }
    private static let emptyReport = (
        Double.nan, Double.nan, Double.nan, Double.nan,
        Double.nan, Double.nan, Double.nan, Double.nan,
        Double.nan, Double.nan, Double.nan, Double.nan,
        Double.nan
    )
    private var reportValues = emptyReport
    private static let emptySensors = (Double.nan, Double.nan, Double.nan, Double.nan, Double.nan, Double.nan, Double.nan, Double.nan)
    private var sensors = emptySensors
    private var fanReadings = [Double](repeating: .nan, count: FanMetricKeys.maxFans * 5)
    private var fanCount = 0
    private var fanManual = Double.nan
    private var fanAnyManual = Double.nan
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

    func releaseMemoryBandwidth() { ticker_report_release_mem_bw(report) }

    func reset() {
        releaseMemoryBandwidth()
        ticker_report_reset(report)
        ticker_thermal_destroy(thermal)
        thermal = nil
        sensors = Self.emptySensors
        for i in fanReadings.indices { fanReadings[i] = .nan }
        fanCount = 0
        fanManual = .nan
        fanAnyManual = .nan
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
        forceStorageRead: Bool = false,
        querySmart: Bool = true,
        fastBatteryTemp: Bool = false
    ) {
        let slowCadence = 10.0 * max(1, cadence)
        let slowReportDue = slowReportWarmup < 2 || (now - lastSlowReport >= slowCadence - 0.1)
        let coreFastFlags = reportFastFlags & Self.reportFlagAll
        let reportMask = coreFastFlags | (slowReportDue ? Self.reportFlagAll : 0)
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
        if (reportFastFlags & Self.reportFlagMemBW) != 0 {
            let bw = ticker_report_read_mem_bw(report)
            if bw.isFinite, bw >= 0 { values["mem.bw"] = bw }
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
            let thermalHandle = ensureThermal()
            let tempMask = thermalMask & ~Self.thermalMaskFan
            if tempMask != 0 {
                var t = Self.emptySensors
                let reportedFans = withUnsafeMutablePointer(to: &t) {
                    $0.withMemoryRebound(to: Double.self, capacity: 8) { ticker_thermal_read_masked(thermalHandle, tempMask, $0) }
                }
                if (tempMask & Self.thermalMaskCpu) != 0 { sensors.0 = t.0 }
                if (tempMask & Self.thermalMaskGpu) != 0 { sensors.1 = t.1 }
                if (tempMask & Self.thermalMaskSoc) != 0 { sensors.2 = t.2 }
                if (tempMask & Self.thermalMaskAne) != 0 { sensors.3 = t.3 }
                if (thermalMask & Self.thermalMaskFan) == 0 {
                    fanCount = Int(max(0, reportedFans))
                    hasFans = fanCount > 0
                    HardwareCapabilities.recordFanCount(fanCount)
                }
            }
            if (thermalMask & Self.thermalMaskFan) != 0 {
                let count = fanReadings.withUnsafeMutableBufferPointer { buf in
                    ticker_thermal_read_fans(thermalHandle, buf.baseAddress!, Int32(FanMetricKeys.maxFans))
                }
                fanCount = Int(max(0, count))
                hasFans = fanCount > 0
                HardwareCapabilities.recordFanCount(fanCount)
                if hasFans {
                    let slots = min(fanCount, FanMetricKeys.maxFans)
                    var bestActual = Double.nan
                    var bestSlot = 0
                    var minRPM = Double.nan
                    var maxRPM = Double.nan
                    var maxTarget = Double.nan
                    var anyManual = false
                    var allKnownAuto = true
                    for i in 0..<slots {
                        let base = i * 5
                        let actual = fanReadings[base]
                        if actual.isFinite, actual >= 0, (!bestActual.isFinite || actual > bestActual) {
                            bestActual = actual
                            bestSlot = i
                        }
                        let lo = fanReadings[base + 1]
                        if lo.isFinite, lo >= 0, (!minRPM.isFinite || lo < minRPM) { minRPM = lo }
                        let hi = fanReadings[base + 2]
                        if hi.isFinite, hi > 0, (!maxRPM.isFinite || hi > maxRPM) { maxRPM = hi }
                        let tgt = fanReadings[base + 3]
                        if tgt.isFinite, tgt >= 0, (!maxTarget.isFinite || tgt > maxTarget) { maxTarget = tgt }
                        let m = fanReadings[base + 4]
                        if m.isFinite {
                            if m > 0.5 {
                                anyManual = true
                                allKnownAuto = false
                            }
                        } else {
                            allKnownAuto = false
                        }
                    }
                    let base = bestSlot * 5
                    sensors.4 = bestActual
                    sensors.5 = minRPM
                    sensors.6 = maxRPM
                    sensors.7 = maxTarget
                    fanManual = fanReadings[base + 4]
                    fanAnyManual = anyManual ? 1.0 : (allKnownAuto ? 0.0 : .nan)
                } else {
                    sensors.4 = .nan; sensors.5 = .nan; sensors.6 = .nan; sensors.7 = .nan
                    fanManual = .nan
                    fanAnyManual = .nan
                }
            }
        }
        let storageInterval = (fastStorage ? 5.0 : 10.0) * max(1, cadence)
        let storageDue = forceStorageRead || now - lastStorage >= storageInterval - 0.1
            || (queryPurgeable && storage.needsPurgeableQuery)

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
            values["fan.count"] = Double(fanCount)
            if fanManual.isFinite { values["fan.manual"] = fanManual }
            if fanAnyManual.isFinite { values["fan.anyManual"] = fanAnyManual }
            if fanCount > 1 {
                let slots = min(fanCount, FanMetricKeys.maxFans)
                for i in 0..<slots {
                    let base = i * 5
                    let keys = FanMetricKeys.slots[i]
                    if fanReadings[base].isFinite { values[keys.rpm] = fanReadings[base] }
                    if fanReadings[base + 1].isFinite { values[keys.min] = fanReadings[base + 1] }
                    if fanReadings[base + 2].isFinite { values[keys.max] = fanReadings[base + 2] }
                    if fanReadings[base + 3].isFinite { values[keys.target] = fanReadings[base + 3] }
                    if fanReadings[base + 4].isFinite { values[keys.manual] = fanReadings[base + 4] }
                }
            }
        }
        for (k, v) in disks { values[k] = v }
        storage.publishSmart(into: &values, at: now, requested: querySmart)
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
