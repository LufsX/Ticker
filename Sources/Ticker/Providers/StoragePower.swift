import Darwin
import Foundation
import IOKit
import os

/// Rootless NVMe SMART health snapshot from `IOEmbeddedNVMeBlockDevice` + `NVMeSMARTLib.plugin`.
struct NVMeSmartInfo: Sendable {
    let criticalWarning: UInt8
    let temperatureC: Int
    let availableSpare: Int
    let spareThreshold: Int
    let percentageUsed: Int
    let bytesRead: Double
    let bytesWritten: Double
    let powerCycles: UInt64
    let powerOnHours: UInt64
    let unsafeShutdowns: UInt64
    let mediaErrors: UInt64

    var healthPercent: Int { max(0, min(100, 100 - percentageUsed)) }
    var hasWarning: Bool { criticalWarning != 0 || mediaErrors > 0 || (spareThreshold > 0 && availableSpare < spareThreshold) }
}

/// Structured USB-PD adapter capability snapshot from `AppleSmartBattery.AdapterDetails`.
struct AdapterPDO: Sendable {
    let index: Int
    let voltageV: Double
    let currentA: Double
    var watts: Double { voltageV * currentA }
}

struct AdapterPDInfo: Sendable {
    let description: String
    let watts: Double
    let negotiatedVoltageV: Double?
    let negotiatedCurrentA: Double?
    let isWireless: Bool
    let activeIndex: Int?
    let pdoSummary: String?

    static func summary(_ profiles: [AdapterPDO]) -> String? {
        guard !profiles.isEmpty else { return nil }
        return profiles.map { p in
            let v = p.voltageV.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(p.voltageV))V" : String(format: "%.1fV", p.voltageV)
            let a = p.currentA.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(p.currentA))A" : String(format: "%.1fA", p.currentA)
            return "\(v)/\(a)"
        }.joined(separator: " · ")
    }
}

/// Decoded charging pause/throttle reason from `AppleSmartBattery.ChargerData`.
enum BatteryChargeReason: Int {
    case normal = 0
    case optimizedHold = 1
    case fullMaintain = 2
    case thermalLimit = 3
    case slowCharger = 4
    case paused = 5

    var shortLabel: String? {
        switch self {
        case .normal: return nil
        case .optimizedHold: return L("优化暂缓")
        case .fullMaintain: return L("已充满")
        case .thermalLimit: return L("过热限流")
        case .slowCharger: return L("慢速充电")
        case .paused: return L("暂缓充电")
        }
    }

    var detailLabel: String? {
        switch self {
        case .normal: return nil
        case .optimizedHold: return L("优化电池充电已暂缓（保护电池寿命）")
        case .fullMaintain: return L("电量已满，由外部电源直供")
        case .thermalLimit: return L("电池温度较高，系统已限流保护")
        case .slowCharger: return L("当前电源功率偏低，正在慢速充电")
        case .paused: return L("系统暂时停止对电池充电")
        }
    }
}

enum NVMeSmartReader {
    /// Reads internal Apple Silicon NVMe SMART data without root using public IOKit COM plugin APIs.
    @inline(never)
    static func readNow() -> NVMeSmartInfo? {
        let matching = IOServiceMatching("IOEmbeddedNVMeBlockDevice")
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }

        let pluginType = CFUUIDGetConstantUUIDWithBytes(
            nil,
            0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F,
            0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F
        )
        let iocfPlugin = CFUUIDGetConstantUUIDWithBytes(
            nil,
            0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4,
            0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F
        )
        let smartUUID = CFUUIDGetConstantUUIDWithBytes(
            nil,
            0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF,
            0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6
        )

