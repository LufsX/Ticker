import Darwin

/// One CPU sample. All fractions are 0...1.
struct CPULoad {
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

    private var prevUser: UInt64 = 0
    private var prevSystem: UInt64 = 0
    private var prevIdle: UInt64 = 0
    private var prevNice: UInt64 = 0
    private var havePrev = false

    private var prevCoreBusy: [UInt64] = []
    private var prevCoreTotal: [UInt64] = []

    private var curCoreBusy: [UInt64] = []
    private var curCoreTotal: [UInt64] = []
    private var curCores: [Double] = []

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

        if curCoreBusy.count != n {
            curCoreBusy = Array(repeating: 0, count: n)
            curCoreTotal = Array(repeating: 0, count: n)
        }
        if curCores.count != n { curCores = Array(repeating: 0, count: n) }

        var sumUser: UInt64 = 0
        var sumSystem: UInt64 = 0
        var sumIdle: UInt64 = 0
        var sumNice: UInt64 = 0

        for i in 0..<n {
            let b = i * Self.stateMax
            let user = UInt64(ticks[b])
            let system = UInt64(ticks[b + 1])
            let idle = UInt64(ticks[b + 2])
            let nice = UInt64(ticks[b + 3])
            sumUser += user
            sumSystem += system
            sumIdle += idle
            sumNice += nice
            let busy = user + system + nice
            curCoreBusy[i] = busy
            curCoreTotal[i] = busy + idle
        }

        var load = CPULoad()
        if havePrev, prevCoreTotal.count == n {
            var busyDelta: UInt64 = 0
            var allDelta: UInt64 = 0
            for i in 0..<n {
                let db = curCoreBusy[i] &- prevCoreBusy[i]
                let dt = curCoreTotal[i] &- prevCoreTotal[i]
                // A counter reset (or absurd jump) means the delta is meaningless.
                if dt == 0 || dt > 0x4000_0000 {
                    curCores[i] = 0
                    continue
                }
                let frac = Double(db) / Double(dt)
                curCores[i] = frac > 1 ? 1 : (frac < 0 ? 0 : frac)
                busyDelta += db
                allDelta += dt
            }
            let dUser = sumUser &- prevUser
            let dSystem = sumSystem &- prevSystem
            let dIdle = sumIdle &- prevIdle
            let dNice = sumNice &- prevNice
            let dTotal = dUser + dSystem + dIdle + dNice
            if dTotal > 0 && dTotal <= 0x8000_0000 {
                let inv = 1.0 / Double(dTotal)
                load.user = Double(dUser) * inv
                load.system = Double(dSystem) * inv
                load.idle = Double(dIdle) * inv
                load.nice = Double(dNice) * inv
                load.total = 1 - load.idle
            }
            if allDelta > 0 { load.total = Double(busyDelta) / Double(allDelta) }
            load.cores = curCores
        } else {
            load.cores = curCores
        }

        prevUser = sumUser
        prevSystem = sumSystem
        prevIdle = sumIdle
        prevNice = sumNice
        prevCoreBusy = curCoreBusy
        prevCoreTotal = curCoreTotal
        havePrev = true
        return load
    }
}
