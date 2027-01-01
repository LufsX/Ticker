import Darwin
import Foundation
import Observation
import os

struct AlertEvent {
    let title: String
    let body: String
    let subtitle: String
    let sound: Bool
    let action: String?
    let icon: String?
    let attachIcon: Bool
    let metric: String?
    let ruleAction: String
    let target: String?
    let metricValue: Double?
    let op: String?
    let thresholdText: String?
    let isRecovery: Bool

    init(
        title: String,
        body: String,
        subtitle: String = "",
        sound: Bool,
        action: String? = nil,
        icon: String? = nil,
        attachIcon: Bool = true,
        metric: String? = nil,
        ruleAction: String = "notify",
        target: String? = nil,
        metricValue: Double? = nil,
        op: String? = nil,
        thresholdText: String? = nil,
        isRecovery: Bool = false
    ) {
        self.title = title
        self.body = body
        self.subtitle = subtitle
        self.sound = sound
        self.action = action
        self.icon = icon
        self.attachIcon = attachIcon
        self.metric = metric
        self.ruleAction = ruleAction
        self.target = target
        self.metricValue = metricValue
        self.op = op
        self.thresholdText = thresholdText
        self.isRecovery = isRecovery
    }

    init?(cliUserInfo info: [AnyHashable: Any]) {
        let title = (info["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let body = (info["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let subtitle = (info["subtitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty || !body.isEmpty else { return nil }
        let action = (info["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let icon = (info["icon"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            title: title.isEmpty ? "Ticker" : title,
            body: body,
            subtitle: subtitle,
            sound: (info["sound"] as? Bool) ?? true,
            action: (action?.isEmpty == false) ? action : nil,
            icon: (icon?.isEmpty == false) ? icon : nil,
            attachIcon: (info["attachIcon"] as? Bool) ?? true
        )
    }

    func cliUserInfo() -> [String: Any] {
        ConfigFile.jsonFields(
            ("title", title),
            ("body", body),
            ("subtitle", subtitle),
            ("sound", sound),
            ("attachIcon", attachIcon),
            ("action", action),
            ("icon", icon)
        )
    }
}

struct Rules {
    private enum State {
        case idle, pending(since: Double), fired(lastNotified: Double)
    }

    private static func sameRule(_ lhs: Config.Alert, _ rhs: Config.Alert) -> Bool {
        guard lhs.metric == rhs.metric,
              lhs.op == rhs.op,
              (lhs.duration ?? 0) == (rhs.duration ?? 0),
              lhs.action == rhs.action,
              lhs.target == rhs.target,
              (lhs.cooldown ?? 0) == (rhs.cooldown ?? 0),
              (lhs.notifyRecovery ?? false) == (rhs.notifyRecovery ?? false),
              (lhs.sound ?? false) == (rhs.sound ?? false) else { return false }
        switch (lhs.value, rhs.value) {
        case (.number(let a), .number(let b)): return a == b
        case (.text(let a), .text(let b)): return a.caseInsensitiveCompare(b) == .orderedSame
        default: return false
        }
    }

    private enum Op {
        case gt, lt, gte, lte, eq, neq, invalid
    }

    @inline(never)
    static func numericValue(forText text: String, metric: String) -> Double? {
        let low = text.lowercased()
        switch metric {
        case "mem.pressure":
            switch low {
            case "normal": return 1
            case "warning": return 2
            case "critical": return 4
            default: return nil
            }
        case "battery.state":
            switch low {
            case "battery": return 0
            case "charging": return 1
            case "ac": return 2
            default: return nil
            }
        case "thermal.state":
            switch low {
            case "nominal": return 0
            case "fair": return 1
            case "serious": return 2
            case "critical": return 3
            default: return nil
            }
        default:
            return nil
        }
    }

    private struct CompiledRule {
        let isSupported: Bool
        let isNotify: Bool
        let isPressureText: Bool
        let op: Op
        let threshold: Double

        init(metric: String, op rawOp: String, value: RuleValue, action: String = "notify") {
            self.isSupported = tickerInDelimitedSet(action, "notify preset awake command")
            self.isNotify = action == "notify"
            let parsedOp: Op
            switch rawOp {
            case ">": parsedOp = .gt
            case "<": parsedOp = .lt
            case ">=": parsedOp = .gte
            case "<=": parsedOp = .lte
            case "==": parsedOp = .eq
            case "!=": parsedOp = .neq
            default: parsedOp = .invalid
            }
            switch value {
            case .number(let number):
                op = parsedOp
                threshold = number
                isPressureText = false
            case .text(let text):
                isPressureText = metric == "mem.pressure"
                if let resolved = Rules.numericValue(forText: text, metric: metric) {
                    op = parsedOp
                    threshold = resolved
                } else {
                    op = .invalid
                    threshold = .nan
                }
            }
        }

        init(_ rule: Config.Alert) {
            self.init(metric: rule.metric, op: rule.op, value: rule.value, action: rule.action)
        }

        @inline(__always)
        func matches(_ sample: Double) -> Bool {
            if isPressureText, sample != 1 && sample != 2 && sample != 4 { return false }
            switch op {
            case .gt: return sample > threshold
            case .lt: return sample < threshold
            case .gte: return sample >= threshold
            case .lte: return sample <= threshold
            case .eq: return sample == threshold
            case .neq: return sample != threshold
            case .invalid: return false
            }
        }
    }

    private var previous: [Config.Alert] = []
    private var compiled: [CompiledRule] = []
    private var states: [State] = []

    var hasActiveAlert: Bool {
        states.contains { if case .fired = $0 { return true } else { return false } }
    }

    mutating func reset() {
        previous = []
        compiled.removeAll(keepingCapacity: true)
        states.removeAll(keepingCapacity: true)
    }

    mutating func evaluate(_ rules: [Config.Alert], values: [String: Double], at now: Double, muted: @autoclosure () -> Bool = false) -> [AlertEvent] {
        guard now.isFinite else { reset(); return [] }
        reconcile(rules)
        var events: [AlertEvent] = []
        for index in rules.indices {
            let rule = rules[index]
            let spec = compiled[index]
            guard spec.isSupported, let value = values[rule.metric], value.isFinite else {
                states[index] = .idle
                continue
            }
            if rule.action == "command" && !AlertCommandAuthorization.isAuthorized(command: rule.target ?? "") {
                states[index] = .idle
                continue
            }
            if !spec.matches(value) {
                if case .fired = states[index], rule.notifyRecovery == true, !muted() {
                    let name = MetricFormat.label(rule.metric).name
                    let current = Self.formattedValue(metric: rule.metric, value: value)
                    events.append(AlertEvent(
                        title: L("告警恢复 · %@", name),
                        body: L("%@已恢复正常（当前 %@）", name, current),
                        sound: false,
                        action: "happy",
                        metric: rule.metric,
                        ruleAction: "notify",
                        metricValue: value,
                        op: rule.op,
                        thresholdText: Self.formattedThreshold(rule: rule),
                        isRecovery: true
                    ))
                }
                states[index] = .idle
                continue
            }
            let duration = rule.duration ?? 0
            let cooldown = rule.cooldown ?? 0
            let start: Double
            switch states[index] {
            case .idle:
                start = now
            case .pending(let since):
                start = min(since, now)
            case .fired(let lastNotified):
                if cooldown > 0, now - lastNotified >= cooldown {
                    states[index] = .fired(lastNotified: now)
                    if !spec.isNotify || !muted() {
                        events.append(Self.triggeredEvent(rule: rule, value: value, duration: duration))
                    }
                }
                continue
            }
            if now - start >= duration {
                states[index] = .fired(lastNotified: now)
                if !spec.isNotify || !muted() {
                    events.append(Self.triggeredEvent(rule: rule, value: value, duration: duration))
                }
            } else {
                states[index] = .pending(since: start)
            }
        }
        return events
    }

    private static func formattedValue(metric: String, value: Double) -> String {
        if metric == "mem.pressure" {
            return TickerMeta.pressureInfo(value).label
        }
        if metric == "battery.state" {
            let state = Int(value.rounded())
            return state == 1 ? L("充电中") : (state == 2 ? L("电源供电") : L("使用电池"))
        }
        return MetricFormat.display(metric, value)
    }

    private static func formattedThreshold(rule: Config.Alert) -> String {
        switch rule.value {
        case .number(let number):
            return MetricFormat.display(rule.metric, number)
        case .text(let text):
            let low = text.lowercased()
            if rule.metric == "thermal.state" {
                switch low {
                case "nominal": return MetricFormat.display("thermal.state", 0)
                case "fair": return MetricFormat.display("thermal.state", 1)
                case "serious": return MetricFormat.display("thermal.state", 2)
                case "critical": return MetricFormat.display("thermal.state", 3)
                default: return text
                }
            }
            switch low {
            case "normal": return L("正常")
            case "warning": return L("警告")
            case "critical": return L("严重")
            case "battery": return L("使用电池")
            case "charging": return L("充电中")
            case "ac": return L("电源供电")
            default: return text
            }
        }
    }

    private static func triggeredEvent(rule: Config.Alert, value: Double, duration: Double) -> AlertEvent {
        let name = MetricFormat.label(rule.metric).name
        let current = formattedValue(metric: rule.metric, value: value)
        let threshold = formattedThreshold(rule: rule)
        let condBody: String
        if duration > 0, let seconds = Int(exactly: duration.rounded()) {
            condBody = L("%@当前 %@（条件 %@ %@，持续 %@）", name, current, rule.op, threshold, L10n.duration(seconds))
        } else {
            condBody = L("%@当前 %@（条件 %@ %@）", name, current, rule.op, threshold)
        }
        let target = rule.target?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String
        let body: String
        switch rule.action {
        case "preset":
            title = L("联动 · 切换预设 %@", target ?? "")
            body = condBody
        case "awake":
            title = L("联动 · 保持唤醒 (%@)", target ?? "on")
            body = condBody
        case "command":
            title = L("联动 · 执行本地命令")
            body = condBody
        default:
            title = "Ticker · " + name
            body = condBody
        }
        return AlertEvent(
            title: title,
            body: body,
            sound: rule.sound ?? false,
            action: "error",
            metric: rule.metric,
            ruleAction: rule.action,
            target: target,
            metricValue: value,
            op: rule.op,
            thresholdText: threshold
        )
    }

    private mutating func reconcile(_ rules: [Config.Alert]) {
        // Retaining the prior array makes matching storage a safe, constant-time fast path.
        if rules.count == previous.count, rules.withUnsafeBufferPointer({ current in
            previous.withUnsafeBufferPointer { $0.baseAddress == current.baseAddress }
        }) { return }

        var used = [Bool](repeating: false, count: previous.count)
        var nextStates: [State] = []
        var nextCompiled: [CompiledRule] = []
        nextStates.reserveCapacity(rules.count)
        nextCompiled.reserveCapacity(rules.count)
        for rule in rules {
            var matched: State = .idle
            for index in previous.indices where !used[index] && Self.sameRule(rule, previous[index]) {
                used[index] = true
                matched = states[index]
                break
            }
            nextStates.append(matched)
            nextCompiled.append(CompiledRule(rule))
        }
        states = nextStates
        compiled = nextCompiled
        previous = rules
    }

    static func matchesMetric(metric: String, op: String, value: RuleValue, sample: Double) -> Bool {
        CompiledRule(metric: metric, op: op, value: value).matches(sample)
    }
}

struct AlertHistoryEntry: Identifiable, Equatable {
    let id: UUID
    let timestamp: Date
    let metric: String
    let title: String
    let body: String
    let isRecovery: Bool

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        metric: String,
        title: String,
        body: String,
        isRecovery: Bool
    ) {
        self.id = id
        self.timestamp = timestamp
        self.metric = metric
        self.title = title
        self.body = body
        self.isRecovery = isRecovery
    }
}

private enum AlertMuteCache {
    private static let mutedUntilEpoch = OSAllocatedUnfairLock(initialState: 0.0)

    static func set(_ epoch: Double) {
        mutedUntilEpoch.withLock { $0 = epoch }
    }

    static func isMutedNow() -> Bool {
        let until = mutedUntilEpoch.withLock { $0 }
        return until > 0 && until > Date().timeIntervalSince1970
    }
}

@MainActor @Observable
final class AlertCenter {
    static let shared = AlertCenter()
    static let maxHistoryCount = 20

    private(set) var records: [AlertHistoryEntry] = []
    @ObservationIgnored private var mutedUntil: Date?
    @ObservationIgnored private var muteControlsVisible = 0
    private(set) var displayedMuteSeconds = 0

    private init() {}

    var isMuted: Bool {
        guard let until = mutedUntil else { return false }
        return until > Date()
    }

    var remainingMuteSeconds: Int {
        guard let until = mutedUntil else { return 0 }
        let remaining = until.timeIntervalSinceNow
        return remaining > 0 ? Int(ceil(remaining)) : 0
    }

    func mute(for seconds: TimeInterval) {
        let target: Date? = seconds > 0 ? Date().addingTimeInterval(seconds) : nil
        mutedUntil = target
        AlertMuteCache.set(target?.timeIntervalSince1970 ?? 0)
        refreshMuteDisplay()
    }

    func unmute() {
        mutedUntil = nil
        AlertMuteCache.set(0)
        refreshMuteDisplay()
    }

    func setMuteControlVisible(_ visible: Bool) {
        muteControlsVisible += visible ? 1 : -1
        if visible { refreshMuteDisplay() }
    }

    func refreshMuteDisplay() {
        guard muteControlsVisible > 0 else { return }
        let remaining = remainingMuteSeconds
        let display = remaining >= 60 ? ((remaining + 59) / 60) * 60 : remaining
        if displayedMuteSeconds != display { displayedMuteSeconds = display }
    }

    func record(_ event: AlertEvent) {
        let entry = AlertHistoryEntry(
            metric: event.metric ?? "",
            title: event.title,
            body: event.body,
            isRecovery: event.isRecovery
        )
        let index = records.firstIndex { $0.timestamp <= entry.timestamp } ?? records.endIndex
        records.insert(entry, at: index)
        if records.count > Self.maxHistoryCount {
            records.removeLast(records.count - Self.maxHistoryCount)
        }
    }

    func clearHistory() {
        records.removeAll(keepingCapacity: true)
    }

    nonisolated static func isMutedNow() -> Bool {
        AlertMuteCache.isMutedNow()
    }
}

/// Local-only machine authorization for alert shell commands. Stored strictly in UserDefaults
/// (never in config.json) so importing untrusted configs can never self-authorize execution.
private enum AlertCommandAuthRuntime {
    struct State: Sendable {
        var enabled: Bool
        var approvedCommands: Set<String>
        var generation: UInt64
    }

    static let enabledKey = "com.ticker.allowAlertCommands"
    static let approvedKey = "com.ticker.approvedAlertCommands"

    static let lock: OSAllocatedUnfairLock<State> = {
        let defaults = UserDefaults.standard
        let enabled = defaults.bool(forKey: enabledKey)
        let approved = Set(defaults.stringArray(forKey: approvedKey) ?? [])
        return OSAllocatedUnfairLock(initialState: State(enabled: enabled, approvedCommands: approved, generation: 1))
    }()
}

@MainActor @Observable
final class AlertCommandAuthorization {
    static let shared = AlertCommandAuthorization()

    private(set) var isEnabled: Bool
    private(set) var approvedCommands: Set<String>

    private init() {
        let state = AlertCommandAuthRuntime.lock.withLock { $0 }
        isEnabled = state.enabled
        approvedCommands = state.approvedCommands
    }

    nonisolated static var isEnabledNow: Bool {
        AlertCommandAuthRuntime.lock.withLock { $0.enabled }
    }

    nonisolated static var currentGeneration: UInt64 {
        AlertCommandAuthRuntime.lock.withLock { $0.generation }
    }

    nonisolated static func isAuthorized(command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return AlertCommandAuthRuntime.lock.withLock { $0.enabled && $0.approvedCommands.contains(trimmed) }
    }

    func isCommandApproved(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && approvedCommands.contains(trimmed)
    }

    func setEnabled(_ enabled: Bool, approving commands: [String] = []) {
        let cleaned = commands.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let updated: (enabled: Bool, approved: Set<String>) = AlertCommandAuthRuntime.lock.withLock { s in
            s.enabled = enabled
            if enabled {
                for cmd in cleaned { s.approvedCommands.insert(cmd) }
            }
            s.generation &+= 1
            return (s.enabled, s.approvedCommands)
        }
        isEnabled = updated.enabled
        approvedCommands = updated.approved
        persist(enabled: updated.enabled, approved: updated.approved)
        if !enabled {
            AlertCommandRunner.revokeRunning()
        }
    }

    func approve(commands: [String]) {
        let cleaned = commands.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        let updated: Set<String> = AlertCommandAuthRuntime.lock.withLock { s in
            for cmd in cleaned { s.approvedCommands.insert(cmd) }
            return s.approvedCommands
        }
        approvedCommands = updated
        persist(enabled: isEnabled, approved: updated)
    }

    func revokeAll() {
        AlertCommandAuthRuntime.lock.withLock { s in
            s.enabled = false
            s.approvedCommands.removeAll()
            s.generation &+= 1
        }
        isEnabled = false
        approvedCommands = []
        persist(enabled: false, approved: [])
        AlertCommandRunner.revokeRunning()
    }

    private func persist(enabled: Bool, approved: Set<String>) {
        let defaults = UserDefaults.standard
        defaults.set(enabled, forKey: AlertCommandAuthRuntime.enabledKey)
        defaults.set(Array(approved).sorted(), forKey: AlertCommandAuthRuntime.approvedKey)
    }
}

/// Runs opt-in local alert hook commands asynchronously inside an isolated POSIX process group,
/// enforcing queue bounds, generation checks, and full process-group termination on timeout or revocation.
enum AlertCommandRunner {
    private static let queue = DispatchQueue(label: "com.ticker.alert-command", qos: .utility)
    private static let maxPending = 4
    private static let timeoutSeconds: TimeInterval = 15

    private struct RunnerState: Sendable {
        var pendingCommands = Set<String>()
        var pendingCount = 0
        var activePGID: pid_t = 0
        var activeTaskID: UInt64 = 0
        var launchingTaskID: UInt64 = 0
        var revokeLaunching = false
        var terminating = false
        var nextTaskID: UInt64 = 0
    }

    private static let stateLock = OSAllocatedUnfairLock(initialState: RunnerState())

    static func revokeRunning() {
        let target: (pgid: pid_t, taskID: UInt64)? = stateLock.withLock { s in
            if s.launchingTaskID != 0 {
                s.revokeLaunching = true
            }
            guard s.activePGID > 0, s.activeTaskID != 0 else { return nil }
            return (s.activePGID, s.activeTaskID)
        }
        guard let target else { return }
        _ = Darwin.kill(-target.pgid, SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
            let stillActive = stateLock.withLock {
                $0.activeTaskID == target.taskID && $0.activePGID == target.pgid
            }
            if stillActive {
                _ = Darwin.kill(-target.pgid, SIGKILL)
            }
        }
    }

    static func terminateAllNow() {
        let target: pid_t = stateLock.withLock { s in
            s.terminating = true
            if s.launchingTaskID != 0 { s.revokeLaunching = true }
            return s.activePGID
        }
        guard target > 0 else { return }
        _ = Darwin.kill(-target, SIGTERM)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        while ProcessInfo.processInfo.systemUptime < deadline {
            if Darwin.kill(-target, 0) == -1 && errno == ESRCH { return }
            usleep(10_000)
        }
        _ = Darwin.kill(-target, SIGKILL)
    }

    static func run(command: String, event: AlertEvent, expectedGeneration: UInt64) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let taskID: UInt64? = stateLock.withLock { s in
            guard !s.terminating, s.pendingCount < maxPending, s.pendingCommands.insert(trimmed).inserted else {
                return nil
            }
            s.pendingCount += 1
            s.nextTaskID &+= 1
            return s.nextTaskID
        }
        guard let taskID else {
            NSLog("Ticker alert command skipped (duplicate or queue full)")
            return
        }

        queue.async {
            defer {
                stateLock.withLock { s in
                    s.pendingCommands.remove(trimmed)
                    s.pendingCount = max(0, s.pendingCount - 1)
                }
            }
            guard AlertCommandAuthorization.currentGeneration == expectedGeneration,
                  AlertCommandAuthorization.isAuthorized(command: trimmed) else {
                return
            }
            executeInProcessGroup(command: trimmed, event: event, taskID: taskID, expectedGeneration: expectedGeneration)
        }
    }

    /// Terminates any lingering descendants in `-pgid` while `childPID` is still unreaped (so PGID cannot be reused).
    private static func drainProcessGroup(_ pgid: pid_t, graceSeconds: TimeInterval) {
        _ = Darwin.kill(-pgid, SIGTERM)
        let deadline = ProcessInfo.processInfo.systemUptime + graceSeconds
        while ProcessInfo.processInfo.systemUptime < deadline {
            if Darwin.kill(-pgid, 0) == -1 && errno == ESRCH { return }
            usleep(15_000)
        }
        if Darwin.kill(-pgid, 0) == 0 || errno == EPERM {
            _ = Darwin.kill(-pgid, SIGKILL)
        }
    }

    private static func executeInProcessGroup(command: String, event: AlertEvent, taskID: UInt64, expectedGeneration: UInt64) {
        let started = ProcessInfo.processInfo.systemUptime
        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else { return }
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else { return }
        defer { posix_spawnattr_destroy(&attr) }
        let flags: Int16 = Int16(POSIX_SPAWN_SETPGROUP)
        posix_spawnattr_setflags(&attr, flags)
        posix_spawnattr_setpgroup(&attr, 0)

        var env = ProcessInfo.processInfo.environment
        if let metric = event.metric { env["TICKER_ALERT_METRIC"] = metric }
        if let val = event.metricValue, val.isFinite { env["TICKER_ALERT_VALUE"] = String(val) }
        if let op = event.op { env["TICKER_ALERT_OP"] = op }
        if let threshold = event.thresholdText { env["TICKER_ALERT_THRESHOLD"] = threshold }
        env["TICKER_ALERT_RECOVERY"] = event.isRecovery ? "1" : "0"

        let argvStrings = ["/bin/zsh", "-lc", command]
        let envStrings = env.map { "\($0.key)=\($0.value)" }
        let cArgv = argvStrings.map { strdup($0) } + [nil]
        let cEnvp = envStrings.map { strdup($0) } + [nil]
        defer {
            for ptr in cArgv { free(ptr) }
            for ptr in cEnvp { free(ptr) }
        }

        // Atomically check authorization & register launch-in-flight so revokeRunning() never misses a spawn.
        let allowedToSpawn: Bool = stateLock.withLock { s in
            guard !s.terminating,
                  AlertCommandAuthorization.currentGeneration == expectedGeneration,
                  AlertCommandAuthorization.isAuthorized(command: command) else {
                return false
            }
            s.launchingTaskID = taskID
            s.revokeLaunching = false
            return true
        }
        guard allowedToSpawn else { return }

        var spawnedPID: pid_t = 0
        let rc = posix_spawn(&spawnedPID, "/bin/zsh", &fileActions, &attr, cArgv, cEnvp)
        guard rc == 0, spawnedPID > 0 else {
            stateLock.withLock { s in
                if s.launchingTaskID == taskID {
                    s.launchingTaskID = 0
                    s.revokeLaunching = false
                }
            }
            NSLog("Ticker alert task #%llu failed to spawn (errno=%d)", taskID, rc)
            return
        }
        let childPID = spawnedPID

        let revokedDuringLaunch: Bool = stateLock.withLock { s in
            let revoked = s.revokeLaunching
                || s.terminating
                || AlertCommandAuthorization.currentGeneration != expectedGeneration
                || !AlertCommandAuthorization.isAuthorized(command: command)
            s.launchingTaskID = 0
            s.revokeLaunching = false
            s.activeTaskID = taskID
            s.activePGID = childPID
            return revoked
        }

        let timedOut = OSAllocatedUnfairLock(initialState: false)
        let killer = DispatchWorkItem {
            let active = stateLock.withLock { $0.activeTaskID == taskID && $0.activePGID == childPID }
            guard active else { return }
            timedOut.withLock { $0 = true }
            _ = Darwin.kill(-childPID, SIGTERM)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
                let stillActive = stateLock.withLock { $0.activeTaskID == taskID && $0.activePGID == childPID }
                if stillActive {
                    _ = Darwin.kill(-childPID, SIGKILL)
                }
            }
        }
        if revokedDuringLaunch {
            _ = Darwin.kill(-childPID, SIGTERM)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0, execute: killer)
        } else {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: killer)
        }

        // Wait without reaping first so childPID/PGID cannot be reused while we drain descendants.
        var siginfo = siginfo_t()
        while waitid(P_PID, id_t(childPID), &siginfo, WEXITED | WNOWAIT) == -1 && errno == EINTR {}
        killer.cancel()
        drainProcessGroup(childPID, graceSeconds: 0.4)

        var status: Int32 = 0
        while waitpid(childPID, &status, 0) == -1 && errno == EINTR {}
        stateLock.withLock { s in
            if s.activeTaskID == taskID {
                s.activeTaskID = 0
                s.activePGID = 0
            }
        }

        let elapsed = ProcessInfo.processInfo.systemUptime - started
        if revokedDuringLaunch {
            NSLog("Ticker alert task #%llu cancelled on revocation in %.2fs", taskID, elapsed)
        } else if timedOut.withLock({ $0 }) {
            NSLog("Ticker alert task #%llu timed out after %.1fs", taskID, elapsed)
        } else {
            let exitCode = (status & 0x7f) == 0 ? ((status >> 8) & 0xff) : -(status & 0x7f)
            NSLog("Ticker alert task #%llu exited (%d) in %.2fs", taskID, exitCode, elapsed)
        }
    }
}
