import AppKit
import Combine
import Darwin
import IOKit
import SwiftUI

enum DashboardPage: Int, CaseIterable, Identifiable {
    case dashboard = 0
    case processes
    case ports
    case history
    case settings

    var id: Self { self }
    var order: Int { rawValue }
    var shortcut: KeyEquivalent { KeyEquivalent(Character(UnicodeScalar(0x31 + rawValue)!)) }

    var title: String {
        switch self {
        case .dashboard: return L("概览")
        case .processes: return L("进程")
        case .ports: return L("端口")
        case .history: return L("历史")
        case .settings: return L("设置")
        }
    }
}

struct ChipProfile {
    let brand: String
    let totalCores: Int
    let gpuCores: Int
    let memoryGB: Int

    var shortBrand: String {
        if brand.hasPrefix("Apple ") {
            return String(brand.dropFirst("Apple ".count))
        }
        return brand
    }

    var specLine: String {
        var parts: [String] = []
        if totalCores > 0 { parts.append("\(totalCores) CPU") }
        if gpuCores > 0 { parts.append("\(gpuCores) GPU") }
        if memoryGB > 0 { parts.append("\(memoryGB) GB") }
        return parts.joined(separator: " · ")
    }

    static let current: ChipProfile = {
        func sysctlString(_ name: String) -> String? {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
            var buf = [CChar](repeating: 0, count: size)
            guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
            return String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func sysctlInt(_ name: String) -> Int {
            var val: Int32 = 0
            var size = MemoryLayout<Int32>.size
            return sysctlbyname(name, &val, &size, nil, 0) == 0 ? Int(val) : 0
        }
        func sysctlUInt64(_ name: String) -> UInt64 {
            var val: UInt64 = 0
            var size = MemoryLayout<UInt64>.size
            return sysctlbyname(name, &val, &size, nil, 0) == 0 ? val : 0
        }
        func readGPUCores() -> Int {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"))
            guard service != 0 else { return 0 }
            defer { IOObjectRelease(service) }
            if let num = IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber {
                return num.intValue
            }
            return 0
        }
        let brand = sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        let total = sysctlInt("hw.physicalcpu")
        let gpu = readGPUCores()
        let memGB = Int((Double(sysctlUInt64("hw.memsize")) / 1_073_741_824.0).rounded())
        return ChipProfile(brand: brand, totalCores: total, gpuCores: gpu, memoryGB: memGB)
    }()
}

@MainActor
final class DashboardStatusModel: ObservableObject {
    @Published fileprivate(set) var text: String = DashboardTelemetry.formatStatus(from: nil)
}

@MainActor
@Observable
final class DashboardTelemetry {
    let status = DashboardStatusModel()
    var isCompactHUD = false

    // Keep the slower bottom-strip readings independent of network and disk rates.
    struct Summary: Equatable {
        let fan, cpu, gpu, soc, ane, battery, health: Int?
        let fanCount: Int
        let fan0, fan1, fan2, fan3: Int?
        let fanManual: Bool
        let free: Double?

        init(_ values: [String: Double]) {
            func rounded(_ key: String) -> Int? { values[key].map { Int($0.rounded()) } }
            fan = rounded("fan.rpm")
            fanManual = (values["fan.anyManual"] ?? values["fan.manual"] ?? 0) > 0.5
            let count = Int((values["fan.count"] ?? 0).rounded())
            fanCount = max(0, min(count, FanMetricKeys.maxFans))
            fan0 = fanCount > 1 ? rounded(FanMetricKeys.slots[0].rpm) : nil
            fan1 = fanCount > 1 ? rounded(FanMetricKeys.slots[1].rpm) : nil
            fan2 = fanCount > 2 ? rounded(FanMetricKeys.slots[2].rpm) : nil
            fan3 = fanCount > 3 ? rounded(FanMetricKeys.slots[3].rpm) : nil
            cpu = rounded("temp.cpu")
            gpu = rounded("temp.gpu")
            soc = rounded("temp.soc")
            ane = rounded("temp.ane")
            battery = rounded("battery.pct")
            health = rounded("battery.health")
            free = values["disk.free"]
        }

        var fanText: String? {
            if fanCount > 1 {
                let rpms = [fan0, fan1, fan2, fan3].prefix(fanCount).compactMap { $0.map(String.init) }
                if !rpms.isEmpty { return "\(rpms.joined(separator: " / ")) RPM" }
            }
            return fan.map { "\($0) RPM" }
        }
    }

    private(set) var summary = Summary([:])
    private(set) var hasSystemPower = false
    private(set) var hasClusterUsage = false

    // Chart layers consume the same buffered frame as the labels, without
    // invalidating SwiftUI layout for each new point.
    typealias Trends = CurrentValueSubject<[String: [MetricPoint]], Never>
    let trends = Trends([:])

