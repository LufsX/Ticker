import Darwin

/// Reads `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` and turns the monotonic
/// tick counters into per-interval usage fractions.
///
/// Holds only the previous tick counters, so it must be sampled from a single
/// serial context (the Sampler queue) exactly once per interval.
struct CPUProvider {
    private static let stateMax = 4  // CPU_STATE_MAX
    private static let hostPort = mach_host_self()

    private var previous: [UInt32] = []
    private var cores: [Double] = []
    private var keys: [String] = []

    mutating func sample(into values: inout [String: Double]) {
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
        var userTicks: UInt64 = 0, sysTicks: UInt64 = 0, totalTicks: UInt64 = 0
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
        }
        previous.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: ticks, count: $0.count) }
        guard totalTicks > 0 else { return }
        let denom = Double(totalTicks)
        values["cpu.usage"] = Double(userTicks + sysTicks) / denom * 100
        values["cpu.user"] = Double(userTicks) / denom * 100
        values["cpu.system"] = Double(sysTicks) / denom * 100
        for i in cores.indices { values[keys[i]] = cores[i] }
        var loads: (Double, Double, Double) = (0, 0, 0)
        let ok = withUnsafeMutablePointer(to: &loads) { ptr in
            ptr.withMemoryRebound(to: Double.self, capacity: 3) { getloadavg($0, 3) }
        }
        if ok == 3 {
            values["cpu.load1"] = loads.0
            values["cpu.load5"] = loads.1
            values["cpu.load15"] = loads.2
        }
    }
}
