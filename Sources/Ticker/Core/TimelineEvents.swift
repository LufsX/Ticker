import Foundation
import IOKit.ps
import os
import SwiftUI

struct SleepDrainRecord: Sendable {
    let sleepStart: Double
    let wakeAt: Double
    var durationSeconds: Double { wakeAt - sleepStart }
    let startPercent: Double
    let endPercent: Double
    enum Power: String, Sendable { case battery, ac, mixed, unknown }
    let power: Power

    var deltaPercent: Double { endPercent - startPercent }

    var drainPerHour: Double? {
        guard power == .battery, durationSeconds >= 300, deltaPercent < -0.05 else { return nil }
        return abs(deltaPercent) / (durationSeconds / 3600.0)
    }

    var summaryText: String {
        let dur = L10n.duration(Int(durationSeconds.rounded()))
        let delta = Int(deltaPercent.rounded())
        if power == .mixed { return L("上次睡眠 %@ · 供电方式有变化", dur) }
        if power == .unknown { return L("上次睡眠 %@ · 供电方式未知", dur) }
        if power == .ac {
            if delta > 0 { return L("上次睡眠 %@ · 充入 +%d%%", dur, delta) }
            return L("上次睡眠 %@ · 电源供电", dur)
        }
        if delta >= 0 {
            return L("上次睡眠 %@ · 无掉电", dur)
        }
        if let rate = drainPerHour {
            return L("上次睡眠 %@ · 掉电 %d%%（%.1f%%/h）", dur, abs(delta), rate)
        }
        return L("上次睡眠 %@ · 掉电 %d%%", dur, abs(delta))
    }

    func toDict() -> [String: Any] {
        ["s": sleepStart, "w": wakeAt, "p0": startPercent, "p1": endPercent, "power": power.rawValue]
    }

    static func fromDict(_ d: [String: Any], now: Double) -> Self? {
        guard let s = d.finiteNumber("s"), let w = d.finiteNumber("w"),
              s > 0, w <= now, (60...Double(HistoryWindows.maximum)).contains(w - s),
              let p0 = d.finiteNumber("p0"), let p1 = d.finiteNumber("p1"),
              (0...100).contains(p0), (0...100).contains(p1),
              let power = Power(rawValue: d.string("power") ?? "") else { return nil }
        return Self(sleepStart: s, wakeAt: w, startPercent: p0, endPercent: p1, power: power)
    }
}

struct TimelineEvent: Sendable {
    enum Kind: String, Sendable {
        case sleep
        case wake
        case powerAC
        case powerBattery
        case thermal
        case alert
        case awake

        var icon: String {
            switch self {
            case .sleep: return "moon.zzz.fill"
            case .wake: return "sun.max.fill"
            case .powerAC: return "powerplug.fill"
            case .powerBattery: return "battery.75percent"
            case .thermal: return "flame.fill"
            case .alert: return "bell.badge.fill"
            case .awake: return "cup.and.saucer.fill"
            }
        }

        var color: Color {
            switch self {
            case .sleep: return .indigo
            case .wake: return .orange
            case .powerAC: return .green
            case .powerBattery: return .yellow
            case .thermal: return .red
            case .alert: return .pink
            case .awake: return .mint
            }
        }
    }

    let wallTime: Double
    let kind: Kind
    var metric: String? = nil
    var value: Int = 0
    var duration: Int = 0

    var label: String {
        switch kind {
        case .sleep: return L("进入睡眠")
        case .wake:
            guard duration > 0 else { return L("已唤醒") }
            let text = L10n.duration(duration)
            return value < 0 ? L("唤醒 · %@ · 掉电 %d%%", text, -value) : L("唤醒 · %@", text)
        case .powerAC: return L("接通电源")
        case .powerBattery: return L("切换电池供电")
        case .thermal: return L("热节流 · %@", MetricFormat.display("thermal.state", Double(value)))
        case .alert: return L("告警 · %@", MetricFormat.label(metric ?? "").name)
        case .awake: return value == 1 ? L("开启保持唤醒") : L("结束保持唤醒")
        }
    }

    func toDict() -> [String: Any] {
        var d: [String: Any] = ["t": wallTime, "k": kind.rawValue, "v": value, "d": duration]
        if let metric { d["m"] = metric }
        return d
    }

    static func fromDict(_ d: [String: Any], now: Double) -> Self? {
        guard let t = d.finiteNumber("t"), t > 0, t <= now,
              let kind = Kind(rawValue: d.string("k") ?? ""),
              let value = d.integer("v"), (-100...100).contains(value),
              let duration = d.integer("d"), (0...HistoryWindows.maximum).contains(duration),
              kind == .wake || duration == 0 else { return nil }
        let metric = d.string("m")
        if d["m"] != nil {
            guard let metric, !metric.isEmpty, metric.utf8.count <= 128, ConfigFile.isKnownMetric(metric) else { return nil }
        }
        switch kind {
        case .alert: guard metric != nil else { return nil }
        case .awake: guard value == 0 || value == 1 else { return nil }
        case .thermal: guard (2...3).contains(value) else { return nil }
        case .wake: break
        default: guard value == 0 else { return nil }
        }
        return Self(wallTime: t, kind: kind, metric: metric, value: value, duration: duration)
    }
}

