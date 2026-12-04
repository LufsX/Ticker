import Darwin
import Foundation

struct MemoryProvider {
    private static let host = mach_host_self()
    private static let total = Double(ProcessInfo.processInfo.physicalMemory)
    private static let pageSize = Double(vm_page_size)
    private static let swapMIB = resolveMIB("vm.swapusage")
    private static let pressureMIB = resolveMIB("kern.memorystatus_vm_pressure_level")

    private static func resolveMIB(_ name: String) -> [Int32]? {
        var mib = [Int32](repeating: 0, count: 4)
        var count = mib.count
        guard sysctlnametomib(name, &mib, &count) == 0, count > 0 else { return nil }
        return Array(mib.prefix(count))
    }

    private static func readSysctl<T>(_ mib: [Int32]?, fallback: String, into value: inout T) -> Bool {
        var size = MemoryLayout<T>.size
        return withUnsafeMutablePointer(to: &value) { dst in
            if var oid = mib {
                return sysctl(&oid, u_int(oid.count), dst, &size, nil, 0) == 0
            }
            return sysctlbyname(fallback, dst, &size, nil, 0) == 0
        }
    }

    func sample(into values: inout [String: Double]) {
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
        var swap = xsw_usage()
        if Self.readSysctl(Self.swapMIB, fallback: "vm.swapusage", into: &swap) {
            values["swap.used"] = Double(swap.xsu_used)
            values["swap.total"] = Double(swap.xsu_total)
        }
        var pressure: Int32 = 0
        if Self.readSysctl(Self.pressureMIB, fallback: "kern.memorystatus_vm_pressure_level", into: &pressure) {
            values["mem.pressure"] = Double(pressure)
        }
    }
}
