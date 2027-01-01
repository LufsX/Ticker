import Combine
import AppKit
import Observation
import SwiftUI

enum PanelPage: Int, CaseIterable, Identifiable {
    case metrics = 0
    case ports
    case history
    case settings

    var id: Self { self }
    var order: Int { rawValue }
    var shortcut: KeyEquivalent { KeyEquivalent(Character(UnicodeScalar(0x31 + rawValue)!)) }

    var title: String {
        switch self {
        case .metrics: return L("概览")
        case .ports: return L("活动")
        case .history: return L("历史")
        case .settings: return L("设置")
        }
    }

    var icon: String {
        switch self {
        case .metrics: return "gauge.with.dots.needle.33percent"
        case .ports: return "waveform.path.ecg"
        case .history: return "chart.xyaxis.line"
        case .settings: return "slider.horizontal.3"
        }
    }
}

@MainActor @Observable
final class PreviewSampleModel {
    @ObservationIgnored private(set) var frameRevision = 0
    var frame: (values: [String: Double], trends: [String: [MetricPoint]]) = ([:], [:]) {
        didSet { frameRevision &+= 1 }
    }
    var tileTrendKeys: [String] { tileDemand?.trends ?? [] }
    @ObservationIgnored private(set) var tileCoreKeys: [String] = []
    @ObservationIgnored var mergedTileFrame: (PanelSnapshot, [String])?
    var tileFrame: (values: [String: Double], trends: [String: [MetricPoint]]) = ([:], [:]) {
        didSet {
            mergedTileFrame = nil
            if tileCoreKeys.isEmpty, !tileFrame.values.isEmpty {
                tileCoreKeys = CoreKeyExtractor.sortedCoreIDs(from: tileFrame.values).map { "cpu.core.\($0)" }
            }
        }
    }
    var previewAllAnimations = false {
        didSet {
            if previewAllAnimations != oldValue { MenuBarRunner.setPreviewAllActive(previewAllAnimations) }
        }
    }
    // Reuse the last measurement when the settings view is recreated.
    var headerHeight: CGFloat = 97
    var slotWidths: [String: CGFloat] = [:]
    var selectedSlotID: String?
    var hoveredSlotID: String?

    func clearSlotFocus() {
        if selectedSlotID != nil { selectedSlotID = nil }
        if hoveredSlotID != nil { hoveredSlotID = nil }
    }

    func highlights(_ id: String) -> Bool {
        selectedSlotID == id || hoveredSlotID == id
    }

    func hoverSlot(_ id: String, over: Bool) {
        guard isMenuTabActive else { return }
        let next = over ? id : (hoveredSlotID == id ? nil : hoveredSlotID)
        if hoveredSlotID != next { hoveredSlotID = next }
    }

    let runnerFrame = CurrentValueSubject<Int, Never>(0)
    @ObservationIgnored let menuTabActiveSubject = CurrentValueSubject<Bool, Never>(false)
    @ObservationIgnored var settingsOwner: UUID?
    @ObservationIgnored private(set) var activationGeneration = 0
    var isSettingsVisible = true {
        didSet {
            guard isSettingsVisible != oldValue else { return }
            activationGeneration &+= 1
            if !isSettingsVisible {
                pauseFlushWork?.cancel()
                pauseFlushWork = nil
                pendingFrame = nil
            }
        }
    }
    var isMenuPaneVisible = false
    var isGeneralTabActive = false
    var tileNetwork: ActiveNetworkInfo? = nil
    var tileVolumes: [MountedVolumeInfo] = []
    var tileBluetooth: [BluetoothDeviceBattery] = []
    var bluetoothAuthState: OverviewExtras.BluetoothAuthState = OverviewExtras.bluetoothAuthState
    @ObservationIgnored var lastExtras: (demand: TilePreviewDemand.Extras, time: TimeInterval)?
    let tileProcesses = OverviewProcesses()
    let tilePorts = OverviewPorts()
    var isMenuTabActive: Bool { menuTabActiveSubject.value }
    @ObservationIgnored private(set) var tileDemand: TilePreviewDemand?
    var isTilesPreviewActive: Bool { tileDemand != nil }
    @ObservationIgnored private var pauseUpdatesUntil: TimeInterval = 0
    @ObservationIgnored private var menuResumeCooldownUntil: TimeInterval = 0
    @ObservationIgnored private var pauseFlushWork: DispatchWorkItem?
    @ObservationIgnored private var pendingFrame: (values: [String: Double], trends: [String: [MetricPoint]])?
    @ObservationIgnored private var menuTrackingCancellable: AnyCancellable?
    @ObservationIgnored var setRunnerPreview: ((RunnerPreviewPlayback?, ObjectIdentifier, Bool, @escaping (Int) -> Void) -> Void)?
    @ObservationIgnored var onTileDemandChange: ((TilePreviewDemand?) -> Void)?