final class TimelineTracker: @unchecked Sendable {
    static let shared = TimelineTracker()
    private struct Storage {
        var events: [TimelineEvent] = []
        var sleepRecords: [SleepDrainRecord] = []
    }
    struct SleepPoint: Sendable {
        let time: Double
        let pct: Double?
        let ac: Bool?
    }
    private struct State {
        var persist = false
        var loaded = false
        var storage = Storage()
        var pendingSleep: SleepPoint?
        var lastPowerAC: Bool?
        var lastThermalRaw = 0
        var lastAlertByMetric: [String: Double] = [:]
        var revision = 0
        var savePending = false
    }
    private static let maxEvents = 120
    private static let maxSleepRecords = 5
    private static let limit = 128 * 1024
    private static let format = "com.ticker.timeline"
    private static let fileURL: URL = {
        let base = ConfigFile.url
        return base.deletingLastPathComponent().appendingPathComponent(".\(base.lastPathComponent).ticker-events.json")
    }()
    private let io = DispatchQueue(label: "com.ticker.timeline-io", qos: .utility)
    private let lock = OSAllocatedUnfairLock(initialState: State())

    private init() {}

    // Only recognize bounded, regular files belonging to this user. Never follow a symlink.
    private static func readFile() throws -> (Storage, Int64)? {
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(),
              st.st_nlink == 1, st.st_size > 0, st.st_size <= limit,
              let data = try handle.read(upToCount: limit + 1), data.count == st.st_size,
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj.string("format") == format, obj.integer("version") == 1,
              let events = obj["events"] as? [[String: Any]], events.count <= maxEvents,
              let sleeps = obj["sleep"] as? [[String: Any]], sleeps.count <= maxSleepRecords
        else { throw CocoaError(.fileReadCorruptFile) }
        let now = Date().timeIntervalSince1970
        let parsed = events.compactMap { TimelineEvent.fromDict($0, now: now) }
        let records = sleeps.compactMap { SleepDrainRecord.fromDict($0, now: now) }
        guard parsed.count == events.count, records.count == sleeps.count else { throw CocoaError(.fileReadCorruptFile) }
        return (Storage(events: parsed, sleepRecords: records), st.st_size)
    }

    static func diskSize() -> Int64? { try? readFile()?.1 }

    // Configuration is applied on the sampler queue, never during a view's body evaluation.
    func setPersistence(_ enabled: Bool) {
        io.sync {
            guard lock.withLock({ $0.persist != enabled }) else { return }
            let load = enabled && lock.withLock { !$0.loaded }
            let disk = load ? try? Self.readFile()?.0 : nil
            lock.withLock { state in
                state.persist = enabled
                if let disk {
                    state.storage.events = Array((disk.events + state.storage.events).suffix(Self.maxEvents))
                    state.storage.sleepRecords = Array((disk.sleepRecords + state.storage.sleepRecords).suffix(Self.maxSleepRecords))
                    state.revision &+= 1
                }
                if enabled { state.loaded = true }
            }
        }
    }

