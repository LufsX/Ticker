import Darwin
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import Observation
import os

enum AwakeMenuOptions {
    static var durationChoices: [(title: String, seconds: TimeInterval?)] {
        [
            (L("不限时"), nil),
            (L("15 分钟"), 900),
            (L("30 分钟"), 1800),
            (L("1 小时"), 3600),
            (L("2 小时"), 7200)
        ]
    }
    static let minBatteryPercents: [Int] = [20, 30, 40]
}

struct AwakeWatchedProcess: Equatable, Sendable {
    let pid: Int32
    let start: UInt64
    let name: String
}

enum AwakeStopReason: Equatable, Sendable {
    case manual
    case expired
    case lowBattery(Int)
    case processExited(String)
}

private enum AwakeRuntime {
    struct WatchPlan: Equatable, Sendable {
        var active = false
        var deadlineContinuous: Double? = nil
        var hasProcess = false
        var hasBatteryWatch = false
    }

    struct Snapshot: Sendable {
        var generation: UInt64 = 0
        var active = false
        var keepDisplayOn = false
        var deadlineContinuous: Double? = nil
        var expiresAtEpoch: Double? = nil
        var minBatteryPercent: Int? = 20
        var watchedProcess: AwakeWatchedProcess? = nil
        var lastPublishedRemaining: Int? = nil
        var lastWatchPlan = WatchPlan()
    }

    static let lock = OSAllocatedUnfairLock(initialState: Snapshot())
}

/// Manages a user-space IOKit power assertion (caffeinate) without root or extra timers.
/// All assertion creation, release, and state transitions happen exclusively on MainActor
/// under a monotonic generation counter; Sampler's single timer only evaluates conditions
/// against lock-protected snapshots and dispatches generation-tagged updates back to MainActor.
@MainActor @Observable
final class AwakeController {
    static let shared = AwakeController()

    nonisolated static let maxDurationSeconds: Double = 86_400 * 7
    nonisolated static let cliAwakeNotification = Notification.Name("com.ticker.app.cli.awake")
    nonisolated static let cliAwakeReplyNotification = Notification.Name("com.ticker.app.cli.awake.reply")
    nonisolated static let configKey: String = ConfigFile.url.standardizedFileURL.path
    nonisolated static let instanceID: String = UUID().uuidString
    nonisolated private static let processPID: Int32 = getpid()
    nonisolated private static let processStart: UInt64 = ticker_process_start(getpid())
    nonisolated private static let stateFileURL: URL = {
        let base = ConfigFile.url.standardizedFileURL
        return base.deletingLastPathComponent()
            .appendingPathComponent(".\(base.lastPathComponent).awake.json")
    }()

    @ObservationIgnored private var assertionID: IOPMAssertionID = 0
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var errorClearTask: Task<Void, Never>?

    private(set) var isActive = false
    private(set) var keepDisplayOn = false
    private(set) var remainingSeconds: Int? = nil
    private(set) var minBatteryPercent: Int? = 20
    private(set) var watchedProcess: AwakeWatchedProcess? = nil
    private(set) var lastError: String? = nil

    func clearError() {
        errorClearTask?.cancel()
        errorClearTask = nil
        if lastError != nil { lastError = nil }
    }

