import Darwin
import Foundation
import IOKit
import os

struct StoragePowerProvider {
    static let smcLoadBit: UInt8 = 1 << 0
    static let smcWattBit: UInt8 = 1 << 1
    static let smcInputPowerBit: UInt8 = 1 << 2
    static let smcInputVoltageBit: UInt8 = 1 << 3
    static let smcInputCurrentBit: UInt8 = 1 << 4
    static let smcTempBit: UInt8 = 1 << 5
    private static let kCurrentCapacity: CFString = "CurrentCapacity" as CFString
    private static let kMaxCapacity: CFString = "MaxCapacity" as CFString
    private static let kVoltage: CFString = "Voltage" as CFString
    private static let kAmperage: CFString = "Amperage" as CFString
    private static let kInstantAmperage: CFString = "InstantAmperage" as CFString
    private static let kDesignCapacity: CFString = "DesignCapacity" as CFString
    private static let kNominalChargeCapacity: CFString = "NominalChargeCapacity" as CFString
    private static let kAppleRawMaxCapacity: CFString = "AppleRawMaxCapacity" as CFString
    private static let kCycleCount: CFString = "CycleCount" as CFString
    private static let kTemperature: CFString = "Temperature" as CFString
    private static let kIsCharging: CFString = "IsCharging" as CFString
    private static let kExternalConnected: CFString = "ExternalConnected" as CFString
    private static let kAdapterDetails: CFString = "AdapterDetails" as CFString
    private static let kPowerTelemetryData: CFString = "PowerTelemetryData" as CFString
    private static let kAvgTimeToFull: CFString = "AvgTimeToFull" as CFString
    private static let kAvgTimeToEmpty: CFString = "AvgTimeToEmpty" as CFString
    private static let kTimeRemaining: CFString = "TimeRemaining" as CFString
    private static let kStatistics: CFString = "Statistics" as CFString
    private static let kWatts: CFString = "Watts" as CFString
    private static let kAdapterVoltage: CFString = "AdapterVoltage" as CFString
    private static let kSystemLoad: CFString = "SystemLoad" as CFString
    private static let kSystemPowerIn: CFString = "SystemPowerIn" as CFString
    private static let kSystemVoltageIn: CFString = "SystemVoltageIn" as CFString
    private static let kSystemCurrentIn: CFString = "SystemCurrentIn" as CFString
    private static let kBytesRead: CFString = "Bytes (Read)" as CFString
    private static let kBytesWrite: CFString = "Bytes (Write)" as CFString
    private static let rootURL = URL(fileURLWithPath: "/")

    @inline(never)
    private static func cfDouble(_ ref: CFTypeRef?) -> Double? {
        guard let ref, CFGetTypeID(ref) == CFNumberGetTypeID() else { return nil }
        var out: Double = 0
        return CFNumberGetValue(unsafeDowncast(ref, to: CFNumber.self), .float64Type, &out) ? out : nil
    }

    @inline(never)
    private static func cfInt64(_ ref: CFTypeRef?) -> Int64? {
        guard let ref, CFGetTypeID(ref) == CFNumberGetTypeID() else { return nil }
        var out: Int64 = 0
        return CFNumberGetValue(unsafeDowncast(ref, to: CFNumber.self), .sInt64Type, &out) ? out : nil
    }

    private static func cfInt32(_ ref: CFTypeRef?) -> Int32? {
        cfInt64(ref).map(Int32.init(truncatingIfNeeded:))
    }

    private static func cfUInt64(_ ref: CFTypeRef?) -> UInt64? {
        cfInt64(ref).map(UInt64.init(bitPattern:))
    }

    @inline(never)
    private static func cfBool(_ ref: CFTypeRef?) -> Bool? {
        guard let ref else { return nil }
        if CFGetTypeID(ref) == CFBooleanGetTypeID() {
            return CFBooleanGetValue(unsafeDowncast(ref, to: CFBoolean.self))
        }
        return cfInt32(ref).map { $0 != 0 }
    }

    @inline(never)
    private static func cfDict(_ service: io_service_t, _ key: CFString) -> CFDictionary? {
        guard let ref = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              CFGetTypeID(ref) == CFDictionaryGetTypeID() else { return nil }
        return unsafeDowncast(ref, to: CFDictionary.self)
    }

    @inline(never)
    private static func dictValue(_ dict: CFDictionary, _ key: CFString) -> CFTypeRef? {
        guard let ptr = CFDictionaryGetValue(dict, Unmanaged.passUnretained(key).toOpaque()) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
    }

