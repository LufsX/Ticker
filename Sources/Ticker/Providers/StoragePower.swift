import Darwin
import Foundation
import IOKit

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

    private var services: Services?
    private var refreshedAt = -Double.infinity
    private var previous: [UInt64: Counters] = [:]
    private var current: [UInt64: Counters] = [:]
    private var lastSample: Double?
    private var cachedPurgeable = 0.0
    private var lastPurgeableCheck = -Double.infinity
    private var lastPurgeableFree = -Double.infinity
    private var cachedDesignCap: Double?
    private var cachedMaxCap: Double?
    private var cachedCycles: Double?
    private var cachedAdapterWatts: Double?
    private var cachedAdapterVoltage: Double?
    private var lastExternalConnected: Bool?

    init() {}

    var hasBattery: Bool { (services?.battery ?? 0) != 0 }

    mutating func resetDelta() {
        previous.removeAll(keepingCapacity: true)
        lastSample = nil
    }

    mutating func invalidateAdapterCache() {
        cachedAdapterWatts = nil
        cachedAdapterVoltage = nil
        lastExternalConnected = nil
    }

    mutating func sample(into values: inout [String: Double], smcMask: UInt8 = 0) {
        values.removeAll(keepingCapacity: true)
        let now = ProcessInfo.processInfo.systemUptime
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
            // Query macOS purgeable space via CacheDelete at most once per minute
            // (or after a >= 256 MB shift with a 10s cooldown) to avoid XPC churn.
            let elapsed = now - lastPurgeableCheck
            let significantShift = abs(physicalFree - lastPurgeableFree) >= 256_000_000 && elapsed >= 10
            if elapsed >= 60 || significantShift {
                let url = URL(fileURLWithPath: "/")
                if let important = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
                   important >= 0 {
                    let available = max(physicalFree, min(total, Double(important)))
                    cachedPurgeable = max(0, available - physicalFree)
                }
                lastPurgeableCheck = now
                lastPurgeableFree = physicalFree
            }
            let available = min(total, physicalFree + cachedPurgeable)
            values["disk.free"] = available
            values["disk.physicalFree"] = physicalFree
            values["disk.purgeable"] = max(0, available - physicalFree)
            if total > 0 { values["disk.total"] = total }
        }
        guard let services else { return }
        if services.battery != 0 {
            func number(_ key: CFString) -> NSNumber? {
                IORegistryEntryCreateCFProperty(services.battery, key, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
            }
            if let capacity = number(Self.kCurrentCapacity)?.doubleValue,
               let maximum = number(Self.kMaxCapacity)?.doubleValue, maximum > 0, (0...maximum).contains(capacity) {
                values["battery.pct"] = 100 * capacity / maximum
            }
            if (smcMask & Self.smcWattBit) == 0,
               let millivolts = number(Self.kVoltage)?.doubleValue, millivolts > 0,
               let milliamps = (number(Self.kAmperage) ?? number(Self.kInstantAmperage))?.int32Value {
                // Signed mA, including drivers that expose a negative value as unsigned bits.
                values["battery.watt"] = millivolts * Double(milliamps) / 1_000_000
            }
            if refreshSlowMetrics {
                if cachedDesignCap == nil, let design = number(Self.kDesignCapacity)?.doubleValue, design > 0 {
                    cachedDesignCap = design
                }
                if let nominal = (number(Self.kNominalChargeCapacity) ?? number(Self.kAppleRawMaxCapacity))?.doubleValue, nominal > 0 {
                    cachedMaxCap = nominal
                }
                if let cycles = number(Self.kCycleCount)?.doubleValue, cycles >= 0 {
                    cachedCycles = cycles
                }
            }
            if let design = cachedDesignCap, let nominal = cachedMaxCap {
                values["battery.health"] = min(120, 100 * nominal / design)
                values["battery.designCap"] = design
                values["battery.maxCap"] = nominal
            }
            if let cycles = cachedCycles {
                values["battery.cycles"] = cycles
            }
            if (smcMask & Self.smcTempBit) == 0,
               let rawTemp = number(Self.kTemperature)?.doubleValue {
                let celsius = rawTemp / 100.0
                if (0...100).contains(celsius) { values["battery.temp"] = celsius }
            }
            let isCharging = number(Self.kIsCharging)?.boolValue ?? false
            let external = number(Self.kExternalConnected)?.boolValue ?? false
            values["battery.state"] = isCharging ? 1 : (external ? 2 : 0)
            if external != lastExternalConnected || refreshSlowMetrics {
                lastExternalConnected = external
                cachedAdapterWatts = nil
                cachedAdapterVoltage = nil
                if external,
                   let adapter = IORegistryEntryCreateCFProperty(services.battery, Self.kAdapterDetails, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSDictionary {
                    if let watts = (adapter["Watts"] as? NSNumber)?.doubleValue, watts > 0 {
                        cachedAdapterWatts = watts
                    }
                    if let rawAdapterV = (adapter["AdapterVoltage"] as? NSNumber)?.doubleValue, (1...100_000).contains(rawAdapterV) {
                        cachedAdapterVoltage = rawAdapterV / 1000.0
                    }
                }
            }
            if external, let watts = cachedAdapterWatts {
                values["battery.adapter"] = watts
            }
            let smcInputAll: UInt8 = Self.smcInputPowerBit | Self.smcInputVoltageBit | Self.smcInputCurrentBit
            let needsTelemetry = (smcMask & Self.smcLoadBit) == 0 || (external && (smcMask & smcInputAll) != smcInputAll)
            if needsTelemetry,
               let telemetry = IORegistryEntryCreateCFProperty(services.battery, Self.kPowerTelemetryData, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSDictionary {
                if (smcMask & Self.smcLoadBit) == 0,
                   let rawLoad = (telemetry["SystemLoad"] as? NSNumber)?.doubleValue, (0...500_000).contains(rawLoad) {
                    values["battery.systemLoad"] = rawLoad / 1000.0
                }
                if external {
                    if (smcMask & Self.smcInputPowerBit) == 0,
                       let rawPowerIn = (telemetry["SystemPowerIn"] as? NSNumber)?.doubleValue, (0...500_000).contains(rawPowerIn) {
                        values["battery.inputPower"] = rawPowerIn / 1000.0
                    }
                    if (smcMask & Self.smcInputVoltageBit) == 0,
                       let rawVoltageIn = (telemetry["SystemVoltageIn"] as? NSNumber)?.doubleValue, (1...100_000).contains(rawVoltageIn) {
                        values["battery.inputVoltage"] = rawVoltageIn / 1000.0
                    }
                    if (smcMask & Self.smcInputCurrentBit) == 0,
                       let rawCurrentIn = (telemetry["SystemCurrentIn"] as? NSNumber)?.doubleValue, (0...50_000).contains(rawCurrentIn) {
                        values["battery.inputCurrent"] = rawCurrentIn / 1000.0
                    }
                }
            }
            if external {
                if (smcMask & Self.smcInputVoltageBit) == 0,
                   values["battery.inputVoltage"] == nil,
                   let adapterV = cachedAdapterVoltage {
                    values["battery.inputVoltage"] = adapterV
                }
                if (smcMask & Self.smcInputPowerBit) == 0,
                   values["battery.inputPower"] == nil,
                   let v = values["battery.inputVoltage"],
                   let a = values["battery.inputCurrent"] {
                    values["battery.inputPower"] = v * a
                }
            }
            let rawTime: Double?
            if isCharging {
                rawTime = (number(Self.kAvgTimeToFull) ?? number(Self.kTimeRemaining))?.doubleValue
            } else if !external {
                rawTime = (number(Self.kAvgTimeToEmpty) ?? number(Self.kTimeRemaining))?.doubleValue
            } else {
                rawTime = nil
            }
            if let mins = rawTime, (1...14400).contains(mins) {
                values["battery.time"] = mins
            }
        }

        current.removeAll(keepingCapacity: true)
        var readBytes = 0.0, writtenBytes = 0.0
        var hasDelta = false
        for (id, disk) in services.disks {
            guard let stats = IORegistryEntryCreateCFProperty(disk, Self.kStatistics, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSDictionary,
                  let read = stats["Bytes (Read)"] as? NSNumber,
                  let write = stats["Bytes (Write)"] as? NSNumber else { continue }
            let counters = Counters(read: read.uint64Value, write: write.uint64Value)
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
