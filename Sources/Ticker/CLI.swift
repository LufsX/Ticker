import AppKit
import Foundation
import os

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
      --awake [on|off|toggle|status]
                                    Keep Mac awake (options: --minutes N | --seconds N [max 7d],
                                    --display | --no-display, --min-battery PCT, --pid PID, --json)
      --open [page]                 Open popover or dashboard in running Ticker
                                    (overview|dashboard|ports|processes|history|settings)
      --ports [options]             List active network ports (--dev, --listening, --all, --json)
      --processes [options]         List top processes (--top N, --sort cpu|mem|io|wakeups,
                                    --interval <ms>, --json)
      --sample [count] [ms] ...     Stream hardware metrics as JSON lines (default: 5 samples, 1000 ms;
                                    options: --once, --metrics k1,k2,...)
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
        case "--awake", "awake":
            runAwake(Array(args.dropFirst()))
            return true
        case "--open", "open":
            runOpen(Array(args.dropFirst()))
            return true
        case "--ports", "ports":
            runPorts(Array(args.dropFirst()))
            return true
        case "--processes", "processes":
            runProcesses(Array(args.dropFirst()))
            return true
        case "--sample", "sample":
            runSample(Array(args.dropFirst()))
            return true
        case "--open-panel", "--dashboard", "--settings", "--history", "--open-ports", "--open-processes", "--allow-multiple":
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
        if let data = try? ConfigFile.encodeJSON(object) {
            writeLine(String(decoding: data, as: UTF8.self), flush: true)
        }
    }

    private static func postOpenPanel(_ page: String) {
        DistributedNotificationCenter.default().postNotificationName(
            openPanelNotification,
            object: nil,
            userInfo: ["page": page],
            deliverImmediately: true
        )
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
        else if args.contains("--open-ports") { page = "ports" }
        else if args.contains("--open-processes") { page = "processes" }
        else if args.contains("--open-panel") { page = "overview" }
        else { page = "dashboard" }
        postOpenPanel(page)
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
    private static func printAwakeStatus(_ payload: [String: Any], asJSON: Bool) {
        let active = payload["active"] as? Bool == true
        if asJSON {
            var out: [String: Any] = ["active": active]
            if active {
                if let d = payload["display"] { out["display"] = d }
                if let rem = payload["remainingSeconds"] {
                    out["remainingSeconds"] = rem
                } else if let exp = (payload["expiresAt"] as? NSNumber)?.doubleValue {
                    out["remainingSeconds"] = max(0, Int(ceil(exp - Date().timeIntervalSince1970)))
                }
                if let mb = payload["minBattery"] { out["minBattery"] = mb }
                if let wp = payload["watchedPID"] { out["watchedPID"] = wp }
                if let wn = payload["watchedName"] { out["watchedName"] = wn }
            }
            printJSON(out)
        } else if active {
            var parts = ["on"]
            if payload["display"] as? Bool == true { parts.append("display") }
            if let rem = (payload["remainingSeconds"] as? NSNumber)?.intValue {
                parts.append("remaining=\(rem)s")
            } else if let exp = (payload["expiresAt"] as? NSNumber)?.doubleValue {
                let rem = max(0, Int(ceil(exp - Date().timeIntervalSince1970)))
                parts.append("remaining=\(rem)s")
            }
            if let wp = (payload["watchedPID"] as? NSNumber)?.intValue {
                let wn = payload["watchedName"] as? String ?? ""
                parts.append("pid=\(wp)\(wn.isEmpty ? "" : "(\(wn))")")
            }
            if let mb = (payload["minBattery"] as? NSNumber)?.intValue {
                parts.append("minBattery=\(mb)%")
            }
            writeLine(parts.joined(separator: " "))
        } else {
            writeLine("off")
        }
    }

    @inline(never)
    private static func runAwake(_ tail: [String]) {
        let usage = "Usage: Ticker --awake [on|off|toggle|status] [--minutes N | --seconds N] [--display | --no-display] [--min-battery PCT] [--pid PID] [--json]"
        var mode: String?
        var asJSON = false
        var seconds: Double?
        var display: Bool?
        var minBatteryPresent = false
        var minBattery: Int = 0
        var pid: Int32?

        var idx = 0
        while idx < tail.count {
            let arg = tail[idx]
            switch arg {
            case "on", "off", "toggle", "status":
                guard mode == nil else { die("error: duplicate mode '\(arg)'\n\(usage)", code: 2) }
                mode = arg
            case "--json":
                asJSON = true
            case "--display":
                guard display == nil else { die("error: conflicting display flags\n\(usage)", code: 2) }
                display = true
            case "--no-display":
                guard display == nil else { die("error: conflicting display flags\n\(usage)", code: 2) }
                display = false
            case "--minutes", "-m":
                guard seconds == nil else { die("error: specify only one of --minutes or --seconds\n\(usage)", code: 2) }
                let mins = parseIntArg(tail, &idx, flag: arg, min: 1, usage: usage)
                let secs = Double(mins) * 60.0
                guard secs <= AwakeController.maxDurationSeconds else {
                    die("error: duration exceeds maximum of 7 days (10080 minutes)\n\(usage)", code: 2)
                }
                seconds = secs
            case "--seconds", "-s":
                guard seconds == nil else { die("error: specify only one of --minutes or --seconds\n\(usage)", code: 2) }
                let secs = parseIntArg(tail, &idx, flag: arg, min: 1, usage: usage)
                guard Double(secs) <= AwakeController.maxDurationSeconds else {
                    die("error: duration exceeds maximum of 7 days (604800 seconds)\n\(usage)", code: 2)
                }
                seconds = Double(secs)
            case "--min-battery":
                guard !minBatteryPresent else { die("error: duplicate --min-battery\n\(usage)", code: 2) }
                let pct = parseIntArg(tail, &idx, flag: arg, min: 0, usage: usage)
                guard pct == 0 || (5...95).contains(pct) else {
                    die("error: --min-battery must be 0 (disable) or 5..95\n\(usage)", code: 2)
                }
                minBatteryPresent = true
                minBattery = pct
            case "--pid":
                guard pid == nil else { die("error: duplicate --pid\n\(usage)", code: 2) }
                let p = parseIntArg(tail, &idx, flag: arg, min: 1, usage: usage)
                guard let pid32 = Int32(exactly: p), pid32 > 0 else {
                    die("error: PID '\(p)' is out of range\n\(usage)", code: 2)
                }
                pid = pid32
            default:
                die("error: unknown option '\(arg)'\n\(usage)", code: 2)
            }
            idx += 1
        }

        let hasModifiers = seconds != nil || display != nil || minBatteryPresent || pid != nil
        let resolvedMode = mode ?? (hasModifiers ? "on" : "status")
        if (resolvedMode == "status" || resolvedMode == "off") && hasModifiers {
            die("error: '\(resolvedMode)' cannot be combined with duration, display, battery, or pid options\n\(usage)", code: 2)
        }

        if resolvedMode == "status" {
            let snapshot = AwakeController.readCLIStateSnapshot() ?? ["active": false]
            printAwakeStatus(snapshot, asJSON: asJSON)
            return
        }

        guard hasRunningApp() else {
            die("error: Ticker.app is not running (launch Ticker first to keep the power assertion alive)")
        }
        let requestID = UUID().uuidString
        var info: [String: Any] = ["mode": resolvedMode, "requestID": requestID]
        if let seconds { info["seconds"] = seconds }
        if let display { info["display"] = display }
        if minBatteryPresent {
            info["minBatteryPresent"] = true
            info["minBattery"] = minBattery
        }
        if let pid { info["pid"] = Int(pid) }

        let center = DistributedNotificationCenter.default()
        let replyLock = OSAllocatedUnfairLock<Data?>(initialState: nil)
        let token = center.addObserver(forName: AwakeController.cliAwakeReplyNotification, object: requestID, queue: .main) { note in
            guard let raw = note.userInfo else { return }
            var clean: [String: Any] = [:]
            for (k, v) in raw {
                if let key = k as? String { clean[key] = v }
            }
            if let data = try? JSONSerialization.data(withJSONObject: clean) {
                replyLock.withLock { $0 = data }
            }
        }
        defer { center.removeObserver(token) }

        center.postNotificationName(
            AwakeController.cliAwakeNotification,
            object: AwakeController.configKey,
            userInfo: info,
            deliverImmediately: true
        )
        let deadline = Date(timeIntervalSinceNow: 1.5)
        while replyLock.withLock({ $0 == nil }) && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        }
        guard let replyData = replyLock.withLock({ $0 }),
              let replyPayload = (try? JSONSerialization.jsonObject(with: replyData)) as? [String: Any] else {
            die("error: no running Ticker instance matched config '\(AwakeController.configKey)'")
        }
        if replyPayload["ok"] as? Bool != true {
            let err = (replyPayload["error"] as? String) ?? "awake request rejected"
            die("error: \(err)")
        }
        printAwakeStatus(replyPayload, asJSON: asJSON)
    }

    @inline(never)
    private static func runOpen(_ tail: [String]) {
        let page = (tail.first ?? "overview").lowercased()
        guard tickerInDelimitedSet(page, "overview metrics dashboard ports processes history settings") else {
            die("Usage: Ticker --open [overview|dashboard|ports|processes|history|settings]", code: 2)
        }
        if hasRunningApp() {
            postOpenPanel(page)
            return
        }
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            die("error: Ticker.app is not running")
        }
        let launchFlag: String
        switch page {
        case "dashboard": launchFlag = "--dashboard"
        case "ports": launchFlag = "--open-ports"
        case "processes": launchFlag = "--open-processes"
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

    // MARK: - Formatting & Argument Helpers

    @inline(never)
    private static func nextArg(_ tail: [String], _ idx: inout Int, flag: String, usage: String) -> String {
        guard idx + 1 < tail.count else {
            die("error: missing value for \(flag)\n\(usage)", code: 2)
        }
        idx += 1
        return tail[idx]
    }

    @inline(never)
    private static func parseIntArg(_ tail: [String], _ idx: inout Int, flag: String, min: Int, usage: String) -> Int {
        let raw = nextArg(tail, &idx, flag: flag, usage: usage)
        guard let v = Int(raw), v >= min else {
            die("error: invalid value '\(raw)' for \(flag) (expected integer >= \(min))\n\(usage)", code: 2)
        }
        return v
    }

    @inline(never)
    private static func printTable(
        _ rows: [[String]],
        rightAlign: UInt8 = 0,
        minWidths: [Int] = [],
        maxWidths: [Int] = []
    ) {
        guard let first = rows.first, !first.isEmpty else { return }
        let cols = first.count
        var widths = (0..<cols).map { $0 < minWidths.count ? minWidths[$0] : 0 }
        for row in rows {
            for i in 0..<min(cols, row.count) {
                let w = max(widths[i], row[i].count)
                widths[i] = i < maxWidths.count && maxWidths[i] > 0 ? min(maxWidths[i], w) : w
            }
        }
        for row in rows {
            var line = ""
            for i in 0..<min(cols, row.count) {
                if i > 0 { line += "  " }
                let cell = row[i]
                if i == cols - 1 {
                    line += cell
                } else {
                    let pad = max(0, widths[i] - cell.count)
                    let spaces = pad > 0 ? String(repeating: " ", count: pad) : ""
                    let alignRight = i < 8 && (rightAlign & (1 << UInt8(i))) != 0
                    line += alignRight ? (spaces + cell) : (cell + spaces)
                }
            }
            writeLine(line)
        }
    }

    // MARK: - --ports

    @inline(never)
    private static func runPorts(_ tail: [String]) {
        let usage = "Usage: Ticker --ports [--dev] [--listening] [--all] [--json]"
        var devOnly = false, listeningOnly = false, showAll = false, asJSON = false

        for arg in tail {
            switch arg {
            case "-h", "--help": writeLine(usage); return
            case "--dev": devOnly = true
            case "--listening": listeningOnly = true
            case "--all": showAll = true
            case "--json": asJSON = true
            default: die("error: unknown option '\(arg)'\n\(usage)", code: 2)
            }
        }

        let scanned = PortScanner().scan()
        let rows: [PortRow]
        if showAll && !devOnly && !listeningOnly {
            rows = scanned
        } else {
            let model = PortsModel()
            model.filters.listening = true
            model.filters.established = showAll
            model.filters.devOnly = devOnly
            model.update(scanned)
            rows = model.visibleRows
        }

        if asJSON {
            printJSON(rows.map { r -> [String: Any] in
                [
                    "pid": Int(r.pid), "uid": Int(r.uid), "name": r.name, "path": r.path,
                    "transport": r.transport, "state": r.state,
                    "localAddress": r.localAddress, "localPort": r.localPort, "local": r.localEndpoint,
                    "remoteAddress": r.remoteAddress, "remotePort": r.remotePort, "remote": r.remoteEndpoint,
                ]
            })
            return
        }

        guard !rows.isEmpty else { writeLine("(no matching ports)"); return }
        var table = [["PROTO", "LOCAL", "REMOTE", "STATE", "PID", "PROCESS"]]
        table.reserveCapacity(rows.count + 1)
        for r in rows {
            table.append([r.transport, r.localEndpoint, r.remoteEndpoint, r.state, String(r.pid), r.name])
        }
        printTable(table, rightAlign: 1 << 4, minWidths: [5, 16, 8, 5, 7], maxWidths: [5, 32, 32, 0, 7])
    }

    // MARK: - --processes

    @inline(never)
    private static func processSortKey(_ r: ProcessRow, sort: Int) -> Double {
        switch sort {
        case 1: return Double(r.memoryBytes)
        case 2: return r.diskReadPerSec + r.diskWritePerSec
        case 3: return r.wakeupsPerSec
        default: return r.cpuPercent
        }
    }

    @inline(never)
    private static func roundScale(_ v: Double, _ s: Double) -> Double { (v * s).rounded() / s }

    @inline(never)
    private static func runProcesses(_ tail: [String]) {
        let usage = "Usage: Ticker --processes [--top N] [--sort cpu|mem|io|wakeups] [--interval <ms>] [--json]"
        var top = 20, sort = 0, intervalMs = 300, asJSON = false, idx = 0

        while idx < tail.count {
            let arg = tail[idx]
            switch arg {
            case "-h", "--help": writeLine(usage); return
            case "--top", "-n": top = parseIntArg(tail, &idx, flag: arg, min: 1, usage: usage)
            case "--sort", "-s":
                let raw = nextArg(tail, &idx, flag: arg, usage: usage).lowercased()
                switch raw {
                case "cpu": sort = 0
                case "mem", "memory": sort = 1
                case "io", "disk": sort = 2
                case "wakeups", "wake": sort = 3
                default: die("error: unknown sort '\(raw)' (expected cpu|mem|io|wakeups)\n\(usage)", code: 2)
                }
            case "--interval", "-i": intervalMs = parseIntArg(tail, &idx, flag: arg, min: 50, usage: usage)
            case "--json": asJSON = true
            default: die("error: unknown option '\(arg)'\n\(usage)", code: 2)
            }
            idx += 1
        }

        let scanner = ProcessScanner()
        _ = scanner.scan(now: ProcessInfo.processInfo.systemUptime)
        Thread.sleep(forTimeInterval: Double(intervalMs) / 1000.0)
        guard var rows = scanner.scan(now: ProcessInfo.processInfo.systemUptime) else {
            die("error: failed to scan processes")
        }

        rows.sort { l, r in
            let a = processSortKey(l, sort: sort), b = processSortKey(r, sort: sort)
            if a != b { return a > b }
            let t1 = sort == 0 ? Double(l.memoryBytes) : l.cpuPercent
            let t2 = sort == 0 ? Double(r.memoryBytes) : r.cpuPercent
            return t1 != t2 ? t1 > t2 : l.pid < r.pid
        }

        let topRows = rows.prefix(top)
        if asJSON {
            printJSON(topRows.map { r -> [String: Any] in
                let io = r.diskReadPerSec + r.diskWritePerSec
                return [
                    "pid": Int(r.pid), "ppid": Int(r.ppid), "name": r.name,
                    "cpuPercent": roundScale(r.cpuPercent, 100), "memoryBytes": r.memoryBytes, "threads": r.threads,
                    "diskReadPerSec": roundScale(r.diskReadPerSec, 10), "diskWritePerSec": roundScale(r.diskWritePerSec, 10),
                    "diskIOPerSec": roundScale(io, 10), "wakeupsPerSec": roundScale(r.wakeupsPerSec, 10),
                ]
            })
            return
        }

        var table = [["PID", "CPU%", "MEM", "DISK I/O", "WAKE/S", "THR", "NAME"]]
        table.reserveCapacity(topRows.count + 1)
        for r in topRows {
            let tenths = Int((r.cpuPercent * 10).rounded())
            table.append([
                String(r.pid),
                "\(tenths / 10).\(abs(tenths % 10))%",
                MetricFormat.display("mem.used", Double(r.memoryBytes)),
                formatProcessDiskRate(r.diskReadPerSec + r.diskWritePerSec),
                formatProcessWakeups(r.wakeupsPerSec),
                String(r.threads),
                r.name,
            ])
        }
        printTable(table, rightAlign: 0x3F, minWidths: [7, 7, 9, 11, 8, 4])
    }

    // MARK: - --sample

    @inline(never)
    private static func runSample(_ tail: [String]) {
        let usage = "Usage: Ticker --sample [count] [ms] [--once] [--metrics k1,k2,...] [--interval <ms>]"
        var once = false, explicitCount: Int?, explicitMs: Int?, metricFilter: Set<String>?, positionals: [String] = [], idx = 0

        while idx < tail.count {
            let arg = tail[idx]
            switch arg {
            case "-h", "--help": writeLine(usage); return
            case "--once", "-1": once = true
            case "--metrics", "-m":
                let keys = nextArg(tail, &idx, flag: arg, usage: usage).split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                guard !keys.isEmpty else { die("error: --metrics requires at least one metric key\n\(usage)", code: 2) }
                metricFilter = (metricFilter ?? []).union(keys)
            case "--count", "-n": explicitCount = parseIntArg(tail, &idx, flag: arg, min: 1, usage: usage)
            case "--interval", "-i": explicitMs = parseIntArg(tail, &idx, flag: arg, min: 50, usage: usage)
            default:
                if arg.hasPrefix("-") { die("error: unknown option '\(arg)'\n\(usage)", code: 2) }
                positionals.append(arg)
            }
            idx += 1
        }

        let count = once ? 1 : (explicitCount ?? max(1, positionals.first.flatMap(Int.init) ?? 5))
        let posMs = (positionals.count >= 2 ? Int(positionals[1]) : (once ? positionals.first.flatMap(Int.init) : nil))
        let milliseconds = max(50, explicitMs ?? posMs ?? 1000)

        let providers = MetricProviders()
        _ = providers.sample(at: ProcessInfo.processInfo.systemUptime)
        for _ in 0..<count {
            Thread.sleep(forTimeInterval: Double(milliseconds) / 1000)
            var values = providers.sample(at: ProcessInfo.processInfo.systemUptime)
            values["thermal.state"] = Double(ProcessInfo.processInfo.thermalState.rawValue)
            if let metricFilter { values = values.filter { metricFilter.contains($0.key) } }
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

        while idx < tail.count {
            let arg = tail[idx]
            if parsingFlags {
                switch arg {
                case "-h", "--help": writeLine(usage); return
                case "--": parsingFlags = false
                case "-t", "--title": title = nextArg(tail, &idx, flag: arg, usage: usage)
                case "-b", "--body": body = nextArg(tail, &idx, flag: arg, usage: usage)
                case "-s", "--subtitle": subtitle = nextArg(tail, &idx, flag: arg, usage: usage)
                case "-a", "--action", "--state": action = nextArg(tail, &idx, flag: arg, usage: usage)
                case "-i", "--icon": icon = nextArg(tail, &idx, flag: arg, usage: usage)
                case "--no-icon": attachIcon = false
                case "--silent", "--no-sound": sound = false
                case "--sound": sound = true
                default:
                    if arg.hasPrefix("-") { die("error: unknown option \(arg)\n\(usage)", code: 2) }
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

        let event = AlertEvent(
            title: title,
            body: body,
            subtitle: subtitle,
            sound: sound,
            action: action.isEmpty ? nil : action,
            icon: icon.isEmpty ? nil : icon,
            attachIcon: attachIcon
        )

        if hasRunningApp() {
            DistributedNotificationCenter.default().postNotificationName(
                AlertNotifications.cliNotifyName,
                object: nil,
                userInfo: event.cliUserInfo(),
                deliverImmediately: true
            )
            return
        }

        guard Bundle.main.bundleURL.pathExtension == "app" else {
            die("error: Ticker.app is not running; launch Ticker.app or invoke Ticker.app/Contents/MacOS/Ticker --notify ...")
        }

        let result = AlertNotifications.sendSynchronously(event, timeout: 3.0)
        if !result.ok {
            die("error: \(result.message)")
        }
    }
}