    var snapshot: PanelSnapshot? {
        didSet {
            if let recent = snapshot?.recent, !recent.isEmpty {
                trends.send(recent)
            } else if !trends.value.isEmpty {
                trends.send([:])
            }
            guard !isCompactHUD else { return }
            let values = snapshot?.values ?? [:]
            let nextSummary = Summary(values)
            if summary != nextSummary { summary = nextSummary }
            let systemPower = values["battery.systemLoad"] != nil
            let clusters = CPUProvider.hasClusterUsage(in: values)
            if hasSystemPower != systemPower { hasSystemPower = systemPower }
            if hasClusterUsage != clusters { hasClusterUsage = clusters }
            if coreKeys.isEmpty, !values.isEmpty {
                let ids = CoreKeyExtractor.sortedCoreIDs(from: values)
                if !ids.isEmpty {
                    let kinds = CPUProvider.clusterKinds
                    for id in ids {
                        let key = "cpu.core.\(id)"
                        coreKeys.append(key)
                        guard ids.count == kinds.count, kinds.indices.contains(id) else { continue }
                        switch kinds[id] {
                        case 1: effCoreKeys.append(key)
                        case 2: perfCoreKeys.append(key)
                        case 3: superCoreKeys.append(key)
                        default: break
                        }
                    }
                }
            }
            if let snapshot {
                let nextStatus = Self.formatStatus(from: snapshot.values)
                if status.text != nextStatus {
                    status.text = nextStatus
                }
            }
        }
    }
    private(set) var coreKeys: [String] = []
    private(set) var effCoreKeys: [String] = []
    private(set) var perfCoreKeys: [String] = []
    private(set) var superCoreKeys: [String] = []
    @ObservationIgnored private var scrollBuffer = ScrollSnapshotBuffer()
    @ObservationIgnored private var menuTrackingCancellable: AnyCancellable?

    init() {
        menuTrackingCancellable = MenuTrackingMonitor.shared.isTrackingSubject
            .sink { [weak self] tracking in
                guard let self, let pending = self.scrollBuffer.setMenuTracking(tracking) else { return }
                self.snapshot = pending
            }
    }

    func setScrolling(_ scrolling: Bool) {
        if let pending = scrollBuffer.setScrolling(scrolling) { snapshot = pending }
    }

    func freezeForDisclosure(reduced: Bool) {
        let duration = reduced ? 0 : PanelMotion.standardDuration + 0.06
        freezeForTransition(duration: duration)
    }

    func freezeForTransition(duration: TimeInterval) {
        scrollBuffer.freeze(for: duration) { [weak self] in
            guard let self, let pending = self.scrollBuffer.flushExpiredFreeze() else { return }
            self.snapshot = pending
        }
    }

    func resetBuffer() {
        scrollBuffer.reset()
    }

    func discardPending() {
        scrollBuffer.discardPending()
    }

    func deliver(_ next: PanelSnapshot) {
        if let immediate = scrollBuffer.deliver(next) { snapshot = immediate }
    }

    static func formatStatus(from vals: [String: Double]?) -> String {
        let vals = vals ?? [:]
        if vals["battery.pct"] != nil {
            let prefix = TickerMeta.batteryStateInfo(Int(vals["battery.state"] ?? 0)).label
            if let mins = vals["battery.time"], mins > 0 {
                return "\(prefix) \(L10n.duration(Int(mins.rounded()) * 60))"
            }
            return prefix
        }
        return L("已运行 %@", L10n.duration(OverviewExtras.systemUptimeSeconds()))
    }
}

@MainActor
final class DashboardModel: ObservableObject {
    private static let showProcessesKey = "ticker.dashboard.showProcesses"
    private static let curveWindowKey = "ticker.dashboard.curveWindow"
    private static let processorModeKey = "ticker.dashboard.processorMode"

    private static let powerTrendKeys = [
        "battery.systemLoad", "power.total", "cpu.power", "gpu.power", "ane.power"
    ]
    static let clusterKinds = CPUProvider.activeClusterKinds
    private static let usageTrendKeys = processorTrendKeys("cpu.usage", gpu: "gpu.usage")
    private static let frequencyTrendKeys = processorTrendKeys("cpu.freq", gpu: "gpu.freq")
    private static let busyTrendKeys = processorTrendKeys("cpu.busyMHz", gpu: "gpu.busyMHz")
    private static let mPercentTrendKeys = processorTrendKeys("cpu.mPct", gpu: "gpu.mPct")

    private static func processorTrendKeys(_ cpu: String, gpu: String) -> [String] {
        let suffixes = ["", ".e", ".p", ".s"]
        let keys = clusterKinds.count >= 2 ? clusterKinds.map { cpu + suffixes[Int($0)] } : [cpu]
        return keys + [gpu] + powerTrendKeys
    }

    var activeTrendKeys: [String] {
        switch processorMode {
        case .usage: Self.usageTrendKeys
        case .frequency: Self.frequencyTrendKeys
        case .loadM: Self.busyTrendKeys
        case .mPercent: Self.mPercentTrendKeys
        }
    }