    private static func save(_ storage: Storage) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: [
            "format": format, "version": 1,
            "events": storage.events.map { $0.toDict() }, "sleep": storage.sleepRecords.map { $0.toDict() }
        ] as [String: Any])
        guard data.count <= limit else { throw CocoaError(.fileWriteUnknown) }
        let temp = dir.appendingPathComponent("." + UUID().uuidString)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = unlink(temp.path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        let existing = try readFile() != nil
        let flags = existing ? 0 : UInt32(RENAME_EXCL)
        guard renameatx_np(AT_FDCWD, temp.path, AT_FDCWD, fileURL.path, flags) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    // Mutations and enqueue are ordered under one lock. IO takes a fresh snapshot
    // after coalescing bursts, and never holds the lock during a filesystem operation.
    private func appendLocked(_ event: TimelineEvent, to state: inout State) {
        state.storage.events.append(event)
        if state.storage.events.count > Self.maxEvents { state.storage.events.removeFirst() }
        state.revision &+= 1
        guard state.persist, !state.savePending else { return }
        state.savePending = true
        io.async { [self] in
            let snapshot: Storage? = lock.withLock { state in
                state.savePending = false
                return state.persist ? state.storage : nil
            }
            guard let snapshot, !snapshot.events.isEmpty else { return }
            do { try Self.save(snapshot) }
            catch { NSLog("Ticker timeline: %@", error.localizedDescription) }
        }
    }

    func flush() { io.sync {} }

    func clearAll() throws {
        try io.sync {
            if try Self.readFile() != nil {
                guard unlink(Self.fileURL.path) == 0 || errno == ENOENT else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            }
            lock.withLock { state in
                state.loaded = true
                state.storage = Storage()
                state.pendingSleep = nil
                state.lastAlertByMetric.removeAll()
                state.revision &+= 1
            }
        }
    }

    static func captureSleepPoint() -> SleepPoint {
        let time = Date().timeIntervalSince1970
        let live = readLiveBatterySnapshot()
        return SleepPoint(time: time, pct: live.pct, ac: live.onAC)
    }

    private static func readLiveBatterySnapshot() -> (pct: Double?, onAC: Bool?) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return (nil, nil)
        }
        let providing = (IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?) ?? ""
        let onAC: Bool? = providing == kIOPSACPowerValue ? true : (providing == kIOPSBatteryPowerValue ? false : nil)
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let cur = (desc[kIOPSCurrentCapacityKey] as? NSNumber)?.doubleValue,
                  let maxV = (desc[kIOPSMaxCapacityKey] as? NSNumber)?.doubleValue, maxV > 0 else { continue }
            return (min(100, max(0, 100 * cur / maxV)), onAC)
        }
        return (nil, onAC)
    }

    func recordSleepStart(_ point: SleepPoint) {
        lock.withLock { state in
            guard state.pendingSleep == nil else { return }
            state.pendingSleep = point
            appendLocked(TimelineEvent(wallTime: point.time, kind: .sleep), to: &state)
        }
    }

    func recordWake(_ point: SleepPoint) {
        lock.withLock { state in
            guard let start = state.pendingSleep else { return }
            state.pendingSleep = nil
            var event = TimelineEvent(wallTime: point.time, kind: .wake)
            if (60...Double(HistoryWindows.maximum)).contains(point.time - start.time),
               let p0 = start.pct, let p1 = point.pct, (0...100).contains(p0), (0...100).contains(p1) {
                let mode: SleepDrainRecord.Power
                switch (start.ac, point.ac) {
                case (true, true): mode = .ac
                case (false, false): mode = .battery
                case (nil, _), (_, nil): mode = .unknown
                default: mode = .mixed
                }
                let rec = SleepDrainRecord(sleepStart: start.time, wakeAt: point.time,
                                           startPercent: p0, endPercent: p1, power: mode)
                state.storage.sleepRecords.append(rec)
                if state.storage.sleepRecords.count > Self.maxSleepRecords { state.storage.sleepRecords.removeFirst() }
                event.duration = Int(rec.durationSeconds.rounded())
                if mode == .battery { event.value = Int(rec.deltaPercent.rounded()) }
            }
            appendLocked(event, to: &state)
        }
    }

    func recordPowerSource(onAC: Bool) {
        lock.withLock { state in
            let prior = state.lastPowerAC
            state.lastPowerAC = onAC
            guard let prior, prior != onAC else { return }
            appendLocked(TimelineEvent(wallTime: Date().timeIntervalSince1970, kind: onAC ? .powerAC : .powerBattery), to: &state)
        }
    }

    func recordThermalState(_ thermal: ProcessInfo.ThermalState) {
        lock.withLock { state in
            let prior = state.lastThermalRaw
            state.lastThermalRaw = thermal.rawValue
            guard thermal.rawValue >= 2, thermal.rawValue > prior else { return }
            appendLocked(TimelineEvent(wallTime: Date().timeIntervalSince1970, kind: .thermal, value: thermal.rawValue), to: &state)
        }
    }

    func recordAlert(metric: String) {
        guard metric.utf8.count <= 128, ConfigFile.isKnownMetric(metric) else { return }
        lock.withLock { state in
            let now = Date().timeIntervalSince1970
            if let last = state.lastAlertByMetric[metric], now - last < 60 { return }
            state.lastAlertByMetric[metric] = now
            appendLocked(TimelineEvent(wallTime: now, kind: .alert, metric: metric), to: &state)
        }
    }

    func recordAwake(active: Bool) {
        lock.withLock { state in
            appendLocked(TimelineEvent(wallTime: Date().timeIntervalSince1970, kind: .awake, value: active ? 1 : 0), to: &state)
        }
    }

    var latestSleepDrain: SleepDrainRecord? {
        lock.withLock { state in
            guard let last = state.storage.sleepRecords.last else { return nil }
            return (0...172800).contains(Date().timeIntervalSince1970 - last.wakeAt) ? last : nil
        }
    }

    func snapshot() -> (events: [TimelineEvent], revision: Int) {
        lock.withLock { ($0.storage.events, $0.revision) }
    }
}
