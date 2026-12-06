import AppKit
import Foundation

/// Lightweight synchronous CLI for scripting, notifications, icon/preset control, and hardware sampling.
@MainActor
enum CLI {
    nonisolated static let openPanelNotification = Notification.Name("com.ticker.app.cli.open")

    private static let helpBody = """

    Usage: Ticker <command> [options]

    Commands:
      --version, -v                 Show full build version
      --help, -h                    Show this help message
      --icons [id] [--json]         List all built-in & library icon IDs (pass <id> to list pet pack actions)
      --notify <title> [body] ...   Send a notification (options: --title, --body, --subtitle,
                                    --action <name>, --icon <id|path>, --no-icon, --silent)
      --set-state [name|auto]       Show, lock, or reset (auto) dynamic icon state (alias: --state)
      --runner [on|off|toggle]      Show or toggle menu bar dynamic icon
      --preset [name] [--json]      List or apply a saved / built-in menu bar preset (alias: --presets)
      --theme [system|light|dark]   Show or switch appearance theme
      --open [page]                 Open popover or dashboard in running Ticker
                                    (overview|dashboard|ports|processes|history|settings)
      --sample [count] [ms]         Stream hardware metrics as JSON lines (default: 5 samples, 1000 ms)
    """

    @inline(never)
    private static func writeLine(_ text: String, flush: Bool = false) {
        fputs(text, stdout)
        fputc(10, stdout)
        if flush { fflush(stdout) }
    }

    @inline(never)
    private static func die(_ message: String, code: Int32 = 1) -> Never {
        fputs(message, stderr)
        fputc(10, stderr)
        exit(code)
    }

    @inline(never)
    static func runIfRequested() -> Bool {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let first = args.first else { return false }

        switch first {
        case "-h", "--help", "help":
            writeLine("Ticker \(AppVersion.current.display) — macOS menu bar system monitor" + helpBody)
            return true
        case "-v", "--version", "version":
            writeLine(AppVersion.current.display)
            return true
        case "--icons", "--list-icons", "icons":
            runIcons(Array(args.dropFirst()))
            return true
        case "--notify", "notify":
            runNotify(Array(args.dropFirst()))
            return true
        case "--set-state", "--state", "state":
            runSetState(Array(args.dropFirst()))
            return true
        case "--runner", "runner":
            runRunner(Array(args.dropFirst()))
            return true
        case "--preset", "--presets", "preset", "presets":
            runPreset(Array(args.dropFirst()))
            return true
        case "--theme", "theme":
            runTheme(Array(args.dropFirst()))
            return true
        case "--open", "open":
            runOpen(Array(args.dropFirst()))
            return true
        case "--sample", "sample":
            runSample(Array(args.dropFirst()))
            return true
        case "--open-panel", "--dashboard", "--settings", "--history", "--ports", "--processes", "--allow-multiple":
            return false
        default:
            if first.hasPrefix("-psn_") || first.hasPrefix("-NS") || first.hasPrefix("-Apple") {
                return false
            }
            die("error: unknown command '\(first)' (run `Ticker --help` for usage)", code: 2)
        }
    }

    // MARK: - Config Helpers

    @inline(never)
    private static func readConfig() -> Config {
        if let data = try? ConfigFile.contents(), let cfg = try? ConfigFile.decode(data) {
            return cfg
        }
        return Config()
    }

    @inline(never)
    @discardableResult
    private static func applyConfigAction(_ action: ConfigFile.QuickAction) -> String {
        do {
            return try ConfigFile.performQuickAction(action)
        } catch let d as ConfigFile.Displaced {
            _ = d
            return ""
        } catch {
            die("error: \(error.localizedDescription)")
        }
    }

