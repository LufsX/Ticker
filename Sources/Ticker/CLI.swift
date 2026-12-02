import Foundation

/// Synchronous samples for comparison with system tools, using the GUI providers.
enum CLI {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--sample") else { return false }
        let count = i + 1 < args.count ? max(1, Int(args[i + 1]) ?? 5) : 5
        let milliseconds = i + 2 < args.count ? max(50, Int(args[i + 2]) ?? 1000) : 1000
        let providers = MetricProviders()
        _ = providers.sample(at: ProcessInfo.processInfo.systemUptime)
        for _ in 0..<count {
            Thread.sleep(forTimeInterval: Double(milliseconds) / 1000)
            let values = providers.sample(at: ProcessInfo.processInfo.systemUptime)
            if let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) {
                print(String(decoding: data, as: UTF8.self))
                fflush(stdout)
            }
        }
        return true
    }
}
