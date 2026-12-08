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

    /// Resolved once per process from `IODeviceTree:/cpus` (`cluster-type`: "E" / "P"),
    /// falling back to `hw.perflevel1.physicalcpu` when DeviceTree lacks cluster tags.
    /// `1` = Efficiency core, `2` = Performance core.
    static let clusterKinds: [UInt8] = {
        var total: Int32 = 0
        var sz = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.physicalcpu", &total, &sz, nil, 0) == 0, total > 0 else { return [] }
        let n = Int(total)
        // 0 = unknown, 1 = E, 2 = P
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
                    if firstByte == UInt8(ascii: "E") { kinds[idx] = 1 }
                    else if firstByte == UInt8(ascii: "P") { kinds[idx] = 2 }
                }
            }
        }
        if kinds.contains(1) && kinds.contains(2) { return kinds }
        var eff: Int32 = 0, perf: Int32 = 0
        var s1 = MemoryLayout<Int32>.size, s2 = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel1.physicalcpu", &eff, &s1, nil, 0) == 0,
           sysctlbyname("hw.perflevel0.physicalcpu", &perf, &s2, nil, 0) == 0,
           eff > 0, perf > 0, Int(eff + perf) == n {
            for i in 0..<Int(eff) { kinds[i] = 1 }
            for i in Int(eff)..<n { kinds[i] = 2 }
            return kinds
        }
        return []
    }()

    private var previous: [UInt32] = []
    private var cores: [Double] = []
    private var keys: [String] = []
    private var lastLoadCheck = -Double.infinity
    private var cachedLoads: (Double, Double, Double) = (0, 0, 0)
    private var hasCachedLoads = false

    mutating func sample(into values: inout [String: Double], at now: Double, fastLoad: Bool = true) {
        var numCPU: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0

        let kr = host_processor_info(Self.hostPort, PROCESSOR_CPU_LOAD_INFO,
                                     &numCPU, &info, &infoCount)
        guard kr == KERN_SUCCESS, let base = info else { return }
        defer {
            vm_deallocate(mach_task_self_,
                          vm_address_t(UInt(bitPattern: base)),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }

        let n = Int(numCPU)
        guard n > 0 else { return }
        let ticks = UnsafeRawPointer(base).bindMemory(to: UInt32.self, capacity: Int(infoCount))

        guard Int(infoCount) >= n * Self.stateMax else { return }
        if previous.count != n * Self.stateMax {
            previous = Array(UnsafeBufferPointer(start: ticks, count: n * Self.stateMax))
            cores = Array(repeating: 0, count: n)
            keys = (0..<n).map { "cpu.core." + String($0) }
            return
        }
        let kinds = Self.clusterKinds
        let hasClusters = kinds.count == n
        var userTicks: UInt64 = 0, sysTicks: UInt64 = 0, totalTicks: UInt64 = 0
        var effBusy: UInt64 = 0, effTotal: UInt64 = 0
        var perfBusy: UInt64 = 0, perfTotal: UInt64 = 0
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
                if kinds[i] == 1 {
                    effBusy += busy; effTotal += total
                } else if kinds[i] == 2 {
                    perfBusy += busy; perfTotal += total
                }
            }
        }
        previous.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: ticks, count: $0.count) }
        guard totalTicks > 0 else { return }
        let denom = Double(totalTicks)
        values["cpu.usage"] = Double(userTicks + sysTicks) / denom * 100
        values["cpu.user"] = Double(userTicks) / denom * 100
        values["cpu.system"] = Double(sysTicks) / denom * 100
        if effTotal > 0 { values["cpu.usage.e"] = Double(effBusy) / Double(effTotal) * 100 }
        if perfTotal > 0 { values["cpu.usage.p"] = Double(perfBusy) / Double(perfTotal) * 100 }
        for i in cores.indices { values[keys[i]] = cores[i] }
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
