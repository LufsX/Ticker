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
    @ObservationIgnored var mergedTileFrame: (PanelSnapshot, [String])?
    var tileFrame: (values: [String: Double], trends: [String: [MetricPoint]]) = ([:], [:]) {
        didSet { mergedTileFrame = nil }
    }
    var previewAllAnimations = false {
        didSet {
            if previewAllAnimations != oldValue { MenuBarRunner.setPreviewAllActive(previewAllAnimations) }
        }
    }
    // Reuse the last measurement when the settings view is recreated.
    var headerHeight: CGFloat = 104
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
    var isGeneralTabActive = false
    var tileNetwork: ActiveNetworkInfo? = nil
    var tileVolumes: [MountedVolumeInfo] = []
    var tileBluetooth: [BluetoothDeviceBattery] = []
    @ObservationIgnored var tileExtrasFetchedAt = -TimeInterval.infinity
    let tileProcesses = OverviewProcesses()
    let tilePorts = OverviewPorts()
    var isMenuTabActive: Bool { menuTabActiveSubject.value }
    @ObservationIgnored private(set) var isTilesPreviewActive = false
    @ObservationIgnored private var pauseUpdatesUntil: TimeInterval = 0
    @ObservationIgnored var setRunnerPreview: ((RunnerPreviewPlayback?, ObjectIdentifier, Bool, @escaping (Int) -> Void) -> Void)?
    @ObservationIgnored var onTilesPreviewActive: ((Bool) -> Void)?

    func setMenuTabActive(_ active: Bool) {
        if !active {
            clearSlotFocus()
            if previewAllAnimations { previewAllAnimations = false }
        }
        if isMenuTabActive != active { menuTabActiveSubject.send(active) }
    }

    func setTilesPreviewActive(_ active: Bool) {
        guard isTilesPreviewActive != active else { return }
        isTilesPreviewActive = active
        if active, tileFrame.values.isEmpty, !frame.values.isEmpty { tileFrame = frame }
        onTilesPreviewActive?(active)
    }

    func pauseLiveUpdates(for duration: TimeInterval = 0.30) {
        let deadline = ProcessInfo.processInfo.systemUptime + duration
        if deadline > pauseUpdatesUntil { pauseUpdatesUntil = deadline }
    }

    func deliverLiveFrame(values: [String: Double], trends: [String: [MetricPoint]], force: Bool) {
        if !force && ProcessInfo.processInfo.systemUptime < pauseUpdatesUntil { return }
        if isTilesPreviewActive {
            tileFrame = (values, trends)
        }
        if isMenuTabActive || (force && !isTilesPreviewActive) {
            frame = (values, trends)
        }
    }

    func clearPreviews() {
        settingsOwner = nil
        if isGeneralTabActive { isGeneralTabActive = false }
        setMenuTabActive(false)
        setTilesPreviewActive(false)
        if !slotWidths.isEmpty { slotWidths = [:] }
        pauseUpdatesUntil = 0
        tileExtrasFetchedAt = -.infinity
        if !frame.values.isEmpty || !frame.trends.isEmpty { frame = ([:], [:]) }
        if !tileFrame.values.isEmpty || !tileFrame.trends.isEmpty { tileFrame = ([:], [:]) }
        tileNetwork = nil
        tileVolumes = []
        tileBluetooth = []
        tileProcesses.clear()
        tilePorts.clear()
    }
}

@MainActor
final class PanelShellModel: ObservableObject {
    @Published var page: PanelPage = .metrics
    @Published var activitySubPage: ActivitySubPage = .ports
    @Published var direction: Int = 1
    @Published var keyboardTriggered = false
    @Published var historyOriginMetric: String?
    @Published var width: CGFloat = Config.Panel().width
    @Published var height: CGFloat = Config.Panel().height
    @Published var cards: [String] = Config.Panel().cards
    @Published var hiddenMetrics: Set<String> = []
    @Published var layout: PanelOverviewLayout = .list
    @Published var tiles: [Config.Panel.Tile] = Config.Panel.Tile.defaults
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
    let onChangeOverviewLayout: (PanelOverviewLayout) -> Void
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

