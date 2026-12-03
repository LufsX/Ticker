import Foundation

enum Killer {
    static func signal(pid: Int32, start: UInt64, force: Bool) throws {
        let error = ticker_process_signal(pid, start, force)
        guard error == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(error))
        }
    }

    static func isAlive(pid: Int32, start: UInt64) -> Bool {
        ticker_process_alive(pid, start)
    }

    static func isProtected(pid: Int32, start: UInt64) -> Bool {
        ticker_process_protected(pid, start)
    }
}

struct ProcessActionState: Equatable {
    struct Target: Equatable {
        let pid: Int32
        let start: UInt64
        let name: String
    }

    var confirmation: Target?
    private(set) var waitingFor: Target?
    private(set) var force = false
    var error: String?
    private var deadline: TimeInterval = 0

    var isBusy: Bool { confirmation != nil || waitingFor != nil }

    /// Returns whether the visible list should be refreshed.
    mutating func tick() -> Bool {
        guard let target = waitingFor else { return false }
        if !Killer.isAlive(pid: target.pid, start: target.start) {
            waitingFor = nil
            if confirmation == target { confirmation = nil }
            return true
        }
        if confirmation == nil, ProcessInfo.processInfo.systemUptime >= deadline {
            waitingFor = nil
            force = true
            confirmation = target
        }
        return false
    }

    mutating func request(_ target: Target, config: Config.Ports) -> Bool {
        error = nil
        force = !config.gracefulFirst
        if force || config.confirmBeforeKill {
            confirmation = target
            return false
        }
        return send(target)
    }

    mutating func requestForce() {
        guard let target = waitingFor else { return }
        force = true
        confirmation = target
    }

    mutating func confirm() -> Bool {
        guard let target = confirmation else { return false }
        return send(target)
    }

    private mutating func send(_ target: Target) -> Bool {
        confirmation = nil
        if force { waitingFor = nil }
        do {
            try Killer.signal(pid: target.pid, start: target.start, force: force)
            if !force {
                deadline = ProcessInfo.processInfo.systemUptime + 3
                waitingFor = target
            }
        } catch { self.error = error.localizedDescription }
        return true
    }
}