    // Own the matching references together so copies of the provider release them safely.
    private final class Services {
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        var disks: [UInt64: io_service_t] = [:]

        init() {
            refreshDisks()
        }

        func refreshDisks() {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return }
            defer { IOObjectRelease(iterator) }
            var seen = Set<UInt64>(minimumCapacity: disks.count)
            while true {
                let disk = IOIteratorNext(iterator)
                guard disk != 0 else { break }
                var id: UInt64 = 0
                if IORegistryEntryGetRegistryEntryID(disk, &id) == KERN_SUCCESS {
                    seen.insert(id)
                    if disks[id] != nil {
                        IOObjectRelease(disk)
                    } else {
                        disks[id] = disk
                    }
                } else {
                    IOObjectRelease(disk)
                }
            }
            for key in Array(disks.keys) where !seen.contains(key) {
                if let old = disks.removeValue(forKey: key) { IOObjectRelease(old) }
            }
        }

        deinit {
            if battery != 0 { IOObjectRelease(battery) }
            for disk in disks.values { IOObjectRelease(disk) }
        }
    }

    private struct Counters {
        let read: UInt64, write: UInt64
    }

    private final class PurgeableCache: @unchecked Sendable {
        private struct State {
            var value: Double?
            var inFlight = false
        }
        private let stateLock = OSAllocatedUnfairLock(initialState: State())

        var current: Double? {
            stateLock.withLock { $0.value }
        }

        func refreshAsync(physicalFree: Double, total: Double) {
            let shouldStart = stateLock.withLock { state -> Bool in
                if state.inFlight { return false }
                state.inFlight = true
                return true
            }
            guard shouldStart else { return }
            DispatchQueue.global(qos: .utility).async { [self] in
                var computed: Double?
                if let important = try? StoragePowerProvider.rootURL
                    .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    .volumeAvailableCapacityForImportantUsage,
                   important >= 0 {
                    let available = max(physicalFree, min(total, Double(important)))
                    computed = max(0, available - physicalFree)
                }
                let resolved = computed
                stateLock.withLock { state in
                    if let resolved {
                        state.value = resolved
                    } else if state.value == nil {
                        state.value = 0.0
                    }
                    state.inFlight = false
                }
            }
        }
    }

    private var services: Services?
    private var refreshedAt = -Double.infinity
    private var previous: [UInt64: Counters] = [:]
    private var current: [UInt64: Counters] = [:]
    private var lastSample: Double?
    private let purgeableCache = PurgeableCache()
    private var lastPurgeableCheck = -Double.infinity
    private var lastPurgeableFree = -Double.infinity
    private var hasRequestedPurgeable = false
    private var hasPublishedPurgeable = false
    private var lastBatteryRead = -Double.infinity
    private var cachedBattery: [String: Double] = [:]
    private var cachedDesignCap: Double?
    private var cachedMaxCap: Double?
    private var cachedCycles: Double?
    private var cachedAdapterWatts: Double?
    private var cachedAdapterVoltage: Double?
    private var lastExternalConnected: Bool?

    init() {}

    var hasBattery: Bool { (services?.battery ?? 0) != 0 }
    var needsPurgeableQuery: Bool { !hasRequestedPurgeable }

    mutating func syncPurgeableIfReady(into values: inout [String: Double]) {
        guard !hasPublishedPurgeable,
              let purgeable = purgeableCache.current,
              let physicalFree = values["disk.physicalFree"],
              let total = values["disk.total"] else { return }
        let available = min(total, physicalFree + purgeable)
        values["disk.free"] = available
        values["disk.purgeable"] = max(0, available - physicalFree)
        hasPublishedPurgeable = true
    }

    mutating func ensureServices(at now: Double) -> Bool {
        if services == nil {
            services = Services()
            refreshedAt = now
        }
        return hasBattery
    }

    mutating func resetDelta() {
        previous.removeAll(keepingCapacity: true)
        lastSample = nil
    }

    mutating func invalidateAdapterCache() {
        cachedAdapterWatts = nil
        cachedAdapterVoltage = nil
        lastExternalConnected = nil
        lastBatteryRead = -.infinity
    }

    mutating func sample(into values: inout [String: Double], at now: Double, smcMask: UInt8 = 0, queryPurgeable: Bool = true) {
        values.removeAll(keepingCapacity: true)
        let refreshSlowMetrics: Bool
        if let existing = services {
            if now - refreshedAt >= 60 {
                existing.refreshDisks()
                refreshedAt = now
                refreshSlowMetrics = true
            } else {
                refreshSlowMetrics = false
            }
        } else {
            services = Services()
            refreshedAt = now
            refreshSlowMetrics = true
        }
        var fs = statfs()
        if statfs("/", &fs) == 0 {
            let blockSize = Double(fs.f_bsize)
            let physicalFree = Double(fs.f_bavail) * blockSize
            let total = Double(fs.f_blocks) * blockSize
            // Query macOS purgeable space via CacheDelete off Sampler.queue at most once per minute
            // (or after a >= 256 MB shift with a 10s cooldown) so XPC never stalls sampling/runner ticks.
            if queryPurgeable {
                hasRequestedPurgeable = true
                let elapsed = now - lastPurgeableCheck
                let significantShift = abs(physicalFree - lastPurgeableFree) >= 256_000_000 && elapsed >= 10
                if elapsed >= 60 || significantShift {
                    purgeableCache.refreshAsync(physicalFree: physicalFree, total: total)
                    lastPurgeableCheck = now
                    lastPurgeableFree = physicalFree
                }
            }
            values["disk.physicalFree"] = physicalFree
            if let purgeable = purgeableCache.current {
                let available = min(total, physicalFree + purgeable)
                values["disk.free"] = available
                values["disk.purgeable"] = max(0, available - physicalFree)
                hasPublishedPurgeable = true
            }
            if total > 0 { values["disk.total"] = total }
        }
        guard let services else { return }
        // AppleSmartBattery IORegistry telemetry updates ~every 30s; read at most every 15s
        // (and immediately on first sample or power-source change via invalidateAdapterCache).
        if services.battery != 0 {
            if lastBatteryRead == -.infinity || refreshSlowMetrics || now - lastBatteryRead >= 15.0 - 0.1 {
                lastBatteryRead = now
                cachedBattery.removeAll(keepingCapacity: true)
                func prop(_ key: CFString) -> CFTypeRef? {
                    IORegistryEntryCreateCFProperty(services.battery, key, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                if let capacity = Self.cfDouble(prop(Self.kCurrentCapacity)),
                   let maximum = Self.cfDouble(prop(Self.kMaxCapacity)), maximum > 0, (0...maximum).contains(capacity) {
                    cachedBattery["battery.pct"] = 100 * capacity / maximum
                }
                if (smcMask & Self.smcWattBit) == 0,
                   let millivolts = Self.cfDouble(prop(Self.kVoltage)), millivolts > 0,
                   let milliamps = Self.cfInt32(prop(Self.kAmperage)) ?? Self.cfInt32(prop(Self.kInstantAmperage)) {
                    cachedBattery["battery.watt"] = millivolts * Double(milliamps) / 1_000_000
                }
                if refreshSlowMetrics || cachedDesignCap == nil {
                    if cachedDesignCap == nil, let design = Self.cfDouble(prop(Self.kDesignCapacity)), design > 0 {
                        cachedDesignCap = design
                    }
                    if let nominal = Self.cfDouble(prop(Self.kNominalChargeCapacity)) ?? Self.cfDouble(prop(Self.kAppleRawMaxCapacity)), nominal > 0 {
                        cachedMaxCap = nominal
                    }
                    if let cycles = Self.cfDouble(prop(Self.kCycleCount)), cycles >= 0 {
                        cachedCycles = cycles
                    }
                }
                if let design = cachedDesignCap, let nominal = cachedMaxCap {
                    cachedBattery["battery.health"] = min(120, 100 * nominal / design)
                    cachedBattery["battery.designCap"] = design
                    cachedBattery["battery.maxCap"] = nominal
                }
                if let cycles = cachedCycles {
                    cachedBattery["battery.cycles"] = cycles
                }
                if (smcMask & Self.smcTempBit) == 0,
                   let rawTemp = Self.cfDouble(prop(Self.kTemperature)) {
                    let celsius = rawTemp / 100.0
                    if (0...100).contains(celsius) { cachedBattery["battery.temp"] = celsius }
                }
                let isCharging = Self.cfBool(prop(Self.kIsCharging)) ?? false
                let external = Self.cfBool(prop(Self.kExternalConnected)) ?? false
                cachedBattery["battery.state"] = isCharging ? 1 : (external ? 2 : 0)
                if external != lastExternalConnected || refreshSlowMetrics {
                    lastExternalConnected = external
                    cachedAdapterWatts = nil
                    cachedAdapterVoltage = nil
                    if external, let adapter = Self.cfDict(services.battery, Self.kAdapterDetails) {
                        if let watts = Self.cfDouble(Self.dictValue(adapter, Self.kWatts)), watts > 0 {
                            cachedAdapterWatts = watts
                        }
                        if let rawAdapterV = Self.cfDouble(Self.dictValue(adapter, Self.kAdapterVoltage)), (1...100_000).contains(rawAdapterV) {
                            cachedAdapterVoltage = rawAdapterV / 1000.0
                        }
                    }
                }
                if external, let watts = cachedAdapterWatts {
                    cachedBattery["battery.adapter"] = watts
                }
                let smcInputAll: UInt8 = Self.smcInputPowerBit | Self.smcInputVoltageBit | Self.smcInputCurrentBit
                let needsTelemetry = (smcMask & Self.smcLoadBit) == 0 || (external && (smcMask & smcInputAll) != smcInputAll)
                if needsTelemetry, let telemetry = Self.cfDict(services.battery, Self.kPowerTelemetryData) {
                    if (smcMask & Self.smcLoadBit) == 0,
                       let rawLoad = Self.cfDouble(Self.dictValue(telemetry, Self.kSystemLoad)), (0...500_000).contains(rawLoad) {
                        cachedBattery["battery.systemLoad"] = rawLoad / 1000.0
                    }
                    if external {
                        if (smcMask & Self.smcInputPowerBit) == 0,
                           let rawPowerIn = Self.cfDouble(Self.dictValue(telemetry, Self.kSystemPowerIn)), (0...500_000).contains(rawPowerIn) {
                            cachedBattery["battery.inputPower"] = rawPowerIn / 1000.0
                        }
                        if (smcMask & Self.smcInputVoltageBit) == 0,
                           let rawVoltageIn = Self.cfDouble(Self.dictValue(telemetry, Self.kSystemVoltageIn)), (1...100_000).contains(rawVoltageIn) {
                            cachedBattery["battery.inputVoltage"] = rawVoltageIn / 1000.0
                        }
                        if (smcMask & Self.smcInputCurrentBit) == 0,
                           let rawCurrentIn = Self.cfDouble(Self.dictValue(telemetry, Self.kSystemCurrentIn)), (0...50_000).contains(rawCurrentIn) {
                            cachedBattery["battery.inputCurrent"] = rawCurrentIn / 1000.0
                        }
                    }
                }
                if external {
                    if (smcMask & Self.smcInputVoltageBit) == 0,
                       cachedBattery["battery.inputVoltage"] == nil,
                       let adapterV = cachedAdapterVoltage {
                        cachedBattery["battery.inputVoltage"] = adapterV
                    }
                    if (smcMask & Self.smcInputPowerBit) == 0,
                       cachedBattery["battery.inputPower"] == nil,
                       let v = cachedBattery["battery.inputVoltage"],
                       let a = cachedBattery["battery.inputCurrent"] {
                        cachedBattery["battery.inputPower"] = v * a
                    }
                }
                let rawTime: Double?
                if isCharging {
                    rawTime = Self.cfDouble(prop(Self.kAvgTimeToFull)) ?? Self.cfDouble(prop(Self.kTimeRemaining))
                } else if !external {
                    rawTime = Self.cfDouble(prop(Self.kAvgTimeToEmpty)) ?? Self.cfDouble(prop(Self.kTimeRemaining))
                } else {
                    rawTime = nil
                }
                if let mins = rawTime, (1...14400).contains(mins) {
                    cachedBattery["battery.time"] = mins
                }
            }
            for (k, v) in cachedBattery { values[k] = v }
        }

        current.removeAll(keepingCapacity: true)
        var readBytes = 0.0, writtenBytes = 0.0
        var hasDelta = false
        for (id, disk) in services.disks {
            guard let stats = Self.cfDict(disk, Self.kStatistics),
                  let read = Self.cfUInt64(Self.dictValue(stats, Self.kBytesRead)),
                  let write = Self.cfUInt64(Self.dictValue(stats, Self.kBytesWrite)) else { continue }
            let counters = Counters(read: read, write: write)
            current[id] = counters
            guard let old = previous[id], counters.read >= old.read, counters.write >= old.write else { continue }
            readBytes += Double(counters.read - old.read)
            writtenBytes += Double(counters.write - old.write)
            hasDelta = true
        }
        if hasDelta, let lastSample, now > lastSample {
            let seconds = now - lastSample
            let read = readBytes / seconds, write = writtenBytes / seconds
            values["disk.read"] = read
            values["disk.write"] = write
            values["disk.io"] = read + write
        }
        swap(&previous, &current)
        lastSample = now
    }
}
