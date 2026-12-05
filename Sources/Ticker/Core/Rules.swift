struct AlertEvent {
    let title: String
    let body: String
    let subtitle: String
    let sound: Bool
    let action: String?
    let icon: String?
    let attachIcon: Bool

    init(
        title: String,
        body: String,
        subtitle: String = "",
        sound: Bool,
        action: String? = nil,
        icon: String? = nil,
        attachIcon: Bool = true
    ) {
        self.title = title
        self.body = body
        self.subtitle = subtitle
        self.sound = sound
        self.action = action
        self.icon = icon
        self.attachIcon = attachIcon
    }
}

struct Rules {
    private enum State {
        case idle, pending(since: Double), fired(lastNotified: Double)
    }

    private struct Identity: Hashable {
        let metric: String
        let op: String
        let number: Double?
        let text: String?
        let duration: Double
        let action: String
        let cooldown: Double
        let notifyRecovery: Bool
        let sound: Bool

        init(_ rule: Config.Alert) {
            metric = rule.metric
            op = rule.op
            duration = rule.duration ?? 0
            action = rule.action
            cooldown = rule.cooldown ?? 0
            notifyRecovery = rule.notifyRecovery ?? false
            sound = rule.sound ?? false
            switch rule.value {
            case .number(let value): number = value; text = nil
            case .text(let value): number = nil; text = value.lowercased()
            }
        }
    }

    private var previous: [Config.Alert] = []
    private var states: [State] = []

    var hasActiveAlert: Bool {
        states.contains { if case .fired = $0 { return true } else { return false } }
    }

    mutating func reset() {
        previous = []
        states.removeAll(keepingCapacity: true)
    }

    mutating func evaluate(_ rules: [Config.Alert], values: [String: Double], at now: Double) -> [AlertEvent] {
        guard now.isFinite else { reset(); return [] }
        reconcile(rules)
        var events: [AlertEvent] = []
        for (index, rule) in rules.enumerated() {
            guard rule.action == "notify", let value = values[rule.metric], value.isFinite else {
                states[index] = .idle
                continue
            }
            if !Self.matches(rule, sample: value) {
                if case .fired = states[index], rule.notifyRecovery == true {
                    let name = MetricFormat.label(rule.metric).name
                    let current = Self.formattedValue(metric: rule.metric, value: value)
                    events.append(AlertEvent(
                        title: L("告警恢复 · %@", name),
                        body: L("%@已恢复正常（当前 %@）", name, current),
                        sound: false,
                        action: "happy"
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
                    events.append(Self.triggeredEvent(rule: rule, value: value, duration: duration))
                }
                continue
            }
            if now - start >= duration {
                states[index] = .fired(lastNotified: now)
                events.append(Self.triggeredEvent(rule: rule, value: value, duration: duration))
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
        return MetricFormat.display(metric, value)
    }

    private static func formattedThreshold(rule: Config.Alert) -> String {
        switch rule.value {
        case .number(let number):
            return MetricFormat.display(rule.metric, number)
        case .text(let text):
            switch text.lowercased() {
            case "normal": return L("正常")
            case "warning": return L("警告")
            case "critical": return L("严重")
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
            action: "error"
        )
    }

    private mutating func reconcile(_ rules: [Config.Alert]) {
        // Retaining the prior array makes matching storage a safe, constant-time fast path.
        if rules.count == previous.count, rules.withUnsafeBufferPointer({ current in
            previous.withUnsafeBufferPointer { $0.baseAddress == current.baseAddress }
        }) { return }

        var available: [Identity: [State]] = [:]
        for index in previous.indices.reversed() {
            available[Identity(previous[index]), default: []].append(states[index])
        }
        states = rules.map { available[Identity($0)]?.popLast() ?? .idle }
        previous = rules
    }

    private static func matches(_ rule: Config.Alert, sample: Double) -> Bool {
        matchesMetric(metric: rule.metric, op: rule.op, value: rule.value, sample: sample)
    }

    static func matchesMetric(metric: String, op: String, value: RuleValue, sample: Double) -> Bool {
        let threshold: Double
        switch value {
        case .number(let number): threshold = number
        case .text(let text):
            let low = text.lowercased()
            if metric == "mem.pressure" {
                guard sample == 1 || sample == 2 || sample == 4 else { return false }
                switch low {
                case "normal": threshold = 1
                case "warning": threshold = 2
                case "critical": threshold = 4
                default: return false
                }
            } else if metric == "battery.state" {
                switch low {
                case "battery": threshold = 0
                case "charging": threshold = 1
                case "ac": threshold = 2
                default: return false
                }
            } else {
                return false
            }
        }
        switch op {
        case ">": return sample > threshold
        case "<": return sample < threshold
        case ">=": return sample >= threshold
        case "<=": return sample <= threshold
        case "==": return sample == threshold
        case "!=": return sample != threshold
        default: return false
        }
    }
}
