import Foundation

/// Synchronous samples for comparison with system tools, using the GUI providers.
enum CLI {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--sample") else { return false }
        let count = i + 1 < args.count ? max(1, Int(args[i + 1]) ?? 5) : 5
        let milliseconds = i + 2 < args.count ? max(50, Int(args[i + 2]) ?? 1000) : 1000
        var cpu = CPUProvider(), net = NetworkProvider()
        let memory = MemoryProvider(), hardware = HardwareProvider()
        _ = cpu.sample()
        _ = net.sample()
        _ = hardware.sample(at: ProcessInfo.processInfo.systemUptime)
        for _ in 0..<count {
            Thread.sleep(forTimeInterval: Double(milliseconds) / 1000)
            let load = cpu.sample()
            var values = memory.sample()
            values.merge(net.sample()) { _, new in new }
            values.merge(hardware.sample(at: ProcessInfo.processInfo.systemUptime)) { _, new in new }
            if load.isMeasured {
                values["cpu.usage"] = 100 * load.total
                for (index, value) in load.cores.enumerated() { values["cpu.core." + String(index)] = value * 100 }
            }
            if let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) {
                print(String(decoding: data, as: UTF8.self))
                fflush(stdout)
            }
        }
        return true
    }
}