        while true {
            let svc = IOIteratorNext(iter)
            guard svc != 0 else { break }
            defer { IOObjectRelease(svc) }
            var plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
            var score: Int32 = 0
            guard IOCreatePlugInInterfaceForService(svc, pluginType, iocfPlugin, &plugIn, &score) == KERN_SUCCESS,
                  let plug = plugIn,
                  let vtbl = plug.pointee?.pointee else { continue }
            defer { _ = IODestroyPlugInInterface(plug) }

            var rawObj: UnsafeMutableRawPointer?
            guard vtbl.QueryInterface(plug, CFUUIDGetUUIDBytes(smartUUID), &rawObj) == 0,
                  let obj = rawObj else { continue }
            // COM interface object is IONVMeSMARTInterface**: load vtable pointer first.
            guard let smartVtbl = obj.load(as: UnsafePointer<UnsafeRawPointer?>?.self) else { continue }
            defer {
                typealias ReleaseFn = @convention(c) (UnsafeMutableRawPointer) -> UInt32
                if let rel = smartVtbl[3] {
                    _ = unsafeBitCast(rel, to: ReleaseFn.self)(obj)
                }
            }
            guard let readPtr = smartVtbl[5] else { continue }
            typealias ReadFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt8>) -> IOReturn
            let readFn = unsafeBitCast(readPtr, to: ReadFn.self)
            var buf = [UInt8](repeating: 0, count: 512)
            guard readFn(obj, &buf) == KERN_SUCCESS else { continue }

            let crit = buf[0]
            let tempK = Int(UInt16(buf[1]) | (UInt16(buf[2]) << 8))
            let tempC = tempK - 273
            guard (-20...130).contains(tempC) else { continue }
            let availSpare = Int(buf[3])
            let spareThresh = Int(buf[4])
            let pctUsed = Int(buf[5])
            func u64LE(_ offset: Int) -> UInt64 {
                var v: UInt64 = 0
                for i in 0..<8 { v |= UInt64(buf[offset + i]) << (i * 8) }
                return v
            }
            let unitsRead = u64LE(32)
            let unitsWritten = u64LE(48)
            let cycles = u64LE(112)
            let hours = u64LE(128)
            let unsafeShut = u64LE(144)
            let mediaErr = u64LE(160)
            // NVMe spec 5.10.1.2: 1 data unit = 1,000 * 512 bytes = 512,000 bytes.
            return NVMeSmartInfo(
                criticalWarning: crit,
                temperatureC: tempC,
                availableSpare: availSpare,
                spareThreshold: spareThresh,
                percentageUsed: pctUsed,
                bytesRead: Double(unitsRead) * 512_000.0,
                bytesWritten: Double(unitsWritten) * 512_000.0,
                powerCycles: cycles,
                powerOnHours: hours,
                unsafeShutdowns: unsafeShut,
                mediaErrors: mediaErr
            )
        }
        return nil
    }
}

