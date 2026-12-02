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
    private var lastTick = -Double.infinity
    private var segment = 0
    private var paused = Set<String>()
    private var lastPowerCheck = -Double.infinity
    private var onBattery = false
    private var panelOpen = false
    private var historyOpen = false
    private var idle = false
    private var rules = Rules()
    private var trendKeys: [String] = []
    func setHistoryOpen(_ visible: Bool) {
        queue.async {
            self.historyOpen = visible
            if self.paused.isEmpty, self.interval > 0 { self.scheduleNextTick() }
        }
    }
    func reloadConfig() {
        queue.async {
            if self.file.reload() {
                self.publishConfig()
                if self.paused.isEmpty, self.interval > 0 { self.scheduleNextTick() }
            }
        }
    }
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
            self.scheduleNextTick()
        }
    }
    private func scanPorts(now: Double) {
        let rows = PortScanner.scan()
        lastScan = now
        DispatchQueue.main.async { self.onPorts?(rows) }
    }
    var onConfig: ((Config, String?) -> Void)?
    var onSample: (([String:Double], [String:[MetricPoint]], Bool, PanelSnapshot?, PanelSnapshot?) -> Void)?
    var onAlert: ((String) -> Void)?

    func start() {
        queue.async {
            self.timer.setEventHandler { [weak self] in self?.fire() }
            self.timer.schedule(deadline: .now())
            _ = self.file.reload()
            self.publishConfig()
            self.timer.resume()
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
                self.lastTick = -.infinity
                self.segment += 1
                self.rules.reset()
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
        trendKeys = Array(Set(config.menubar.items.compactMap { item in
            item.sparkline == true || item.displayTemplate.contains("{min}") || item.displayTemplate.contains("{max}") ? item.metric : nil
        }))
        store.configureHistory(windows: config.panel.curveWindow)
        DispatchQueue.main.async { self.onConfig?(config, issue) }
    }
    private func fire() {
        guard paused.isEmpty else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        if uptime >= lastTick + interval - 0.005 {
            lastTick = uptime
            sample()
        }
        if portsOpen, uptime >= lastScan + scanInterval(at: uptime) - 0.005 {
            scanPorts(now: uptime)
        }
        scheduleNextTick()
    }
    private func scanInterval(at now: Double) -> Double {
        let refresh = max(0.25, file.config.ports.refresh)
        return now < rescanUntil ? min(0.8, refresh) : refresh
    }
    private func sample() {
        if file.reload() { publishConfig() }
        let now = Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
        if now - lastPowerCheck >= 5 {
            lastPowerCheck = now
            if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() {
                onBattery = (type as String) == kIOPSBatteryPowerValue
            }
        }
        updateCadence()
        let load = cpu.sample()
        var values = memory.sample()
        values.merge(hardware.sample(at: now, cadence: interval)) { _, new in new }
        values.merge(network.sample()) { _, new in new }
        if load.isMeasured {
            values["cpu.usage"] = load.total * 100
            for (i, usage) in load.cores.enumerated() { values["cpu.core." + String(i)] = usage * 100 }
        }
        store.record(values, at: now, segment: segment)
        let history = historyOpen ? store.snapshot(includingHistory: true) : nil
        let snapshot = panelOpen ? history ?? store.snapshot() : nil
        let trends = store.menuTrends(keys: trendKeys), isIdle = idle
        let events = rules.evaluate(file.config.alerts, values: values, at: now)
        DispatchQueue.main.async {
            self.onSample?(values, trends, isIdle, snapshot, history)
            for event in events { self.onAlert?(event) }
        }
    }

    private func scheduleNextTick() {
        updateCadence()
        let now = ProcessInfo.processInfo.systemUptime
        var earliest = lastTick + interval
        if portsOpen { earliest = min(earliest, lastScan + scanInterval(at: now)) }
        timer.schedule(deadline: .now() + max(0, earliest - now), leeway: .milliseconds(100))
    }
    private func updateCadence() {
        idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!) >= 60
        let sampling = file.config.sampling
        let preferred = panelOpen || historyOpen || portsOpen ? sampling.panelOpen : idle ? sampling.idle : onBattery ? sampling.onBattery : sampling.active
        interval = min(60, max(0.25, preferred))
    }
}
