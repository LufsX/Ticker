import Foundation

/// Synchronous CLI utilities: hardware sampling and runner state control.
enum CLI {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--set-state") {
            let raw = (i + 1 < args.count ? args[i + 1] : "").trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                let baseline = try ConfigFile.contents()
                var doc = try ConfigFile.rawDocument(try baseline ?? ConfigFile.defaults())
                var menu = doc["menubar"] as? [String: Any] ?? [:]
                var runner = menu["runner"] as? [String: Any] ?? [:]
                if raw.isEmpty || raw.lowercased() == "auto" {
                    runner.removeValue(forKey: "activeState")
                } else {
                    runner["activeState"] = raw
                }
                menu["runner"] = runner
                doc["menubar"] = menu
                let data = try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                do { try ConfigFile.save(data, replacing: baseline) }
                catch is ConfigFile.Displaced {}
                print(raw.isEmpty || raw.lowercased() == "auto" ? "auto" : raw)
                fflush(stdout)
            } catch {
                fputs("error: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
            return true
        }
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
