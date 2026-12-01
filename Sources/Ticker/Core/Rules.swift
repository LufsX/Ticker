struct Rules {
    private enum State {
        case idle, pending(since: Double), fired
    }

    private struct Identity: Hashable {
        let metric: String
        let op: String
        let number: Double?
        let text: String?
        let duration: Double
        let action: String

        init(_ rule: Config.Alert) {
            metric = rule.metric
            op = rule.op
            duration = rule.duration ?? 0
            action = rule.action
            switch rule.value {
            case .number(let value): number = value; text = nil
            case .text(let value): number = nil; text = value.lowercased()
            }
        }
    }

    private var previous: [Config.Alert] = []
    private var states: [State] = []

    mutating func reset() {
        previous = []
        states.removeAll(keepingCapacity: true)
    }

    mutating func evaluate(_ rules: [Config.Alert], values: [String: Double], at now: Double) -> [String] {
        guard now.isFinite else { reset(); return [] }
        reconcile(rules)
        var messages: [String] = []
        for (index, rule) in rules.enumerated() {
            guard rule.action == "notify", let value = values[rule.metric], value.isFinite,
                  Self.matches(rule, sample: value) else {
                states[index] = .idle
                continue
            }
            let start: Double
            switch states[index] {
            case .idle: start = now
            case .pending(let since): start = min(since, now)
            case .fired: continue
            }
            let duration = rule.duration ?? 0
            if now - start >= duration {
                states[index] = .fired
                let threshold: String
                switch rule.value {
                case .number(let number): threshold = String(number)
                case .text(let text): threshold = text
                }
                var message = "\(rule.metric) \(rule.op) \(threshold)"
                if duration > 0 { message += " (\(duration)s)" }
                messages.append(message)
            } else {
                states[index] = .pending(since: start)
            }
        }
        return messages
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
        let threshold: Double
        switch rule.value {
        case .number(let value): threshold = value
        case .text(let text):
            guard rule.metric == "mem.pressure", sample == 1 || sample == 2 || sample == 4 else { return false }
            switch text.lowercased() {
            case "normal": threshold = 1
            case "warning": threshold = 2
            case "critical": threshold = 4
            default: return false
            }
        }
        switch rule.op {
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
