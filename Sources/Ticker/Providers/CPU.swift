import Darwin
import Foundation
import IOKit

/// Reads `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` and turns the monotonic
/// tick counters into per-interval usage fractions.
///
/// Holds only the previous tick counters, so it must be sampled from a single
/// serial context (the Sampler queue) exactly once per interval.
struct CPUProvider {
    private static let stateMax = 4  // CPU_STATE_MAX
    private static let hostPort = mach_host_self()

    /// Resolved once per process from `IODeviceTree:/cpus` (`cluster-type`: "E" / "P" / "M" / "S")
    /// cross-checked against `sysctl hw.perflevel*.name` and `hw.perflevel*.physicalcpu`.
    /// `1` = Efficiency (E), `2` = Performance (P / M), `3` = Super (S).
    static let clusterKinds: [UInt8] = {
        func sysctlInt(_ name: String) -> Int {
            var val: Int32 = 0
            var size = MemoryLayout<Int32>.size
            return sysctlbyname(name, &val, &size, nil, 0) == 0 ? Int(val) : 0
        }
        func sysctlString(_ name: String) -> String? {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
            var buf = [CChar](repeating: 0, count: size)
            guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
            return String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func perfKind(for name: String?) -> UInt8? {
            switch name?.lowercased() {
            case "super": return 3
            case "performance": return 2
            case "efficiency": return 1
            default: return nil
            }
        }

        let n = sysctlInt("hw.physicalcpu")
        guard n > 0 else { return [] }

        // Read sysctl perflevel hierarchy (perflevel0 = highest tier, perflevel{k-1} = lowest tier).
        let levelCount = max(2, sysctlInt("hw.nperflevels"))
        var perfLevels: [(kind: UInt8, count: Int)] = []
        for idx in 0..<levelCount {
            let count = sysctlInt("hw.perflevel\(idx).physicalcpu")
            guard count > 0 else { continue }
            let kind = perfKind(for: sysctlString("hw.perflevel\(idx).name"))
                ?? (idx == 0 ? 2 : 1)
            perfLevels.append((kind, count))
        }

        // Keep P and M distinct until the DeviceTree tags have been reconciled.
        // 0 = unknown, 1 = E, 2 = P, 3 = S, 4 = M.
        var kinds = [UInt8](repeating: 0, count: n)
        let cpusNode = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        if cpusNode != 0 {
            defer { IOObjectRelease(cpusNode) }
            var iter: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(cpusNode, "IODeviceTree", &iter) == KERN_SUCCESS {
                defer { IOObjectRelease(iter) }
                while true {
                    let entry = IOIteratorNext(iter)
                    guard entry != 0 else { break }
                    defer { IOObjectRelease(entry) }
                    guard let idRef = IORegistryEntryCreateCFProperty(entry, "cpu-id" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                          CFGetTypeID(idRef) == CFDataGetTypeID(),
                          CFDataGetLength(unsafeDowncast(idRef, to: CFData.self)) >= 4,
                          let idPtr = CFDataGetBytePtr(unsafeDowncast(idRef, to: CFData.self)),
                          let typeRef = IORegistryEntryCreateCFProperty(entry, "cluster-type" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                          CFGetTypeID(typeRef) == CFDataGetTypeID(),
                          CFDataGetLength(unsafeDowncast(typeRef, to: CFData.self)) >= 1,
                          let typePtr = CFDataGetBytePtr(unsafeDowncast(typeRef, to: CFData.self)) else { continue }
                    let cpuID = UnsafeRawPointer(idPtr).loadUnaligned(as: UInt32.self)
                    let firstByte = typePtr[0]
                    let idx = Int(cpuID)
                    guard idx >= 0 && idx < n else { continue }
                    switch firstByte {
                    case UInt8(ascii: "E"), UInt8(ascii: "e"): kinds[idx] = 1
                    case UInt8(ascii: "P"), UInt8(ascii: "p"): kinds[idx] = 2
                    case UInt8(ascii: "M"), UInt8(ascii: "m"): kinds[idx] = 4
                    case UInt8(ascii: "S"), UInt8(ascii: "s"): kinds[idx] = 3
                    default: break
                    }
                }
            }
        }
        let hasSuper = perfLevels.contains { $0.kind == 3 }
        let hasExplicitSuper = kinds.contains(3)
        let hasMedium = kinds.contains(4)
        let hasEfficiency = perfLevels.contains { $0.kind == 1 }
        var counts = [Int](repeating: 0, count: 4)
        for i in kinds.indices {
            switch kinds[i] {
            case 2 where hasSuper && !hasExplicitSuper: kinds[i] = 3
            case 4: kinds[i] = 2
            case 1 where hasSuper && !hasEfficiency && !hasMedium: kinds[i] = 2
            default: break
            }
            counts[Int(kinds[i])] += 1
        }
        var expected = [Int](repeating: 0, count: 4)
        for level in perfLevels { expected[Int(level.kind)] += level.count }
        let hasCompleteLevels = expected[1] + expected[2] + expected[3] == n
        if !hasCompleteLevels || counts == expected {
            return kinds
        }

        // When the perf levels account for every CPU, fall back to their CPU-ID order.
        var cursor = 0
        for level in perfLevels.reversed() {
            for _ in 0..<level.count {
                kinds[cursor] = level.kind
                cursor += 1
            }
        }
        return kinds
    }()

    static let activeClusterKinds: [UInt8] = {
        var present: UInt8 = 0
        for kind in clusterKinds { present |= 1 << kind }
        return [3, 2, 1].filter { (present & (1 << $0)) != 0 }
    }()

    static func hasClusterUsage(in values: [String: Double]) -> Bool {
        let superUsage = values["cpu.usage.s"] != nil
        let perfUsage = values["cpu.usage.p"] != nil
        let effUsage = values["cpu.usage.e"] != nil
        return superUsage ? perfUsage || effUsage : perfUsage && effUsage
    }

    private var previous: [UInt32] = []
    private var previousHost: (UInt32, UInt32, UInt32, UInt32)?
    private var lastCoreSample = -Double.infinity
    private var coreWarmup = 0
    private var hasCachedCores = false
    private var cachedEffUsage: Double?
    private var cachedPerfUsage: Double?
    private var cachedSuperUsage: Double?
    private var cores: [Double] = []
    private var keys: [String] = []
    private var lastLoadCheck = -Double.infinity
    private var cachedLoads: (Double, Double, Double) = (0, 0, 0)
    private var hasCachedLoads = false

    private mutating func sampleAggregate(into values: inout [String: Double]) {
        var load = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: load) / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &load) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(Self.hostPort, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return }
        let cur = (load.cpu_ticks.0, load.cpu_ticks.1, load.cpu_ticks.2, load.cpu_ticks.3)
        defer { previousHost = cur }
        guard let prev = previousHost else { return }
        let u = UInt64(cur.0 &- prev.0)
        let s = UInt64(cur.1 &- prev.1)
        let d = UInt64(cur.2 &- prev.2)
        let k = UInt64(cur.3 &- prev.3)
        let user = u + k
        let total = user + s + d
        guard total > 0 else { return }
        let denom = Double(total)
        values["cpu.usage"] = Double(user + s) / denom * 100
        values["cpu.user"] = Double(user) / denom * 100
        values["cpu.system"] = Double(s) / denom * 100
        if hasCachedCores {
            if let e = cachedEffUsage { values["cpu.usage.e"] = e }
            if let p = cachedPerfUsage { values["cpu.usage.p"] = p }
            if let sup = cachedSuperUsage { values["cpu.usage.s"] = sup }
            for i in cores.indices { values[keys[i]] = cores[i] }
        }
    }

    mutating func sample(
        into values: inout [String: Double],
        at now: Double,
        cadence: Double = 1,
        fastLoad: Bool = true,
        fastCores: Bool = true
    ) {
        let slowCoreInterval = 10.0 * max(1, cadence)
        let needPerCore = fastCores || coreWarmup < 2 || (now - lastCoreSample >= slowCoreInterval - 0.1)
        if needPerCore {
            var numCPU: natural_t = 0
            var info: processor_info_array_t?
            var infoCount: mach_msg_type_number_t = 0

            let kr = host_processor_info(Self.hostPort, PROCESSOR_CPU_LOAD_INFO,
                                         &numCPU, &info, &infoCount)
            if kr == KERN_SUCCESS, let base = info {
                defer {
                    vm_deallocate(mach_task_self_,
                                  vm_address_t(UInt(bitPattern: base)),
                                  vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
                }

                let n = Int(numCPU)
                if n > 0, Int(infoCount) >= n * Self.stateMax {
                    let ticks = UnsafeRawPointer(base).bindMemory(to: UInt32.self, capacity: Int(infoCount))
                    var sumU: UInt32 = 0, sumS: UInt32 = 0, sumD: UInt32 = 0, sumK: UInt32 = 0
                    for i in 0..<n {
                        let base = i * Self.stateMax
                        sumU &+= ticks[base]
                        sumS &+= ticks[base + 1]
                        sumD &+= ticks[base + 2]
                        sumK &+= ticks[base + 3]
                    }
                    previousHost = (sumU, sumS, sumD, sumK)
                    if previous.count != n * Self.stateMax {
                        previous = Array(UnsafeBufferPointer(start: ticks, count: n * Self.stateMax))
                        cores = Array(repeating: 0, count: n)
                        keys = (0..<n).map { "cpu.core." + String($0) }
                        lastCoreSample = now
                        if coreWarmup < 1 { coreWarmup = 1 }
                    } else {
                        let kinds = Self.clusterKinds
                        let hasClusters = kinds.count == n
                        var userTicks: UInt64 = 0, sysTicks: UInt64 = 0, totalTicks: UInt64 = 0
                        var effBusy: UInt64 = 0, effTotal: UInt64 = 0
                        var perfBusy: UInt64 = 0, perfTotal: UInt64 = 0
                        var superBusy: UInt64 = 0, superTotal: UInt64 = 0
                        for i in 0..<n {
                            let base = i * Self.stateMax
                            let u = UInt64(ticks[base] &- previous[base])
                            let s = UInt64(ticks[base + 1] &- previous[base + 1])
                            let d = UInt64(ticks[base + 2] &- previous[base + 2])
                            let k = UInt64(ticks[base + 3] &- previous[base + 3])
                            let busy = u + s + k, total = busy + d
                            cores[i] = total > 0 ? Double(busy) / Double(total) * 100 : 0
                            userTicks += u + k
                            sysTicks += s
                            totalTicks += total
                            if hasClusters {
                                switch kinds[i] {
                                case 1: effBusy += busy; effTotal += total
                                case 2: perfBusy += busy; perfTotal += total
                                case 3: superBusy += busy; superTotal += total
                                default: break
                                }
                            }
                        }
                        previous.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: ticks, count: $0.count) }
                        lastCoreSample = now
                        if coreWarmup < 2 { coreWarmup = 2 }
                        if totalTicks > 0 {
                            let denom = Double(totalTicks)
                            values["cpu.usage"] = Double(userTicks + sysTicks) / denom * 100
                            values["cpu.user"] = Double(userTicks) / denom * 100
                            values["cpu.system"] = Double(sysTicks) / denom * 100
                            cachedEffUsage = effTotal > 0 ? Double(effBusy) / Double(effTotal) * 100 : nil
                            cachedPerfUsage = perfTotal > 0 ? Double(perfBusy) / Double(perfTotal) * 100 : nil
                            cachedSuperUsage = superTotal > 0 ? Double(superBusy) / Double(superTotal) * 100 : nil
                            hasCachedCores = true
                            if let e = cachedEffUsage { values["cpu.usage.e"] = e }
                            if let p = cachedPerfUsage { values["cpu.usage.p"] = p }
                            if let sup = cachedSuperUsage { values["cpu.usage.s"] = sup }
                            for i in cores.indices { values[keys[i]] = cores[i] }
                        }
                    }
                }
            }
        } else {
            sampleAggregate(into: &values)
        }
        if !hasCachedLoads || now - lastLoadCheck >= (fastLoad ? 4.0 : 10.0) {
            var loads: (Double, Double, Double) = (0, 0, 0)
            let ok = withUnsafeMutablePointer(to: &loads) { ptr in
                ptr.withMemoryRebound(to: Double.self, capacity: 3) { getloadavg($0, 3) }
            }
            if ok == 3 {
                cachedLoads = loads
                hasCachedLoads = true
                lastLoadCheck = now
            }
        }
        if hasCachedLoads {
            values["cpu.load1"] = cachedLoads.0
            values["cpu.load5"] = cachedLoads.1
            values["cpu.load15"] = cachedLoads.2
        }
    }
}
