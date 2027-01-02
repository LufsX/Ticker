import AppKit
import IOKit.ps

/// Multiply before history bucketing so changes in clock speed and load stay paired.
enum ProcessorLoadM {
    private static let clusters = CPUProvider.activeClusterKinds.map { kind in
        let suffix = ["", ".e", ".p", ".s"][Int(kind)]
        let count = CPUProvider.clusterKinds.filter { $0 == kind }.count
        return (usage: "cpu.usage" + suffix, frequency: "cpu.freq" + suffix,
                result: "cpu.busyMHz" + suffix, peak: "cpu.maxMHz" + suffix,
                percent: "cpu.mPct" + suffix, count: count)
    }

    static var singlePeakKey: String? {
        guard clusters.count == 1, clusters[0].count == CPUProvider.clusterKinds.count else { return nil }
        return clusters[0].peak
    }

    static func calculate(usage: Double?, frequency: Double?) -> Double? {
        guard let usage, let frequency, usage.isFinite, frequency.isFinite,
              usage >= 0, frequency >= 0 else { return nil }
        return frequency * usage / 100
    }

    static func percent(_ load: Double?, peak: Double?) -> Double? {
        guard let load, load.isFinite, let peak, peak.isFinite, peak > 0 else { return nil }
        return load / peak * 100
    }

    static func add(to values: inout [String: Double]) {
        let gpu = calculate(usage: values["gpu.usage"], frequency: values["gpu.freq"])
        values["gpu.busyMHz"] = gpu
        values["gpu.mPct"] = percent(gpu, peak: values["gpu.maxMHz"])

        // Compare total busy cycles to the capacity of the same set of cores.
        // Never substitute the fastest tier's clock for a missing tier.
        var weighted = 0.0, capacity = 0.0
        var count = 0
        for cluster in clusters {
            let load = calculate(usage: values[cluster.usage], frequency: values[cluster.frequency])
            let peak = values[cluster.peak]
            values[cluster.result] = load
            values[cluster.percent] = percent(load, peak: peak)
            guard let load else { continue }
            weighted += load * Double(cluster.count)
            count += cluster.count
            if let peak, peak > 0 { capacity += peak * Double(cluster.count) }
            else { capacity = .nan }
        }
        if count > 0, count == CPUProvider.clusterKinds.count {
            values["cpu.busyMHz"] = weighted / Double(count)
            values["cpu.mPct"] = percent(weighted, peak: capacity)
        } else if clusters.count <= 1 {
            let load = calculate(usage: values["cpu.usage"], frequency: values["cpu.freq"])
            values["cpu.busyMHz"] = load
            values["cpu.mPct"] = percent(load, peak: singlePeakKey.flatMap { values[$0] })
        } else {
            values["cpu.busyMHz"] = nil
            values["cpu.mPct"] = nil
        }
    }
}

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

    func releaseMemoryBandwidth() { hardware.releaseMemoryBandwidth() }

    var lastPowerSampleTime: Double { hardware.lastPowerReadAt }

    func sample(
        at now: Double,
        cadence: Double = 1,
        reportFastFlags: UInt32 = HardwareProvider.reportFlagAll,
        thermalFastMask: UInt32 = HardwareProvider.thermalMaskAll,
        fastPower: Bool = true,
        fastStorage: Bool = true,
        queryPurgeable: Bool = true,
        forceStorageRead: Bool = false,
        querySmart: Bool = true,
        queryWiFi: Bool = true,
        fastBatteryTemp: Bool = false,
        fastSwap: Bool = true,
        fastPressure: Bool = true,
        fastLoad: Bool = true,
        fastNetwork: Bool = true,
        fastCores: Bool = true
    ) -> [String: Double] {
        var values = [String: Double](minimumCapacity: lastCount)
        cpu.sample(into: &values, at: now, cadence: cadence, fastLoad: fastLoad, fastCores: fastCores)
        memory.sample(into: &values, at: now, cadence: cadence, fastSwap: fastSwap, fastPressure: fastPressure)
        hardware.sample(
            into: &values,
            at: now,
            cadence: cadence,
            reportFastFlags: reportFastFlags,
            thermalFastMask: thermalFastMask,
            fastPower: fastPower,
            fastStorage: fastStorage,
            queryPurgeable: queryPurgeable,
            forceStorageRead: forceStorageRead,
            querySmart: querySmart,
            fastBatteryTemp: fastBatteryTemp
        )
        network.sample(into: &values, at: now, cadence: cadence, fastNetwork: fastNetwork, queryWiFi: queryWiFi)
        ProcessorLoadM.add(to: &values)
        lastCount = values.count
        return values
    }
}

// Both settings surfaces can be open with different unsaved tile configurations.
struct TilePreviewDemand: Equatable {
    struct Extras: Equatable {
        var network = false
        var volumes = false
        var bluetooth = false
    }

    private(set) var trends: [String]
    fileprivate var fast = Sampler.FastSamplingDemand()
    private(set) var processes = false
    private(set) var ports = false
    private(set) var extras = Extras()

    init(_ draft: [Config.Panel.Tile]) {
        let tiles = draft.filter { !$0.hidden && HardwareCapabilities.supports($0.id) }
        trends = Self.trendKeys(for: tiles)
        Sampler.includeTiles(tiles, in: &fast)
        for tile in tiles {
            switch tile.id {
            case "ports": ports = true
            case "processes": processes = true
            case "network": extras.network = true
            case "bluetooth": extras.bluetooth = true
            case "disk" where tile.span == 2:
                if tile.resolvedStyle == .ring || tile.resolvedStyle == .bar { extras.volumes = true }
            case "battery" where tile.span == 2 && tile.resolvedStyle == .ring:
                extras.bluetooth = true
            default: break
            }
        }
    }

    static func combined(_ panel: Self?, _ dashboard: Self?) -> Self? {
        guard let panel, let dashboard else { return panel ?? dashboard }
        var result = panel
        result.trends = dashboard.addingTrends(to: panel.trends)
        result.fast.formUnion(dashboard.fast)
        result.processes = panel.processes || dashboard.processes
        result.ports = panel.ports || dashboard.ports
        result.extras.network = panel.extras.network || dashboard.extras.network
        result.extras.volumes = panel.extras.volumes || dashboard.extras.volumes
        result.extras.bluetooth = panel.extras.bluetooth || dashboard.extras.bluetooth
        return result
    }

    func addingTrends(to menu: [String]) -> [String] {
        var result = menu
        for key in trends where !result.contains(key) { result.append(key) }
        return result
    }

    static func trendKeys(for tiles: [Config.Panel.Tile]) -> [String] {
        var keys: [String] = []
        keys.reserveCapacity(8)
        for tile in tiles where !tile.hidden {
            let style = tile.resolvedStyle
            switch (tile.id, style) {
            case ("cpu", .sparkline), ("gpu", .sparkline), ("cpu", .combined), ("gpu", .combined):
                keys.append(tile.primary.key(tile.id))
                if tile.id == "cpu", tile.primary == .usage { keys.append("cpu.system") }
            case ("memory", .pressure):
                keys.append("mem.pressure")
            case ("disk", .pulse):
                keys.append("disk.read")
                keys.append("disk.write")
            case ("network", .sparkline), ("network", .duplex):
                keys.append("net.down")
                keys.append("net.up")
            case ("thermal", .sparkline):
                keys.append("temp.cpu")
            case ("power", .sparkline):
                keys.append("battery.systemLoad")
                keys.append("power.total")
            case ("battery", .sparkline):
                keys.append("battery.pct")
            case ("fan", .sparkline):
                keys.append("fan.rpm")
                keys.append("fan.0.rpm")
                keys.append("fan.1.rpm")
            case ("swap", .sparkline):
                keys.append("swap.used")
            default: break
            }
        }
        return keys
    }
}

/// All mutable provider and history state belongs to this queue.
final class Sampler {
    let queue = DispatchQueue(label: "com.ticker.sampler", qos: .utility, autoreleaseFrequency: .workItem)
    private var timer: DispatchSourceTimer?
    private lazy var providers = MetricProviders()
    let store = MetricsStore()
    let file = ConfigFile()
    private var interval = 0.0
    private var lastTick = -Double.infinity
    private var segment = 0
    private var conditions = Set<String>()
    private enum RunMode: Equatable {
        case active
        case awakeWatchOnly
        case paused
    }