    init() {
        menuTrackingCancellable = MenuTrackingMonitor.shared.isTrackingSubject
            .sink { [weak self] tracking in
                self?.setMenuTracking(tracking)
            }
    }

    private func setMenuTracking(_ tracking: Bool) {
        tileProcesses.setMenuTracking(tracking)
        tilePorts.setMenuTracking(tracking)
        if !tracking {
            if pendingFrame != nil {
                menuResumeCooldownUntil = ProcessInfo.processInfo.systemUptime + ScrollSnapshotBuffer.menuResumeCooldown
            }
            flushPendingFrame()
        }
    }

    var remainingPauseDuration: TimeInterval {
        max(0, pauseUpdatesUntil - ProcessInfo.processInfo.systemUptime)
    }

    func setMenuTabActive(_ active: Bool) {
        if isMenuPaneVisible != active { isMenuPaneVisible = active }
        if !active {
            clearSlotFocus()
            if previewAllAnimations { previewAllAnimations = false }
        }
        if isMenuTabActive != active { menuTabActiveSubject.send(active) }
    }

    func setTileDemand(_ demand: TilePreviewDemand?) {
        guard tileDemand != demand else { return }
        let previous = tileDemand
        tileDemand = demand
        mergedTileFrame = nil
        if previous?.processes == true && demand?.processes != true { tileProcesses.clear() }
        if previous?.ports == true && demand?.ports != true { tilePorts.clear() }
        if demand == nil {
            tileFrame = ([:], [:])
        } else if tileFrame.values.isEmpty, !frame.values.isEmpty {
            tileFrame = frame
        }
        onTileDemandChange?(demand)
    }

    func pauseLiveUpdates(for duration: TimeInterval = 0.30) {
        let now = ProcessInfo.processInfo.systemUptime
        let deadline = now + duration
        if deadline > pauseUpdatesUntil { pauseUpdatesUntil = deadline }
        let remaining = max(0, pauseUpdatesUntil - now)
        pauseFlushWork?.cancel()
        guard remaining > 0 else {
            flushPendingFrame()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.flushPendingFrame()
            }
        }
        pauseFlushWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
    }

    private func flushPendingFrame() {
        guard ProcessInfo.processInfo.systemUptime >= pauseUpdatesUntil else { return }
        pauseFlushWork = nil
        guard !MenuTrackingMonitor.shared.isTracking else { return }
        guard let next = pendingFrame else { return }
        pendingFrame = nil
        guard isSettingsVisible else { return }
        applyLiveFrame(values: next.values, trends: next.trends, force: false)
    }

    private func applyLiveFrame(values: [String: Double], trends: [String: [MetricPoint]], force: Bool) {
        if isTilesPreviewActive {
            tileFrame = (values, trends)
        }
        if isMenuTabActive || (force && !isTilesPreviewActive) {
            frame = (values, trends)
        }
    }

    func deliverLiveFrame(values: [String: Double], trends: [String: [MetricPoint]], force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if !force && (MenuTrackingMonitor.shared.isTracking || now < pauseUpdatesUntil) {
            pendingFrame = (values, trends)
            return
        }
        if !force && now < menuResumeCooldownUntil {
            pendingFrame = nil
            return
        }
        pendingFrame = nil
        applyLiveFrame(values: values, trends: trends, force: force)
    }

    func clearPreviews() {
        settingsOwner = nil
        activationGeneration &+= 1
        pauseFlushWork?.cancel()
        pauseFlushWork = nil
        pendingFrame = nil
        if isGeneralTabActive { isGeneralTabActive = false }
        if !isSettingsVisible { isSettingsVisible = true }
        setMenuTabActive(false)
        setTileDemand(nil)
        if !slotWidths.isEmpty { slotWidths = [:] }
        pauseUpdatesUntil = 0
        menuResumeCooldownUntil = 0
        if !frame.values.isEmpty || !frame.trends.isEmpty { frame = ([:], [:]) }
        if !tileFrame.values.isEmpty || !tileFrame.trends.isEmpty { tileFrame = ([:], [:]) }
        lastExtras = nil
        tileCoreKeys = []
        tileNetwork = nil
        tileVolumes = []
        tileBluetooth = []
        tileProcesses.clear()
        tilePorts.clear()
    }
}