    @Published var page: DashboardPage = .dashboard
    @Published var direction: Int = 1
    @Published var keyboardTriggered = false
    @Published var historyOriginMetric: String?
    @Published var processorMode: ProcessorDisplayMode {
        didSet {
            if processorMode != oldValue {
                UserDefaults.standard.set(processorMode.rawValue, forKey: Self.processorModeKey)
                onDemandChange?()
            }
        }
    }
    @Published var curveWindow: Int {
        didSet {
            if curveWindow != oldValue {
                UserDefaults.standard.set(curveWindow, forKey: Self.curveWindowKey)
                onDemandChange?()
            }
        }
    }
    @Published var showProcesses: Bool {
        didSet {
            if showProcesses != oldValue {
                UserDefaults.standard.set(showProcesses, forKey: Self.showProcessesKey)
                onDemandChange?()
            }
        }
    }
    @Published var isPaused = false {
        didSet {
            if isPaused != oldValue { onDemandChange?() }
        }
    }
    @Published var isPinned = false {
        didSet {
            if isPinned != oldValue { onPinnedChange?(isPinned) }
        }
    }
    @Published var isCompactHUD = false {
        didSet {
            if isCompactHUD != oldValue { onCompactHUDChange?(isCompactHUD) }
        }
    }
    @Published var isMiniaturized = false
    @Published var colorScheme: ColorScheme = StatusItem.resolvedTheme("system").colorScheme
    @Published var issue: String?
    let chip = ChipProfile.current

    var onDemandChange: (() -> Void)?
    var onPinnedChange: ((Bool) -> Void)?
    var onCompactHUDChange: ((Bool) -> Void)?

    init() {
        let defaults = UserDefaults.standard
        // Default to pure hardware mode (zero process scan overhead); user can toggle Top Processes on anytime.
        self.showProcesses = defaults.bool(forKey: Self.showProcessesKey)
        let savedWindow = defaults.integer(forKey: Self.curveWindowKey)
        self.curveWindow = (savedWindow == 300) ? 300 : 60
        let savedMode = defaults.string(forKey: Self.processorModeKey)
        self.processorMode = savedMode.flatMap(ProcessorDisplayMode.init(rawValue:)) ?? .loadM
    }
}

@MainActor
final class DashboardWindow: NSWindow {
    static let topBarHeight: CGFloat = 36
    private static let trafficLightLeading: CGFloat = 12
    private static let trafficLightSpacing: CGFloat = 20

    var suppressKeyFocus = false
    private var trafficLightObserver: NSObjectProtocol?

    private(set) var clampedMinSize = NSSize(width: 840, height: 560)
    private(set) var clampedMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

    func setSizeBounds(min nextMin: NSSize, max nextMax: NSSize) {
        clampedMinSize = nextMin
        clampedMaxSize = nextMax
        // Widen max before raising min so AppKit never observes an inverted min > max intermediate state.
        let transitionalMax = NSSize(
            width: Swift.max(super.maxSize.width, nextMax.width, nextMin.width),
            height: Swift.max(super.maxSize.height, nextMax.height, nextMin.height)
        )
        super.contentMaxSize = transitionalMax
        super.maxSize = transitionalMax
        super.contentMinSize = nextMin
        super.minSize = nextMin
        super.contentMaxSize = nextMax
        super.maxSize = nextMax
    }

    // NSHostingController resets window min/max size to (0, 0)..(inf, inf) during layout passes
    // even with sizingOptions = []; keep the active Dashboard/HUD bounds authoritative.
    override var minSize: NSSize {
        get { clampedMinSize }
        set { super.minSize = clampedMinSize }
    }

    override var maxSize: NSSize {
        get { clampedMaxSize }
        set { super.maxSize = clampedMaxSize }
    }

    override var contentMinSize: NSSize {
        get { clampedMinSize }
        set { super.contentMinSize = clampedMinSize }
    }

    override var contentMaxSize: NSSize {
        get { clampedMaxSize }
        set { super.contentMaxSize = clampedMaxSize }
    }

    override var canBecomeKey: Bool { !suppressKeyFocus && super.canBecomeKey }
    override var canBecomeMain: Bool { !suppressKeyFocus && super.canBecomeMain }

    func installTrafficLightAlignment() {
        alignTrafficLights()
        guard trafficLightObserver == nil, let closeBtn = standardWindowButton(.closeButton) else { return }
        closeBtn.postsFrameChangedNotifications = true
        trafficLightObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: closeBtn,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.alignTrafficLights()
            }
        }
    }

    func removeTrafficLightObserver() {
        if let token = trafficLightObserver {
            NotificationCenter.default.removeObserver(token)
            trafficLightObserver = nil
        }
    }

    func alignTrafficLights() {
        guard !styleMask.contains(.fullScreen) else { return }
        if standardWindowButton(.closeButton)?.isHidden == true { return }
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let centerFromTop = Self.topBarHeight * 0.5
        for (idx, kind) in kinds.enumerated() {
            guard let btn = standardWindowButton(kind), let sv = btn.superview else { continue }
            let targetY = sv.isFlipped
                ? (centerFromTop - btn.frame.height * 0.5)
                : (sv.bounds.height - centerFromTop - btn.frame.height * 0.5)
            let targetOrigin = NSPoint(
                x: Self.trafficLightLeading + CGFloat(idx) * Self.trafficLightSpacing,
                y: round(targetY)
            )
            if btn.frame.origin != targetOrigin {
                btn.setFrameOrigin(targetOrigin)
            }
        }
    }

    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        alignTrafficLights()
    }
}

