import AppKit
import Darwin
import IOKit
import SwiftUI

enum DashboardPage: String, CaseIterable, Identifiable {
    case dashboard
    case processes
    case ports
    case history
    case settings

    var id: Self { self }

    var title: String {
        switch self {
        case .dashboard: return L("概览")
        case .processes: return L("进程")
        case .ports: return L("端口")
        case .history: return L("历史")
        case .settings: return L("设置")
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.33percent"
        case .processes: return "cpu"
        case .ports: return "network"
        case .history: return "chart.xyaxis.line"
        case .settings: return "slider.horizontal.3"
        }
    }

    var order: Int {
        switch self {
        case .dashboard: return 0
        case .processes: return 1
        case .ports: return 2
        case .history: return 3
        case .settings: return 4
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .dashboard: return "1"
        case .processes: return "2"
        case .ports: return "3"
        case .history: return "4"
        case .settings: return "5"
        }
    }
}

struct ChipProfile {
    let brand: String
    let totalCores: Int
    let gpuCores: Int
    let memoryGB: Int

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
final class DashboardTelemetry: ObservableObject {
    let status = DashboardStatusModel()

    @Published var snapshot: PanelSnapshot? {
        didSet {
            if coreKeys.isEmpty, let keys = snapshot?.values.keys {
                let ids = keys.compactMap { key in
                    key.hasPrefix("cpu.core.") ? Int(key.dropFirst("cpu.core.".count)) : nil
                }.sorted()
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
    private var isScrolling = false
    private var deferredSnapshot: PanelSnapshot?

    func setScrolling(_ scrolling: Bool) {
        guard isScrolling != scrolling else { return }
        isScrolling = scrolling
        if !scrolling, let pending = deferredSnapshot {
            deferredSnapshot = nil
            snapshot = pending
        }
    }

    func deliver(_ next: PanelSnapshot) {
        if isScrolling {
            deferredSnapshot = next
        } else {
            snapshot = next
        }
    }

    static func formatStatus(from vals: [String: Double]?) -> String {
        let vals = vals ?? [:]
        if vals["battery.pct"] != nil {
            let state = Int(vals["battery.state"] ?? 0)
            let prefix: String = state == 1 ? L("充电中") : (state == 2 ? L("电源供电") : L("使用电池"))
            if let mins = vals["battery.time"], mins > 0 {
                return "\(prefix) \(L10n.duration(Int(mins.rounded()) * 60))"
            }
            return prefix
        }
        return L("运行 %@", L10n.duration(OverviewExtras.systemUptimeSeconds()))
    }
}

enum ProcessorDisplayMode: String, CaseIterable {
    case usage
    case frequency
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

    private static func processorTrendKeys(_ cpu: String, gpu: String) -> [String] {
        let suffixes = ["", ".e", ".p", ".s"]
        let keys = clusterKinds.count >= 2 ? clusterKinds.map { cpu + suffixes[Int($0)] } : [cpu]
        return keys + [gpu] + powerTrendKeys
    }

    var activeTrendKeys: [String] {
        processorMode == .frequency ? Self.frequencyTrendKeys : Self.usageTrendKeys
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
    @Published var colorScheme: ColorScheme = StatusItem.isDarkTheme("system") ? .dark : .light
    @Published var issue: String?
    let chip = ChipProfile.current

    var onDemandChange: (() -> Void)?
    var onPinnedChange: ((Bool) -> Void)?

    init() {
        let defaults = UserDefaults.standard
        // Default to pure hardware mode (zero process scan overhead); user can toggle Top Processes on anytime.
        self.showProcesses = defaults.bool(forKey: Self.showProcessesKey)
        let savedWindow = defaults.integer(forKey: Self.curveWindowKey)
        self.curveWindow = (savedWindow == 300) ? 300 : 60
        let savedMode = defaults.string(forKey: Self.processorModeKey)
        self.processorMode = savedMode.flatMap(ProcessorDisplayMode.init(rawValue:)) ?? .usage
    }
}

@MainActor
final class DashboardWindow: NSWindow {
    static let topBarHeight: CGFloat = 36
    private static let trafficLightLeading: CGFloat = 12
    private static let trafficLightSpacing: CGFloat = 20

    var suppressKeyFocus = false
    private var trafficLightObserver: NSObjectProtocol?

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
    var onSaved: (() -> Void)?
    var onRecordingHotkey: ((Bool) -> Void)?
    var onDidClose: (() -> Void)?
    private(set) var isRecordingHotkey = false

    private let onClearHistoryCache: () async throws -> Void
    private var window: DashboardWindow?
    private var host: NSHostingController<DashboardView>?
    private var lastConfig = Config()
    private var activeTheme = "system"
    private var isClosingConfirmed = false
    private var suppressFocusWorkItem: DispatchWorkItem?
    private var pageReleaseWorkItem: DispatchWorkItem?
    private var memoryReliefWorkItem: DispatchWorkItem?
    private var publishedDemand = Sampler.DashboardDemand()

    init(onClearHistoryCache: @escaping () async throws -> Void) {
        self.onClearHistoryCache = onClearHistoryCache
        super.init()
        model.onDemandChange = { [weak self] in
            guard let self else { return }
            if self.model.showProcesses { _ = self.ensureProcesses() }
            self.publishDemand()
        }
        model.onPinnedChange = { [weak self] pinned in
            guard let self, let win = self.window else { return }
            win.level = pinned ? .floating : .normal
            self.applyCollectionBehavior(to: win, pinned: pinned)
        }
    }

    var isVisible: Bool { window?.isVisible == true }
    var isKeyWindow: Bool { window?.isKeyWindow == true }
    var isOnActiveSpace: Bool { window?.isOnActiveSpace ?? false }
    var hasDirtySettings: Bool { settingsDraft?.dirty == true }
    private var isPresenting: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }
    func showing(_ page: DashboardPage) -> Bool { model.page == page && isPresenting }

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
        m.configure(lastConfig.ports)
        m.onRescan = { [weak self] in self?.onRescanProcesses?() }
        m.onPausedChange = { [weak self] _ in self?.publishDemand() }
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
            previewSamplesModel = preview
        }
        return (draft, preview)
    }

    private func publishDemand() {
        var next = Sampler.DashboardDemand()
        next.settings = window != nil && model.page == .settings
        if isPresenting {
            switch model.page {
            case .dashboard:
                if !model.isPaused {
                    next.overview = true
                    next.trendKeys = model.activeTrendKeys
                    next.curveWindow = model.curveWindow
                    next.processes = model.showProcesses
                    next.processesPaused = false
                }
            case .history:
                next.history = true
                if let historyModel {
                    next.historyMetric = historyModel.metric
                    next.historyWindow = historyModel.window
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
        guard next != publishedDemand else { return }
        publishedDemand = next
        onDemandChange?(next)
    }

    func configure(_ config: Config, issue: String?) {
        lastConfig = config
        activeTheme = config.theme
        if !hasDirtySettings {
            let scheme: ColorScheme = StatusItem.isDarkTheme(config.theme) ? .dark : .light
            applyAppearance(StatusItem.resolvedThemeAppearance(for: config.theme), colorScheme: scheme)
        }
        historyModel?.configure(HistoryWindows.bounded(config.panel.curveWindow))
        portsModel?.configure(config.ports)
        processesModel?.configure(config.ports)
        setIssue(issue)
        if showing(.settings) { settingsDraft?.checkDisk() }
    }

    func refreshSystemTheme() {
        guard activeTheme == "system" else { return }
        let scheme: ColorScheme = StatusItem.isDarkTheme("system") ? .dark : .light
        applyAppearance(StatusItem.resolvedThemeAppearance(for: "system"), colorScheme: scheme)
    }

    private func applyAppearance(_ appearance: NSAppearance?, colorScheme: ColorScheme) {
        window?.appearance = appearance
        host?.view.appearance = appearance
        model.colorScheme = colorScheme
    }

    func setIssue(_ issue: String?) {
        if model.issue != issue { model.issue = issue }
        if settingsDraft?.runtimeIssue != issue { settingsDraft?.runtimeIssue = issue }
    }

    func updateLivePreview(values: [String: Double], trends: [String: [MetricPoint]], force: Bool = false) {
        guard force || (showing(.settings) && previewSamplesModel?.isMenuTabActive == true) else { return }
        previewSamplesModel?.frame = (values, trends)
    }

    func show(page target: DashboardPage? = nil, historyMetric: String? = nil, processSort: ProcessSort? = nil) {
        memoryReliefWorkItem?.cancel()
        memoryReliefWorkItem = nil
        if model.showProcesses { _ = ensureProcesses() }
        let win = ensureWindow()
        suppressFocusWorkItem?.cancel()
        suppressFocusWorkItem = nil
        win.suppressKeyFocus = false
        if let target {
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
        applyAppearance(
            StatusItem.resolvedThemeAppearance(for: showTheme),
            colorScheme: StatusItem.isDarkTheme(showTheme) ? .dark : .light
        )
        // If the user explicitly opens Dashboard from another Space, bring it to the current Space
        // cleanly without enabling permanent moveToActiveSpace (which would teleport it on popover clicks).
        let needsMoveToActiveSpace = !model.isPinned && win.isVisible && !win.isOnActiveSpace
        if needsMoveToActiveSpace {
            win.collectionBehavior = [.moveToActiveSpace]
        }
        win.makeKeyAndOrderFront(nil)
        win.alignTrafficLights()
        NSApp.activate(ignoringOtherApps: true)
        if needsMoveToActiveSpace {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak win] in
                guard let self, let win, !self.model.isPinned else { return }
                win.collectionBehavior = []
            }
        }
        publishDemand()
    }

    func selectPage(_ page: DashboardPage, viaKeyboard: Bool = false) {
        if page != .history { model.historyOriginMetric = nil }
        navigate(page, viaKeyboard: viaKeyboard)
    }

    func close() {
        window?.performClose(nil)
    }

    private func navigate(_ target: DashboardPage, viaKeyboard: Bool) {
        switch target {
        case .history: _ = ensureHistory()
        case .ports: _ = ensurePorts()
        case .processes: _ = ensureProcesses()
        case .settings:
            let (draft, _) = ensureSettings()
            draft.checkDisk()
        case .dashboard:
            if model.showProcesses { _ = ensureProcesses() }
        }
        if target != model.page {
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
        let active = model.page
        if active != .dashboard || (miniaturized && !model.isPaused) {
            telemetry.snapshot = nil
        }
        if active != .history || miniaturized {
            historyModel?.snapshot = nil
            HistoryTextMetrics.clearCache()
        }
        // The hosted page survives minimization and keeps observing these models.
        if active != .ports || (miniaturized && portsModel?.isPaused == false) {
            portsModel?.close()
            if active != .ports { portsModel = nil }
        }
        let needsProcesses = active == .processes || (active == .dashboard && model.showProcesses)
        let keepsPausedProcesses = processesModel?.isPaused == true || (active == .dashboard && model.isPaused)
        if !needsProcesses || (miniaturized && !keepsPausedProcesses) {
            processesModel?.close()
            if !needsProcesses { processesModel = nil }
            ProcessIconCache.shared.clear()
        }
        if active != .settings || miniaturized {
            previewSamplesModel?.frame = ([:], [:])
        }
        if active != .settings {
            previewSamplesModel?.previewAllAnimations = false
            if !hasDirtySettings {
                settingsDraft = nil
                previewSamplesModel = nil
            }
            MenuBarRunner.trimCache(clearThumbnails: true, relieveMemory: true)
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
                proc.focusProcess(row)
                self.navigate(.processes, viaKeyboard: false)
            },
            onRecordingHotkey: { [weak self] recording in
                guard let self, self.isRecordingHotkey != recording else { return }
                self.isRecordingHotkey = recording
                self.onRecordingHotkey?(recording)
            },
            onPreviewTheme: { [weak self] theme in
                guard let self else { return }
                self.applyAppearance(
                    StatusItem.resolvedThemeAppearance(for: theme),
                    colorScheme: StatusItem.isDarkTheme(theme) ? .dark : .light
                )
            },
            onClearHistoryCache: onClearHistoryCache,
            onSaved: { [weak self] in self?.onSaved?() }
        )

        let controller = NSHostingController(rootView: root)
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
        win.minSize = NSSize(width: 840, height: 560)
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed
        win.contentViewController = controller
        win.setContentSize(rect.size)
        win.delegate = self
        applyCollectionBehavior(to: win, pinned: model.isPinned)
        if !win.setFrameUsingName(Self.frameAutosaveName) {
            win.center()
        }
        win.setFrameAutosaveName(Self.frameAutosaveName)
        win.level = model.isPinned ? .floating : .normal
        win.installTrafficLightAlignment()
        window = win
        return win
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
        window?.alignTrafficLights()
        publishDemand()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        publishDemand()
        releaseInactivePages(miniaturized: true)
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
        window?.removeTrafficLightObserver()
        window?.delegate = nil
        window?.contentViewController = nil
        host = nil
        window = nil
        publishDemand()
        telemetry.snapshot = nil
        historyModel?.snapshot = nil
        historyModel = nil
        portsModel?.close()
        portsModel = nil
        processesModel?.close()
        processesModel = nil
        settingsDraft = nil
        previewSamplesModel?.frame = ([:], [:])
        previewSamplesModel?.previewAllAnimations = false
        previewSamplesModel = nil
        ProcessIconCache.shared.clear()
        HistoryTextMetrics.clearCache()
        FontFamilyPicker.releaseTransientCaches()
        Killer.clearProtectedCache()
        MenuBarRunner.trimCache(clearThumbnails: true)
        CATransaction.flush()
        memoryReliefWorkItem?.cancel()
        let relief = DispatchWorkItem {
            malloc_zone_pressure_relief(nil, 0)
        }
        memoryReliefWorkItem = relief
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: relief)
        onDidClose?()
    }
}