@MainActor @Observable
final class PanelOverviewState {
    var compactList = false
    var coreDisplay: CoreDisplay = .detailed
    var cards: [String] = Config.Panel().cards
    var hiddenMetrics: Set<String> = []
    var layout: PanelOverviewLayout = .list
    var tiles: [Config.Panel.Tile] = Config.Panel.Tile.defaults
    var matchedMetric: String?
}

@MainActor @Observable
final class PanelActivityState {
    var subPage: ActivitySubPage = .ports
}

@MainActor
final class PanelShellModel: ObservableObject {
    @Published var page: PanelPage = .metrics
    let activityState = PanelActivityState()
    let overviewState = PanelOverviewState()
    var activitySubPage: ActivitySubPage {
        get { activityState.subPage }
        set { if activityState.subPage != newValue { activityState.subPage = newValue } }
    }
    @Published var direction: Int = 1
    @Published var keyboardTriggered = false
    @Published var historyOriginMetric: String? {
        didSet {
            if overviewState.matchedMetric != historyOriginMetric {
                overviewState.matchedMetric = historyOriginMetric
            }
        }
    }
    @Published var width: CGFloat = Config.Panel().width
    @Published var height: CGFloat = Config.Panel().height
    var cards: [String] {
        get { overviewState.cards }
        set { if overviewState.cards != newValue { overviewState.cards = newValue } }
    }
    var hiddenMetrics: Set<String> {
        get { overviewState.hiddenMetrics }
        set { if overviewState.hiddenMetrics != newValue { overviewState.hiddenMetrics = newValue } }
    }
    var layout: PanelOverviewLayout {
        get { overviewState.layout }
        set { if overviewState.layout != newValue { overviewState.layout = newValue } }
    }
    var tiles: [Config.Panel.Tile] {
        get { overviewState.tiles }
        set { if overviewState.tiles != newValue { overviewState.tiles = newValue } }
    }
    @Published var screenSize: CGSize = CGSize(width: 1280, height: 800)

    var wantsOverviewProcesses: Bool {
        layout == .tiles && tiles.contains { $0.id == "processes" && !$0.hidden }
    }
    var wantsOverviewPorts: Bool {
        layout == .tiles && tiles.contains { $0.id == "ports" && !$0.hidden }
    }
    @Published var issue: String?
    @Published var colorScheme: ColorScheme = StatusItem.resolvedTheme("system").colorScheme

    /// All four pages share one unified size so switching tabs NEVER triggers
    /// NSPopover window resizing, backdrop blur reallocation, or content reflow.
    var preferredSize: CGSize {
        let minWidth: CGFloat = 420
        let minHeight: CGFloat = 360
        let w = min(max(minWidth, width), max(minWidth, screenSize.width - 28))
        let maxHeight = max(minHeight, screenSize.height - 44)
        let h = min(max(minHeight, height), maxHeight)
        return CGSize(width: w, height: h)
    }
}

struct PanelShellView: View {
    @ObservedObject var shell: PanelShellModel
    let metrics: PanelModel
    let ports: PortsModel
    let processes: ProcessesModel
    let history: HistoryModel
    let settings: SettingsDraft
    let previewSamples: PreviewSampleModel
    let onSelectPage: (PanelPage, Bool) -> Void
    let onSelectActivitySubPage: (ActivitySubPage) -> Void
    let onReleaseActivitySubPage: (ActivitySubPage) -> Void
    let onOpenProcesses: (ProcessSortColumn, ProcessRow?) -> Void
    let onOpenPort: (PortRow?, Bool) -> Void
    let onOpenHistoryMetric: (String) -> Void
    let onReturnFromHistory: () -> Void
    let onChangeOverviewTiles: ([Config.Panel.Tile]) -> Void
    let onOpenSettingsTab: (SettingsCategory, Int?) -> Void
    let onReleasePage: (PanelPage) -> Void
    let onRecordingHotkey: (Bool) -> Void
    let onPreviewTheme: (String) -> Void
    let onClearHistoryCache: () async throws -> Void
    let onSaved: () -> Void

