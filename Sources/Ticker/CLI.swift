import Darwin
import Foundation

/// Headless probe mode: `Ticker --sample [count] [intervalMs]`.
///
/// Exists so every provider can be cross-checked against `top`/`vm_stat`/
/// `powermetrics` without a GUI or a screenshot. Uses a blocking loop, not a
/// timer — the GUI's single DispatchSourceTimer rule still holds.
enum CLI {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--sample") else { return false }

        var count = 5
        var intervalMs = 1000
        if idx + 1 < args.count, let v = Int(args[idx + 1]) { count = max(v, 1) }
        if idx + 2 < args.count, let v = Int(args[idx + 2]) { intervalMs = max(v, 50) }

        var cpu = CPUProvider()
        _ = cpu.sample()  // prime the delta baseline

        for i in 0..<count {
            if i > 0 { usleep(useconds_t(intervalMs) * 1000) }
            let load = cpu.sample()
            let cores = load.cores.map { String(format: "%.0f", $0 * 100) }.joined(separator: ",")
            print(String(format: "t=%d cpu=%.1f%% user=%.1f%% sys=%.1f%% idle=%.1f%% cores=[%@]",
                         i, load.total * 100, load.user * 100,
                         load.system * 100, load.idle * 100, cores))
            fflush(stdout)
        }
        return true
    }
}
