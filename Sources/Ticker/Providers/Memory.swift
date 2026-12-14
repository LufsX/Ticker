import Darwin
import Foundation

struct MemoryProvider {
    private struct MIB {
        var oids: (Int32, Int32, Int32, Int32) = (0, 0, 0, 0)
        var count: u_int = 0
    }

    private static let host = mach_host_self()
    private static let total = Double(ProcessInfo.processInfo.physicalMemory)
    private static let pageSize = Double(vm_page_size)
    private static let swapMIB = resolveMIB("vm.swapusage")
    private static let pressureMIB = resolveMIB("kern.memorystatus_vm_pressure_level")
    private static let pressureLevelMIB = resolveMIB("kern.memorystatus_level")

    private var lastSwapCheck = -Double.infinity
    private var cachedSwap: (used: Double, total: Double)?
    private var lastPressureCheck = -Double.infinity
    private var cachedPressure: Double?
    private var cachedPressurePct: Double?

    private static func resolveMIB(_ name: String) -> MIB? {
        var mib = MIB()
        var count = 4
        let rc = withUnsafeMutablePointer(to: &mib.oids) { ptr in
            ptr.withMemoryRebound(to: Int32.self, capacity: 4) {
                sysctlnametomib(name, $0, &count)
            }
        }
        guard rc == 0, count > 0, count <= 4 else { return nil }
        mib.count = u_int(count)
        return mib
    }

    private static func readSysctl<T>(_ mib: MIB?, fallback: String, into value: inout T) -> Bool {
        var size = MemoryLayout<T>.size
        return withUnsafeMutablePointer(to: &value) { dst in
            if var local = mib {
                return withUnsafeMutablePointer(to: &local.oids) { ptr in
                    ptr.withMemoryRebound(to: Int32.self, capacity: 4) {
                        sysctl($0, local.count, dst, &size, nil, 0) == 0
                    }
                }
            }
            return sysctlbyname(fallback, dst, &size, nil, 0) == 0
        }
    }

    mutating func sample(
        into values: inout [String: Double],
        at now: Double = 0,
        cadence: Double = 1,
        fastSwap: Bool = true,
        fastPressure: Bool = true
    ) {
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vm) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(Self.host, HOST_VM_INFO64, $0, &count)
            }
        }
        let page = Self.pageSize
        if result == KERN_SUCCESS {
            let app = max(0, Double(vm.internal_page_count) - Double(vm.purgeable_count)) * page
            let wired = Double(vm.wire_count) * page
            let compressed = Double(vm.compressor_page_count) * page
            let used = app + wired + compressed
            values["mem.app"] = app
            values["mem.wired"] = wired
            values["mem.compressed"] = compressed
            values["mem.used"] = used
            if Self.total > 0 {
                values["mem.total"] = Self.total
                values["mem.pct"] = 100 * used / Self.total
            }
            values["mem.physicalUsed"] = (Double(vm.active_count) + Double(vm.inactive_count) + Double(vm.wire_count) + Double(vm.compressor_page_count)) * page
        }
        let slowInterval = 10.0 * max(1, cadence)
        let fastInterval = max(2.0, cadence)
        let swapInterval = fastSwap ? fastInterval : slowInterval
        if cachedSwap == nil || now - lastSwapCheck >= swapInterval - 0.1 {
            var swap = xsw_usage()
            if Self.readSysctl(Self.swapMIB, fallback: "vm.swapusage", into: &swap) {
                cachedSwap = (Double(swap.xsu_used), Double(swap.xsu_total))
                lastSwapCheck = now
            }
        }
        if let swap = cachedSwap {
            values["swap.used"] = swap.used
            values["swap.total"] = swap.total
        }
        let pressureInterval = fastPressure ? fastInterval : slowInterval
        if now - lastPressureCheck >= pressureInterval - 0.1 {
            cachedPressure = nil
            cachedPressurePct = nil
            var pressure: Int32 = 0
            if Self.readSysctl(Self.pressureMIB, fallback: "kern.memorystatus_vm_pressure_level", into: &pressure) {
                cachedPressure = Double(pressure)
            }
            var freeLevel: Int32 = 0
            if Self.readSysctl(Self.pressureLevelMIB, fallback: "kern.memorystatus_level", into: &freeLevel),
               (0...100).contains(freeLevel) {
                cachedPressurePct = 100 - Double(freeLevel)
            }
            lastPressureCheck = now
        }
        if let pressure = cachedPressure {
            values["mem.pressure"] = pressure
        }
        if let pressurePct = cachedPressurePct {
            values["mem.pressurePct"] = pressurePct
        }
    }
}
