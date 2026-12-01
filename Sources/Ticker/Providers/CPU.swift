import Darwin

/// One CPU sample. All fractions are 0...1.
struct CPULoad {
    var isMeasured = false
    var total: Double = 0
    var user: Double = 0
    var system: Double = 0
    var nice: Double = 0
    var idle: Double = 1
    var cores: [Double] = []
}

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

    mutating func sample() -> CPULoad {
        var numCPU: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0

        let kr = host_processor_info(Self.hostPort, PROCESSOR_CPU_LOAD_INFO,
                                     &numCPU, &info, &infoCount)
        guard kr == KERN_SUCCESS, let base = info else { return CPULoad() }
        defer {
            vm_deallocate(mach_task_self_,
                          vm_address_t(UInt(bitPattern: base)),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }

        let n = Int(numCPU)
        guard n > 0 else { return CPULoad() }
        let ticks = UnsafeRawPointer(base).bindMemory(to: UInt32.self, capacity: Int(infoCount))

        guard Int(infoCount) >= n * Self.stateMax else { return CPULoad() }
        if previous.count != n * Self.stateMax {
            previous = Array(UnsafeBufferPointer(start: ticks, count: n * Self.stateMax))
            cores = Array(repeating: 0, count: n)
            return CPULoad(cores: cores)
        }
        var user: UInt64 = 0, system: UInt64 = 0, idle: UInt64 = 0, nice: UInt64 = 0
        for i in 0..<n {
            let base = i * Self.stateMax
            let u = UInt64(ticks[base] &- previous[base])
            let s = UInt64(ticks[base + 1] &- previous[base + 1])
            let d = UInt64(ticks[base + 2] &- previous[base + 2])
            let k = UInt64(ticks[base + 3] &- previous[base + 3])
            let total = u + s + d + k
            cores[i] = total > 0 ? Double(u + s + k) / Double(total) : 0
            user += u
            system += s
            idle += d
            nice += k
        }
        previous.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: ticks, count: $0.count) }
        let total = Double(user + system + nice + idle)
        guard total > 0 else { return CPULoad() }
        return CPULoad(isMeasured: true, total: Double(user + system + nice) / total, user: Double(user) / total,
                       system: Double(system) / total, nice: Double(nice) / total,
                       idle: Double(idle) / total, cores: cores)
    }
}