    var body: some View {
        let isLight = shell.colorScheme == .light
        erasedVStack(spacing: 0) {
            PanelHeaderBar(
                page: shell.page,
                keyboardTriggered: shell.keyboardTriggered,
                settingsDirty: settings.dirty,
                onSelectPage: onSelectPage
            )
            uiDivider(0.6)
            issueBannerDisclosure(issue: shell.issue, hidden: shell.page == .settings, hPad: 10, topPad: 8) {
                onSelectPage(.settings, false)
            }
            pageStage
                .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .erasedClipped()
        }
        .id(l10n.revision)
        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .erasedBackground(Color(nsColor: .windowBackgroundColor).opacity(isLight ? 0.42 : 0.22))
        .environment(\.colorScheme, shell.colorScheme)
        .preferredColorScheme(shell.colorScheme)
        .focusEffectDisabled()
    }

    @inline(never)
    private var pageStage: AnyView {
        let transition = PanelMotion.slide(direction: shell.direction, distance: 14, reduced: reduced)
        let page = shell.page
        return erasedZStack(alignment: .topLeading) {
            pageView(for: page)
                .id(page)
                .erasedTransition(transition)
                .erasedOnDisappear {
                    if shell.page != page { onReleasePage(page) }
                }
        }
        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .erasedAnimation(PanelMotion.stage(reduced: reduced, keyboard: shell.keyboardTriggered), value: shell.page)
    }

    private func pageView(for page: PanelPage) -> AnyView {
        switch page {
        case .metrics:
            return AnyView(MetricsPanel(
                model: metrics,
                cards: shell.cards,
                hiddenMetrics: shell.hiddenMetrics,
                layout: shell.layout,
                tiles: shell.tiles,
                matchedMetric: shell.historyOriginMetric,
                metricNamespace: tabNamespace,
                onInspectMetric: onOpenHistoryMetric,
                onInspectProcesses: onOpenProcesses,
                onInspectPort: onOpenPort,
                onChangeLayout: onChangeOverviewLayout,
                onMutateTiles: onChangeOverviewTiles,
                onOpenTilesSettings: { onOpenSettingsTab(.panel, 2) },
                onOpenUpdates: { onOpenSettingsTab(.general, SettingsCategory.aboutCardIndex) },
                onOpenSettings: { onSelectPage(.settings, false) }
            ))
        case .ports:
            return AnyView(PortsView(
                model: ports,
                processes: processes,
                subPage: shell.activitySubPage,
                onSelectSubPage: onSelectActivitySubPage,
                onReleaseSubPage: onReleaseActivitySubPage
            ))
        case .history:
            return AnyView(HistoryView(
                model: history,
                originMetric: shell.historyOriginMetric,
                metricNamespace: tabNamespace,
                onReturnToMetrics: shell.historyOriginMetric == nil ? nil : onReturnFromHistory
            ))
        case .settings:
            return AnyView(ZStack {
                if settings.loaded || !settings.message.isEmpty {
                    SettingsView(
                        draft: settings,
                        previewSamples: previewSamples,
                        onRecordingHotkey: onRecordingHotkey,
                        onPreviewTheme: onPreviewTheme,
                        onClearHistoryCache: onClearHistoryCache,
                        onSaved: onSaved
                    )
                } else {
                    Color.clear
                }
            }.task { await settings.checkDiskOnOpen() })
        }
    }
}

private struct PanelHeaderBar: View {
    let page: PanelPage
    let keyboardTriggered: Bool
    let settingsDirty: Bool
    let onSelectPage: (PanelPage, Bool) -> Void

    @State private var hoveredTab: PanelPage?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let pages = PanelPage.allCases
        let selectedIndex = pages.firstIndex(of: page) ?? 0
        return erasedZStack(alignment: .leading) {
            GeometryReader { geo in
                let spacing: CGFloat = 3
                let slotWidth = max(1, (geo.size.width - spacing * CGFloat(pages.count - 1)) / CGFloat(pages.count))
                SegmentSurface(radius: 7, selected: true)
                    .shadow(color: Color.black.opacity(0.09), radius: 2, y: 1)
                    .erasedFrame(width: slotWidth, height: geo.size.height)
                    .offset(x: CGFloat(selectedIndex) * (slotWidth + spacing))
                    .erasedAnimation(
                        reduced ? nil : PanelMotion.tactile(reduced: false, keyboard: keyboardTriggered),
                        value: selectedIndex
                    )
            }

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