@MainActor
final class DashboardWindowController: NSObject, NSWindowDelegate {
    private static let frameAutosaveName = NSWindow.FrameAutosaveName("TickerDashboardWindow")
    private static let fullMinSize = NSSize(width: 840, height: 560)
    private static let fullMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    private static let hudMinSize = NSSize(width: 344, height: 138)
    private static let hudMaxSize = NSSize(width: 440, height: 156)
    private static let hudDefaultSize = NSSize(width: 364, height: 138)

    let model = DashboardModel()
    let telemetry = DashboardTelemetry()

    // Lazily created only when the user actually visits each sub-page (or enables live processes).
    private(set) var historyModel: HistoryModel?
    private(set) var portsModel: PortsModel?
    private(set) var processesModel: ProcessesModel?
    private(set) var settingsDraft: SettingsDraft?
    private(set) var previewSamplesModel: PreviewSampleModel?

    var onDemandChange: ((Sampler.DashboardDemand) -> Void)?
    var onRescanPorts: (() -> Void)?
    var onRescanProcesses: (() -> Void)?
    var onSetRunnerPreview: ((RunnerPreviewPlayback?, ObjectIdentifier, Bool, @escaping (Int) -> Void) -> Void)?
    var onTileDemandChange: ((TilePreviewDemand?) -> Void)?
    var onSaved: (() -> Void)?
    var onRecordingHotkey: ((Bool) -> Void)?
    var onDidClose: (() -> Void)?
    private(set) var isRecordingHotkey = false

    private let onClearHistoryCache: () async throws -> Void
    private var window: DashboardWindow?
    private var host: NSHostingController<PanelGlassRoot<DashboardView>?>?
    private var lastConfig = Config()
    private var activeTheme = "system"
    private var isClosingConfirmed = false
    private var suppressFocusWorkItem: DispatchWorkItem?
    private var pageReleaseWorkItem: DispatchWorkItem?
    private var publishedDemand = Sampler.DashboardDemand()
    private var savedFullFrame: NSRect?
    private var savedFullPinned: Bool?

    init(onClearHistoryCache: @escaping () async throws -> Void) {
        self.onClearHistoryCache = onClearHistoryCache
        super.init()
        model.onDemandChange = { [weak self] in
            guard let self else { return }
            if !self.model.isCompactHUD && self.model.showProcesses { _ = self.ensureProcesses() }
            self.publishDemand()
        }
        model.onPinnedChange = { [weak self] pinned in
            guard let self, let win = self.window else { return }
            win.level = pinned ? .floating : .normal
            self.applyCollectionBehavior(to: win, pinned: pinned)
        }
        model.onCompactHUDChange = { [weak self] compact in
            self?.applyCompactHUD(compact)
        }
    }

