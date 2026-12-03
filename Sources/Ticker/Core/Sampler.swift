import AppKit
import IOKit.ps

/// Assemble each immutable frame in one dictionary, sized from the last sample.
final class MetricProviders {
    private let hardware = HardwareProvider()
    private let memory = MemoryProvider()
    private var cpu = CPUProvider()
    private var network = NetworkProvider()
    private var lastCount = 0

    func reset() {
        cpu = CPUProvider()
        network.resetDelta()
        hardware.reset()
    }

    func sample(at now: Double, cadence: Double = 1) -> [String: Double] {
        var values = [String: Double](minimumCapacity: lastCount)
        cpu.sample(into: &values)
        memory.sample(into: &values)
        hardware.sample(into: &values, at: now, cadence: cadence)
        network.sample(into: &values)
        lastCount = values.count
        return values
    }
}

/// All mutable provider and history state belongs to this queue.
final class Sampler {
    let queue = DispatchQueue(label: "com.ticker.sampler", qos: .utility, autoreleaseFrequency: .workItem)
    private lazy var timer = DispatchSource.makeTimerSource(queue: queue)
    private lazy var providers = MetricProviders()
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
    private var historyMetric = "cpu.usage"
    private var historyWindow = HistoryWindows.defaults[0]
    private var persistHistory = false
    private var lastHistorySave = -Double.infinity
    private var hasUnsavedHistory = false
    private static let historySaveInterval = 300.0

    func selectHistory(metric: String, window: Int, deliver: @escaping (HistorySnapshot) -> Void) {
        queue.async {
            self.historyMetric = metric
            self.historyWindow = window
            let snapshot = self.store.historySnapshot(for: metric, window: window)
            DispatchQueue.main.async { deliver(snapshot) }
        }
    }

