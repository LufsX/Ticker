import AppKit
import IOKit.ps

/// All mutable provider and history state belongs to this queue.
final class Sampler {
    let queue = DispatchQueue(label: "com.ticker.sampler", qos: .utility)
    private lazy var timer = DispatchSource.makeTimerSource(queue: queue)
    private lazy var hardware = HardwareProvider()
    private var cpu = CPUProvider()
    private var memory = MemoryProvider()
    private var network = NetworkProvider()
    let store = MetricsStore()
    let file = ConfigFile()
    private var interval = 0.0
    private var lastTick = DispatchTime.now()
    private var segment = 0
    private var paused = Set<String>()
    private var lastPowerCheck = -Double.infinity
    private var onBattery = false
    private var panelOpen = false
    private var portsOpen = false
    private var lastScan = -Double.infinity
    private var rescanUntil = 0.0
    var onPorts: (([PortRow]?) -> Void)?

    func setPortsOpen(_ value: Bool) {
        queue.async {
            self.portsOpen = value
            if value, self.paused.isEmpty { self.scanPorts(now: ProcessInfo.processInfo.systemUptime) }
            if self.interval > 0, self.paused.isEmpty { self.scheduleNextTick() }
        }
    }
    func rescanPorts() {
        queue.async {
            guard self.portsOpen, self.paused.isEmpty else { return }
            let now = ProcessInfo.processInfo.systemUptime
            self.rescanUntil = now + 4
            self.scanPorts(now: now)
        }
    }
    private func scanPorts(now: Double) {
        let rows = PortScanner.scan()
        lastScan = now
        DispatchQueue.main.async { self.onPorts?(rows) }
    }
    var onConfig: ((Config, String?) -> Void)?
    var onSample: ((CPULoad, PanelSnapshot?) -> Void)?

    func start() {
        queue.async {
            self.timer.setEventHandler { [weak self] in self?.sample() }
            self.timer.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(100))
            self.timer.resume()
            self.publishConfig()
        }
    }
    func stop() { queue.async { self.timer.cancel() } }

    func setPaused(_ reason: String, _ value: Bool) {
        queue.async {
            let wasPaused = !self.paused.isEmpty
            if value { self.paused.insert(reason) } else { self.paused.remove(reason) }
            if !self.paused.isEmpty { self.timer.schedule(deadline: .distantFuture) }
            else if wasPaused {
                self.cpu = CPUProvider()
                self.network = NetworkProvider()
                self.hardware.reset()
                self.interval = 0
                self.segment += 1
                self.timer.schedule(deadline: .now())
            }
        }
    }
    func setPanelOpen(_ value: Bool) {
        queue.async {
            self.panelOpen = value
            if self.paused.isEmpty, self.interval > 0 { self.scheduleNextTick() }
        }
    }
    private func publishConfig() {
        let config = file.config, issue = file.issue
        DispatchQueue.main.async { self.onConfig?(config, issue) }
    }
    private func sample() {
        guard paused.isEmpty else { return }
        if file.reload() { publishConfig() }
        lastTick = .now()
        let now = Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
        if now - lastPowerCheck >= 5 {
            lastPowerCheck = now
            if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() {
                onBattery = (type as String) == kIOPSBatteryPowerValue
            }
        }
        scheduleNextTick()
        if portsOpen {
            let uptime = ProcessInfo.processInfo.systemUptime
            if uptime < rescanUntil || uptime - lastScan >= max(0.25, file.config.ports.refresh) - 0.05 { scanPorts(now: uptime) }
            else { DispatchQueue.main.async { self.onPorts?(nil) } }
        }
        let load = cpu.sample()
        var values = memory.sample()
        values.merge(hardware.sample(at: now)) { _, new in new }
        values.merge(network.sample()) { _, new in new }
        if load.isMeasured {
            values["cpu.usage"] = load.total * 100
            for (i, usage) in load.cores.enumerated() { values["cpu.core." + String(i)] = usage * 100 }
        }
        store.record(values, at: now, segment: segment)
        let snapshot = panelOpen ? store.snapshot() : nil
        DispatchQueue.main.async { self.onSample?(load, snapshot) }
    }

    private func scheduleNextTick() {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!) >= 60
        let sampling = file.config.sampling
        let preferred = portsOpen ? min(1, min(sampling.panelOpen, file.config.ports.refresh)) : panelOpen ? sampling.panelOpen : idle ? sampling.idle : onBattery ? sampling.onBattery : sampling.active
        let next = min(60, max(0.25, preferred))
        if interval != next {
            interval = next
            timer.schedule(deadline: lastTick + next, repeating: next, leeway: .milliseconds(100))
        }
    }
}