    var isVisible: Bool { window?.isVisible == true }
    var isKeyWindow: Bool { window?.isKeyWindow == true }
    var isOnActiveSpace: Bool { window?.isOnActiveSpace ?? false }
    var hasDirtySettings: Bool { settingsDraft?.dirty == true }
    var currentHistoryOverlayMetric: String? { historyModel?.overlayMetric }
    var currentHistoryPaused: Bool { historyModel?.isPaused == true }
    private var isPresenting: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }
    private var awaitingProcessRefresh = false

    func deliverProcesses(_ rows: [ProcessRow]?, forced: Bool) {
        let requested = forced && awaitingProcessRefresh
        if forced { awaitingProcessRefresh = false }
        guard let processesModel else { return }
        if showing(.processes) {
            if let rows, requested || !processesModel.isPaused { processesModel.update(rows) }
            processesModel.tick()
        } else if let rows, showsLiveProcessSummary {
            processesModel.updateOverview(rows)
        }
    }

    private var showsLiveProcessSummary: Bool {
        showing(.dashboard) && !model.isCompactHUD && model.showProcesses && !model.isPaused
    }

    func showing(_ page: DashboardPage) -> Bool {
        guard isPresenting else { return false }
        if model.isCompactHUD { return page == .dashboard }
        return model.page == page
    }

    /// Prevents AppKit from promoting an off-space Dashboard window to key while the status bar
    /// popover is open or closing on another Desktop/Space (which would trigger a Mission Control jump).
    func setOffSpaceKeyFocusSuppressed(_ suppressed: Bool) {
        guard let win = window else { return }
        suppressFocusWorkItem?.cancel()
        suppressFocusWorkItem = nil
        win.suppressKeyFocus = suppressed
    }

    func releaseOffSpaceKeyFocusSoon() {
        guard let win = window, win.suppressKeyFocus else { return }
        suppressFocusWorkItem?.cancel()
        let work = DispatchWorkItem { [weak win] in
            win?.suppressKeyFocus = false
        }
        suppressFocusWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func applyCollectionBehavior(to win: NSWindow, pinned: Bool) {
        if pinned {
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            win.collectionBehavior = []
        }
    }

    func ensureHistory() -> HistoryModel {
        if let existing = historyModel { return existing }
        let m = HistoryModel()
        m.configure(HistoryWindows.bounded(lastConfig.panel.curveWindow))
        m.onSelection = { [weak self] _, _ in self?.publishDemand() }
        m.onOverlaySelection = { [weak self] _, _ in self?.publishDemand() }
        m.onPauseChange = { [weak self] _ in self?.publishDemand() }
        historyModel = m
        return m
    }

    func ensurePorts() -> PortsModel {
        if let existing = portsModel { return existing }
        let m = PortsModel()
        m.configure(lastConfig.ports)
        m.onRescan = { [weak self] in self?.onRescanPorts?() }
        m.onPausedChange = { [weak self] _ in self?.publishDemand() }
        portsModel = m
        return m
    }

    func ensureProcesses() -> ProcessesModel {
        if let existing = processesModel { return existing }
        let m = ProcessesModel()
        m.tracksAllColumns = true
        m.configure(lastConfig.ports)
        m.onRescan = { [weak self] in
            guard let self else { return }
            self.awaitingProcessRefresh = true
            self.onRescanProcesses?()
        }
        m.onPausedChange = { [weak self, weak m] paused in
            if !paused, self?.showing(.processes) == true { m?.restoreOverviewSample() }
            self?.publishDemand()
        }
        m.onInspectPort = { [weak self] row in
            guard let self else { return }
            self.ensurePorts().focusPort(row)
            self.navigate(.ports, viaKeyboard: false)
        }
        processesModel = m
        return m
    }

    func ensureSettings() -> (SettingsDraft, PreviewSampleModel) {
        let draft: SettingsDraft
        if let existing = settingsDraft {
            draft = existing
        } else {
            draft = SettingsDraft()
            draft.runtimeIssue = model.issue
            settingsDraft = draft
        }
        let preview: PreviewSampleModel
        if let existing = previewSamplesModel {
            preview = existing
        } else {
            preview = PreviewSampleModel()
            preview.setRunnerPreview = onSetRunnerPreview
            preview.onTileDemandChange = onTileDemandChange
            previewSamplesModel = preview
        }
        return (draft, preview)
    }

    private func applyCompactHUD(_ compact: Bool) {
        guard let win = window else { return }
        telemetry.resetBuffer()
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if compact {
            if win.styleMask.contains(.fullScreen) {
                model.isCompactHUD = false
                return
            }
            telemetry.isCompactHUD = true
            if !model.isPaused, let snapshot = telemetry.snapshot, !snapshot.recent.isEmpty {
                telemetry.snapshot = PanelSnapshot(timestamp: snapshot.timestamp, values: snapshot.values, recent: [:])
            }
            savedFullFrame = win.frame
            savedFullPinned = model.isPinned
            win.setFrameAutosaveName("")
            for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                win.standardWindowButton(kind)?.isHidden = true
            }
            if !model.isPinned {
                model.isPinned = true
            } else {
                win.level = .floating
                applyCollectionBehavior(to: win, pinned: true)
            }
            win.setSizeBounds(min: Self.hudMinSize, max: Self.hudMaxSize)
            let current = win.frame
            let size = Self.hudDefaultSize
            let target = NSRect(origin: NSPoint(x: current.maxX - size.width, y: current.maxY - size.height), size: size)
            win.setFrame(Self.clampedFrame(target, min: Self.hudMinSize, max: Self.hudMaxSize, visible: (win.screen ?? NSScreen.main)?.visibleFrame, inset: 12), display: true, animate: animate)
            scheduleInactivePageRelease()
            publishDemand()
        } else {
            telemetry.isCompactHUD = false
            for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                win.standardWindowButton(kind)?.isHidden = false
            }
            win.setSizeBounds(min: Self.fullMinSize, max: Self.fullMaxSize)
            let restorePinned = savedFullPinned ?? false
            savedFullPinned = nil
            if model.isPinned != restorePinned {
                model.isPinned = restorePinned
            } else {
                win.level = restorePinned ? .floating : .normal
                applyCollectionBehavior(to: win, pinned: restorePinned)
            }
            if let fullFrame = savedFullFrame {
                savedFullFrame = nil
                let restored = Self.clampedFrame(fullFrame, min: Self.fullMinSize, max: Self.fullMaxSize, visible: (win.screen ?? NSScreen.main)?.visibleFrame)
                win.setFrame(restored, display: true, animate: animate)
            }
            win.setFrameAutosaveName(Self.frameAutosaveName)
            win.alignTrafficLights()
            DispatchQueue.main.async { [weak win] in
                win?.alignTrafficLights()
            }
            if model.page == .dashboard && model.showProcesses {
                _ = ensureProcesses()
            }
            publishDemand()
        }
    }

    private func publishDemand() {
        if model.isPaused { telemetry.discardPending() }
        var next = Sampler.DashboardDemand()
        next.settings = window != nil && !model.isCompactHUD && model.page == .settings
        if isPresenting {
            if model.isCompactHUD {
                if !model.isPaused {
                    next.overview = true
                    next.compactHUD = true
                }
            } else {
                switch model.page {
                case .dashboard:
                    if !model.isPaused {
                        next.overview = true
                        next.trendKeys = model.activeTrendKeys
                        next.curveWindow = model.curveWindow
                        next.processes = showsLiveProcessSummary
                    }
                case .history:
                    next.history = true
                    if let historyModel {
                        next.historyMetric = historyModel.metric
                        next.historyWindow = historyModel.window
                        next.historyOverlayMetric = currentHistoryOverlayMetric
                        next.historyPaused = currentHistoryPaused
                        next.historyPausedAt = currentHistoryPaused ? historyModel.snapshot?.timestamp : nil
                    }
                case .ports:
                    next.ports = true
                    next.portsPaused = portsModel?.isPaused == true
                case .processes:
                    next.processes = true
                    next.processesPaused = processesModel?.isPaused == true
                case .settings:
                    next.settingsVisible = true
                }
            }
        }
        guard next != publishedDemand else { return }
        publishedDemand = next
        onDemandChange?(next)
    }

    func configure(_ config: Config, issue: String?) {
        lastConfig = config
        activeTheme = config.theme
        if !hasDirtySettings { applyTheme(config.theme) }
        historyModel?.configure(HistoryWindows.bounded(config.panel.curveWindow))
        portsModel?.configure(config.ports)
        processesModel?.configure(config.ports)
        setIssue(issue)
        if showing(.settings) { settingsDraft?.checkDisk() }
    }

    func refreshSystemTheme() {
        guard activeTheme == "system" else { return }
        applyTheme("system")
    }

    private func applyTheme(_ theme: String) {
        let resolved = StatusItem.resolvedTheme(theme)
        window?.appearance = resolved.appearance
        host?.view.appearance = resolved.appearance
        model.colorScheme = resolved.colorScheme
    }

    func setIssue(_ issue: String?) {
        if model.issue != issue { model.issue = issue }
        if settingsDraft?.runtimeIssue != issue { settingsDraft?.runtimeIssue = issue }
    }

    func updateLivePreview(values: [String: Double], trends: [String: [MetricPoint]], force: Bool = false) {
        guard force || (showing(.settings) && (
            previewSamplesModel?.isMenuTabActive == true
                || previewSamplesModel?.isTilesPreviewActive == true
                || (previewSamplesModel?.remainingPauseDuration ?? 0) > 0
        )) else { return }
        previewSamplesModel?.deliverLiveFrame(values: values, trends: trends, force: force)
    }

    func show(page target: DashboardPage? = nil, historyMetric: String? = nil, processSort: ProcessSort? = nil,
              settingsFocus: (SettingsCategory, Int?)? = nil, promotedFromAccessory: Bool = false) {
        if model.showProcesses { _ = ensureProcesses() }
        if target == .settings, let (category, cardIndex) = settingsFocus {
            ensureSettings().0.focus(category: category, cardIndex: cardIndex)
        }
        let win = ensureWindow()
        suppressFocusWorkItem?.cancel()
        suppressFocusWorkItem = nil
        win.suppressKeyFocus = false
        if let target {
            if model.isCompactHUD && target != .dashboard {
                model.isCompactHUD = false
            }
            if target == .history, let historyMetric {
                model.historyOriginMetric = historyMetric
                ensureHistory().metric = historyMetric
            } else if target != .history {
                model.historyOriginMetric = nil
            }
            if target == .processes, let processSort {
                ensureProcesses().sort = processSort
            }
            navigate(target, viaKeyboard: false)
        }
        if win.isMiniaturized {
            win.deminiaturize(nil)
        }
        let showTheme = hasDirtySettings ? (settingsDraft?.rawValue(forKey: "theme") as? String ?? activeTheme) : activeTheme
        applyTheme(showTheme)
        // If the user explicitly opens Dashboard from another Space, bring it to the current Space
        // cleanly without enabling permanent moveToActiveSpace (which would teleport it on popover clicks).
        let needsMoveToActiveSpace = !model.isPinned && win.isVisible && !win.isOnActiveSpace
        if needsMoveToActiveSpace {
            win.collectionBehavior = [.moveToActiveSpace]
        }
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
        win.alignTrafficLights()
        NSApp.activate(ignoringOtherApps: true)
        if promotedFromAccessory || !win.isKeyWindow {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak win] in
                guard let win, win.isVisible, !win.suppressKeyFocus else { return }
                NSApp.activate(ignoringOtherApps: true)
                win.makeKeyAndOrderFront(nil)
                win.alignTrafficLights()
            }
        }
        if needsMoveToActiveSpace {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak win] in
                guard let self, let win, !self.model.isPinned else { return }
                win.collectionBehavior = []
            }
        }
        publishDemand()
    }

    func selectPage(_ page: DashboardPage, viaKeyboard: Bool = false) {
        if model.isCompactHUD { model.isCompactHUD = false }
        if model.isMiniaturized { model.isMiniaturized = false }
        if page != .history { model.historyOriginMetric = nil }
        navigate(page, viaKeyboard: viaKeyboard)
    }

    func close() {
        window?.performClose(nil)
    }

    private func navigate(_ target: DashboardPage, viaKeyboard: Bool) {
        let slideFreeze = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? 0 : (viaKeyboard ? PanelMotion.keyboardDuration : PanelMotion.stageDuration) + 0.04
        switch target {
        case .history: _ = ensureHistory()
        case .ports: _ = ensurePorts()
        case .processes: ensureProcesses().restoreOverviewSample()
        case .settings:
            let (draft, preview) = ensureSettings()
            preview.pauseLiveUpdates(for: max(0.32, slideFreeze))
            preview.isSettingsVisible = !model.isMiniaturized && !model.isCompactHUD
            if !draft.loaded {
                Task { await draft.checkDiskOnOpen() }
            }
        case .dashboard:
            if model.showProcesses { _ = ensureProcesses() }
            if telemetry.snapshot != nil, slideFreeze > 0, target != model.page {
                telemetry.freezeForTransition(duration: slideFreeze)
            }
        }
        if target != model.page {
            if model.page == .settings {
                previewSamplesModel?.isSettingsVisible = false
                if settingsDraft?.savedBanner == true { settingsDraft?.savedBanner = false }
            }
            awaitingProcessRefresh = false
            model.direction = target.order >= model.page.order ? 1 : -1
            model.keyboardTriggered = viaKeyboard
            model.page = target
            scheduleInactivePageRelease()
        }
        publishDemand()
    }

    private func scheduleInactivePageRelease(delay: TimeInterval = 0.32) {
        pageReleaseWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.releaseInactivePages()
            }
        }
        pageReleaseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func releaseInactivePages(miniaturized: Bool = false) {
        pageReleaseWorkItem?.cancel()
        pageReleaseWorkItem = nil
        let active: DashboardPage = model.isCompactHUD ? .dashboard : model.page
        let releaseWarmSlots = miniaturized || model.isCompactHUD
        if (active != .dashboard && releaseWarmSlots) || (miniaturized && !model.isPaused) {
            telemetry.resetBuffer()
            telemetry.snapshot = nil
        }
        if active != .history || miniaturized {
            if historyModel?.isPaused == false { historyModel?.snapshot = nil }
            HistoryTextMetrics.clearCache()
        }
        // The hosted page survives minimization and keeps observing these models.
        if active != .ports || (miniaturized && portsModel?.isPaused == false) {
            portsModel?.close()
            if active != .ports { portsModel = nil }
        }
        let needsProcesses = !model.isCompactHUD && (active == .processes || (active == .dashboard && model.showProcesses))
        let keepsPausedProcesses = processesModel?.isPaused == true || (needsProcesses && active == .dashboard && model.isPaused)
        if !keepsPausedProcesses && (!needsProcesses || miniaturized) {
            processesModel?.close()
            if !needsProcesses && (releaseWarmSlots || !model.showProcesses) {
                processesModel = nil
            }
            ProcessIconCache.shared.clear()
        }
        if active == .settings && miniaturized {
            previewSamplesModel?.isSettingsVisible = false
            previewSamplesModel?.frame = ([:], [:])
            previewSamplesModel?.tileFrame = ([:], [:])
        }
        if active != .settings {
            previewSamplesModel?.isSettingsVisible = false
            previewSamplesModel?.clearPreviews()
            if !hasDirtySettings {
                settingsDraft = nil
                previewSamplesModel = nil
            }
            MenuBarRunner.trimCache(clearThumbnails: true, relieveMemory: false)
        }
        malloc_zone_pressure_relief(nil, 0)
    }

    private func ensureWindow() -> DashboardWindow {
        if let existing = window { return existing }
        let root = DashboardView(
            controller: self,
            model: model,
            telemetry: telemetry,
            onSelectPage: { [weak self] page, kb in self?.selectPage(page, viaKeyboard: kb) },
            onInspectMetric: { [weak self] metric in
                guard let self else { return }
                self.model.historyOriginMetric = metric
                self.ensureHistory().metric = metric
                self.navigate(.history, viaKeyboard: false)
            },
            onReturnFromHistory: { [weak self] in
                guard let self else { return }
                self.model.historyOriginMetric = nil
                self.navigate(.dashboard, viaKeyboard: false)
            },
            onInspectProcesses: { [weak self] sort in
                guard let self else { return }
                self.ensureProcesses().sort = sort
                self.navigate(.processes, viaKeyboard: false)
            },
            onSelectProcess: { [weak self] row in
                guard let self else { return }
                let proc = self.ensureProcesses()
                self.navigate(.processes, viaKeyboard: false)
                proc.focusOverviewProcess(row)
            },
            onRecordingHotkey: { [weak self] recording in
                guard let self, self.isRecordingHotkey != recording else { return }
                self.isRecordingHotkey = recording
                self.onRecordingHotkey?(recording)
            },
            onPreviewTheme: { [weak self] theme in
                self?.applyTheme(theme)
            },
            onClearHistoryCache: onClearHistoryCache,
            onSaved: { [weak self] in self?.onSaved?() }
        )

        let controller = NSHostingController(rootView: Optional(PanelGlassRoot(content: root)))
        controller.sizingOptions = []
        controller.safeAreaRegions = []
        controller.view.focusRingType = .none
        host = controller

        let rect = NSRect(x: 0, y: 0, width: 920, height: 612)
        let win = DashboardWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Ticker"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isOpaque = false
        win.backgroundColor = .clear
        win.isMovableByWindowBackground = false
        win.setSizeBounds(min: Self.fullMinSize, max: Self.fullMaxSize)
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed
        win.contentViewController = controller
        win.setContentSize(rect.size)
        win.delegate = self
        applyCollectionBehavior(to: win, pinned: model.isPinned)
        if !win.setFrameUsingName(Self.frameAutosaveName) {
            win.center()
        } else {
            let clamped = Self.clampedFrame(win.frame, min: Self.fullMinSize, max: Self.fullMaxSize, visible: (win.screen ?? NSScreen.main)?.visibleFrame)
            if clamped != win.frame {
                win.setFrame(clamped, display: false)
            }
        }
        win.setFrameAutosaveName(Self.frameAutosaveName)
        win.level = model.isPinned ? .floating : .normal
        win.installTrafficLightAlignment()
        window = win
        return win
    }

    private static func clampedFrame(_ frame: NSRect, min minSize: NSSize, max maxSize: NSSize, visible: NSRect?, inset: CGFloat = 0) -> NSRect {
        var r = frame
        let maxW = visible.map { Swift.min(maxSize.width, $0.width) } ?? maxSize.width
        let maxH = visible.map { Swift.min(maxSize.height, $0.height) } ?? maxSize.height
        r.size.width = Swift.max(minSize.width, Swift.min(r.size.width, Swift.max(minSize.width, maxW)))
        r.size.height = Swift.max(minSize.height, Swift.min(r.size.height, Swift.max(minSize.height, maxH)))
        if let visible {
            r.origin.x = Swift.min(Swift.max(r.origin.x, visible.minX + inset), visible.maxX - r.size.width - inset)
            r.origin.y = Swift.min(Swift.max(r.origin.y, visible.minY + inset), visible.maxY - r.size.height - inset)
        }
        return r
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let minS = model.isCompactHUD ? Self.hudMinSize : Self.fullMinSize
        let maxS = model.isCompactHUD ? Self.hudMaxSize : Self.fullMaxSize
        return NSSize(
            width: min(max(frameSize.width, minS.width), maxS.width),
            height: min(max(frameSize.height, minS.height), maxS.height)
        )
    }

    func windowDidResize(_ notification: Notification) {
        window?.alignTrafficLights()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        window?.alignTrafficLights()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        window?.alignTrafficLights()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        model.isMiniaturized = false
        if model.page == .settings && !model.isCompactHUD {
            previewSamplesModel?.isSettingsVisible = true
        }
        window?.alignTrafficLights()
        publishDemand()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        model.isMiniaturized = true
        previewSamplesModel?.isSettingsVisible = false
        publishDemand()
        releaseInactivePages(miniaturized: true)
        if let view = host?.view {
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        publishDemand()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isClosingConfirmed || !hasDirtySettings { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("放弃未保存的设置更改？")
        alert.informativeText = L("当前在设置中编辑的内容尚未保存，关闭监控面板将丢弃这些更改。")
        alert.addButton(withTitle: L("放弃并关闭"))
        alert.addButton(withTitle: L("取消"))
        alert.beginSheetModal(for: sender) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.isClosingConfirmed = true
            self.window?.close()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        suppressFocusWorkItem?.cancel()
        suppressFocusWorkItem = nil
        pageReleaseWorkItem?.cancel()
        pageReleaseWorkItem = nil
        if isRecordingHotkey {
            isRecordingHotkey = false
            onRecordingHotkey?(false)
        }
        window?.makeFirstResponder(nil)
        window?.removeTrafficLightObserver()
        window?.delegate = nil
        if let host {
            host.rootView = nil
            host.view.needsLayout = true
            host.view.layoutSubtreeIfNeeded()
            host.view.removeFromSuperview()
        }
        window?.contentViewController = nil
        window?.contentView = nil
        host = nil
        window = nil
        savedFullFrame = nil
        savedFullPinned = nil
        if model.isCompactHUD { model.isCompactHUD = false }
        if model.isMiniaturized { model.isMiniaturized = false }
        publishDemand()
        telemetry.isCompactHUD = false
        telemetry.resetBuffer()
        telemetry.snapshot = nil
        historyModel?.snapshot = nil
        historyModel = nil
        portsModel?.close()
        portsModel = nil
        processesModel?.close()
        processesModel = nil
        settingsDraft = nil
        previewSamplesModel?.clearPreviews()
        previewSamplesModel = nil
        releaseTransientUICaches()
        onDidClose?()
    }
}
