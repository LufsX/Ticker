import Darwin
import Foundation
import IOKit

struct StoragePowerProvider {
    // Own the matching references together so copies of the provider release them safely.
    private final class Services {
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        var disks: [UInt64: io_service_t] = [:]

        init() {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return }
            defer { IOObjectRelease(iterator) }
            while true {
                let disk = IOIteratorNext(iterator)
                guard disk != 0 else { break }
                var id: UInt64 = 0
                if IORegistryEntryGetRegistryEntryID(disk, &id) == KERN_SUCCESS {
                    disks[id] = disk
                } else {
                    IOObjectRelease(disk)
                }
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
    private var refreshedAt = 0.0
    private var previous: [UInt64: Counters] = [:]
    private var lastSample: Double?
    private var cachedPurgeable = 0.0
    private var lastPurgeableCheck = -Double.infinity
    private var lastPurgeableFree = -Double.infinity

    init() {}

    mutating func sample() -> [String: Double] {
        let now = ProcessInfo.processInfo.systemUptime
        // Pick up hot-plugged devices even if the sampler runs continuously.
        if services == nil || now - refreshedAt >= 60 {
            services = Services()
            refreshedAt = now
        }
        var values: [String: Double] = [:]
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
        guard let services else { return values }
        if services.battery != 0 {
            func number(_ key: String) -> NSNumber? {
                IORegistryEntryCreateCFProperty(services.battery, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
            }
            if let capacity = number("CurrentCapacity")?.doubleValue,
               let maximum = number("MaxCapacity")?.doubleValue, maximum > 0, (0...maximum).contains(capacity) {
                values["battery.pct"] = 100 * capacity / maximum
            }
            if let millivolts = number("Voltage")?.doubleValue, millivolts > 0,
               let milliamps = (number("Amperage") ?? number("InstantAmperage"))?.int32Value {
                // Signed mA, including drivers that expose a negative value as unsigned bits.
                values["battery.watt"] = millivolts * Double(milliamps) / 1_000_000
            }
        }

        var current: [UInt64: Counters] = [:]
        var readBytes = 0.0, writtenBytes = 0.0
        var hasDelta = false
        for (id, disk) in services.disks {
            guard let stats = IORegistryEntryCreateCFProperty(disk, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSDictionary,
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
        previous = current
        lastSample = now
        return values
    }
}