    @Namespace private var tabNamespace
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.usesPanelGlass) private var usesGlass

    var body: some View {
        let isLight = shell.colorScheme == .light
        let pageKey = PanelPageKey(
            page: shell.page,
            colorScheme: shell.colorScheme,
            languageRevision: l10n.revision,
            historyOriginMetric: shell.page == .history ? shell.historyOriginMetric : nil
        )
        erasedVStack(spacing: 0) {
            PanelHeaderBar(
                page: shell.page,
                keyboardTriggered: shell.keyboardTriggered,
                settingsDirty: settings.dirty,
                onSelectPage: onSelectPage
            )
            uiDivider(0.6)
            AwakeStatusBanner()
            issueBannerDisclosure(issue: shell.issue, hidden: shell.page == .settings, hPad: 10, topPad: 8) {
                onSelectPage(.settings, false)
            }
            Color.clear.overlay {
                PanelPageDeck(
                    key: pageKey,
                    direction: shell.direction,
                    keyboardTriggered: shell.keyboardTriggered,
                    reduced: reduced,
                    overviewState: shell.overviewState,
                    activityState: shell.activityState,
                    metrics: metrics,
                    ports: ports,
                    processes: processes,
                    history: history,
                    settings: settings,
                    previewSamples: previewSamples,
                    tabNamespace: tabNamespace,
                    onSelectPage: onSelectPage,
                    onSelectActivitySubPage: onSelectActivitySubPage,
                    onReleaseActivitySubPage: onReleaseActivitySubPage,
                    onOpenProcesses: onOpenProcesses,
                    onOpenPort: onOpenPort,
                    onOpenHistoryMetric: onOpenHistoryMetric,
                    onReturnFromHistory: onReturnFromHistory,
                    onChangeOverviewTiles: onChangeOverviewTiles,
                    onOpenSettingsTab: onOpenSettingsTab,
                    onReleasePage: onReleasePage,
                    onRecordingHotkey: onRecordingHotkey,
                    onPreviewTheme: onPreviewTheme,
                    onClearHistoryCache: onClearHistoryCache,
                    onSaved: onSaved
                )
            }
        }
        .onChange(of: shell.page, initial: true) { _, next in
            let showSettings = next == .settings
            if previewSamples.isSettingsVisible != showSettings {
                previewSamples.isSettingsVisible = showSettings
            }
            metrics.setPageVisible(next == .metrics)
        }
        .id(l10n.revision)
        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .erasedBackground(usesGlass ? .clear : Color(nsColor: .windowBackgroundColor).opacity(isLight ? 0.42 : 0.22))
        .environment(\.colorScheme, shell.colorScheme)
        .preferredColorScheme(shell.colorScheme)
        .focusEffectDisabled()
    }
}

private struct PanelPageKey: Hashable {
    let page: PanelPage
    let colorScheme: ColorScheme
    let languageRevision: Int
    let historyOriginMetric: String?
}

private struct PanelPageDeck: NSViewRepresentable {
    let key: PanelPageKey
    let direction: Int
    let keyboardTriggered: Bool
    let reduced: Bool
    let overviewState: PanelOverviewState
    let activityState: PanelActivityState
    let metrics: PanelModel
    let ports: PortsModel
    let processes: ProcessesModel
    let history: HistoryModel
    let settings: SettingsDraft
    let previewSamples: PreviewSampleModel
    let tabNamespace: Namespace.ID
    let onSelectPage: (PanelPage, Bool) -> Void
    let onSelectActivitySubPage: (ActivitySubPage) -> Void
    let onReleaseActivitySubPage: (ActivitySubPage) -> Void
    let onOpenProcesses: (ProcessSortColumn, ProcessRow?) -> Void
    let onOpenPort: (PortRow?, Bool) -> Void
    let onOpenHistoryMetric: (String) -> Void
    let onReturnFromHistory: () -> Void
    let onChangeOverviewTiles: ([Config.Panel.Tile]) -> Void
    let onOpenSettingsTab: (SettingsCategory, Int?) -> Void
    let onReleasePage: (PanelPage) -> Void
    let onRecordingHotkey: (Bool) -> Void
    let onPreviewTheme: (String) -> Void
    let onClearHistoryCache: () async throws -> Void
    let onSaved: () -> Void