    private var runMode: RunMode = .active
    private var effectivelyPaused: Bool { runMode != .active }
    private var lastAwakeBatteryCheck = -Double.infinity
    private var startupReliefPending = true
    private var startupSampleTicks: UInt8 = 0
    private var lastPowerCheck = -Double.infinity
    private var onBattery = false
    private var hasPowerNotification = false
    private var overviewTrendKeys: [String]?
    private var isScreenInactive: Bool { conditions.contains("display") || conditions.contains("lock") }
    private var shouldRecordWhileLocked: Bool {
        let s = file.config.sampling
        return onBattery ? s.recordWhileLockedOnBattery : s.recordWhileLockedOnAC
    }
    private func desiredRunMode() -> RunMode {
        if conditions.contains("sleep") { return .paused }
        if isScreenInactive {
            if shouldRecordWhileLocked { return .active }
            return AwakeController.needsBackgroundWatch ? .awakeWatchOnly : .paused
        }
        return .active
    }
    func syncAwakeWatch() {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.syncPauseState()
        }
    }
    private func refreshPowerSource(now: Double) {
        lastPowerCheck = now
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() {
            onBattery = (type as String) == kIOPSBatteryPowerValue
            TimelineTracker.shared.recordPowerSource(onAC: !onBattery)
        }
    }
    private var thermalState: ProcessInfo.ThermalState = .nominal
    private var lowPowerMode = false
    private var configDirSource: DispatchSourceFileSystemObject?
    private var configFileSource: DispatchSourceFileSystemObject?
    private var configReloadWorkItem: DispatchWorkItem?
    private var configDirWatchedPath: String?
    private var configFileInode: ino_t?
    private var stopped = false
    struct DashboardDemand: Equatable {
        var overview = false
        var compactHUD = false
        var metrics = FastSamplingDemand()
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
        var historyOverlayMetric: String? = nil
        var historyPaused: Bool = false
        var historyPausedAt: Double? = nil

        var isOpen: Bool { overview || history || ports || processes || settingsVisible }
    }

    private var dashboard = DashboardDemand()
    private var panelOpen = false
    private var historyOpen = false
    private var historyMetric = "cpu.usage"
    private var historyWindow = HistoryWindows.defaults[0]
    private var historyOverlayMetric: String? = nil
    private var historyPaused = false
    private var persistHistory = false
    private var lastHistorySave = -Double.infinity
    private var hasUnsavedHistory = false
    private static let historySaveInterval = 300.0

    func selectHistory(metric: String, window: Int, deliver: @escaping (HistorySnapshot) -> Void) {
        queue.async {
            let previousFast = self.fastSampling
            self.historyMetric = metric
            self.historyWindow = window
            self.refreshFastSamplingDemand()
            let snapshot = self.store.historySnapshot(for: metric, window: window)
            let isEmpty = snapshot.points.isEmpty
            self.lastHistoryEmpty = isEmpty
            self.lastHistoryPush = isEmpty ? -.infinity : MetricsStore.monotonicNow()
            self.enqueueDelivery {
                $0.selectedHistory = { deliver(snapshot) }
                $0.sample?.history = nil
            }
            if (isEmpty || self.fastSampling != previousFast), !self.effectivelyPaused {
                self.lastTick = -.infinity
                self.timer?.schedule(deadline: .now())
            }
        }
    }

    func selectHistoryOverlay(metric: String?, window: Int, until endTimestamp: Double? = nil, deliver: @escaping (HistorySnapshot?) -> Void) {
        queue.async {
            let previousFast = self.fastSampling
            let clean = (metric?.isEmpty == false) ? metric : nil
            self.historyOverlayMetric = clean
            self.historyWindow = window
            self.refreshFastSamplingDemand()
            guard let clean else {
                self.enqueueDelivery {
                    $0.selectedOverlay = { deliver(nil) }
                    $0.deliverHistoryOverlay = false
                    $0.historyOverlay = nil
                }
                return
            }
            let snapshot = self.store.historySnapshot(for: clean, window: window, until: endTimestamp)
            let isEmpty = snapshot.points.isEmpty
            if isEmpty {
                self.lastHistoryEmpty = true
                self.lastHistoryPush = -.infinity
            }
            self.enqueueDelivery {
                $0.selectedOverlay = { deliver(snapshot) }
                $0.deliverHistoryOverlay = false
                $0.historyOverlay = nil
            }
            if (isEmpty || self.fastSampling != previousFast), !self.effectivelyPaused {
                self.lastTick = -.infinity
                self.timer?.schedule(deadline: .now())
            }
        }
    }

    func setHistoryPaused(_ paused: Bool) {
        queue.async {
            self.historyPaused = paused
            self.refreshFastSamplingDemand()
        }
    }

    func setThermalState(_ state: ProcessInfo.ThermalState) {
        queue.async {
            guard self.thermalState != state else { return }
            self.thermalState = state
            TimelineTracker.shared.recordThermalState(state)
        }
    }

    func setLowPowerMode(_ enabled: Bool) {
        queue.async {
            guard self.lowPowerMode != enabled else { return }
            self.lowPowerMode = enabled
            if !self.effectivelyPaused && self.interval > 0 {
                self.scheduleNextTick()
            }
        }
    }

    func requestSnapshot(trendKeys: [String]?, window: Int = 60, deliver: @escaping (PanelSnapshot) -> Void) {
        queue.async {
            let snapshot = self.store.snapshot(trendKeys: trendKeys, window: window)
            DispatchQueue.main.async { deliver(snapshot) }
        }
    }

    func setMenuBarOccluded(_ occluded: Bool) {
        queue.async {
            guard self.menuBarOccluded != occluded else { return }
            self.menuBarOccluded = occluded
            if !occluded {
                self.lastMenuUpdate = -.infinity
                if !self.effectivelyPaused && self.interval > 0 {
                    self.scheduleNextTick(refreshCadence: false)
                }
            }
        }
    }

    func setRunnerOccluded(_ occluded: Bool) {
        queue.async {
            guard self.runnerOccluded != occluded else { return }
            self.runnerOccluded = occluded
            if !occluded { self.lastMenuUpdate = -.infinity }
            if !self.effectivelyPaused && self.interval > 0 { self.scheduleNextTick(refreshCadence: false) }
        }
    }

    func revealMenu() {
        queue.async {
            self.idle = false
            self.nextIdleCheck = ProcessInfo.processInfo.systemUptime + 60
            self.lastMenuUpdate = -.infinity
            if !self.effectivelyPaused && self.interval > 0 { self.scheduleNextTick() }
        }
    }

    func clearPersistedHistory() async throws {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            queue.async(execute: DispatchWorkItem {
                let now = MetricsStore.monotonicNow()
                do {
                    try self.store.clearDiskHistory(at: now)
                    try TimelineTracker.shared.clearAll()
                    self.cachedDashTrends = nil
                    self.lastHistorySave = now
                    self.hasUnsavedHistory = false
                    reply.resume()
                } catch { reply.resume(throwing: error) }
            })
        }
    }

    private var idle = false
    private var nextIdleCheck = -Double.infinity
    private var rules = Rules()
    private var trendKeys: [String] = []
    struct FastSamplingDemand: Equatable {
        static let power: UInt16 = 1 << 0
        static let storage: UInt16 = 1 << 1
        static let batteryTemp: UInt16 = 1 << 2
        static let swap: UInt16 = 1 << 3
        static let pressure: UInt16 = 1 << 4
        static let load: UInt16 = 1 << 5
        static let network: UInt16 = 1 << 6
        static let cores: UInt16 = 1 << 7
        static let diskSpace: UInt16 = 1 << 8
        static let wifi: UInt16 = 1 << 9
        static let smart: UInt16 = 1 << 10
        static let regular = power | storage | batteryTemp | swap | pressure | load | network | cores

        var report: UInt32 = 0
        var thermal: UInt32 = 0
        var options: UInt16 = 0

        mutating func formUnion(_ other: Self) {
            report |= other.report
            thermal |= other.thermal
            options |= other.options
        }

        @inline(never)
        mutating func include(_ metric: String?, history: Bool = false) {
            guard let metric else { return }
            report |= Sampler.reportFlag(for: metric)
            thermal |= Sampler.thermalMask(for: metric)
            if metric.hasPrefix("battery.") {
                if history || metric == "battery.watt" || metric == "battery.systemLoad" || metric.hasPrefix("battery.input") {
                    options |= Self.power
                }
                if history || metric != "battery.state" { options |= Self.storage }
                if metric == "battery.temp" { options |= Self.batteryTemp }
            } else if metric.hasPrefix("disk.") {
                options |= Self.storage
                if metric == "disk.free" || metric == "disk.purgeable" {
                    options |= Self.diskSpace
                }
                if metric.hasPrefix("disk.smart.") {
                    options |= Self.smart
                }
            } else if metric.hasPrefix("swap.") {
                options |= Self.swap
            } else if metric == "mem.pressure" || metric == "mem.pressurePct" {
                options |= Self.pressure
            } else if metric.hasPrefix("cpu.load") {
                options |= Self.load
            } else if metric.hasPrefix("net.") {
                options |= Self.network
            } else if metric.hasPrefix("wifi.") {
                options |= Self.network | Self.wifi
            } else if metric.hasPrefix("cpu.core.") || metric.hasPrefix("cpu.usage.") || metric.hasPrefix("cpu.busyMHz") || metric.hasPrefix("cpu.mPct") {
                options |= Self.cores
            }
        }
    }

    private var alertsFastSampling = FastSamplingDemand()
    private var configFastSampling = FastSamplingDemand()
    private var fastSampling = FastSamplingDemand() {
        didSet {
            if oldValue.report & HardwareProvider.reportFlagMemBW != 0,
               fastSampling.report & HardwareProvider.reportFlagMemBW == 0 { providers.releaseMemoryBandwidth() }
        }
    }
    private var cachedDashTrends: (window: Int, keys: [String], at: Double, recent: [String: [MetricPoint]])?
    private var menuBarOccluded = false
    private var idlePolicy = MenuIdlePolicy()

    struct MenuIdlePolicy {
        var hideAll = false
        var hideRunner = false

        init() {}

        init(_ menu: Config.Menu) {
            guard menu.groupOptions != nil else {
                hideAll = menu.hideWhenIdle
                hideRunner = menu.runner.enabled && menu.hideWhenIdle
                return
            }
            let slots = MenuBarGrouping.slots(for: menu)
            hideAll = slots.allSatisfy(\.hideWhenIdle)
            hideRunner = slots.first(where: \.hasRunner)?.hideWhenIdle ?? false
        }
    }
    private var runnerOccluded = false
    private var lastHistoryPush = -Double.infinity
    private var lastHistoryEmpty = false
    private var lastDashHistoryPush = -Double.infinity
    private var lastDashHistoryEmpty = false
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

    private func clearRunnerPreview() {
        deliveryLock.withLock { pendingDelivery.previewFrame = nil }
        previewPlayback = nil
        previewOwner = nil
        deliverPreviewFrame = nil
    }

    func setRunnerPreview(_ playback: RunnerPreviewPlayback?, owner: ObjectIdentifier, restart: Bool, inDashboard: Bool = false, deliver: @escaping (Int) -> Void) {
        queue.async {
            if playback == nil {
                guard self.previewOwner == owner else { return }
            } else {
                guard inDashboard ? self.dashboard.settings : self.settingsOpen else { return }
            }
            self.deliveryLock.withLock { self.pendingDelivery.previewFrame = nil }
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
            self.ensureConfigWatchers()
            if self.file.reload() {
                self.publishConfig()
                self.syncPauseState()
            }
        }
    }

    private func cancelConfigFileWatcher() {
        configFileSource?.cancel()
        configFileSource = nil
        configFileInode = nil
    }

    private func cancelConfigDirWatcher() {
        configDirSource?.cancel()
        configDirSource = nil
        configDirWatchedPath = nil
    }

    private func cancelConfigWatchers() {
        configReloadWorkItem?.cancel()
        configReloadWorkItem = nil
        cancelConfigFileWatcher()
        cancelConfigDirWatcher()
    }

    private func scheduleConfigReload(rearmFile: Bool, rearmDir: Bool) {
        guard !stopped else { return }
        if rearmDir { cancelConfigDirWatcher() }
        if rearmFile { cancelConfigFileWatcher() }
        configReloadWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped else { return }
            self.configReloadWorkItem = nil
            self.ensureConfigWatchers()
            if self.file.reload() {
                self.publishConfig()
                self.syncPauseState()
            }
        }
        configReloadWorkItem = work
        queue.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func makeFSWatcher(
        path: String,
        mask: DispatchSource.FileSystemEvent,
        handler: @escaping (DispatchSource.FileSystemEvent) -> Void
    ) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: queue)
        source.setEventHandler { [weak source] in
            guard let source else { return }
            handler(source.data)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    private func ensureConfigWatchers() {
        guard !stopped else { return }
        let filePath = ConfigFile.url.path
        let targetDir = ConfigFile.url.deletingLastPathComponent()
        var watchDir = targetDir
        let fm = FileManager.default
        while !fm.fileExists(atPath: watchDir.path) {
            let parent = watchDir.deletingLastPathComponent()
            if parent.path == watchDir.path { break }
            watchDir = parent
        }
        let dirPath = watchDir.path
        let watchingAncestor = watchDir != targetDir
        if configDirSource == nil || configDirWatchedPath != dirPath {
            cancelConfigDirWatcher()
            if let source = makeFSWatcher(path: dirPath, mask: [.write, .delete, .rename, .revoke], handler: { [weak self] flags in
                guard let self else { return }
                let lost = flags.contains(.delete) || flags.contains(.rename) || flags.contains(.revoke)
                if lost || watchingAncestor || self.file.hasDiskChange {
                    self.scheduleConfigReload(rearmFile: false, rearmDir: lost)
                }
            }) {
                configDirSource = source
                configDirWatchedPath = dirPath
            }
        }

        var st = stat()
        if stat(filePath, &st) == 0 {
            if configFileSource == nil || configFileInode != st.st_ino {
                cancelConfigFileWatcher()
                if let source = makeFSWatcher(path: filePath, mask: [.write, .delete, .rename, .extend, .attrib, .revoke], handler: { [weak self] flags in
                    guard let self else { return }
                    let lost = flags.contains(.delete) || flags.contains(.rename) || flags.contains(.revoke)
                    self.scheduleConfigReload(rearmFile: lost, rearmDir: false)
                }) {
                    configFileSource = source
                    configFileInode = st.st_ino
                }
            }
        } else {
            cancelConfigFileWatcher()
        }
    }
    private var portsOpen = false
    private var activitySubPage: ActivitySubPage = .ports
    private var portsRefreshPaused = false
    private var processesRefreshPaused = false
    private var portScanner: PortScanner?
    private var lastScan = -Double.infinity
    private var rescanUntil = 0.0
    private let processScanner = ProcessScanner()
    private var lastProcessScan = -Double.infinity
    private var needsProcessDelta = false
    private static let processCoalescingWindow = 0.1
    var onPorts: (([PortRow]?, Bool) -> Void)?
    var onProcesses: (([ProcessRow]?, Bool) -> Void)?

    private var overviewWantsProcesses = false
    private var overviewWantsPorts = false
    private var settingsTilePreview: TilePreviewDemand?
    private var previewTrendKeys: [String] = []

    private var previewActive: Bool {
        settingsTilePreview != nil && (settingsOpen || dashboard.settingsVisible)
    }
    private var panelWantsPorts: Bool {
        (portsOpen && activitySubPage == .ports) || (panelOpen && overviewWantsPorts)
            || (previewActive && settingsTilePreview?.ports == true)
    }
    private var panelWantsProcesses: Bool {
        (portsOpen && activitySubPage == .processes) || (panelOpen && overviewWantsProcesses)
            || (previewActive && settingsTilePreview?.processes == true)
    }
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

    private struct ActivityState: Equatable {
        let wantsProcesses, wantsPorts, scanningProcesses, scanningPorts: Bool
    }

    private var activityState: ActivityState {
        ActivityState(wantsProcesses: wantsProcesses, wantsPorts: wantsPorts,
                      scanningProcesses: processesScanActive, scanningPorts: portsScanActive)
    }

    private func reconcileActivityScanners(from previous: ActivityState) {
        if !wantsPorts {
            rescanUntil = 0
            portScanner = nil
        }
        if previous.wantsProcesses && !wantsProcesses {
            lastProcessScan = -.infinity
            processScanner.reset()
        }
        guard !effectivelyPaused else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if !previous.scanningPorts && portsScanActive {
            scanPorts(now: now)
        }
        if !previous.scanningProcesses && processesScanActive {
            processScanner.reset()
            scanProcesses(now: now)
        }
    }

    func setDashboardDemand(_ next: DashboardDemand) {
        queue.async {
            guard next != self.dashboard else { return }
            let oldActivity = self.activityState
            let previousOverlay = self.dashboard.historyOverlayMetric
            let refreshHistory = next.history && (!self.dashboard.history
                || self.dashboard.historyMetric != next.historyMetric
                || self.dashboard.historyWindow != next.historyWindow
                || (self.dashboard.historyPaused && !next.historyPaused))
            let refreshOverlay = next.history && (!self.dashboard.history
                || previousOverlay != next.historyOverlayMetric
                || self.dashboard.historyWindow != next.historyWindow
                || (self.dashboard.historyPaused && !next.historyPaused))
            self.dashboard = next
            if !next.overview || next.curveWindow != self.cachedDashTrends?.window || next.trendKeys != self.cachedDashTrends?.keys {
                self.cachedDashTrends = nil
            }
            self.deliveryLock.withLock {
                if !next.overview { self.pendingDelivery.dashSnapshot = nil }
                if !next.history {
                    self.pendingDelivery.dashHistory = nil
                    self.pendingDelivery.deliverDashHistoryOverlay = false
                    self.pendingDelivery.dashHistoryOverlay = nil
                }
                if !self.wantsPorts { self.pendingDelivery.ports = nil }
                if !self.wantsProcesses { self.pendingDelivery.processes = nil }
            }
            let previousFast = self.fastSampling
            self.refreshFastSamplingDemand()
            if self.previewInDashboard && !next.settings {
                self.clearRunnerPreview()
            }
            self.reconcileActivityScanners(from: oldActivity)
            self.evictColdHistoryIfIdle()
            var needsImmediateSample = self.fastSampling != previousFast && next.history
            if refreshHistory {
                let snapshot = self.store.historySnapshot(for: next.historyMetric, window: next.historyWindow)
                let isEmpty = snapshot.points.isEmpty
                self.lastDashHistoryEmpty = isEmpty
                self.lastDashHistoryPush = isEmpty ? -.infinity : MetricsStore.monotonicNow()
                if isEmpty { needsImmediateSample = true }
                self.enqueueDelivery { $0.dashHistory = snapshot }
            }
            if refreshOverlay {
                if let overlayMetric = next.historyOverlayMetric, !overlayMetric.isEmpty {
                    let pausedUntil = next.historyPaused ? next.historyPausedAt : nil
                    let overlaySnap = self.store.historySnapshot(for: overlayMetric, window: next.historyWindow, until: pausedUntil)
                    if overlaySnap.points.isEmpty {
                        self.lastDashHistoryEmpty = true
                        self.lastDashHistoryPush = -.infinity
                        needsImmediateSample = true
                    }
                    self.enqueueDelivery {
                        $0.deliverDashHistoryOverlay = true
                        $0.dashHistoryOverlay = overlaySnap
                    }
                } else if previousOverlay != nil {
                    self.enqueueDelivery {
                        $0.deliverDashHistoryOverlay = true
                        $0.dashHistoryOverlay = nil
                    }
                }
            }
            if !self.effectivelyPaused {
                if needsImmediateSample {
                    self.lastTick = -.infinity
                    self.timer?.schedule(deadline: .now())
                } else if self.interval > 0 {
                    self.scheduleNextTick()
                }
            }
        }
    }

    // Editing a chart must not disturb another surface's scanner or timer.
    private func syncTileScanners(from previous: ActivityState) {
        guard previous != activityState else { return }
        deliveryLock.withLock {
            if !wantsProcesses { pendingDelivery.processes = nil }
            if !wantsPorts { pendingDelivery.ports = nil }
        }
        reconcileActivityScanners(from: previous)
        if interval > 0, !effectivelyPaused { scheduleNextTick() }
    }

    func setOverviewDemand(trendKeys: [String]?, processes: Bool, ports: Bool) {
        queue.async {
            self.overviewTrendKeys = trendKeys
            guard self.overviewWantsProcesses != processes || self.overviewWantsPorts != ports else { return }
            let oldActivity = self.activityState
            self.overviewWantsProcesses = processes
            self.overviewWantsPorts = ports
            self.syncTileScanners(from: oldActivity)
        }
    }

    func setSettingsTilePreview(_ demand: TilePreviewDemand?) {
        queue.async {
            guard self.settingsTilePreview != demand else { return }
            let oldActivity = self.activityState
            self.settingsTilePreview = demand
            self.previewTrendKeys = demand?.addingTrends(to: self.trendKeys) ?? []
            self.refreshFastSamplingDemand()
            self.syncTileScanners(from: oldActivity)
        }
    }

    func setPage(_ page: PanelPage?, activity subPage: ActivitySubPage) {
        queue.async {
            let oldActivity = self.activityState
            let previous = self.portsOpen ? self.activitySubPage : nil
            let next = page == .ports ? subPage : nil
            self.panelOpen = page == .metrics
            self.historyOpen = page == .history
            self.portsOpen = page == .ports
            self.settingsOpen = page == .settings
            if page == nil {
                self.historyOverlayMetric = nil
                self.historyPaused = false
            }
            self.refreshFastSamplingDemand()
            if !self.settingsOpen && !self.previewInDashboard {
                self.clearRunnerPreview()
            }
            self.activitySubPage = subPage
            self.deliveryLock.withLock {
                if !self.panelOpen { self.pendingDelivery.sample?.snapshot = nil }
                if !self.historyOpen {
                    self.pendingDelivery.sample?.history = nil
                    self.pendingDelivery.selectedHistory = nil
                    self.pendingDelivery.selectedOverlay = nil
                    self.pendingDelivery.deliverHistoryOverlay = false
                    self.pendingDelivery.historyOverlay = nil
                }
                if !self.wantsPorts { self.pendingDelivery.ports = nil }
                if !self.wantsProcesses { self.pendingDelivery.processes = nil }
            }
            if previous != next {
                self.portsRefreshPaused = false
                self.processesRefreshPaused = false
            }
            self.reconcileActivityScanners(from: oldActivity)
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

    private func readPorts() -> [PortRow] {
        if let portScanner { return portScanner.scan() }
        let scanner = PortScanner()
        portScanner = scanner
        return scanner.scan()
    }

    private func scanPorts(now: Double, forced: Bool = false) {
        let rows = readPorts()
        lastScan = now
        enqueueDelivery { $0.ports = (rows, forced || $0.ports?.forced == true) }
    }

    private func scanProcesses(now: Double, forced: Bool = false) {
        let needsDelta = !processScanner.hasBaseline
        let rows = processScanner.scan(now: now)
        // One earlier follow-up supplies the first CPU delta. Explicit refreshes run once.
        needsProcessDelta = needsDelta && !forced && rows != nil
        lastProcessScan = now
        enqueueDelivery { $0.processes = (rows ?? $0.processes?.rows, forced || $0.processes?.forced == true) }
    }
    var onConfig: ((Config, String?) -> Void)?
    var onSample: (([String:Double], [String:[MetricPoint]], Bool, ResolvedRunner?, Bool, PanelSnapshot?, HistorySnapshot?) -> Void)?
    var onHistoryOverlay: ((HistorySnapshot?) -> Void)?
    var onDashboardSample: ((PanelSnapshot?, HistorySnapshot?) -> Void)?
    var onDashboardHistoryOverlay: ((HistorySnapshot?) -> Void)?
    var onAlert: ((AlertEvent) -> Void)?

    func setPowerNotificationInstalled(_ installed: Bool) {
        queue.async { self.hasPowerNotification = installed }
    }

    func start(waitForPID: pid_t? = nil) {
        queue.async { [self] in
            if let oldPID = waitForPID, oldPID > 0, oldPID != getpid() {
                for _ in 0..<120 {
                    if kill(oldPID, 0) != 0 && errno == ESRCH { break }
                    usleep(25_000)
                }
            }
            guard self.timer == nil else { return }
            self.stopped = false
            self.thermalState = ProcessInfo.processInfo.thermalState
            self.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            self.timer = timer
            timer.setEventHandler { [weak self] in self?.fire() }
            timer.schedule(deadline: .now())
            let now = MetricsStore.monotonicNow()
            self.refreshPowerSource(now: now)
            _ = self.file.reload()
            self.ensureConfigWatchers()
            self.publishConfig()
            if self.persistHistory {
                self.store.deferDiskHistory()
                self.lastHistorySave = now
            }
            self.syncPauseState()
            timer.resume()
        }
    }
    func stop() {
        queue.sync {
            guard !self.stopped else { return }
            self.stopped = true
            self.fireDelivery.reset()
            self.deliveryLock.withLock {
                self.pendingDelivery.reset(keepingAlerts: true)
            }
            self.cancelConfigWatchers()
            self.timer?.cancel()
            self.timer = nil
            if self.persistHistory && (self.hasUnsavedHistory || self.store.needsHistoryCheckpoint || self.store.hasRecentOrWALData) {
                self.saveHistory(at: MetricsStore.monotonicNow(), fullCheckpoint: true)
            }
        }
    }

    func setPaused(_ reason: String, _ value: Bool) {
        let sleepPoint = reason == "sleep" ? TimelineTracker.captureSleepPoint() : nil
        queue.async {
            let wasInactive = self.isScreenInactive
            if value {
                if let sleepPoint, !self.conditions.contains(reason) {
                    TimelineTracker.shared.recordSleepStart(sleepPoint)
                    if self.persistHistory && self.hasUnsavedHistory {
                        self.saveHistory(at: MetricsStore.monotonicNow())
                    }
                }
                self.conditions.insert(reason)
            } else {
                if self.conditions.remove(reason) != nil, let sleepPoint {
                    TimelineTracker.shared.recordWake(sleepPoint)
                }
            }
            self.refreshPowerSource(now: MetricsStore.monotonicNow())
            if reason == "sleep" && !value && AwakeController.isActiveNow {
                self.evaluateAwakeFromIOPS()
            }
            if wasInactive != self.isScreenInactive {
                self.refreshFastSamplingDemand()
            }
            self.syncPauseState()
            // Refresh the menu bar immediately when unlocking after background locked recording.
            if wasInactive && !self.isScreenInactive && !self.effectivelyPaused {
                self.lastTick = -.infinity
                self.timer?.schedule(deadline: .now())
            }
        }
    }

    private func evaluateAwakeFromIOPS() {
        guard AwakeController.isActiveNow else { return }
        if AwakeController.needsBatteryCheck, let batt = AwakeController.readBatteryStateFromIOPS() {
            onBattery = batt.onBattery
            lastAwakeBatteryCheck = MetricsStore.monotonicNow()
            AwakeController.evaluateTick(batteryPct: batt.percent, onBattery: batt.onBattery)
        } else {
            AwakeController.evaluateTick(batteryPct: nil, onBattery: onBattery)
        }
    }

    func notifyPowerSourceChanged() {
        queue.async {
            let previous = self.onBattery
            self.refreshPowerSource(now: MetricsStore.monotonicNow())
            let changedSource = self.onBattery != previous
            if changedSource { self.providers.invalidateStorage() }
            if AwakeController.needsBatteryCheck {
                self.evaluateAwakeFromIOPS()
            }
            if changedSource || self.isScreenInactive {
                self.syncPauseState()
            }
            // IOPS also reports ordinary updates while the power source stays the same.
            if changedSource && !self.effectivelyPaused {
                self.lastTick = -.infinity
                self.timer?.schedule(deadline: .now())
            }
        }
    }

    private func syncPauseState() {
        let nextMode = desiredRunMode()
        if nextMode == runMode {
            if nextMode == .active, interval > 0 { scheduleNextTick() }
            else if nextMode == .awakeWatchOnly { scheduleNextTick(refreshCadence: false) }
            return
        }
        let wasActive = runMode == .active
        runMode = nextMode
        if wasActive && nextMode != .active {
            if persistHistory && hasUnsavedHistory {
                saveHistory(at: MetricsStore.monotonicNow())
            }
            providers.reset()
            cachedDashTrends = nil
            malloc_zone_pressure_relief(nil, 0)
        }
        switch nextMode {
        case .paused:
            timer?.schedule(deadline: .distantFuture)
        case .awakeWatchOnly:
            scheduleNextTick(refreshCadence: false)
        case .active:
            providers.reset()
            processScanner.reset()
            lastProcessScan = -.infinity
            lastMenuUpdate = -.infinity
            cachedDashTrends = nil
            interval = 0
            lastTick = -.infinity
            segment += 1
            rules.reset()
            runnerStateEvaluator.reset()
            timer?.schedule(deadline: .now())
        }
    }
    private func publishConfig() {
        let config = file.config, issue = file.issue
        lastMenuUpdate = -.infinity
        let wasPersisting = persistHistory
        persistHistory = config.panel.persistHistory
        if persistHistory != wasPersisting { TimelineTracker.shared.setPersistence(persistHistory) }
        if persistHistory && !wasPersisting {
            lastHistorySave = -Double.infinity
        } else if !persistHistory && wasPersisting {
            store.ensureDiskHistoryLoaded(monotonicNow: MetricsStore.monotonicNow())
        }
        let runner = config.menubar.runner
        idlePolicy = MenuIdlePolicy(config.menubar)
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
        previewTrendKeys = settingsTilePreview?.addingTrends(to: trendKeys) ?? []
        var alertDemand = FastSamplingDemand()
        for alert in config.alerts { alertDemand.include(alert.metric) }
        alertsFastSampling = alertDemand
        var demand = alertDemand
        for item in config.menubar.items where !item.isRunner { demand.include(item.metric) }
        if runner.enabled {
            demand.include(runner.metric)
            for state in runner.states ?? [] where state.isEnabled {
                demand.include(state.metric)
                demand.include(state.speedMetric)
            }
        }
        configFastSampling = demand
        refreshFastSamplingDemand()
        store.configureHistory(windows: config.panel.curveWindow)
        L10n.prewarm(config.language)
        DispatchQueue.main.async { self.onConfig?(config, issue) }
    }

    static func extractMenuTrendKeys(from items: [Config.Menu.Item]) -> [String] {
        var result: [String] = []
        for item in items where !item.isRunner {
            if item.resolvedGraph.needsTrend || item.displayTemplate.contains("{min}") || item.displayTemplate.contains("{max}") {
                if !result.contains(item.metric) { result.append(item.metric) }
            }
        }
        return result
    }
    private var runnerActive: Bool {
        runnerConfig.enabled && runnerTiming.count > 1 && !runnerPausedByThreshold && !isScreenInactive && !runnerOccluded && !menuBarOccluded && !(idlePolicy.hideRunner && idle)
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
        if hasUnsavedHistory || store.needsHistoryCheckpoint {
            saveHistory(at: MetricsStore.monotonicNow())
        } else {
            store.evictColdHistory()
        }
        malloc_zone_pressure_relief(nil, 0)
    }

    private static let runnerCoalescingWindow = 0.03

    private final class MainDelivery {
        var sample: (values: [String: Double], trends: [String: [MetricPoint]], idle: Bool, runner: ResolvedRunner?, menuDue: Bool, snapshot: PanelSnapshot?, history: HistorySnapshot?)?
        var deliverHistoryOverlay = false
        var historyOverlay: HistorySnapshot?
        var dashSnapshot: PanelSnapshot?
        var dashHistory: HistorySnapshot?
        var deliverDashHistoryOverlay = false
        var dashHistoryOverlay: HistorySnapshot?
        var alerts: [AlertEvent] = []
        var ports: (rows: [PortRow]?, forced: Bool)?
        var processes: (rows: [ProcessRow]?, forced: Bool)?
        var runnerFrame: Int?
        var previewFrame: (Int, (Int) -> Void)?

        var selectedHistory: (() -> Void)?
        var selectedOverlay: (() -> Void)?

        func reset(keepingAlerts: Bool = false) {
            sample = nil
            deliverHistoryOverlay = false
            historyOverlay = nil
            dashSnapshot = nil
            dashHistory = nil
            deliverDashHistoryOverlay = false
            dashHistoryOverlay = nil
            if !keepingAlerts { alerts.removeAll(keepingCapacity: alerts.capacity <= 16) }
            ports = nil
            processes = nil
            runnerFrame = nil
            previewFrame = nil
            selectedHistory = nil
            selectedOverlay = nil
        }

        func merge(_ newer: MainDelivery) {
            if var next = newer.sample {
                if let prior = sample {
                    next.history = next.history ?? prior.history
                    if prior.menuDue && !next.menuDue {
                        next.menuDue = true
                        if next.trends.isEmpty { next.trends = prior.trends }
                    }
                }
                sample = next
            }
            if let selection = newer.selectedHistory {
                selectedHistory = selection
                sample?.history = nil
            }
            if let selection = newer.selectedOverlay {
                selectedOverlay = selection
                deliverHistoryOverlay = false
                historyOverlay = nil
            }
            if newer.deliverHistoryOverlay {
                deliverHistoryOverlay = true
                historyOverlay = newer.historyOverlay
            }
            if let next = newer.dashSnapshot { dashSnapshot = next }
            if let next = newer.dashHistory { dashHistory = next }
            if newer.deliverDashHistoryOverlay {
                deliverDashHistoryOverlay = true
                dashHistoryOverlay = newer.dashHistoryOverlay
            }
            if let next = newer.ports { ports = (next.rows ?? ports?.rows, next.forced || ports?.forced == true) }
            if let next = newer.processes { processes = (next.rows ?? processes?.rows, next.forced || processes?.forced == true) }
            if let next = newer.runnerFrame { runnerFrame = next }
            if let next = newer.previewFrame { previewFrame = next }
            if !newer.alerts.isEmpty { alerts.append(contentsOf: newer.alerts) }
        }

        var isEmpty: Bool {
            selectedHistory == nil && selectedOverlay == nil && sample == nil && !deliverHistoryOverlay && dashSnapshot == nil && dashHistory == nil
                && !deliverDashHistoryOverlay && alerts.isEmpty
                && ports == nil && processes == nil && runnerFrame == nil && previewFrame == nil
        }
    }

    private var fireDelivery = MainDelivery()

    private func fire() {
        if runMode == .paused { return }
        if runMode == .awakeWatchOnly {
            evaluateAwakeFromIOPS()
            if runMode == .awakeWatchOnly {
                scheduleNextTick(refreshCadence: false)
            }
            return
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        let delivery = fireDelivery
        delivery.reset()
        let sampleDue = uptime >= lastTick + interval - (runnerActive ? Self.runnerCoalescingWindow : 0.005)
        if sampleDue {
            lastTick = uptime
            sample(uptime: uptime, into: delivery)
            if runMode != .active {
                flushFireDelivery()
                return
            }
        } else if AwakeController.isDeadlineReachedNow {
            AwakeController.evaluateTick(batteryPct: nil, onBattery: onBattery)
        }
        let scanSlack = sampleDue ? Self.processCoalescingWindow : 0.005
        if portsScanActive, uptime >= lastScan + scanInterval(at: uptime) - scanSlack {
            let rows = readPorts()
            lastScan = uptime
            delivery.ports = (rows, false)
        }
        if processesScanActive, uptime >= nextProcessScan - scanSlack {
            let needsDelta = !processScanner.hasBaseline
            let rows = processScanner.scan(now: uptime)
            needsProcessDelta = needsDelta && rows != nil
            lastProcessScan = uptime
            delivery.processes = (rows, false)
        }
        let runnerSlack = sampleDue ? Self.runnerCoalescingWindow : 0.004
        if runnerActive, uptime >= lastRunnerStep + runnerStepInterval - runnerSlack {
            lastRunnerStep = uptime
            runnerFrame = (runnerFrame + 1) % runnerTiming.count
            delivery.runnerFrame = runnerFrame
        }
        if let playback = previewPlayback, let deliverPreviewFrame, let step = previewStepInterval,
           uptime >= lastPreviewStep + step - 0.004 {
            lastPreviewStep = uptime
            previewFrame = playback.playsBadges ? previewFrame + 1 : (previewFrame + 1) % playback.timing.count
            delivery.previewFrame = (previewFrame, deliverPreviewFrame)
        }
        flushFireDelivery()
        scheduleNextTick(refreshCadence: sampleDue, now: sampleDue ? nil : uptime)
    }

    private let deliveryLock = NSLock()
    private var pendingDelivery = MainDelivery()
    private var spareDelivery: MainDelivery? = MainDelivery()
    private var deliveryScheduled = false

    private func enqueueDelivery(_ mutate: (MainDelivery) -> Void) {
        guard !stopped else { return }
        let schedule = deliveryLock.withLock {
            mutate(pendingDelivery)
            guard !pendingDelivery.isEmpty, !deliveryScheduled else { return false }
            deliveryScheduled = true
            return true
        }
        if schedule { scheduleMainDelivery() }
    }

    private func flushFireDelivery() {
        guard !stopped else { fireDelivery.reset(); return }
        guard !fireDelivery.isEmpty else { return }
        let schedule = deliveryLock.withLock {
            if pendingDelivery.isEmpty {
                swap(&pendingDelivery, &fireDelivery)
            } else {
                pendingDelivery.merge(fireDelivery)
                fireDelivery.reset()
            }
            guard !deliveryScheduled else { return false }
            deliveryScheduled = true
            return true
        }
        if schedule { scheduleMainDelivery() }
    }

    private func scheduleMainDelivery() {
        DispatchQueue.main.async {
            let delivery = self.deliveryLock.withLock {
                let latest = self.pendingDelivery
                self.pendingDelivery = self.spareDelivery ?? MainDelivery()
                self.spareDelivery = nil
                return latest
            }
            delivery.selectedHistory?()
            delivery.selectedOverlay?()
            if let s = delivery.sample {
                self.onSample?(s.values, s.trends, s.idle, s.runner, s.menuDue, s.snapshot, s.history)
            }
            if delivery.deliverHistoryOverlay {
                self.onHistoryOverlay?(delivery.historyOverlay)
            }
            if delivery.dashSnapshot != nil || delivery.dashHistory != nil {
                self.onDashboardSample?(delivery.dashSnapshot, delivery.dashHistory)
            }
            if delivery.deliverDashHistoryOverlay {
                self.onDashboardHistoryOverlay?(delivery.dashHistoryOverlay)
            }
            if let p = delivery.ports {
                self.onPorts?(p.rows, p.forced)
            }
            if let pr = delivery.processes {
                self.onProcesses?(pr.rows, pr.forced)
            }
            if let frame = delivery.runnerFrame {
                self.onRunnerFrame?(frame)
            }
            if let pf = delivery.previewFrame {
                pf.1(pf.0)
            }
            for event in delivery.alerts {
                self.onAlert?(event)
            }
            delivery.reset()
            let more = self.deliveryLock.withLock {
                if self.spareDelivery == nil { self.spareDelivery = delivery }
                self.deliveryScheduled = !self.pendingDelivery.isEmpty
                return self.deliveryScheduled
            }
            if more { self.scheduleMainDelivery() }
        }
    }
    private func scanInterval(at now: Double) -> Double {
        let refresh = file.config.ports.refresh
        return now < rescanUntil ? min(0.8, refresh) : refresh
    }
    private func saveHistory(at now: Double, fullCheckpoint: Bool = false) {
        lastHistorySave = now
        hasUnsavedHistory = !store.saveToDisk(monotonicNow: now, evictCold: !needsLiveColdHistory, fullCheckpoint: fullCheckpoint)
    }

    private static func reportFlag(for metric: String) -> UInt32 {
        if metric == "mem.bw" { return HardwareProvider.reportFlagMemBW }
        if metric == "gpu.usage" || metric == "gpu.mem.inUse" || metric == "gpu.mem.alloc"
            || metric == "gpu.renderer" || metric == "gpu.tiler" {
            return HardwareProvider.reportFlagGpuUsage
        }
        if metric == "power.total" || metric == "cpu.power" || metric == "gpu.power"
            || metric == "ane.power" || metric == "dram.power" {
            return HardwareProvider.reportFlagEnergy
        }
        if metric == "gpu.busyMHz" || metric == "gpu.mPct" { return HardwareProvider.reportFlagGpuUsage | HardwareProvider.reportFlagFreq }
        if metric.hasPrefix("cpu.freq") || metric.hasPrefix("cpu.busyMHz") || metric.hasPrefix("cpu.mPct") || metric == "gpu.freq" { return HardwareProvider.reportFlagFreq }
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

    private static func historyRefreshCadence(for window: Int) -> Double {
        if window <= 60 { return 0 }
        if window <= 3600 { return 2.0 }
        return 5.0
    }

    // Menu, alerts, histories and each open surface contribute independently.
    fileprivate static func includeTiles(_ tiles: [Config.Panel.Tile], in demand: inout FastSamplingDemand) {
        for tile in tiles where !tile.hidden {
            switch tile.id {
            case "load", "pressure", "cooling", "energy":
                for key in tile.summaryKeys { demand.include(key) }
            case _ where tile.isCustom:
                for key in tile.metrics { demand.include(key) }
            case "system":
                demand.include("mem.pressure")
                demand.include("battery.watt")
            case "cpu":
                demand.include("cpu.freq")
                demand.include("cpu.power")
                demand.include("temp.cpu")
                demand.include("cpu.load1")
                demand.include(tile.primary.key("cpu"))
                demand.include(tile.secondary?.key("cpu"))
                let style = tile.resolvedStyle
                if style == .cores || style == .matrix || (style == .combined && tile.span == 2) {
                    demand.options |= FastSamplingDemand.cores
                }
            case "gpu":
                demand.include("gpu.usage")
                demand.include("gpu.freq")
                demand.include("gpu.power")
                demand.include("temp.gpu")
            case "memory":
                demand.include("mem.pressure")
                let memStyle = tile.resolvedStyle
                if memStyle == .pressure || (tile.span == 2 && memStyle == .bar) { demand.include("swap.used") }
            case "disk":
                demand.include("disk.free")
                demand.include("disk.smart.health")
            case "network":
                demand.include("net.down")
                demand.options |= FastSamplingDemand.wifi
            case "thermal":
                demand.include("temp.cpu")
                demand.include("temp.gpu")
                demand.include("temp.soc")
                if tile.span == 2 || tile.resolvedStyle == .matrix {
                    demand.include("temp.ane")
                }
                if tile.span == 2 && tile.resolvedStyle == .matrix { demand.include("battery.temp") }
            case "power":
                demand.include("power.total")
                demand.include("battery.systemLoad")
            case "battery":
                demand.include("battery.watt")
                if tile.span == 2 { demand.include("battery.temp") }
            case "swap": demand.include("swap.used")
            case "fan": demand.include("fan.rpm")
            default: break
            }
        }
    }

    @inline(never)
    private func refreshFastSamplingDemand() {
        if isScreenInactive {
            fastSampling = alertsFastSampling
            return
        }
        let panel = file.config.panel
        var demand = configFastSampling
        demand.formUnion(dashboard.metrics)
        if (dashboard.overview && !dashboard.compactHUD) || !file.config.sampling.throttleBackgroundMetrics {
            demand.report |= HardwareProvider.reportFlagAll
            demand.thermal |= HardwareProvider.thermalMaskAll
            demand.options |= FastSamplingDemand.regular
            if !file.config.sampling.throttleBackgroundMetrics {
                demand.options |= FastSamplingDemand.smart | FastSamplingDemand.wifi
            }
        }
        if panelOpen {
            if panel.resolvedLayout == .list {
                let hidden = Set(panel.hiddenCards)
                for card in panel.cards where !hidden.contains(card) {
                    switch card {
                    case "cpu":
                        demand.include("cpu.freq")
                        demand.include("cpu.power")
                        demand.include("temp.cpu")
                        demand.include("cpu.load1")
                        demand.options |= FastSamplingDemand.cores
                    case "gpu":
                        demand.include("gpu.usage")
                        demand.include("gpu.freq")
                        demand.include("gpu.power")
                        demand.include("temp.gpu")
                    case "memory":
                        demand.include("mem.pressure")
                        demand.include("swap.used")
                    case "network":
                        demand.include("net.down")
                        demand.options |= FastSamplingDemand.wifi
                    case "thermal":
                        demand.include("temp.cpu")
                        demand.include("temp.gpu")
                        demand.include("temp.soc")
                        demand.include("temp.ane")
                        demand.include("battery.temp")
                    case "disk":
                        demand.include("disk.free")
                        demand.options |= FastSamplingDemand.smart
                    case "battery":
                        demand.include("battery.watt")
                        demand.include("battery.systemLoad")
                        demand.include("battery.temp")
                    case "fan": demand.include("fan.rpm")
                    case "swap": demand.include("swap.used")
                    case "power":
                        demand.include("power.total")
                        demand.include("battery.systemLoad")
                    default: break
                    }
                }
            } else {
                Self.includeTiles(panel.tiles, in: &demand)
            }
        }
        if previewActive, let preview = settingsTilePreview {
            demand.formUnion(preview.fast)
        }
        if historyOpen && !historyPaused {
            demand.include(historyMetric, history: true)
            demand.include(historyOverlayMetric, history: true)
        }
        if dashboard.history && !dashboard.historyPaused {
            demand.include(dashboard.historyMetric, history: true)
            demand.include(dashboard.historyOverlayMetric, history: true)
        }
        fastSampling = demand
    }

    private func fetchHistoryPair(
        open: Bool,
        paused: Bool,
        metric: String,
        overlay overlayMetric: String?,
        window: Int,
        now: Double,
        lastPush: inout Double,
        lastEmpty: inout Bool
    ) -> (history: HistorySnapshot?, overlay: HistorySnapshot?, deliverOverlay: Bool) {
        guard open, !paused,
              lastEmpty || now - lastPush >= Self.historyRefreshCadence(for: window) - 0.05 else {
            return (nil, nil, false)
        }
        lastPush = now
        let history = store.historySnapshot(for: metric, window: window)
        if let overlayMetric, !overlayMetric.isEmpty {
            let overlay = store.historySnapshot(for: overlayMetric, window: window)
            lastEmpty = history.points.isEmpty || overlay.points.isEmpty
            return (history, overlay, true)
        }
        lastEmpty = history.points.isEmpty
        return (history, nil, false)
    }

    private func sample(uptime: Double, into delivery: MainDelivery) {
        let now = MetricsStore.monotonicNow()
        if now - lastPowerCheck >= (hasPowerNotification ? 60 : 5) {
            refreshPowerSource(now: now)
            if desiredRunMode() != .active {
                syncPauseState()
                return
            }
        }
        let fast = fastSampling
        let screenInactive = isScreenInactive
        let needsPurgeable = !screenInactive && fast.options & FastSamplingDemand.diskSpace != 0
        let needsSmart = fast.options & FastSamplingDemand.smart != 0
        let needsWiFi = fast.options & FastSamplingDemand.wifi != 0
        var values = providers.sample(
            at: now,
            cadence: interval,
            reportFastFlags: fast.report,
            thermalFastMask: fast.thermal,
            fastPower: fast.options & FastSamplingDemand.power != 0,
            fastStorage: fast.options & FastSamplingDemand.storage != 0,
            queryPurgeable: needsPurgeable,
            querySmart: needsSmart,
            queryWiFi: needsWiFi,
            fastBatteryTemp: fast.options & FastSamplingDemand.batteryTemp != 0,
            fastSwap: fast.options & FastSamplingDemand.swap != 0,
            fastPressure: fast.options & FastSamplingDemand.pressure != 0,
            fastLoad: fast.options & FastSamplingDemand.load != 0,
            fastNetwork: fast.options & FastSamplingDemand.network != 0,
            fastCores: fast.options & FastSamplingDemand.cores != 0
        )
        if startupReliefPending {
            startupSampleTicks &+= 1
            if startupSampleTicks >= 6 {
                startupReliefPending = false
                malloc_zone_pressure_relief(nil, 0)
            }
        }
        values["thermal.state"] = Double(thermalState.rawValue)
        if AwakeController.isActiveNow {
            var batteryPct = values["battery.pct"]
            if onBattery && AwakeController.needsBatteryCheck && (now - lastAwakeBatteryCheck >= 30 || batteryPct == nil) {
                if let batt = AwakeController.readBatteryStateFromIOPS() {
                    batteryPct = batt.percent
                    onBattery = batt.onBattery
                    lastAwakeBatteryCheck = now
                }
            }
            AwakeController.evaluateTick(batteryPct: batteryPct, onBattery: onBattery)
        }
        store.record(values, at: now, segment: segment)
        if persistHistory {
            hasUnsavedHistory = true
            if now - lastHistorySave >= Self.historySaveInterval {
                saveHistory(at: now)
            }
        }
        let alerts = file.config.alerts
        let events = rules.evaluate(alerts, values: values, at: now, muted: AlertCenter.isMutedNow())
        for ev in events where !ev.isRecovery {
            if let metric = ev.metric { TimelineTracker.shared.recordAlert(metric: metric) }
        }
        if runnerConfig.enabled && !screenInactive && !menuBarOccluded {
            let nextResolved = runnerStateEvaluator.evaluate(
                config: runnerConfig, values: values, idle: idle,
                hasActiveAlert: rules.hasActiveAlert, at: now
            )
            if nextResolved != resolvedRunner {
                resolvedRunner = nextResolved
                runnerTiming = MenuBarRunner.frameTiming(for: nextResolved)
                runnerFrame = 0
                lastRunnerStep = uptime
                delivery.runnerFrame = 0
            } else if runnerTiming.count == 0 {
                runnerTiming = MenuBarRunner.frameTiming(for: resolvedRunner)
            }
            let eval = MenuBarRunner.evaluateLoad(resolved: resolvedRunner, value: values[resolvedRunner.speedMetric])
            runnerLoad = eval.load
            let wasPaused = runnerPausedByThreshold
            runnerPausedByThreshold = eval.paused
            if eval.paused && !wasPaused && runnerFrame != 0 {
                runnerFrame = 0
                delivery.runnerFrame = 0
            }
        }
        if !events.isEmpty { delivery.alerts = events }
        if screenInactive {
            return
        }
        let panelHistory = fetchHistoryPair(
            open: historyOpen, paused: historyPaused, metric: historyMetric,
            overlay: historyOverlayMetric, window: historyWindow, now: now,
            lastPush: &lastHistoryPush, lastEmpty: &lastHistoryEmpty
        )
        let powerTime = providers.lastPowerSampleTime
        let cadence = max(0.25, interval)
        let snapshot = panelOpen ? store.snapshot(trendKeys: overviewTrendKeys, powerSampleTime: powerTime, samplingCadence: cadence) : nil
        let dashSnapshot: PanelSnapshot?
        if dashboard.overview {
            var keys = dashboard.trendKeys
            if let first = keys.first,
               first.hasPrefix("cpu.usage.") || first.hasPrefix("cpu.freq.") || first.hasPrefix("cpu.busyMHz.") || first.hasPrefix("cpu.mPct."),
               !CPUProvider.hasClusterUsage(in: values) {
                // Use the aggregate curve while the sampled core count differs from the topology.
                let end = keys.firstIndex { !$0.hasPrefix("cpu.") } ?? keys.endIndex
                let aggregate = String(first.dropLast(2))
                keys.replaceSubrange(..<end, with: [aggregate])
            }
            let win = dashboard.curveWindow
            if win > 60,
               let cached = cachedDashTrends,
               cached.window == win,
               cached.keys == keys,
               now - cached.at < Self.historyRefreshCadence(for: win) - 0.05 {
                dashSnapshot = PanelSnapshot(timestamp: now, values: values, recent: cached.recent, powerSampleTime: powerTime, samplingCadence: cadence)
            } else {
                let fresh = store.snapshot(trendKeys: keys, window: win, reusingMinute: snapshot, powerSampleTime: powerTime, samplingCadence: cadence)
                cachedDashTrends = win > 60 ? (win, keys, now, fresh.recent) : nil
                dashSnapshot = fresh
            }
        } else {
            dashSnapshot = nil
        }
        let dashHistoryPair = fetchHistoryPair(
            open: dashboard.history, paused: dashboard.historyPaused, metric: dashboard.historyMetric,
            overlay: dashboard.historyOverlayMetric, window: dashboard.historyWindow, now: now,
            lastPush: &lastDashHistoryPush, lastEmpty: &lastDashHistoryEmpty
        )
        let isIdle = idle
        let activeRunner: ResolvedRunner? = runnerConfig.enabled ? resolvedRunner : nil
        let sampling = file.config.sampling
        let menuCadence = min(1.0, max(0.25, isIdle ? sampling.idle : onBattery ? sampling.onBattery : sampling.active))
        let menuVisible = !menuBarOccluded && !(idlePolicy.hideAll && isIdle)
        let menuDue = (menuVisible && (now - lastMenuUpdate >= menuCadence - 0.05 || lastMenuRunner != activeRunner))
            || (!menuBarOccluded && lastMenuIdle != isIdle)
        if menuDue {
            lastMenuUpdate = now
            lastMenuIdle = isIdle
            lastMenuRunner = activeRunner
        }
        let previewVisible = settingsOpen || dashboard.settingsVisible
        let activeTrendKeys = previewActive ? previewTrendKeys : trendKeys
        // The menu uses the same one-minute buckets as the short dashboard.
        // Longer dashboard windows are coarser and may be cached across ticks.
        let recent = snapshot?.recent ?? (dashboard.curveWindow == 60 ? dashSnapshot?.recent : nil)
        let trends = ((menuDue && menuVisible) || previewVisible)
            ? store.menuTrends(keys: activeTrendKeys, reusing: recent ?? [:]) : [:]
        let needsSample = menuDue || panelOpen || historyOpen || portsOpen || settingsOpen || dashboard.isOpen
        if needsSample {
            delivery.sample = (values, trends, isIdle, activeRunner, menuDue, snapshot, panelHistory.history)
        }
        delivery.deliverHistoryOverlay = panelHistory.deliverOverlay
        delivery.historyOverlay = panelHistory.overlay
        delivery.dashSnapshot = dashSnapshot
        delivery.dashHistory = dashHistoryPair.history
        delivery.deliverDashHistoryOverlay = dashHistoryPair.deliverOverlay
        delivery.dashHistoryOverlay = dashHistoryPair.overlay
    }

    private func scheduleNextTick(refreshCadence: Bool = true, now knownNow: Double? = nil) {
        if runMode == .paused { return }
        if runMode == .awakeWatchOnly {
            var delay: Double = .infinity
            if let deadlineDelay = AwakeController.nextDeadlineDelay() {
                delay = min(delay, deadlineDelay)
            }
            if AwakeController.needsProcessWatch {
                delay = min(delay, max(5.0, file.config.sampling.idle))
            }
            if AwakeController.needsBatteryCheck {
                delay = min(delay, 60.0)
            }
            if delay.isFinite {
                let leewayMs = delay <= 5 ? 50 : 500
                timer?.schedule(deadline: .now() + max(0.05, delay), leeway: .milliseconds(leewayMs))
            } else {
                timer?.schedule(deadline: .distantFuture)
            }
            return
        }
        let now = knownNow ?? ProcessInfo.processInfo.systemUptime
        if refreshCadence { updateCadence(at: now) }
        let sampleDeadline = lastTick + interval
        var earliest = sampleDeadline
        if let awakeDelay = AwakeController.nextDeadlineDelay() {
            earliest = min(earliest, now + awakeDelay)
        }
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
        let anyLive = panelOpen || historyOpen || portsOpen
            || dashboard.overview || dashboard.history || dashboard.ports || dashboard.processes
        var leewayMs = isScreenInactive
            ? max(250, min(1000, Int((interval * 100).rounded())))
            : (anyLive ? min(100, max(15, Int((interval * 150).rounded()))) : max(100, min(1000, Int((interval * 150).rounded()))))
        if runnerActive && !idle {
            let step = runnerStepInterval
            earliest = min(earliest, lastRunnerStep + step)
            leewayMs = max(5, min(50, Int((step * 200).rounded())))
        }
        if let step = previewStepInterval {
            earliest = min(earliest, lastPreviewStep + step)
            leewayMs = min(leewayMs, max(5, min(50, Int((step * 200).rounded()))))
        }
        timer?.schedule(deadline: .now() + max(0, earliest - now), leeway: .milliseconds(leewayMs))
    }
    private func updateCadence(at now: Double) {
        let sampling = file.config.sampling
        let lowPowerFloor = max(sampling.onBattery, 2.0)
        let preferred: Double
        if isScreenInactive {
            let base = max(sampling.idle, onBattery ? sampling.onBattery : sampling.active)
            preferred = lowPowerMode ? max(base, lowPowerFloor) : base
        } else {
            if now >= nextIdleCheck {
                let elapsed = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
                idle = elapsed >= 60
                nextIdleCheck = idle ? (interval > 0 && interval < 1.0 ? now + 1.0 : -Double.infinity) : now + max(1.0, 60.0 - elapsed)
            }
            let dashTelemetryOpen = dashboard.overview || dashboard.history || dashboard.ports || dashboard.processes
            let anyLivePanel = panelOpen || historyOpen || portsOpen || dashTelemetryOpen
            if anyLivePanel {
                preferred = sampling.panelOpen
            } else {
                let base = idle ? sampling.idle : onBattery ? sampling.onBattery : sampling.active
                preferred = lowPowerMode ? max(base, lowPowerFloor) : base
            }
        }
        interval = min(60, max(0.25, preferred))
    }
}
