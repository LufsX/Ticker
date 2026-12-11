import Darwin
import Foundation
import Observation

struct AlertEvent {
    let title: String
    let body: String
    let subtitle: String
    let sound: Bool
    let action: String?
    let icon: String?
    let attachIcon: Bool
    let metric: String?
    let target: String?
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
        target: String? = nil,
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
        self.target = target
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
        let isNotify: Bool
        let isPressureText: Bool
        let op: Op
        let threshold: Double

        init(metric: String, op rawOp: String, value: RuleValue, isNotify: Bool = true) {
            self.isNotify = isNotify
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
            self.init(metric: rule.metric, op: rule.op, value: rule.value, isNotify: rule.action == "notify")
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
            guard spec.isNotify, let value = values[rule.metric], value.isFinite else {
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
                    if !muted() {
                        events.append(Self.triggeredEvent(rule: rule, value: value, duration: duration))
                    }
                }
                continue
            }
            if now - start >= duration {
                states[index] = .fired(lastNotified: now)
                if !muted() {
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
        let body: String
        if duration > 0, let seconds = Int(exactly: duration.rounded()) {
            body = L("%@当前 %@（条件 %@ %@，持续 %@）", name, current, rule.op, threshold, L10n.duration(seconds))
        } else {
            body = L("%@当前 %@（条件 %@ %@）", name, current, rule.op, threshold)
        }
        return AlertEvent(
            title: "Ticker · " + name,
            body: body,
            sound: rule.sound ?? false,
            action: "error",
            metric: rule.metric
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
    private static var lock = os_unfair_lock()
    private static var mutedUntilEpoch: Double = 0

    static func set(_ epoch: Double) {
        os_unfair_lock_lock(&lock)
        mutedUntilEpoch = epoch
        os_unfair_lock_unlock(&lock)
    }

    static func isMutedNow() -> Bool {
        os_unfair_lock_lock(&lock)
        let until = mutedUntilEpoch
        os_unfair_lock_unlock(&lock)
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