    private func makeRootView() -> AnyView {
        let content: AnyView
        switch key.page {
        case .metrics:
            content = AnyView(MetricsPanel(
                model: metrics,
                overview: overviewState,
                metricNamespace: tabNamespace,
                onInspectMetric: onOpenHistoryMetric,
                onInspectProcesses: onOpenProcesses,
                onInspectPort: onOpenPort,
                onMutateTiles: onChangeOverviewTiles,
                onOpenTilesSettings: { onOpenSettingsTab(.panel, 2) },
                onOpenUpdates: { onOpenSettingsTab(.general, SettingsCategory.aboutCardIndex) },
                onOpenSettings: { onSelectPage(.settings, false) }
            ))
        case .ports:
            content = AnyView(PortsView(
                model: ports,
                processes: processes,
                activityState: activityState,
                onSelectSubPage: onSelectActivitySubPage,
                onReleaseSubPage: onReleaseActivitySubPage
            ))
        case .history:
            content = AnyView(HistoryView(
                model: history,
                originMetric: key.historyOriginMetric,
                metricNamespace: tabNamespace,
                onReturnToMetrics: key.historyOriginMetric == nil ? nil : onReturnFromHistory
            ))
        case .settings:
            content = AnyView(SettingsDeckHost(
                draft: settings,
                previewSamples: previewSamples,
                onRecordingHotkey: onRecordingHotkey,
                onPreviewTheme: onPreviewTheme,
                onClearHistoryCache: onClearHistoryCache,
                onSaved: onSaved
            ))
        }
        return AnyView(
            content
                .environment(\.colorScheme, key.colorScheme)
                .preferredColorScheme(key.colorScheme)
                .focusEffectDisabled()
        )
    }

    func makeNSView(context: Context) -> LayerSlotDeckView {
        LayerSlotDeckView()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LayerSlotDeckView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func updateNSView(_ view: LayerSlotDeckView, context: Context) {
        let duration = reduced ? PanelMotion.microDuration : (keyboardTriggered ? PanelMotion.keyboardDuration : PanelMotion.stageDuration)
        view.apply(
            id: key.page,
            key: key,
            direction: direction,
            vertical: false,
            slideDistance: reduced ? 0 : 14,
            duration: duration,
            keepWarm: { ($0 as? PanelPage) == .metrics },
            onEvict: { evicted in
                if let p = evicted as? PanelPage { onReleasePage(p) }
            },
            makeContent: makeRootView
        )
    }

    static func dismantleNSView(_ view: LayerSlotDeckView, coordinator: ()) {
        view.teardownAll()
    }
}

private struct PanelHeaderBar: View {
    let page: PanelPage
    let keyboardTriggered: Bool
    let settingsDirty: Bool
    let onSelectPage: (PanelPage, Bool) -> Void

    @ViewState private var hoveredTab: PanelPage?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let pages = PanelPage.allCases
        let selectedIndex = pages.firstIndex(of: page) ?? 0
        return erasedZStack(alignment: .leading) {
            SlidingTrackHighlight(
                count: pages.count,
                selectedIndex: selectedIndex,
                spacing: 3,
                surface: AnyView(SegmentSurface(radius: 7, selected: true)
                    .shadow(color: Color.black.opacity(0.09), radius: 2, y: 1)),
                keyboardTriggered: keyboardTriggered
            )

            erasedHStack(spacing: 3) {
                ForEach(pages) { item in
                    let selected = page == item
                    let isHovered = hoveredTab == item && !selected
                    let dirty = item == .settings && settingsDirty
                    let iconColor: Color = selected ? .accentColor : (isHovered ? .primary : .secondary)
                    let titleColor: Color = selected ? .primary : (isHovered ? primaryInk(0.85) : .secondary)
                    erasedPlainButton {
                        onSelectPage(item, false)
                    } label: {
                        erasedHStack(spacing: 5) {
                            uiIcon(item.icon, size: 11.5, weight: selected ? .semibold : .regular, color: iconColor)
                            uiText(item.title, size: 12, weight: selected ? .semibold : .medium, color: titleColor, lineLimit: 1)
                            if dirty {
                                uiDot(.orange, size: 5.5)
                                    .erasedTransition(.badge, reduced: reduced)
                            }
                        }
                        .erasedMotion(.micro, reduced: reduced, value: dirty)
                        .erasedFlexFrame(maxWidth: .infinity)
                        .padding(horizontal: 6, vertical: 6)
                        .erasedRoundedFill(isHovered ? primaryInk(0.045) : Color.clear, radius: 7)
                        .erasedMotion(.micro, reduced: reduced, value: isHovered)
                        .erasedContentRect()
                    }
                    .erasedOnHover { over in hoveredTab = over ? item : (hoveredTab == item ? nil : hoveredTab) }
                    .erasedHelp("\(item.title) (⌘\(item.shortcut.character))")
                    .keyboardShortcut(item.shortcut, modifiers: .command)
                }
            }
        }
        .erasedFixedSize(horizontal: false, vertical: true)
        .erasedPadding(3)
        .background(SegmentSurface(radius: 9.5))
        .padding(horizontal: 10, vertical: 8)
    }
}