struct StoragePowerProvider {
    private static let sharedMetaLock = OSAllocatedUnfairLock<(smart: NVMeSmartInfo?, pd: AdapterPDInfo?)>(initialState: (nil, nil))
    static var latestSmartInfo: NVMeSmartInfo? { sharedMetaLock.withLock { $0.smart } }
    static var latestAdapterPDInfo: AdapterPDInfo? { sharedMetaLock.withLock { $0.pd } }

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
    private static let kFullyCharged: CFString = "FullyCharged" as CFString
    private static let kExternalConnected: CFString = "ExternalConnected" as CFString
    private static let kAdapterDetails: CFString = "AdapterDetails" as CFString
    private static let kChargerData: CFString = "ChargerData" as CFString
    private static let kNotChargingReason: CFString = "NotChargingReason" as CFString
    private static let kSlowChargingReason: CFString = "SlowChargingReason" as CFString
    private static let kTimeChargingThermallyLimited: CFString = "TimeChargingThermallyLimited" as CFString
    private static let kPowerTelemetryData: CFString = "PowerTelemetryData" as CFString
    private static let kAvgTimeToFull: CFString = "AvgTimeToFull" as CFString
    private static let kAvgTimeToEmpty: CFString = "AvgTimeToEmpty" as CFString
    private static let kTimeRemaining: CFString = "TimeRemaining" as CFString
    private static let kStatistics: CFString = "Statistics" as CFString
    private static let kWatts: CFString = "Watts" as CFString
    private static let kAdapterVoltage: CFString = "AdapterVoltage" as CFString
    private static let kCurrent: CFString = "Current" as CFString
    private static let kDescription: CFString = "Description" as CFString
    private static let kIsWireless: CFString = "IsWireless" as CFString
    private static let kUsbHvcHvcIndex: CFString = "UsbHvcHvcIndex" as CFString
    private static let kUsbHvcMenu: CFString = "UsbHvcMenu" as CFString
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
        return CFNumberGetValue(unsafeDowncast(ref, to: CFNumber.self), .float64Type, &out) && out.isFinite ? out : nil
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
    private var lastSmartAttempt = -Double.infinity
    private var lastSmartSuccess = -Double.infinity
    private var lastThermalLimit: Int64?
    private var cachedSmart: NVMeSmartInfo?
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
        lastThermalLimit = nil
        lastBatteryRead = -.infinity
    }

    mutating func publishSmart(into values: inout [String: Double], at now: Double, requested: Bool) {
        guard requested else { return }
        if now - lastSmartSuccess >= 300, now - lastSmartAttempt >= 30 {
            lastSmartAttempt = now
            if let fresh = NVMeSmartReader.readNow() {
                cachedSmart = fresh
                lastSmartSuccess = now
                Self.sharedMetaLock.withLock { $0.smart = fresh }
            } else if now - lastSmartSuccess >= 600 {
                cachedSmart = nil
                Self.sharedMetaLock.withLock { $0.smart = nil }
            }
        }
        if now - lastSmartSuccess < 600, let smart = cachedSmart {
            values["disk.smart.warning"] = smart.hasWarning ? 1 : 0
            values["disk.smart.health"] = Double(smart.healthPercent)
            values["disk.smart.wear"] = Double(smart.percentageUsed)
            values["disk.smart.temp"] = Double(smart.temperatureC)
            values["disk.smart.tbw"] = smart.bytesWritten
            values["disk.smart.tbr"] = smart.bytesRead
            values["disk.smart.hours"] = Double(smart.powerOnHours)
            values["disk.smart.cycles"] = Double(smart.powerCycles)
            values["disk.smart.unsafe"] = Double(smart.unsafeShutdowns)
            values["disk.smart.errors"] = Double(smart.mediaErrors)
            values["disk.smart.spare"] = Double(smart.availableSpare)
            values["disk.smart.critical"] = Double(smart.criticalWarning)
        }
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
                if let millivolts = Self.cfDouble(prop(Self.kVoltage)), millivolts > 0 {
                    cachedBattery["battery.voltage"] = millivolts / 1000.0
                    if (smcMask & Self.smcWattBit) == 0,
                       let milliamps = Self.cfInt32(prop(Self.kAmperage)) ?? Self.cfInt32(prop(Self.kInstantAmperage)) {
                        cachedBattery["battery.watt"] = millivolts * Double(milliamps) / 1_000_000
                    }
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
                let fullyCharged = Self.cfBool(prop(Self.kFullyCharged)) ?? false
                let external = Self.cfBool(prop(Self.kExternalConnected)) ?? false
                cachedBattery["battery.state"] = isCharging ? 1 : (external ? 2 : 0)
                if external {
                    var reason: BatteryChargeReason = .normal
                    if let charger = Self.cfDict(services.battery, Self.kChargerData) {
                        let notReason = Self.cfInt64(Self.dictValue(charger, Self.kNotChargingReason)) ?? 0
                        let slowReason = Self.cfInt64(Self.dictValue(charger, Self.kSlowChargingReason)) ?? 0
                        let thermalLim = Self.cfInt64(Self.dictValue(charger, Self.kTimeChargingThermallyLimited))
                        let limited = thermalLim.map { $0 > (lastThermalLimit ?? $0) } ?? false
                        lastThermalLimit = thermalLim
                        if limited || (!isCharging && (notReason & 0x22) != 0) {
                            reason = .thermalLimit
                        } else if !isCharging {
                            let pct = cachedBattery["battery.pct"] ?? 0
                            if fullyCharged || pct >= 99 {
                                reason = .fullMaintain
                            } else if (notReason & 0x0120_0800) != 0 {
                                reason = .optimizedHold
                            } else {
                                reason = .paused
                            }
                        } else if slowReason != 0 {
                            reason = .slowCharger
                        }
                    } else {
                        lastThermalLimit = nil
                        if !isCharging {
                            reason = fullyCharged || (cachedBattery["battery.pct"] ?? 0) >= 99 ? .fullMaintain : .paused
                        }
                    }
                    cachedBattery["battery.chargeReason"] = Double(reason.rawValue)
                } else {
                    lastThermalLimit = nil
                    cachedBattery["battery.chargeReason"] = 0
                }
                if external != lastExternalConnected || refreshSlowMetrics {
                    lastExternalConnected = external
                    cachedAdapterWatts = nil
                    cachedAdapterVoltage = nil
                    var parsedPD: AdapterPDInfo?
                    if external, let adapter = Self.cfDict(services.battery, Self.kAdapterDetails) {
                        if let watts = Self.cfDouble(Self.dictValue(adapter, Self.kWatts)), watts > 0 {
                            cachedAdapterWatts = watts
                        }
                        if let rawAdapterV = Self.cfDouble(Self.dictValue(adapter, Self.kAdapterVoltage)), rawAdapterV > 0 {
                            cachedAdapterVoltage = rawAdapterV / 1000.0
                        }
                        let rawCurrentA = Self.cfDouble(Self.dictValue(adapter, Self.kCurrent)).flatMap { $0 > 0 ? $0 / 1000.0 : nil }
                        let desc = (Self.dictValue(adapter, Self.kDescription) as? String) ?? ""
                        let isWireless = Self.cfBool(Self.dictValue(adapter, Self.kIsWireless)) ?? false
                        let activeIdx = Self.cfInt32(Self.dictValue(adapter, Self.kUsbHvcHvcIndex)).map(Int.init)
                        var profiles: [AdapterPDO] = []
                        if let menu = Self.dictValue(adapter, Self.kUsbHvcMenu) as? [[String: Any]] {
                            for entry in menu {
                                guard let mv = (entry["MaxVoltage"] as? NSNumber)?.intValue,
                                      let ma = (entry["MaxCurrent"] as? NSNumber)?.intValue,
                                      mv > 0, ma > 0, mv < 60000, ma < 60000 else { continue }
                                let idx = (entry["Index"] as? NSNumber)?.intValue ?? profiles.count
                                profiles.append(AdapterPDO(index: idx, voltageV: Double(mv) / 1000.0, currentA: Double(ma) / 1000.0))
                            }
                        }
                        if cachedAdapterWatts != nil || !profiles.isEmpty {
                            parsedPD = AdapterPDInfo(
                                description: desc,
                                watts: cachedAdapterWatts ?? 0,
                                negotiatedVoltageV: cachedAdapterVoltage,
                                negotiatedCurrentA: rawCurrentA,
                                isWireless: isWireless,
                                activeIndex: activeIdx,
                                pdoSummary: AdapterPDInfo.summary(profiles)
                            )
                        }
                    }
                    let resolvedPD = parsedPD
                    Self.sharedMetaLock.withLock { $0.pd = resolvedPD }
                }
                if external, let watts = cachedAdapterWatts {
                    cachedBattery["battery.adapter"] = watts
                }
                let smcInputAll: UInt8 = Self.smcInputPowerBit | Self.smcInputVoltageBit | Self.smcInputCurrentBit
                let needsTelemetry = (smcMask & Self.smcLoadBit) == 0 || (external && (smcMask & smcInputAll) != smcInputAll)
                if needsTelemetry, let telemetry = Self.cfDict(services.battery, Self.kPowerTelemetryData) {
                    if (smcMask & Self.smcLoadBit) == 0,
                       let rawLoad = Self.cfDouble(Self.dictValue(telemetry, Self.kSystemLoad)), rawLoad >= 0 {
                        cachedBattery["battery.systemLoad"] = rawLoad / 1000.0
                    }
                    if external {
                        if (smcMask & Self.smcInputPowerBit) == 0,
                           let rawPowerIn = Self.cfDouble(Self.dictValue(telemetry, Self.kSystemPowerIn)), rawPowerIn >= 0 {
                            cachedBattery["battery.inputPower"] = rawPowerIn / 1000.0
                        }
                        if (smcMask & Self.smcInputVoltageBit) == 0,
                           let rawVoltageIn = Self.cfDouble(Self.dictValue(telemetry, Self.kSystemVoltageIn)), rawVoltageIn > 0 {
                            cachedBattery["battery.inputVoltage"] = rawVoltageIn / 1000.0
                        }
                        if (smcMask & Self.smcInputCurrentBit) == 0,
                           let rawCurrentIn = Self.cfDouble(Self.dictValue(telemetry, Self.kSystemCurrentIn)), rawCurrentIn >= 0 {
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
