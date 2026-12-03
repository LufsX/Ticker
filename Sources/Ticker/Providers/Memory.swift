import Darwin
import Foundation

struct MemoryProvider {
    private static let host = mach_host_self()
    private static let total = Double(ProcessInfo.processInfo.physicalMemory)
    func sample(into values: inout [String: Double]) {
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vm) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(Self.host, HOST_VM_INFO64, $0, &count)
            }
        }
        let page = Double(vm_page_size)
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
        var size = MemoryLayout.size(ofValue: swap)
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            values["swap.used"] = Double(swap.xsu_used)
            values["swap.total"] = Double(swap.xsu_total)
        }
        var pressure: Int32 = 0
        size = MemoryLayout.size(ofValue: pressure)
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0) == 0 {
            values["mem.pressure"] = Double(pressure)
        }
    }
}