struct AwakeContextMenuContent: View {
    let showStop: Bool
    private let awake = AwakeController.shared

    var body: some View {
        if showStop {
            Button(L("停止保持唤醒")) { awake.deactivate() }
            Divider()
        }
        ForEach(AwakeMenuOptions.durationChoices, id: \.title) { choice in
            Button(choice.title) { _ = awake.activate(duration: choice.seconds) }
        }
        Divider()
        Toggle(L("同时保持亮屏"), isOn: Binding(
            get: { awake.keepDisplayOn },
            set: { awake.setKeepDisplayOn($0) }
        ))
        if HardwareCapabilities.hasBattery {
            Menu(L("低电量自动停止")) {
                Button(awake.minBatteryPercent == nil ? "✓ \(L("不限制"))" : L("不限制")) { awake.setMinBatteryPercent(nil) }
                ForEach(AwakeMenuOptions.minBatteryPercents, id: \.self) { pct in
                    let label = L("电量 ≤ %d%%", pct)
                    Button(awake.minBatteryPercent == pct ? "✓ \(label)" : label) { awake.setMinBatteryPercent(pct) }
                }
            }
        }
    }
}

struct AwakeErrorBanner: View {
    let hPad: CGFloat
    let topPad: CGFloat
    private let awake = AwakeController.shared
    @ViewState private var lastError = ""

    @inline(never)
    var body: AnyView {
        let current = awake.lastError
        let display = current ?? lastError
        return AnyView(StagedDisclosure(isExpanded: current != nil, freezeOnCollapse: true) {
            if !display.isEmpty {
                IssueBanner(message: display, actionTitle: L("关闭")) {
                    awake.clearError()
                }
                .padding(horizontal: hPad, top: topPad)
            }
        }
        .onChange(of: current, initial: true) { _, next in
            if let next, !next.isEmpty { lastError = next }
        })
    }
}

private struct AwakeStatusBanner: View {
    private let awake = AwakeController.shared
    @ViewState private var lastSummary = ""
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let active = awake.isActive
        let liveSummary = active ? awake.statusSummary() : ""
        let summary = active ? liveSummary : lastSummary
        return AnyView(erasedVStack(spacing: 0) {
            StagedDisclosure(isExpanded: active, freezeOnCollapse: true) {
                erasedHStack(spacing: 6) {
                    uiIcon("cup.and.saucer.fill", size: 10.5, weight: .semibold, color: .orange)
                    uiText(summary, size: 11, weight: .medium, style: .primary, monospacedDigit: true, lineLimit: 1, truncation: .tail)
                    Spacer(minLength: 4)
                    ActionButton(title: L("停止"), mini: true) {
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            awake.deactivate()
                        }
                    }
                }
                .padding(horizontal: 9, vertical: 5.5)
                .cardSurface(radius: 8, fill: Color.orange.opacity(0.11), stroke: Color.orange.opacity(0.32), lineWidth: 0.5)
                .padding(horizontal: 10, top: 7, bottom: 0)
                .contextMenu {
                    AwakeContextMenuContent(showStop: true)
                }
            }
            AwakeErrorBanner(hPad: 10, topPad: 7)
        }
        .onChange(of: liveSummary, initial: true) { _, next in
            if !next.isEmpty { lastSummary = next }
        })
    }
}