    @inline(never)
    private static func printJSON(_ object: Any) {
        if let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) {
            writeLine(String(decoding: data, as: UTF8.self), flush: true)
        }
    }

    @inline(never)
    static func forwardToExistingInstanceIfNeeded() -> Bool {
        if ProcessInfo.processInfo.environment["TICKER_CONFIG"] != nil
            || CommandLine.arguments.contains("--allow-multiple") {
            return false
        }
        guard hasRunningApp() else { return false }
        let args = CommandLine.arguments
        let page: String
        if args.contains("--settings") { page = "settings" }
        else if args.contains("--history") { page = "history" }
        else if args.contains("--ports") { page = "ports" }
        else if args.contains("--processes") { page = "processes" }
        else if args.contains("--open-panel") { page = "overview" }
        else { page = "dashboard" }
        DistributedNotificationCenter.default().postNotificationName(
            openPanelNotification,
            object: nil,
            userInfo: ["page": page],
            deliverImmediately: true
        )
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.06))
        return true
    }

    @inline(never)
    private static func hasRunningApp() -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.ticker.app"
        let myPID = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { $0.processIdentifier != myPID && !$0.isTerminated }
    }

    // MARK: - --icons

    @inline(never)
    private static func inspectLibraryIcon(at url: URL) -> (id: String, name: String, isPack: Bool, states: [String], actions: [String]) {
        let cliID = MenuBarRunner.cliID(forPath: url.lastPathComponent)
        let manifest = PetPack.loadManifest(in: url)
        let displayName = manifest?.displayName ?? MenuBarRunner.displayName(forStoredPath: url.lastPathComponent) ?? cliID
        let states = manifest.map(PetPack.orderedStates(in:)) ?? []
        let actions = manifest.map(PetPack.orderedAnimations(in:)) ?? []
        return (cliID, displayName, manifest != nil, states, actions)
    }

    @inline(never)
    private static func runIcons(_ tail: [String]) {
        _ = L10n.shared.setLanguage(readConfig().language)
        let asJSON = tail.contains("--json")
        let query = tail.first { !$0.hasPrefix("-") }?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let query, !query.isEmpty {
            if let style = RunnerStyle(rawValue: query.lowercased()), style != .custom {
                if asJSON {
                    printJSON(["id": style.rawValue, "name": style.title, "type": "builtin", "actions": [] as [String]])
                } else {
                    writeLine("\(style.rawValue)\t[builtin]\t\(style.title)")
                }
                return
            }
            guard let url = AlertNotifications.findLibraryAsset(matching: query) else {
                die("error: icon '\(query)' not found (run `Ticker --icons` to list available icons)")
            }
            let info = inspectLibraryIcon(at: url)
            let kind = info.isPack ? "petpack" : "asset"
            if asJSON {
                printJSON(["id": info.id, "name": info.name, "type": kind, "states": info.states, "actions": info.actions])
            } else {
                writeLine("\(info.id)\t[\(kind)]\t\(info.name)")
                if !info.states.isEmpty { writeLine("states:  \(info.states.joined(separator: ", "))") }
                if !info.actions.isEmpty { writeLine("actions: \(info.actions.joined(separator: ", "))") }
            }
            return
        }

        let builtinStyles = RunnerStyle.allCases.filter { $0 != .custom }
        let libraryItems = MenuBarRunner.sortedRunnerURLs().map(inspectLibraryIcon)

        if asJSON {
            printJSON([
                "builtin": builtinStyles.map { ["id": $0.rawValue, "name": $0.title, "type": "builtin"] },
                "library": libraryItems.map { [
                    "id": $0.id, "name": $0.name, "type": $0.isPack ? "petpack" : "asset", "actions": $0.actions
                ] as [String: Any] }
            ])
            return
        }

        writeLine("Built-in:")
        for b in builtinStyles {
            writeLine("  \(b.rawValue)\t\(b.title)")
        }
        writeLine("\nLibrary:")
        if libraryItems.isEmpty {
            writeLine("  (empty)")
        } else {
            for item in libraryItems {
                if item.isPack {
                    let preview = item.actions.prefix(6).joined(separator: ", ")
                    let suffix = item.actions.count > 6 ? ", ..." : ""
                    writeLine("  \(item.id)\t[petpack · \(item.actions.count)]\t\(item.name)\t(\(preview)\(suffix))")
                } else {
                    writeLine("  \(item.id)\t[asset]\t\(item.name)")
                }
            }
        }
    }

    // MARK: - --set-state / --runner / --preset / --theme / --open

    @inline(never)
    private static func runSetState(_ tail: [String]) {
        guard let rawArg = tail.first else {
            let current = readConfig().menubar.runner.activeState?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            writeLine(current.isEmpty ? "auto" : current)
            return
        }
        let applied = applyConfigAction(.runnerActiveState(rawArg))
        let resolved = rawArg.trimmingCharacters(in: .whitespacesAndNewlines)
        writeLine(applied.isEmpty ? ((resolved.isEmpty || resolved.lowercased() == "auto") ? "auto" : resolved) : applied)
    }

    @inline(never)
    private static func runRunner(_ tail: [String]) {
        guard let mode = tail.first?.lowercased() else {
            writeLine(readConfig().menubar.runner.enabled ? "on" : "off")
            return
        }
        let target: Bool?
        switch mode {
        case "on", "true", "1", "enable": target = true
        case "off", "false", "0", "disable": target = false
        case "toggle": target = nil
        default:
            die("Usage: Ticker --runner [on|off|toggle]", code: 2)
        }
        let res = applyConfigAction(.runnerEnabled(target))
        writeLine(res.isEmpty ? (readConfig().menubar.runner.enabled ? "on" : "off") : res)
    }

    @inline(never)
    private static func runPreset(_ tail: [String]) {
        let cfg = readConfig()
        _ = L10n.shared.setLanguage(cfg.language)
        let asJSON = tail.contains("--json")
        let name = tail.first { !$0.hasPrefix("-") }?.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedList = cfg.menubar.presets ?? []

        guard let name, !name.isEmpty else {
            let builtins = MenuBarPreset.allCases.map { ["id": $0.rawValue, "title": $0.title] }
            let saved = savedList.map { ["name": $0.name, "items": $0.items.count, "layout": $0.layout] as [String: Any] }
            if asJSON {
                printJSON(["saved": saved, "builtin": builtins])
                return
            }
            writeLine("Saved presets:")
            if savedList.isEmpty {
                writeLine("  (none)")
            } else {
                for p in savedList {
                    writeLine("  \(p.name)\t(\(p.items.count) items · \(p.layout))")
                }
            }
            writeLine("\nBuilt-in layouts:")
            for b in MenuBarPreset.allCases {
                writeLine("  \(b.rawValue)\t\(b.title)")
            }
            return
        }

        if let saved = savedList.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            applyConfigAction(.savedPreset(saved))
            writeLine(saved.name)
            return
        }

        if let builtin = MenuBarPreset.allCases.first(where: {
            $0.rawValue.caseInsensitiveCompare(name) == .orderedSame || $0.title == name
        }) {
            applyConfigAction(.builtinPreset(builtin))
            writeLine(builtin.rawValue)
            return
        }

        die("error: preset '\(name)' not found (run `Ticker --preset` to list presets)")
    }

    @inline(never)
    private static func runTheme(_ tail: [String]) {
        guard let next = tail.first?.lowercased() else {
            writeLine(readConfig().theme)
            return
        }
        guard next == "system" || next == "light" || next == "dark" else {
            die("Usage: Ticker --theme [system|light|dark]", code: 2)
        }
        applyConfigAction(.theme(next))
        writeLine(next)
    }

    @inline(never)
    private static func runOpen(_ tail: [String]) {
        let page = (tail.first ?? "overview").lowercased()
        guard tickerInDelimitedSet(page, "overview metrics dashboard ports processes history settings") else {
            die("Usage: Ticker --open [overview|dashboard|ports|processes|history|settings]", code: 2)
        }
        if hasRunningApp() {
            DistributedNotificationCenter.default().postNotificationName(
                openPanelNotification,
                object: nil,
                userInfo: ["page": page],
                deliverImmediately: true
            )
            return
        }
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            die("error: Ticker.app is not running")
        }
        let launchFlag: String
        switch page {
        case "dashboard": launchFlag = "--dashboard"
        case "ports": launchFlag = "--ports"
        case "processes": launchFlag = "--processes"
        case "history": launchFlag = "--history"
        case "settings": launchFlag = "--settings"
        default: launchFlag = "--open-panel"
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = [Bundle.main.bundleURL.path, "--args", launchFlag]
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            die("error: failed to launch Ticker.app: \(error.localizedDescription)")
        }
    }

    // MARK: - --sample

    @inline(never)
    private static func runSample(_ tail: [String]) {
        let count = tail.count >= 1 ? max(1, Int(tail[0]) ?? 5) : 5
        let milliseconds = tail.count >= 2 ? max(50, Int(tail[1]) ?? 1000) : 1000
        let providers = MetricProviders()
        _ = providers.sample(at: ProcessInfo.processInfo.systemUptime)
        for _ in 0..<count {
            Thread.sleep(forTimeInterval: Double(milliseconds) / 1000)
            let values = providers.sample(at: ProcessInfo.processInfo.systemUptime)
            if let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) {
                writeLine(String(decoding: data, as: UTF8.self), flush: true)
            }
        }
    }

    // MARK: - --notify

    @inline(never)
    private static func runNotify(_ tail: [String]) {
        let usage = """
        Usage: Ticker --notify <title> [body] [--action <name>] [--icon <pet|style|path>] [--silent]
               Ticker --notify --title <text> [--body <text>] [--subtitle <text>] [--action <name>] [--icon <pet|style|path>] [--no-icon] [--silent]
        """
        var title = "", body = "", subtitle = "", action = "", icon = ""
        var attachIcon = true, sound = true, parsingFlags = true
        var positionals: [String] = []
        var idx = 0

        func nextValue(for flag: String) -> String {
            guard idx + 1 < tail.count else {
                die("error: missing value for \(flag)\n\(usage)", code: 2)
            }
            idx += 1
            return tail[idx]
        }

        while idx < tail.count {
            let arg = tail[idx]
            if parsingFlags {
                switch arg {
                case "-h", "--help":
                    writeLine(usage)
                    return
                case "--":
                    parsingFlags = false
                case "-t", "--title": title = nextValue(for: arg)
                case "-b", "--body": body = nextValue(for: arg)
                case "-s", "--subtitle": subtitle = nextValue(for: arg)
                case "-a", "--action", "--state": action = nextValue(for: arg)
                case "-i", "--icon": icon = nextValue(for: arg)
                case "--no-icon": attachIcon = false
                case "--silent", "--no-sound": sound = false
                case "--sound": sound = true
                default:
                    if arg.hasPrefix("-") {
                        die("error: unknown option \(arg)\n\(usage)", code: 2)
                    }
                    positionals.append(arg)
                }
            } else {
                positionals.append(arg)
            }
            idx += 1
        }

        if title.isEmpty, let first = positionals.first {
            title = first
            positionals.removeFirst()
        }
        if body.isEmpty, !positionals.isEmpty {
            body = positionals.joined(separator: " ")
        }

        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        subtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        action = action.trimmingCharacters(in: .whitespacesAndNewlines)
        icon = icon.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !title.isEmpty || !body.isEmpty else {
            die("error: notification title or body is required\n\(usage)", code: 2)
        }
        if title.isEmpty { title = "Ticker" }

        if hasRunningApp() {
            var userInfo: [String: Any] = [
                "title": title,
                "body": body,
                "subtitle": subtitle,
                "sound": sound,
                "attachIcon": attachIcon
            ]
            if !action.isEmpty { userInfo["action"] = action }
            if !icon.isEmpty { userInfo["icon"] = icon }
            DistributedNotificationCenter.default().postNotificationName(
                AlertNotifications.cliNotifyName,
                object: nil,
                userInfo: userInfo,
                deliverImmediately: true
            )
            return
        }

        guard Bundle.main.bundleURL.pathExtension == "app" else {
            die("error: Ticker.app is not running; launch Ticker.app or invoke Ticker.app/Contents/MacOS/Ticker --notify ...")
        }

        let event = AlertEvent(
            title: title,
            body: body,
            subtitle: subtitle,
            sound: sound,
            action: action.isEmpty ? nil : action,
            icon: icon.isEmpty ? nil : icon,
            attachIcon: attachIcon
        )
        let result = AlertNotifications.sendSynchronously(event, timeout: 3.0)
        if !result.ok {
            die("error: \(result.message)")
        }
    }
}