    private func reportError(_ message: String) {
        errorClearTask?.cancel()
        lastError = message
        errorClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.lastError = nil
            self?.errorClearTask = nil
        }
    }

    @ObservationIgnored var onWatchNeedChanged: (() -> Void)?
    @ObservationIgnored var onAutoStopped: ((AwakeStopReason) -> Void)?

    private init() {}

    nonisolated static func continuousNow() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000.0
    }

    nonisolated static var isActiveNow: Bool {
        AwakeRuntime.lock.withLock { $0.active }
    }

    nonisolated static var needsBatteryCheck: Bool {
        guard HardwareCapabilities.hasBattery else { return false }
        return AwakeRuntime.lock.withLock { $0.active && $0.minBatteryPercent != nil }
    }

    nonisolated static var needsProcessWatch: Bool {
        AwakeRuntime.lock.withLock { $0.active && $0.watchedProcess != nil }
    }

    nonisolated static var needsBackgroundWatch: Bool {
        let hasBattery = HardwareCapabilities.hasBattery
        return AwakeRuntime.lock.withLock { s in
            guard s.active else { return false }
            return s.deadlineContinuous != nil
                || s.watchedProcess != nil
                || (hasBattery && s.minBatteryPercent != nil)
        }
    }

    nonisolated static func nextDeadlineDelay() -> Double? {
        let deadline = AwakeRuntime.lock.withLock { s -> Double? in
            s.active ? s.deadlineContinuous : nil
        }
        guard let deadline else { return nil }
        return max(0, deadline - continuousNow())
    }

    nonisolated static var isDeadlineReachedNow: Bool {
        guard let delay = nextDeadlineDelay() else { return false }
        return delay <= 0.02
    }

    func isWatching(pid: Int32, start: UInt64) -> Bool {
        guard isActive, let watched = watchedProcess else { return false }
        return watched.pid == pid && watched.start == start
    }

    func toggleDefault() {
        if isActive { deactivate() } else { activate() }
    }

    @discardableResult
    func activate(
        duration: TimeInterval? = nil,
        keepDisplayOn: Bool? = nil,
        minBatteryPercent: Int?? = nil,
        watchProcess: AwakeWatchedProcess?? = nil
    ) -> Bool {
        activateWithResult(
            duration: duration,
            keepDisplayOn: keepDisplayOn,
            minBatteryPercent: minBatteryPercent,
            watchProcess: watchProcess
        ).ok
    }

    @discardableResult
    func activateWithResult(
        duration: TimeInterval? = nil,
        keepDisplayOn: Bool? = nil,
        minBatteryPercent: Int?? = nil,
        watchProcess: AwakeWatchedProcess?? = nil
    ) -> (ok: Bool, error: String?) {
        let desiredDisplay = keepDisplayOn ?? self.keepDisplayOn
        let desiredMinBattery: Int? = {
            if let explicit = minBatteryPercent {
                return explicit.map { min(95, max(5, $0)) }
            }
            return self.minBatteryPercent
        }()
        let desiredProcess: AwakeWatchedProcess? = {
            if let explicit = watchProcess { return explicit }
            return nil
        }()
        if let proc = desiredProcess, !ticker_process_alive(proc.pid, proc.start) {
            let err = L("目标进程已退出")
            reportError(err)
            return (false, err)
        }

        if let floor = desiredMinBattery, HardwareCapabilities.hasBattery,
           let batt = Self.readBatteryStateFromIOPS(), batt.onBattery, batt.percent <= Double(floor) {
            let err = L("当前电量 %d%% 已低于设定下限 %d%%", Int(batt.percent.rounded()), floor)
            reportError(err)
            return (false, err)
        }

        let cleanDuration: TimeInterval?
        if let duration {
            guard duration.isFinite, duration > 0, duration <= Self.maxDurationSeconds else {
                let err = L("定时长度无效（最长 7 天）")
                reportError(err)
                return (false, err)
            }
            cleanDuration = duration
        } else {
            cleanDuration = nil
        }

        let nowCont = Self.continuousNow()
        let nowEpoch = Date().timeIntervalSince1970
        let deadline = cleanDuration.map { nowCont + $0 }
        let expiresAt = cleanDuration.map { nowEpoch + $0 }

        var oldIDToRelease: IOPMAssertionID?
        let nextID: IOPMAssertionID
        if !isActive || self.keepDisplayOn != desiredDisplay || assertionID == 0 {
            guard let created = Self.createAssertion(keepDisplayOn: desiredDisplay) else {
                let err = L("无法创建系统唤醒断言")
                reportError(err)
                return (false, err)
            }
            if isActive && assertionID != 0 {
                oldIDToRelease = assertionID
            }
            nextID = created
        } else {
            nextID = assertionID
        }

        clearError()
        generation &+= 1
        assertionID = nextID
        let displayRemaining = cleanDuration.map { Self.displayGranularity(Int(ceil($0))) }
        let hasBattery = HardwareCapabilities.hasBattery
        let nextPlan = AwakeRuntime.WatchPlan(
            active: true,
            deadlineContinuous: deadline,
            hasProcess: desiredProcess != nil,
            hasBatteryWatch: hasBattery && desiredMinBattery != nil
        )
        let newGen = generation
        let planChanged = AwakeRuntime.lock.withLock { s -> Bool in
            let prev = s.lastWatchPlan
            s.generation = newGen
            s.active = true
            s.keepDisplayOn = desiredDisplay
            s.deadlineContinuous = deadline
            s.expiresAtEpoch = expiresAt
            s.minBatteryPercent = desiredMinBattery
            s.watchedProcess = desiredProcess
            s.lastPublishedRemaining = displayRemaining
            s.lastWatchPlan = nextPlan
            return prev != nextPlan
        }

        if let oldIDToRelease {
            IOPMAssertionRelease(oldIDToRelease)
        }

        let wasActive = isActive
        syncObservableFromCore()
        persistStateFile()
        if !wasActive {
            TimelineTracker.shared.recordAwake(active: true)
        }
        if planChanged {
            onWatchNeedChanged?()
        }
        return (true, nil)
    }

    func deactivate(reason: AwakeStopReason = .manual) {
        guard isActive else { return }
        generation &+= 1
        let idToRelease = assertionID != 0 ? assertionID : nil
        assertionID = 0
        let newGen = generation
        let planChanged = AwakeRuntime.lock.withLock { s -> Bool in
            let prev = s.lastWatchPlan
            s.generation = newGen
            s.active = false
            s.deadlineContinuous = nil
            s.expiresAtEpoch = nil
            s.watchedProcess = nil
            s.lastPublishedRemaining = nil
            s.lastWatchPlan = AwakeRuntime.WatchPlan()
            return prev != s.lastWatchPlan
        }
        if let idToRelease {
            IOPMAssertionRelease(idToRelease)
        }
        syncObservableFromCore()
        removeOwnedStateFile()
        TimelineTracker.shared.recordAwake(active: false)
        if planChanged { onWatchNeedChanged?() }
        if reason != .manual { onAutoStopped?(reason) }
    }

    private func handleAutoStop(_ reason: AwakeStopReason, expectedGeneration: UInt64) {
        guard isActive, generation == expectedGeneration else { return }
        deactivate(reason: reason)
    }

    private func applyPublishedRemaining(_ remaining: Int, expectedGeneration: UInt64) {
        guard isActive, generation == expectedGeneration else { return }
        if remainingSeconds != remaining {
            remainingSeconds = remaining
        }
    }

    func toggle(duration: TimeInterval? = nil) {
        if isActive && duration == nil {
            deactivate()
        } else {
            _ = activate(duration: duration)
        }
    }

    func setKeepDisplayOn(_ enabled: Bool) {
        guard keepDisplayOn != enabled else { return }
        if isActive {
            let snap = AwakeRuntime.lock.withLock { $0 }
            let remaining = snap.deadlineContinuous.map { max(1, $0 - Self.continuousNow()) }
            _ = activate(
                duration: remaining,
                keepDisplayOn: enabled,
                minBatteryPercent: .some(snap.minBatteryPercent),
                watchProcess: .some(snap.watchedProcess)
            )
        } else {
            AwakeRuntime.lock.withLock { $0.keepDisplayOn = enabled }
            keepDisplayOn = enabled
        }
    }

    func setMinBatteryPercent(_ pct: Int?) {
        let clean = pct.map { min(95, max(5, $0)) }
        let hasBattery = HardwareCapabilities.hasBattery
        if isActive, let floor = clean, hasBattery,
           let batt = Self.readBatteryStateFromIOPS(), batt.onBattery, batt.percent <= Double(floor) {
            minBatteryPercent = clean
            AwakeRuntime.lock.withLock { $0.minBatteryPercent = clean }
            deactivate(reason: .lowBattery(Int(batt.percent.rounded())))
            return
        }
        let planChanged = AwakeRuntime.lock.withLock { s -> Bool in
            let prev = s.lastWatchPlan
            s.minBatteryPercent = clean
            let next = AwakeRuntime.WatchPlan(
                active: s.active,
                deadlineContinuous: s.active ? s.deadlineContinuous : nil,
                hasProcess: s.active && s.watchedProcess != nil,
                hasBatteryWatch: s.active && hasBattery && clean != nil
            )
            s.lastWatchPlan = next
            return prev != next
        }
        minBatteryPercent = clean
        if isActive { persistStateFile() }
        if planChanged { onWatchNeedChanged?() }
    }

    @discardableResult
    func toggleWatchProcess(_ row: ProcessRow) -> String? {
        if isWatching(pid: row.pid, start: row.start) {
            deactivate()
            return nil
        } else {
            let target = AwakeWatchedProcess(pid: row.pid, start: row.start, name: row.name)
            return activateWithResult(watchProcess: .some(target)).error
        }
    }

    func applyAlertTarget(_ rawTarget: String?) {
        let token = (rawTarget ?? "on").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch token {
        case "off", "stop", "0":
            deactivate()
        case "display":
            _ = activate(keepDisplayOn: true)
        case "15m":
            _ = activate(duration: 900)
        case "30m":
            _ = activate(duration: 1800)
        case "60m", "1h":
            _ = activate(duration: 3600)
        case "2h":
            _ = activate(duration: 7200)
        default:
            _ = activate()
        }
    }

    func handleCLINotification(_ userInfo: [AnyHashable: Any]) {
        let requestID = userInfo["requestID"] as? String
        let mode = ((userInfo["mode"] as? String) ?? "toggle").lowercased()
        let seconds = (userInfo["seconds"] as? NSNumber)?.doubleValue
        let duration: TimeInterval? = seconds.flatMap { $0 > 0 ? $0 : nil }
        let displayOpt = userInfo["display"] as? Bool
        let minBatteryPresent = userInfo["minBatteryPresent"] as? Bool == true
        let minBatteryVal = (userInfo["minBattery"] as? NSNumber)?.intValue
        let hasPIDParam = userInfo["pid"] != nil
        let pidVal = (userInfo["pid"] as? NSNumber)?.int32Value

        func reply(ok: Bool, error: String? = nil) {
            guard let requestID, !requestID.isEmpty else { return }
            var payload = currentStatusPayload()
            payload["ok"] = ok
            if let error { payload["error"] = error }
            DistributedNotificationCenter.default().postNotificationName(
                Self.cliAwakeReplyNotification,
                object: requestID,
                userInfo: payload,
                deliverImmediately: true
            )
        }

        switch mode {
        case "status":
            reply(ok: true)
        case "off":
            deactivate()
            reply(ok: true)
        case "on", "toggle":
            if mode == "toggle" && isActive && duration == nil && displayOpt == nil && !minBatteryPresent && !hasPIDParam {
                deactivate()
                reply(ok: true)
                return
            }
            var watched: AwakeWatchedProcess?? = nil
            if hasPIDParam {
                guard let pidVal, pidVal > 0, let resolved = Self.resolveWatchedProcess(pid: pidVal) else {
                    reply(ok: false, error: "process PID \(pidVal.map(String.init) ?? "?") is not running or inaccessible")
                    return
                }
                watched = .some(resolved)
            }
            let res = activateWithResult(
                duration: duration,
                keepDisplayOn: displayOpt,
                minBatteryPercent: minBatteryPresent ? .some(minBatteryVal.flatMap { $0 > 0 ? $0 : nil }) : nil,
                watchProcess: watched
            )
            reply(ok: res.ok, error: res.error)
        default:
            reply(ok: false, error: "invalid mode '\(mode)'")
        }
    }

    /// Called on Sampler's single DispatchSourceTimer queue. Never creates timers or mutates assertions directly.
    nonisolated static func evaluateTick(batteryPct: Double?, onBattery: Bool) {
        let now = continuousNow()
        let hasBattery = HardwareCapabilities.hasBattery
        let snap = AwakeRuntime.lock.withLock { $0 }
        guard snap.active else { return }

        var stopReason: AwakeStopReason?
        if let deadline = snap.deadlineContinuous, now >= deadline {
            stopReason = .expired
        } else if hasBattery, let floor = snap.minBatteryPercent, onBattery,
                  let pct = batteryPct, pct.isFinite, pct <= Double(floor) {
            stopReason = .lowBattery(Int(pct.rounded()))
        } else if let proc = snap.watchedProcess, !ticker_process_alive(proc.pid, proc.start) {
            stopReason = .processExited(proc.name)
        }

        if let reason = stopReason {
            let gen = snap.generation
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    AwakeController.shared.handleAutoStop(reason, expectedGeneration: gen)
                }
            }
            return
        }

        if let deadline = snap.deadlineContinuous {
            let raw = max(0, Int(ceil(deadline - now)))
            let display = displayGranularity(raw)
            let gen = snap.generation
            let shouldPublish = AwakeRuntime.lock.withLock { s -> Bool in
                guard s.active, s.generation == gen, s.lastPublishedRemaining != display else { return false }
                s.lastPublishedRemaining = display
                return true
            }
            if shouldPublish {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        AwakeController.shared.applyPublishedRemaining(display, expectedGeneration: gen)
                    }
                }
            }
        }
    }

    func statusSummary(compact: Bool = false) -> String {
        guard isActive else { return L("保持唤醒") }
        var parts: [String] = []
        if let rem = remainingSeconds, rem > 0 {
            parts.append(L("剩余 %@", L10n.duration(rem)))
        }
        if let proc = watchedProcess {
            parts.append(compact ? proc.name : L("跟随 %@", proc.name))
        }
        if keepDisplayOn {
            parts.append(L("亮屏"))
        }
        if !compact, let floor = minBatteryPercent, HardwareCapabilities.hasBattery {
            parts.append(L("电量 ≤ %d%% 停止", floor))
        }
        if parts.isEmpty {
            return compact ? L("不限时") : L("保持唤醒 · 不限时")
        }
        return parts.joined(separator: " · ")
    }

    private func currentStatusPayload() -> [String: Any] {
        let s = AwakeRuntime.lock.withLock { $0 }
        guard s.active else { return ["active": false] }
        let rem = s.deadlineContinuous.map { max(0, Int(ceil($0 - Self.continuousNow()))) }
        return ConfigFile.jsonFields(
            ("active", true),
            ("display", s.keepDisplayOn),
            ("remainingSeconds", rem),
            ("minBattery", HardwareCapabilities.hasBattery ? s.minBatteryPercent : nil),
            ("watchedPID", s.watchedProcess.map { Int($0.pid) }),
            ("watchedName", s.watchedProcess?.name)
        )
    }

    private func syncObservableFromCore() {
        let s = AwakeRuntime.lock.withLock { $0 }
        if isActive != s.active { isActive = s.active }
        if keepDisplayOn != s.keepDisplayOn { keepDisplayOn = s.keepDisplayOn }
        if remainingSeconds != s.lastPublishedRemaining { remainingSeconds = s.lastPublishedRemaining }
        if minBatteryPercent != s.minBatteryPercent { minBatteryPercent = s.minBatteryPercent }
        if watchedProcess != s.watchedProcess { watchedProcess = s.watchedProcess }
    }

    private nonisolated static func displayGranularity(_ seconds: Int) -> Int {
        seconds >= 60 ? ((seconds + 59) / 60) * 60 : max(0, seconds)
    }

    private nonisolated static func createAssertion(keepDisplayOn: Bool) -> IOPMAssertionID? {
        var id: IOPMAssertionID = 0
        let type = (keepDisplayOn ? "PreventUserIdleDisplaySleep" : "PreventUserIdleSystemSleep") as CFString
        let reason = "Ticker Keep Awake" as CFString
        let kr = IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason, &id)
        return kr == kIOReturnSuccess ? id : nil
    }

    private nonisolated static func resolveWatchedProcess(pid: Int32) -> AwakeWatchedProcess? {
        let start = ticker_process_start(pid)
        guard start > 0 else { return nil }
        let path = ProcessScanner.resolvePath(pid: pid, start: start)
        let name = path.isEmpty ? "PID \(pid)" : URL(fileURLWithPath: path).lastPathComponent
        return AwakeWatchedProcess(pid: pid, start: start, name: name.isEmpty ? "PID \(pid)" : name)
    }

    nonisolated static func readBatteryStateFromIOPS() -> (onBattery: Bool, percent: Double)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        let powerType = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?
        let onBattery = powerType == kIOPSBatteryPowerValue
        for item in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, item)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let cur = desc[kIOPSCurrentCapacityKey] as? Double,
                  let maxCap = desc[kIOPSMaxCapacityKey] as? Double,
                  maxCap > 0 else { continue }
            return (onBattery, (cur / maxCap) * 100.0)
        }
        return nil
    }

    private func persistStateFile() {
        let s = AwakeRuntime.lock.withLock { $0 }
        guard s.active else {
            removeOwnedStateFile()
            return
        }
        let dict = ConfigFile.jsonFields(
            ("active", true),
            ("pid", Int(Self.processPID)),
            ("start", Self.processStart),
            ("instanceID", Self.instanceID),
            ("configPath", Self.configKey),
            ("display", s.keepDisplayOn),
            ("expiresAt", s.expiresAtEpoch),
            ("minBattery", HardwareCapabilities.hasBattery ? s.minBatteryPercent : nil),
            ("watchedPID", s.watchedProcess.map { Int($0.pid) }),
            ("watchedName", s.watchedProcess?.name)
        )
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        let url = Self.stateFileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func removeOwnedStateFile() {
        let url = Self.stateFileURL
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              dict["instanceID"] as? String == Self.instanceID else { return }
        try? FileManager.default.removeItem(at: url)
    }

    nonisolated static func readCLIStateSnapshot() -> [String: Any]? {
        guard let data = try? Data(contentsOf: stateFileURL),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              dict["active"] as? Bool == true,
              dict["configPath"] as? String == configKey,
              let ownerPID = (dict["pid"] as? NSNumber)?.int32Value,
              let ownerStart = (dict["start"] as? NSNumber)?.uint64Value,
              ownerPID > 0, ownerStart > 0,
              ticker_process_alive(ownerPID, ownerStart) else { return nil }
        if let exp = (dict["expiresAt"] as? NSNumber)?.doubleValue, exp <= Date().timeIntervalSince1970 {
            return nil
        }
        return dict
    }
}
