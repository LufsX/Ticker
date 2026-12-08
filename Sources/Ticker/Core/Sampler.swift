import AppKit
import IOKit.ps

/// Assemble each immutable frame in one dictionary, sized from the last sample.
final class MetricProviders {
    private let hardware = HardwareProvider()
    private var memory = MemoryProvider()
    private var cpu = CPUProvider()
    private var network = NetworkProvider()
    private var lastCount = 0

    func reset() {
        cpu = CPUProvider()
        network.resetDelta()
        hardware.reset()
    }

    func invalidateStorage() {
        hardware.invalidateStorage()
    }

    func sample(
        at now: Double,
        cadence: Double = 1,
        reportFastFlags: UInt32 = HardwareProvider.reportFlagAll,
        thermalFastMask: UInt32 = HardwareProvider.thermalMaskAll,
        fastPower: Bool = true,
        fastStorage: Bool = true,
        fastBatteryTemp: Bool = false,
        fastSwap: Bool = true,
        fastPressure: Bool = true,
        fastLoad: Bool = true
    ) -> [String: Double] {
        var values = [String: Double](minimumCapacity: lastCount)
        cpu.sample(into: &values, at: now, fastLoad: fastLoad)
        memory.sample(into: &values, at: now, cadence: cadence, fastSwap: fastSwap, fastPressure: fastPressure)
        hardware.sample(
            into: &values,
            at: now,
            cadence: cadence,
            reportFastFlags: reportFastFlags,
            thermalFastMask: thermalFastMask,
            fastPower: fastPower,
            fastStorage: fastStorage,
            fastBatteryTemp: fastBatteryTemp
        )
        network.sample(into: &values, at: now)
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
    private var conditions = Set<String>()
    private var effectivelyPaused = false
    private var lastPowerCheck = -Double.infinity
    private var onBattery = false
    private var hasPowerNotification = false
    private var overviewTrendKeys: [String]?
    private var isScreenInactive: Bool { conditions.contains("display") || conditions.contains("lock") }
    private func shouldPause() -> Bool {
        if conditions.contains("sleep") { return true }
        if isScreenInactive {
            let s = file.config.sampling
            return !(onBattery ? s.recordWhileLockedOnBattery : s.recordWhileLockedOnAC)
        }
        return false
    }
    private func refreshPowerSource(now: Double) {
        lastPowerCheck = now
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() {
            onBattery = (type as String) == kIOPSBatteryPowerValue
        }
    }
    struct DashboardDemand: Equatable {
        var overview = false
        var history = false
        var ports = false
        var portsPaused = false
        var processes = false
        var processesPaused = false
        var settings = false
        var settingsVisible = false
        var trendKeys: [String] = []
        var curveWindow: Int = 60
        var historyMetric: String = "cpu.usage"
        var historyWindow: Int = HistoryWindows.defaults[0]

        var isOpen: Bool { overview || history || ports || processes || settingsVisible }
    }

    private var dashboard = DashboardDemand()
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
    private var nextIdleCheck = -Double.infinity
    private var rules = Rules()
    private var trendKeys: [String] = []
    private var configReportFastFlags: UInt32 = 0
    private var configThermalFastMask: UInt32 = 0
    private var configNeedsFastPower = false
    private var configNeedsFastStorage = false
    private var configNeedsFastBatteryTemp = false
    private var configNeedsFastSwap = false
    private var configNeedsFastPressure = false
    private var configNeedsFastLoad = false
    private var lastMemoryRelief = -Double.infinity
    private var lastConfigCheck = -Double.infinity
    private var lastMenuUpdate = -Double.infinity
    private var lastMenuIdle: Bool?
    private var lastMenuRunner: ResolvedRunner?
    private var runnerConfig = Config.Menu.Runner()
    private var runnerStateEvaluator = RunnerStateEvaluator()
    private var resolvedRunner = ResolvedRunner.base(from: Config.Menu.Runner())
    private var runnerTiming = MenuBarRunner.FrameTiming(count: 5)
    private var runnerFrame = 0
    private var lastRunnerStep = -Double.infinity
    private var runnerLoad = 0.0
    private var runnerPausedByThreshold = false
    var onRunnerFrame: ((Int) -> Void)?

    private var settingsOpen = false
    private var previewPlayback: RunnerPreviewPlayback?
    private var previewFrame = 0
    private var lastPreviewStep = 0.0
    private var previewOwner: ObjectIdentifier?
    private var previewInDashboard = false
    private var deliverPreviewFrame: ((Int) -> Void)?

    func setRunnerPreview(_ playback: RunnerPreviewPlayback?, owner: ObjectIdentifier, restart: Bool, inDashboard: Bool = false, deliver: @escaping (Int) -> Void) {
        queue.async {
            if playback == nil {
                guard self.previewOwner == owner else { return }
            } else {
                guard inDashboard ? self.dashboard.settings : self.settingsOpen else { return }
            }
            self.previewPlayback = playback
            self.previewInDashboard = inDashboard
            self.deliverPreviewFrame = playback == nil ? nil : deliver
            if restart || self.previewOwner != owner {
                self.previewFrame = 0
                self.lastPreviewStep = ProcessInfo.processInfo.systemUptime
            }
            self.previewOwner = playback == nil ? nil : owner
            if self.interval > 0, !self.effectivelyPaused { self.scheduleNextTick(refreshCadence: false) }
        }
    }
    func reloadConfig() {
        queue.async {
            if self.file.reload() {
                self.publishConfig()
                self.syncPauseState()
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

    private var panelWantsPorts: Bool { portsOpen && activitySubPage == .ports }
    private var panelWantsProcesses: Bool { portsOpen && activitySubPage == .processes }
    private var wantsPorts: Bool { panelWantsPorts || dashboard.ports }
    private var wantsProcesses: Bool { panelWantsProcesses || dashboard.processes }
    private var portsScanActive: Bool {
        !isScreenInactive && ((panelWantsPorts && !portsRefreshPaused) || (dashboard.ports && !dashboard.portsPaused))
    }
    private var processesScanActive: Bool {
        !isScreenInactive && ((panelWantsProcesses && !processesRefreshPaused) || (dashboard.processes && !dashboard.processesPaused))
    }
    private var nextProcessScan: Double {
        let refresh = min(Config.Sampling.maximumInterval, max(Config.Sampling.minimumInterval, file.config.sampling.processes))
        return lastProcessScan + (needsProcessDelta ? min(1, refresh) : refresh)
    }

    func setDashboardDemand(_ next: DashboardDemand) {
        queue.async {
            guard next != self.dashboard else { return }
            let hadPorts = self.wantsPorts
            let hadProcesses = self.wantsProcesses
            let wasScanningPorts = self.portsScanActive
            let wasScanningProcesses = self.processesScanActive
            let refreshHistory = next.history && (!self.dashboard.history
                || self.dashboard.historyMetric != next.historyMetric || self.dashboard.historyWindow != next.historyWindow)
            self.dashboard = next
            if self.previewInDashboard && !next.settings {
                self.previewPlayback = nil
                self.previewOwner = nil
                self.deliverPreviewFrame = nil
            }
            if hadPorts && !self.wantsPorts { self.rescanUntil = 0 }
            if hadProcesses && !self.wantsProcesses {
                self.lastProcessScan = -.infinity
                self.processScanner.reset()
            }
            self.evictColdHistoryIfIdle()
            if !self.effectivelyPaused {
                if !wasScanningPorts && self.portsScanActive {
                    self.scanPorts(now: ProcessInfo.processInfo.systemUptime)
                }
                if !wasScanningProcesses && self.processesScanActive {
                    self.processScanner.reset()
                    self.scanProcesses(now: ProcessInfo.processInfo.systemUptime)
                }
                if self.interval > 0 { self.scheduleNextTick() }
            }
            if refreshHistory {
                let snapshot = self.store.historySnapshot(for: next.historyMetric, window: next.historyWindow)
                DispatchQueue.main.async { self.onDashboardSample?(nil, snapshot) }
            }
        }
    }

    func setPage(_ page: PanelPage?, activity subPage: ActivitySubPage) {
        queue.async {
            let hadProcesses = self.wantsProcesses
            let wasScanningPorts = self.portsScanActive
            let wasScanningProcesses = self.processesScanActive
            let previous = self.portsOpen ? self.activitySubPage : nil
            let next = page == .ports ? subPage : nil
            self.panelOpen = page == .metrics
            self.historyOpen = page == .history
            self.portsOpen = page == .ports
            self.settingsOpen = page == .settings
            if !self.settingsOpen && !self.previewInDashboard {
                self.previewPlayback = nil
                self.previewOwner = nil
                self.deliverPreviewFrame = nil
            }
            self.activitySubPage = subPage
            if previous != next {
                self.portsRefreshPaused = false
                self.processesRefreshPaused = false
                if !self.wantsPorts { self.rescanUntil = 0 }
                if hadProcesses && !self.wantsProcesses {
                    self.lastProcessScan = -.infinity
                    self.processScanner.reset()
                }
                if !self.effectivelyPaused {
                    let now = ProcessInfo.processInfo.systemUptime
                    if !wasScanningPorts && self.portsScanActive { self.scanPorts(now: now) }
                    if !wasScanningProcesses && self.processesScanActive {
                        self.processScanner.reset()
                        self.scanProcesses(now: now)
                    }
                }
            }
            if self.interval > 0, !self.effectivelyPaused { self.scheduleNextTick() }
            self.evictColdHistoryIfIdle()
        }
    }

    func setPortsPaused(_ value: Bool) {
        queue.async {
            guard self.portsRefreshPaused != value else { return }
            let wasScanning = self.portsScanActive
            self.portsRefreshPaused = value
            if !wasScanning, self.portsScanActive, !self.effectivelyPaused {
                self.scanPorts(now: ProcessInfo.processInfo.systemUptime)
            }
            if self.interval > 0, !self.effectivelyPaused { self.scheduleNextTick() }
            self.evictColdHistoryIfIdle()
        }
    }

    func setProcessesPaused(_ value: Bool) {
        queue.async {
            guard self.processesRefreshPaused != value else { return }
            let wasScanning = self.processesScanActive
            self.processesRefreshPaused = value
            if !wasScanning, self.processesScanActive, !self.effectivelyPaused {
                let now = ProcessInfo.processInfo.systemUptime
                self.processScanner.reset()
                self.scanProcesses(now: now)
            }
            if self.interval > 0, !self.effectivelyPaused { self.scheduleNextTick() }
            self.evictColdHistoryIfIdle()
        }
    }

    func rescanPorts() {
        queue.async {
            guard self.wantsPorts, !self.effectivelyPaused, !self.isScreenInactive else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if self.portsScanActive { self.rescanUntil = now + 4 }
            self.scanPorts(now: now, forced: true)
            self.scheduleNextTick()
        }
    }

    func rescanProcesses() {
        queue.async {
            guard self.wantsProcesses, !self.effectivelyPaused, !self.isScreenInactive else { return }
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
    var onSample: (([String:Double], [String:[MetricPoint]], Bool, ResolvedRunner?, Bool, PanelSnapshot?, HistorySnapshot?) -> Void)?
    var onDashboardSample: ((PanelSnapshot?, HistorySnapshot?) -> Void)?
    var onAlert: ((AlertEvent) -> Void)?

    func setPowerNotificationInstalled(_ installed: Bool) {
        queue.async { self.hasPowerNotification = installed }
    }

    func setOverviewTrendKeys(_ keys: [String]?) {
        queue.async { self.overviewTrendKeys = keys }
    }

    func start() {
        queue.async {
            self.timer.setEventHandler { [weak self] in self?.fire() }
            self.timer.schedule(deadline: .now())
            let now = self.monotonicNow()
            self.refreshPowerSource(now: now)
            _ = self.file.reload()
            self.publishConfig()
            if self.persistHistory {
                self.store.deferDiskHistory()
                self.lastHistorySave = now
            }
            self.syncPauseState()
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
            let wasInactive = self.isScreenInactive
            if value {
                if reason == "sleep" && self.persistHistory && self.hasUnsavedHistory {
                    self.saveHistory(at: self.monotonicNow())
                }
                self.conditions.insert(reason)
            } else {
                self.conditions.remove(reason)
            }
            self.refreshPowerSource(now: self.monotonicNow())
            self.syncPauseState()
            // Refresh the menu bar immediately when unlocking after background locked recording.
            if wasInactive && !self.isScreenInactive && !self.effectivelyPaused {
                self.lastTick = -.infinity
                self.timer.schedule(deadline: .now())
            }
        }
    }

    func notifyPowerSourceChanged() {
        queue.async {
            let previous = self.onBattery
            self.refreshPowerSource(now: self.monotonicNow())
            let changedSource = self.onBattery != previous
            if changedSource { self.providers.invalidateStorage() }
            if changedSource || self.isScreenInactive {
                self.syncPauseState()
            }
            // IOPS also reports ordinary updates while the power source stays the same.
            if changedSource && !self.effectivelyPaused {
                self.lastTick = -.infinity
                self.timer.schedule(deadline: .now())
            }
        }
    }

    private func syncPauseState() {
        let nextPaused = shouldPause()
        if nextPaused == effectivelyPaused {
            if !nextPaused, interval > 0 { scheduleNextTick() }
            return
        }
        effectivelyPaused = nextPaused
        if nextPaused {
            if persistHistory && hasUnsavedHistory {
                saveHistory(at: monotonicNow())
            }
            providers.reset()
            timer.schedule(deadline: .distantFuture)
        } else {
            providers.reset()
            processScanner.reset()
            lastProcessScan = -.infinity
            lastMenuUpdate = -.infinity
            interval = 0
            lastTick = -.infinity
            segment += 1
            rules.reset()
            runnerStateEvaluator.reset()
            timer.schedule(deadline: .now())
        }
    }
    private func publishConfig() {
        let config = file.config, issue = file.issue
        lastConfigCheck = monotonicNow()
        lastMenuUpdate = -.infinity
        let wasPersisting = persistHistory
        persistHistory = config.panel.persistHistory
        if persistHistory && !wasPersisting {
            lastHistorySave = -Double.infinity
        } else if !persistHistory && wasPersisting {
            store.ensureDiskHistoryLoaded(monotonicNow: monotonicNow())
        }
        let runner = config.menubar.runner
        runnerConfig = runner
        runnerStateEvaluator.reset()
        resolvedRunner = RunnerStateEvaluator.resolvePinned(config: runner, stateName: runner.activeState)
        if runner.enabled {
            runnerTiming = MenuBarRunner.frameTiming(for: resolvedRunner)
        } else {
            runnerTiming = MenuBarRunner.FrameTiming(count: 1)
            lastRunnerStep = -Double.infinity
            runnerPausedByThreshold = false
        }
        runnerFrame %= max(1, runnerTiming.count)
        trendKeys = Self.extractMenuTrendKeys(from: config.menubar.items)
        var reportFlags: UInt32 = 0
        var thermalMask: UInt32 = 0
        var needsPower = false
        var needsStorage = false
        var needsBatteryTemp = false
        var needsSwap = false
        var needsPressure = false
        var needsLoad = false
        let inspectKey: (String?) -> Void = { key in
            guard let key else { return }
            if key == "gpu.usage" {
                reportFlags |= HardwareProvider.reportFlagGpuUsage
            } else if key == "power.total" || key == "cpu.power" || key == "gpu.power" || key == "ane.power" {
                reportFlags |= HardwareProvider.reportFlagEnergy
            } else if key.hasPrefix("cpu.freq") || key == "gpu.freq" {
                reportFlags |= HardwareProvider.reportFlagFreq
            }
            if key == "battery.watt" || key == "battery.systemLoad"
                || key.hasPrefix("battery.input") {
                needsPower = true
            }
            if key == "battery.temp" {
                needsBatteryTemp = true
            } else if key == "temp.cpu" {
                thermalMask |= HardwareProvider.thermalMaskCpu
            } else if key == "temp.gpu" {
                thermalMask |= HardwareProvider.thermalMaskGpu
            } else if key == "temp.soc" {
                thermalMask |= HardwareProvider.thermalMaskSoc
            } else if key == "temp.ane" {
                thermalMask |= HardwareProvider.thermalMaskAne
            } else if key.hasPrefix("fan.") {
                thermalMask |= HardwareProvider.thermalMaskFan
            }
            if key.hasPrefix("disk.") || (key.hasPrefix("battery.") && key != "battery.state") {
                needsStorage = true
            }
            if key.hasPrefix("swap.") { needsSwap = true }
            if key == "mem.pressure" { needsPressure = true }
            if key.hasPrefix("cpu.load") { needsLoad = true }
        }
        for item in config.menubar.items { inspectKey(item.metric) }
        for alert in config.alerts { inspectKey(alert.metric) }
        if runner.enabled {
            inspectKey(runner.metric)
            for state in runner.states ?? [] where state.isEnabled {
                inspectKey(state.metric)
                inspectKey(state.speedMetric)
            }
        }
        configReportFastFlags = reportFlags
        configThermalFastMask = thermalMask
        configNeedsFastPower = needsPower
        configNeedsFastStorage = needsStorage
        configNeedsFastBatteryTemp = needsBatteryTemp
        configNeedsFastSwap = needsSwap
        configNeedsFastPressure = needsPressure
        configNeedsFastLoad = needsLoad
        store.configureHistory(windows: config.panel.curveWindow)
        DispatchQueue.main.async { self.onConfig?(config, issue) }
    }

    static func extractMenuTrendKeys(from items: [Config.Menu.Item]) -> [String] {
        var result: [String] = []
        for item in items {
            if item.resolvedGraph == .sparkline || item.displayTemplate.contains("{min}") || item.displayTemplate.contains("{max}") {
                if !result.contains(item.metric) { result.append(item.metric) }
            }
        }
        return result
    }
    private var runnerActive: Bool {
        runnerConfig.enabled && runnerTiming.count > 1 && !runnerPausedByThreshold && !isScreenInactive && !(file.config.menubar.hideWhenIdle && idle)
    }
    private var runnerStepInterval: Double {
        runnerTiming.interval(for: resolvedRunner, frame: runnerFrame, load: runnerLoad, onBattery: onBattery, idle: idle)
    }
    private var previewStepInterval: Double? {
        guard !isScreenInactive, previewInDashboard ? dashboard.settingsVisible : settingsOpen,
              let previewPlayback, previewPlayback.isAnimated else { return nil }
        return previewPlayback.timing.interval(
            for: previewPlayback.runner, frame: previewFrame % max(1, previewPlayback.timing.count),
            load: previewPlayback.load, onBattery: onBattery, idle: false
        )
    }
    private var needsLiveColdHistory: Bool {
        historyOpen || dashboard.history || (dashboard.overview && dashboard.curveWindow > 60)
    }

    private func evictColdHistoryIfIdle() {
        guard persistHistory, !needsLiveColdHistory, store.isHistoryHydrated else { return }
        if hasUnsavedHistory {
            saveHistory(at: monotonicNow())
        } else {
            store.evictColdHistory()
        }
    }

    private static let runnerCoalescingWindow = 0.03

    private func fire() {
        guard !effectivelyPaused else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        let sampleDue = uptime >= lastTick + interval - (runnerActive ? Self.runnerCoalescingWindow : 0.005)
        if sampleDue {
            lastTick = uptime
            sample(uptime: uptime)
            if effectivelyPaused { return }
        }
        let scanSlack = sampleDue ? Self.processCoalescingWindow : 0.005
        if portsScanActive, uptime >= lastScan + scanInterval(at: uptime) - scanSlack {
            scanPorts(now: uptime)
        }
        if processesScanActive, uptime >= nextProcessScan - scanSlack {
            scanProcesses(now: uptime)
        }
        let runnerSlack = sampleDue ? Self.runnerCoalescingWindow : 0.004
        if runnerActive, uptime >= lastRunnerStep + runnerStepInterval - runnerSlack {
            lastRunnerStep = uptime
            runnerFrame = (runnerFrame + 1) % runnerTiming.count
            let nextFrame = runnerFrame
            DispatchQueue.main.async { self.onRunnerFrame?(nextFrame) }
        }
        if let playback = previewPlayback, let deliverPreviewFrame, let step = previewStepInterval,
           uptime >= lastPreviewStep + step - 0.004 {
            lastPreviewStep = uptime
            previewFrame = playback.playsBadges ? previewFrame + 1 : (previewFrame + 1) % playback.timing.count
            let nextFrame = previewFrame
            DispatchQueue.main.async { deliverPreviewFrame(nextFrame) }
        }
        scheduleNextTick(refreshCadence: sampleDue, now: sampleDue ? nil : uptime)
    }
    private func scanInterval(at now: Double) -> Double {
        let refresh = file.config.ports.refresh
        return now < rescanUntil ? min(0.8, refresh) : refresh
    }
    private func saveHistory(at now: Double) {
        lastHistorySave = now
        hasUnsavedHistory = !store.saveToDisk(monotonicNow: now, evictCold: !needsLiveColdHistory)
    }

    private static func reportFlag(for metric: String) -> UInt32 {
        if metric == "gpu.usage" { return HardwareProvider.reportFlagGpuUsage }
        if metric == "power.total" || metric == "cpu.power" || metric == "gpu.power" || metric == "ane.power" {
            return HardwareProvider.reportFlagEnergy
        }
        if metric.hasPrefix("cpu.freq") || metric == "gpu.freq" { return HardwareProvider.reportFlagFreq }
        return 0
    }

    private static func thermalMask(for metric: String) -> UInt32 {
        if metric == "temp.cpu" { return HardwareProvider.thermalMaskCpu }
        if metric == "temp.gpu" { return HardwareProvider.thermalMaskGpu }
        if metric == "temp.soc" { return HardwareProvider.thermalMaskSoc }
        if metric == "temp.ane" { return HardwareProvider.thermalMaskAne }
        if metric.hasPrefix("fan.") { return HardwareProvider.thermalMaskFan }
        return 0
    }

    private func sample(uptime: Double) {
        let now = monotonicNow()
        if now - lastConfigCheck >= 3.0 {
            lastConfigCheck = now
            if file.reload() {
                publishConfig()
                syncPauseState()
                if effectivelyPaused { return }
            }
        }
        if now - lastPowerCheck >= (hasPowerNotification ? 60 : 5) {
            refreshPowerSource(now: now)
            if shouldPause() {
                syncPauseState()
                return
            }
        }
        let overviewActive = panelOpen || dashboard.overview
        let fastPower = overviewActive
            || (historyOpen && historyMetric.hasPrefix("battery."))
            || (dashboard.history && dashboard.historyMetric.hasPrefix("battery."))
            || configNeedsFastPower
        let fastStorage = overviewActive
            || (historyOpen && (historyMetric.hasPrefix("disk.") || historyMetric.hasPrefix("battery.")))
            || (dashboard.history && (dashboard.historyMetric.hasPrefix("disk.") || dashboard.historyMetric.hasPrefix("battery.")))
            || configNeedsFastStorage
        let fastBatteryTemp = overviewActive
            || (historyOpen && historyMetric == "battery.temp")
            || (dashboard.history && dashboard.historyMetric == "battery.temp")
            || configNeedsFastBatteryTemp
        let reportFastFlags: UInt32 = overviewActive ? HardwareProvider.reportFlagAll : (
            configReportFastFlags
            | (historyOpen ? Self.reportFlag(for: historyMetric) : 0)
            | (dashboard.history ? Self.reportFlag(for: dashboard.historyMetric) : 0)
        )
        let thermalFastMask: UInt32 = overviewActive ? HardwareProvider.thermalMaskAll : (
            configThermalFastMask
            | (historyOpen ? Self.thermalMask(for: historyMetric) : 0)
            | (dashboard.history ? Self.thermalMask(for: dashboard.historyMetric) : 0)
        )
        let fastSwap = overviewActive
            || (historyOpen && historyMetric.hasPrefix("swap."))
            || (dashboard.history && dashboard.historyMetric.hasPrefix("swap."))
            || configNeedsFastSwap
        let fastPressure = overviewActive
            || (historyOpen && historyMetric == "mem.pressure")
            || (dashboard.history && dashboard.historyMetric == "mem.pressure")
            || configNeedsFastPressure
        let fastLoad = overviewActive
            || (historyOpen && historyMetric.hasPrefix("cpu.load"))
            || (dashboard.history && dashboard.historyMetric.hasPrefix("cpu.load"))
            || configNeedsFastLoad
        let values = providers.sample(
            at: now,
            cadence: interval,
            reportFastFlags: reportFastFlags,
            thermalFastMask: thermalFastMask,
            fastPower: fastPower,
            fastStorage: fastStorage,
            fastBatteryTemp: fastBatteryTemp,
            fastSwap: fastSwap,
            fastPressure: fastPressure,
            fastLoad: fastLoad
        )
        if store.frame >= 1 && (now - lastMemoryRelief >= 30.0) {
            lastMemoryRelief = now
            malloc_zone_pressure_relief(nil, 0)
        }
        let screenInactive = isScreenInactive
        store.record(values, at: now, segment: segment)
        if persistHistory {
            hasUnsavedHistory = true
            if now - lastHistorySave >= Self.historySaveInterval {
                saveHistory(at: now)
            }
        }
        let events = rules.evaluate(file.config.alerts, values: values, at: now)
        if runnerConfig.enabled && !screenInactive {
            let nextResolved = runnerStateEvaluator.evaluate(
                config: runnerConfig, values: values, idle: idle,
                hasActiveAlert: rules.hasActiveAlert, at: now
            )
            if nextResolved != resolvedRunner {
                resolvedRunner = nextResolved
                runnerTiming = MenuBarRunner.frameTiming(for: nextResolved)
                runnerFrame = 0
                lastRunnerStep = uptime
                DispatchQueue.main.async { self.onRunnerFrame?(0) }
            } else if runnerTiming.count == 0 {
                runnerTiming = MenuBarRunner.frameTiming(for: resolvedRunner)
            }
            let eval = MenuBarRunner.evaluateLoad(resolved: resolvedRunner, value: values[resolvedRunner.speedMetric])
            runnerLoad = eval.load
            let wasPaused = runnerPausedByThreshold
            runnerPausedByThreshold = eval.paused
            if eval.paused && !wasPaused && runnerFrame != 0 {
                runnerFrame = 0
                DispatchQueue.main.async { self.onRunnerFrame?(0) }
            }
        }
        if screenInactive {
            if !events.isEmpty {
                DispatchQueue.main.async {
                    for event in events { self.onAlert?(event) }
                }
            }
            return
        }
        let history = historyOpen ? store.historySnapshot(for: historyMetric, window: historyWindow) : nil
        let snapshot = panelOpen ? store.snapshot(trendKeys: overviewTrendKeys) : nil
        let dashSnapshot: PanelSnapshot?
        if dashboard.overview {
            var keys = dashboard.trendKeys
            if let first = keys.first,
               first.hasPrefix("cpu.usage.") || first.hasPrefix("cpu.freq."),
               !CPUProvider.hasClusterUsage(in: values) {
                // Use the aggregate curve while the sampled core count differs from the topology.
                let end = keys.firstIndex { !$0.hasPrefix("cpu.") } ?? keys.endIndex
                let aggregate = first.hasPrefix("cpu.freq.") ? "cpu.freq" : "cpu.usage"
                keys.replaceSubrange(..<end, with: [aggregate])
            }
            dashSnapshot = store.snapshot(trendKeys: keys, window: dashboard.curveWindow)
        } else {
            dashSnapshot = nil
        }
        let dashHistory = dashboard.history
            ? store.historySnapshot(for: dashboard.historyMetric, window: dashboard.historyWindow)
            : nil
        let isIdle = idle
        let activeRunner: ResolvedRunner? = runnerConfig.enabled ? resolvedRunner : nil
        let sampling = file.config.sampling
        let menuCadence = min(1.0, max(0.25, isIdle ? sampling.idle : onBattery ? sampling.onBattery : sampling.active))
        let menuDue = (now - lastMenuUpdate >= menuCadence - 0.05) || lastMenuIdle != isIdle || lastMenuRunner != activeRunner
        if menuDue {
            lastMenuUpdate = now
            lastMenuIdle = isIdle
            lastMenuRunner = activeRunner
        }
        let previewVisible = settingsOpen || dashboard.settingsVisible
        let menuVisible = !(file.config.menubar.hideWhenIdle && isIdle)
        let trends = ((menuDue && menuVisible) || previewVisible) ? store.menuTrends(keys: trendKeys) : [:]
        let needsMain = menuDue || panelOpen || historyOpen || portsOpen || settingsOpen || dashboard.isOpen || !events.isEmpty
        if needsMain {
            DispatchQueue.main.async {
                self.onSample?(values, trends, isIdle, activeRunner, menuDue, snapshot, history)
                if dashSnapshot != nil || dashHistory != nil {
                    self.onDashboardSample?(dashSnapshot, dashHistory)
                }
                for event in events { self.onAlert?(event) }
            }
        }
    }

    private func scheduleNextTick(refreshCadence: Bool = true, now knownNow: Double? = nil) {
        let now = knownNow ?? ProcessInfo.processInfo.systemUptime
        if refreshCadence { updateCadence(at: now) }
        let sampleDeadline = lastTick + interval
        var earliest = sampleDeadline
        if portsScanActive {
            let portsDeadline = lastScan + scanInterval(at: now)
            if portsDeadline + Self.processCoalescingWindow < sampleDeadline {
                earliest = min(earliest, portsDeadline)
            }
        }
        // Let a nearby hardware tick service a due process scan on the same wakeup.
        if processesScanActive, nextProcessScan + Self.processCoalescingWindow < sampleDeadline {
            earliest = min(earliest, nextProcessScan)
        }
        var leewayMs = isScreenInactive ? max(250, min(1000, Int((interval * 100).rounded()))) : 100
        if runnerActive && !idle {
            let step = runnerStepInterval
            earliest = min(earliest, lastRunnerStep + step)
            leewayMs = max(5, min(50, Int((step * 200).rounded())))
        }
        if let step = previewStepInterval {
            earliest = min(earliest, lastPreviewStep + step)
            leewayMs = min(leewayMs, max(5, min(50, Int((step * 200).rounded()))))
        }
        timer.schedule(deadline: .now() + max(0, earliest - now), leeway: .milliseconds(leewayMs))
    }
    private func updateCadence(at now: Double) {
        let sampling = file.config.sampling
        let preferred: Double
        if isScreenInactive {
            preferred = max(sampling.idle, onBattery ? sampling.onBattery : sampling.active)
        } else {
            if idle || now >= nextIdleCheck {
                let elapsed = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
                idle = elapsed >= 60
                nextIdleCheck = idle ? -Double.infinity : now + max(1.0, 60.0 - elapsed)
            }
            let dashTelemetryOpen = dashboard.overview || dashboard.history || dashboard.ports || dashboard.processes
            let anyLivePanel = panelOpen || historyOpen || portsOpen || dashTelemetryOpen
            preferred = anyLivePanel ? sampling.panelOpen : idle ? sampling.idle : onBattery ? sampling.onBattery : sampling.active
        }
        interval = min(60, max(0.25, preferred))
    }
}