    func clearPersistedHistory() async throws {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            queue.async(execute: DispatchWorkItem {
                let now = self.monotonicNow()
                do {
                    try self.store.clearDiskHistory(at: now)
                    self.lastHistorySave = now
                    self.hasUnsavedHistory = false
                    reply.resume()
                } catch { reply.resume(throwing: error) }
            })
        }
    }

    private func monotonicNow() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }
    private var idle = false
    private var rules = Rules()
    private var trendKeys: [String] = []
    private var runnerConfig = Config.Menu.Runner()
    private var runnerFrameCount = 5
    private var runnerFrame = 0
    private var lastRunnerStep = -Double.infinity
    private var runnerLoad = 0.0
    private var runnerPausedByThreshold = false
    var onRunnerFrame: ((Int) -> Void)?
    func reloadConfig() {
        queue.async {
            if self.file.reload() {
                self.publishConfig()
                if self.paused.isEmpty, self.interval > 0 { self.scheduleNextTick() }
            }
        }
    }
    private var portsOpen = false
    private var activitySubPage: ActivitySubPage = .ports
    private var portsRefreshPaused = false
    private var processesRefreshPaused = false
    private var lastScan = -Double.infinity
    private var rescanUntil = 0.0
    private let processScanner = ProcessScanner()
    private var lastProcessScan = -Double.infinity
    private var needsProcessDelta = false
    private static let processCoalescingWindow = 0.1
    var onPorts: (([PortRow]?, Bool) -> Void)?
    var onProcesses: (([ProcessRow]?, Bool) -> Void)?

    private var portsScanActive: Bool { portsOpen && activitySubPage == .ports && !portsRefreshPaused }
    private var processesScanActive: Bool { portsOpen && activitySubPage == .processes && !processesRefreshPaused }
    private var nextProcessScan: Double {
        let refresh = min(Config.Sampling.maximumInterval, max(Config.Sampling.minimumInterval, file.config.sampling.processes))
        return lastProcessScan + (needsProcessDelta ? min(1, refresh) : refresh)
    }

    func setPage(_ page: PanelPage?, activity subPage: ActivitySubPage) {
        queue.async {
            let previous = self.portsOpen ? self.activitySubPage : nil
            let next = page == .ports ? subPage : nil
            self.panelOpen = page == .metrics
            self.historyOpen = page == .history
            self.portsOpen = page == .ports
            self.activitySubPage = subPage
            if previous != next {
                self.portsRefreshPaused = false
                self.processesRefreshPaused = false
                self.rescanUntil = 0
                self.lastProcessScan = -.infinity
                if previous == .processes { self.processScanner.reset() }
                if self.paused.isEmpty {
                    let now = ProcessInfo.processInfo.systemUptime
                    if next == .ports { self.scanPorts(now: now) }
                    if next == .processes { self.scanProcesses(now: now) }
                }
            }
            if self.interval > 0, self.paused.isEmpty { self.scheduleNextTick() }
        }
    }

    func setPortsPaused(_ value: Bool) {
        queue.async {
            guard self.portsRefreshPaused != value else { return }
            self.portsRefreshPaused = value
            if !value, self.portsScanActive, self.paused.isEmpty {
                self.scanPorts(now: ProcessInfo.processInfo.systemUptime)
            }
            if self.interval > 0, self.paused.isEmpty { self.scheduleNextTick() }
        }
    }

    func setProcessesPaused(_ value: Bool) {
        queue.async {
            guard self.processesRefreshPaused != value else { return }
            self.processesRefreshPaused = value
            if !value, self.processesScanActive, self.paused.isEmpty {
                let now = ProcessInfo.processInfo.systemUptime
                self.processScanner.reset()
                self.scanProcesses(now: now)
            }
            if self.interval > 0, self.paused.isEmpty { self.scheduleNextTick() }
        }
    }

    func rescanPorts() {
        queue.async {
            guard self.portsOpen, self.activitySubPage == .ports, self.paused.isEmpty else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if !self.portsRefreshPaused { self.rescanUntil = now + 4 }
            self.scanPorts(now: now, forced: true)
            self.scheduleNextTick()
        }
    }

    func rescanProcesses() {
        queue.async {
            guard self.portsOpen, self.activitySubPage == .processes, self.paused.isEmpty else { return }
            let now = ProcessInfo.processInfo.systemUptime
            self.scanProcesses(now: now, forced: true)
            self.scheduleNextTick()
        }
    }

    private func scanPorts(now: Double, forced: Bool = false) {
        let rows = PortScanner.scan()
        lastScan = now
        DispatchQueue.main.async { self.onPorts?(rows, forced) }
    }

    private func scanProcesses(now: Double, forced: Bool = false) {
        let needsDelta = !processScanner.hasBaseline
        let rows = processScanner.scan(now: now)
        // One earlier follow-up supplies the first CPU delta. Explicit refreshes run once.
        needsProcessDelta = needsDelta && !forced && rows != nil
        lastProcessScan = now
        DispatchQueue.main.async { self.onProcesses?(rows, forced) }
    }
    var onConfig: ((Config, String?) -> Void)?
    var onSample: (([String:Double], [String:[MetricPoint]], Bool, PanelSnapshot?, HistorySnapshot?) -> Void)?
    var onAlert: ((AlertEvent) -> Void)?

    func start() {
        queue.async {
            self.timer.setEventHandler { [weak self] in self?.fire() }
            self.timer.schedule(deadline: .now())
            _ = self.file.reload()
            self.publishConfig()
            if self.persistHistory {
                let now = self.monotonicNow()
                self.store.loadFromDisk(monotonicNow: now)
                self.lastHistorySave = now
            }
            self.timer.resume()
        }
    }
    func stop() {
        queue.sync {
            self.timer.cancel()
            if self.persistHistory && self.hasUnsavedHistory {
                self.saveHistory(at: self.monotonicNow())
            }
        }
    }

    func setPaused(_ reason: String, _ value: Bool) {
        queue.async {
            let wasPaused = !self.paused.isEmpty
            if value {
                if reason == "sleep" && self.persistHistory && self.hasUnsavedHistory {
                    let now = self.monotonicNow()
                    self.saveHistory(at: now)
                }
                self.paused.insert(reason)
            } else {
                self.paused.remove(reason)
            }
            if !self.paused.isEmpty { self.timer.schedule(deadline: .distantFuture) }
            else if wasPaused {
                self.providers.reset()
                self.processScanner.reset()
                self.lastProcessScan = -.infinity
                self.interval = 0
                self.lastTick = -.infinity
                self.segment += 1
                self.rules.reset()
                self.timer.schedule(deadline: .now())
            }
        }
    }
    private func publishConfig() {
        let config = file.config, issue = file.issue
        let wasPersisting = persistHistory
        persistHistory = config.panel.persistHistory
        if persistHistory && !wasPersisting {
            lastHistorySave = -Double.infinity
        }
        let runner = config.menubar.runner
        runnerConfig = runner
        runnerFrameCount = runner.enabled ? MenuBarRunner.frameCount(for: runner) : 1
        runnerFrame %= runnerFrameCount
        if !runner.enabled {
            lastRunnerStep = -Double.infinity
            runnerPausedByThreshold = false
        }
        trendKeys = Array(Set(config.menubar.items.compactMap { item in
            item.resolvedGraph == .sparkline || item.displayTemplate.contains("{min}") || item.displayTemplate.contains("{max}") ? item.metric : nil
        }))
        store.configureHistory(windows: config.panel.curveWindow)
        DispatchQueue.main.async { self.onConfig?(config, issue) }
    }
    private var runnerActive: Bool {
        runnerConfig.enabled && runnerFrameCount > 1 && !runnerPausedByThreshold && !(file.config.menubar.hideWhenIdle && idle)
    }
    private func fire() {
        guard paused.isEmpty else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        let sampleDue = uptime >= lastTick + interval - 0.005
        if sampleDue {
            lastTick = uptime
            sample()
        }
        if portsScanActive, uptime >= lastScan + scanInterval(at: uptime) - 0.005 {
            scanPorts(now: uptime)
        }
        if processesScanActive, uptime >= nextProcessScan - 0.005 {
            scanProcesses(now: uptime)
        }
        if runnerActive {
            let step = MenuBarRunner.frameInterval(load: runnerLoad, onBattery: onBattery, idle: idle)
            if uptime >= lastRunnerStep + step - 0.004 {
                lastRunnerStep = uptime
                runnerFrame = (runnerFrame + 1) % runnerFrameCount
                let nextFrame = runnerFrame
                DispatchQueue.main.async { self.onRunnerFrame?(nextFrame) }
            }
        }
        scheduleNextTick(refreshCadence: sampleDue)
    }
    private func scanInterval(at now: Double) -> Double {
        let refresh = file.config.ports.refresh
        return now < rescanUntil ? min(0.8, refresh) : refresh
    }
    private func saveHistory(at now: Double) {
        lastHistorySave = now
        hasUnsavedHistory = !store.saveToDisk(monotonicNow: now)
    }

    private func sample() {
        if file.reload() { publishConfig() }
        let now = monotonicNow()
        if now - lastPowerCheck >= 5 {
            lastPowerCheck = now
            if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() {
                onBattery = (type as String) == kIOPSBatteryPowerValue
            }
        }
        let values = providers.sample(at: now, cadence: interval)
        if runnerConfig.enabled {
            if runnerConfig.style == RunnerStyle.custom.rawValue { runnerFrameCount = MenuBarRunner.frameCount(for: runnerConfig) }
            let eval = MenuBarRunner.evaluateLoad(config: runnerConfig, value: values[runnerConfig.metric])
            runnerLoad = eval.load
            let wasPaused = runnerPausedByThreshold
            runnerPausedByThreshold = eval.paused
            if eval.paused && !wasPaused && runnerFrame != 0 {
                runnerFrame = 0
                DispatchQueue.main.async { self.onRunnerFrame?(0) }
            }
        }
        store.record(values, at: now, segment: segment)
        if persistHistory {
            hasUnsavedHistory = true
            if now - lastHistorySave >= Self.historySaveInterval {
                saveHistory(at: now)
            }
        }
        let history = historyOpen ? store.historySnapshot(for: historyMetric, window: historyWindow) : nil
        let snapshot = panelOpen ? store.snapshot() : nil
        let trends = store.menuTrends(keys: trendKeys), isIdle = idle
        let events = rules.evaluate(file.config.alerts, values: values, at: now)
        DispatchQueue.main.async {
            self.onSample?(values, trends, isIdle, snapshot, history)
            for event in events { self.onAlert?(event) }
        }
    }

    private func scheduleNextTick(refreshCadence: Bool = true) {
        if refreshCadence { updateCadence() }
        let now = ProcessInfo.processInfo.systemUptime
        let sampleDeadline = lastTick + interval
        var earliest = sampleDeadline
        if portsScanActive { earliest = min(earliest, lastScan + scanInterval(at: now)) }
        // Let a nearby hardware tick service a due process scan on the same wakeup.
        if processesScanActive, nextProcessScan + Self.processCoalescingWindow < sampleDeadline {
            earliest = min(earliest, nextProcessScan)
        }
        var leewayMs = 100
        if runnerActive && !idle {
            let step = MenuBarRunner.frameInterval(load: runnerLoad, onBattery: onBattery, idle: idle)
            earliest = min(earliest, lastRunnerStep + step)
            leewayMs = max(10, min(50, Int((step * 200).rounded())))
        }
        timer.schedule(deadline: .now() + max(0, earliest - now), leeway: .milliseconds(leewayMs))
    }
    private func updateCadence() {
        idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!) >= 60
        let sampling = file.config.sampling
        let preferred = panelOpen || historyOpen || portsOpen ? sampling.panelOpen : idle ? sampling.idle : onBattery ? sampling.onBattery : sampling.active
        interval = min(60, max(0.25, preferred))
    }
}
