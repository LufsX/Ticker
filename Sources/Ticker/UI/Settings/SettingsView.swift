import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum SettingsCategory: String, CaseIterable, Identifiable {
    static let aboutCardIndex = 5

    case menu
    case panel
    case general
    case sampling
    case ports
    case alerts

    var id: Self { self }

    var title: String {
        switch self {
        case .menu: return L("菜单栏")
        case .panel: return L("面板")
        case .general: return L("通用")
        case .sampling: return L("采样")
        case .ports: return L("活动")
        case .alerts: return L("告警")
        }
    }

    var order: Int {
        switch self {
        case .menu: return 0
        case .panel: return 1
        case .general: return 2
        case .sampling: return 3
        case .ports: return 4
        case .alerts: return 5
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .menu: return "menubar.rectangle"
        case .panel: return "rectangle.grid.1x2"
        case .sampling: return "timer"
        case .ports: return "waveform.path.ecg"
        case .alerts: return "bell.badge"
        }
    }
}


// MARK: - Main Settings View

struct SettingsDeckHost: View {
    let draft: SettingsDraft
    let previewSamples: PreviewSampleModel
    let onRecordingHotkey: (Bool) -> Void
    let onPreviewTheme: (String) -> Void
    let onClearHistoryCache: () async throws -> Void
    let onSaved: () -> Void
    var windowMode: Bool = false

    @inline(never)
    var body: AnyView {
        AnyView(ZStack {
            if draft.loaded || !draft.message.isEmpty {
                SettingsView(
                    draft: draft,
                    previewSamples: previewSamples,
                    onRecordingHotkey: onRecordingHotkey,
                    onPreviewTheme: onPreviewTheme,
                    onClearHistoryCache: onClearHistoryCache,
                    onSaved: onSaved,
                    windowMode: windowMode
                )
            } else {
                Color.clear
            }
        }
        .task(id: previewSamples.isSettingsVisible) {
            guard previewSamples.isSettingsVisible else { return }
            await draft.checkDiskOnOpen()
        })
    }
}

struct SettingsView: View {
    private struct Session: Hashable {
        let draft: ObjectIdentifier
        let samples: ObjectIdentifier
    }

    private struct SettleKey: Hashable {
        let category: SettingsCategory
        let visible: Bool
    }

    let draft: SettingsDraft
    let previewSamples: PreviewSampleModel
    let onRecordingHotkey: (Bool) -> Void
    let onPreviewTheme: (String) -> Void
    let onClearHistoryCache: () async throws -> Void
    let onSaved: () -> Void
    var windowMode: Bool = false

    @ViewState private var category: SettingsCategory
    @ViewState private var settledMask: UInt8
    @ViewState private var expandedMask: UInt8
    @ViewState private var confirmReload = false
    @Environment(\.accessibilityReduceMotion) var reduced

    private static func bit(for category: SettingsCategory) -> UInt8 {
        1 << UInt8(category.order)
    }

    init(
        draft: SettingsDraft,
        previewSamples: PreviewSampleModel,
        onRecordingHotkey: @escaping (Bool) -> Void,
        onPreviewTheme: @escaping (String) -> Void,
        onClearHistoryCache: @escaping () async throws -> Void,
        onSaved: @escaping () -> Void,
        windowMode: Bool = false
    ) {
        self.draft = draft
        self.previewSamples = previewSamples
        self.onRecordingHotkey = onRecordingHotkey
        self.onPreviewTheme = onPreviewTheme
        self.onClearHistoryCache = onClearHistoryCache
        self.onSaved = onSaved
        self.windowMode = windowMode
        let initialCategory = draft.pendingFocus?.category ?? .menu
        let requestedCard = draft.pendingFocus?.cardIndex
        let needsImmediateFull = requestedCard.map { $0 >= Self.initialCardCount(for: initialCategory) } ?? false
        let initialFull = needsImmediateFull || !Self.usesProgressiveMount(initialCategory)
        let mask = initialFull ? Self.bit(for: initialCategory) : 0
        _category = State(initialValue: initialCategory)
        _settledMask = State(initialValue: mask)
        _expandedMask = State(initialValue: mask)
    }

    private static func usesProgressiveMount(_ category: SettingsCategory) -> Bool {
        category == .menu || category == .panel
    }

    private static func initialCardCount(for category: SettingsCategory) -> Int {
        switch category {
        case .menu: return 2
        case .panel: return 3
        case .general: return 6
        case .sampling: return 4
        case .ports: return 4
        case .alerts: return 2
        }
    }

    private func selectCategory(_ next: SettingsCategory, immediateFull: Bool = false) {
        let mask = Self.bit(for: next)
        guard category != next || (immediateFull && (settledMask & mask) == 0) else { return }
        previewSamples.pauseLiveUpdates(for: 0.32)
        if immediateFull || !Self.usesProgressiveMount(next) {
            expandedMask |= mask
            settledMask |= mask
        }
        guard category != next else { return }
        category = next
    }

    private var categoryBinding: Binding<SettingsCategory> {
        Binding(
            get: { category },
            set: { next in
                if draft.pendingFocus != nil { draft.pendingFocus = nil }
                selectCategory(next)
            }
        )
    }

    @inline(never)
    var body: AnyView {
        return AnyView(Group {
            if windowMode {
                windowLayout
            } else {
                erasedVStack(spacing: 0) {
                    mainStage
                    SettingsDivider(opacity: 0.6)
                    SettingsFooterBar(
                        draft: draft,
                        confirmReload: $confirmReload,
                        isSettingsVisible: previewSamples.isSettingsVisible,
                        onSaved: onSaved
                    )
                }
            }
        }
        .alert(L("放弃未保存的更改并重新载入？"), isPresented: $confirmReload) {
            Button(L("取消"), role: .cancel) {}
            Button(L("放弃并重载"), role: .destructive) {
                withAnimation(PanelMotion.standard(reduced: reduced)) {
                    draft.load()
                    if let theme = draft.rawValue(forKey: "theme") as? String { onPreviewTheme(theme) }
                }
            }
        } message: {
            Text(L("当前编辑中的改动将被丢弃，并恢复为磁盘上的配置。"))
        }
        .onChange(of: draft.pendingFocus, initial: true) { _, request in
            guard let request else { return }
            if !draft.repair {
                let immediate = request.cardIndex.map { $0 >= Self.initialCardCount(for: request.category) } ?? false
                selectCategory(request.category, immediateFull: immediate)
            }
            if draft.repair || request.cardIndex == nil {
                draft.pendingFocus = nil
            }
        }
        .onChange(of: draft.repair, initial: true) { _, repair in
            if repair {
                if draft.pendingFocus != nil { draft.pendingFocus = nil }
                previewSamples.clearPreviews()
            }
        }
        .id(Session(draft: ObjectIdentifier(draft), samples: ObjectIdentifier(previewSamples))))
    }

    @inline(never)
    private var windowLayout: AnyView {
        erasedHStack(spacing: 0) {
            SettingsCategorySelector(style: .sidebar, category: categoryBinding)
                .erasedFrame(width: 184)
                .erasedFlexFrame(maxHeight: .infinity, alignment: .top)
            SettingsDivider(opacity: 0.38)
            erasedVStack(spacing: 0) {
                if draft.repair {
                    repairView.erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    settingsContentStage(constrainedWidth: 640, horizontalPadding: 24, verticalPadding: 14, verticalTransition: true)
                }
                SettingsDivider()
                SettingsFooterBar(
                    draft: draft,
                    confirmReload: $confirmReload,
                    isSettingsVisible: previewSamples.isSettingsVisible,
                    onSaved: onSaved,
                    horizontalPadding: 20
                )
            }
            .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var mainStage: AnyView {
        if draft.repair {
            return repairView.erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
        }
        return erasedVStack(spacing: 0) {
            SettingsCategorySelector(style: .bar, category: categoryBinding)
                .zIndex(2)
            SettingsDivider(opacity: 0.5)
                .zIndex(2)
            settingsContentStage(constrainedWidth: nil, horizontalPadding: 12, verticalPadding: 12, verticalTransition: false)
        }
    }

    @inline(never)
    private func settingsContentStage(
        constrainedWidth: CGFloat?,
        horizontalPadding: CGFloat,
        verticalPadding: CGFloat,
        verticalTransition: Bool
    ) -> AnyView {
        let activeCategory = category
        let activeBit = Self.bit(for: activeCategory)
        let isExpanded = (expandedMask & activeBit) != 0
        let isSettled = (settledMask & activeBit) != 0
        let cardCount = visibleCardCount(for: activeCategory, settled: isSettled)
        let language = L10n.resolved
        let request = draft.pendingFocus
        let scrollFocus = previewSamples.isSettingsVisible && isSettled && request?.category == activeCategory && request?.cardIndex != nil ? request : nil

        return AnyView(Color.clear.overlay {
            SettingsPaneDeck(
                activeCategory: activeCategory,
                isSettled: isExpanded,
                cardCount: cardCount,
                cardSpacing: verticalTransition ? 12 : 10,
                constrainedWidth: constrainedWidth,
                horizontalPadding: horizontalPadding,
                verticalPadding: verticalPadding,
                verticalTransition: verticalTransition,
                draft: draft,
                previewSamples: previewSamples,
                disabled: !draft.loaded,
                reduced: reduced,
                language: language,
                scrollFocus: scrollFocus,
                buildCard: { tab, index, expanded, paneReduced in
                    categoryCard(tab, index: index, expanded: expanded, reduced: paneReduced)
                }
            )
        }
        .background(
            SettingsPreviewCoordinator(
                category: activeCategory,
                draft: draft,
                previewSamples: previewSamples
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
        .task(id: SettleKey(category: activeCategory, visible: previewSamples.isSettingsVisible)) {
            let bit = Self.bit(for: activeCategory)
            guard previewSamples.isSettingsVisible, (settledMask & bit) == 0 else { return }
            // Wait until after the 280ms page or category slide finishes so expansion never hitches mid-transition.
            let delay = reduced ? PanelMotion.microDuration : (PanelMotion.stageDuration + 0.04)
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, previewSamples.isSettingsVisible, category == activeCategory else { return }
            if (expandedMask & bit) == 0 {
                expandedMask |= bit
                // Let the expanded card claim its full height before attaching below-the-fold LazyVStack cards
                // so offscreen cards (e.g. menuBar items editor) stay lazy until scrolled into view.
                if activeCategory == .menu {
                    try? await Task.sleep(for: .milliseconds(32))
                    guard !Task.isCancelled, previewSamples.isSettingsVisible, category == activeCategory else { return }
                }
            }
            if (settledMask & bit) == 0 {
                settledMask |= bit
            }
        })
    }

    private func visibleCardCount(for category: SettingsCategory, settled: Bool) -> Int {
        settled ? cardCount(for: category) : Self.initialCardCount(for: category)
    }

    private func cardCount(for category: SettingsCategory) -> Int {
        switch category {
        case .menu: return 5
        case .panel: return 4
        case .general: return 6
        case .sampling: return 4
        case .ports: return 4
        case .alerts: return 2
        }
    }

    @inline(never)
    private func categoryCard(_ category: SettingsCategory, index: Int, expanded: Bool, reduced: Bool) -> SurfaceCard {
        switch category {
        case .general: return generalCard(at: index, reduced: reduced)
        case .menu: return menuCard(at: index, expanded: expanded)
        case .panel: return panelCard(at: index, expanded: expanded, reduced: reduced)
        case .sampling: return samplingCard(at: index, reduced: reduced)
        case .ports: return portsCard(at: index)
        case .alerts: return alertsCard(at: index)
        }
    }

    // MARK: Repair & Footer

    private var repairView: AnyView {
        EmptyStateView(
            icon: "wrench.and.screwdriver",
            title: L("配置文件格式异常"),
            detail: draft.message.isEmpty ? L("配置文件无法解析。可一键恢复默认设置，原文件会自动保留为 .bak 备份。") : draft.message
        )
    }

    func sectionCard(
        title: String,
        icon: String,
        subtitle: String? = nil,
        @ErasedViewBuilder content: () -> AnyView
    ) -> SurfaceCard {
        makeSettingsSectionCard(title: title, icon: icon, subtitle: subtitle, bodyContent: content())
    }
}

// Keep the fixed bars readable over scrolling content without another material pass.
private struct SettingsBarBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let base = scheme == .dark ? Color(white: 0.15) : Color(white: 0.96)
        base.opacity(reduceTransparency ? 1 : 0.9)
    }
}

private struct SettingsFooterBar: View {
    let draft: SettingsDraft
    @Binding var confirmReload: Bool
    let isSettingsVisible: Bool
    let onSaved: () -> Void
    var horizontalPadding: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let errorText = [draft.runtimeIssue, draft.message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let statusKey = "\(draft.dirty):\(draft.savedBanner):\(draft.repair):\(errorText)"
        return erasedHStack(spacing: 8) {
            statusIndicator(errorText: errorText)
            Spacer(minLength: 6)
            ActionButton(title: L("还原")) {
                guard isSettingsVisible else { return }
                if draft.dirty {
                    confirmReload = true
                } else {
                    draft.load()
                }
            }
            .erasedDisabled(!isSettingsVisible || !draft.loaded)

            ActionButton(title: draft.repair ? L("恢复默认") : L("保存"), prominent: true) {
                guard isSettingsVisible else { return }
                withAnimation(PanelMotion.standard(reduced: reduced)) {
                    if draft.save() { onSaved() }
                }
            }
            .keyboardShortcut("s")
            .erasedDisabled(!isSettingsVisible || (!draft.dirty && !draft.repair))
        }
        .padding(horizontal: horizontalPadding, vertical: 9)
        .background(SettingsBarBackground())
        .environment(\.panelGlassEnabled, false)
        .erasedMotion(.micro, reduced: reduced, value: statusKey)
    }

    @inline(never)
    private func statusIndicator(errorText: String) -> AnyView {
        let state: (icon: String?, text: String, color: Color)? = {
            if !errorText.isEmpty { return ("exclamationmark.triangle.fill", errorText, .orange) }
            if draft.dirty { return (nil, L("未保存（⌘S）"), .secondary) }
            if draft.savedBanner { return ("checkmark.circle.fill", L("已保存"), .green) }
            return nil
        }()
        guard let state else { return AnyView(EmptyView()) }
        return erasedHStack(spacing: 5) {
            if let icon = state.icon {
                uiIcon(icon, size: 11, color: state.color)
            } else {
                uiDot(.orange, size: 6)
            }
            Text(state.text)
                .font(.caption)
                .foregroundStyle(!errorText.isEmpty ? .primary : state.color)
                .lineLimit(2)
        }
        .erasedTransition(.badge, reduced: reduced)
    }
}

@inline(never)
private func makeSettingsSectionCard(title: String, icon: String, subtitle: String?, bodyContent: AnyView) -> SurfaceCard {
    SurfaceCard(padding: 11, cornerRadius: 10) {
        erasedVStack(alignment: .leading, spacing: 9) {
            erasedHStack(alignment: .center, spacing: 7) {
                SectionIconBadge(icon: icon, tint: .accentColor)
                erasedVStack(alignment: .leading, spacing: 1.5) {
                    uiText(title, size: 12.5, weight: .semibold)
                    if let subtitle, !subtitle.isEmpty {
                        uiText(subtitle, size: 10.5, style: .secondary, lineLimit: 2, truncation: .middle)
                    }
                }
            }
            .id(title)
            .erasedTransition()
            bodyContent
        }
    }
}

private struct SettingsCategorySelector: View {
    enum Style { case sidebar, bar }

    let style: Style
    @Binding var category: SettingsCategory
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let items = SettingsCategory.allCases
        let selectedIndex = items.firstIndex(of: category) ?? 0
        let spacing: CGFloat = 3
        if style == .sidebar {
            return AnyView(erasedVStack(alignment: .leading, spacing: 0) {
                erasedVStack(alignment: .leading, spacing: spacing) {
                    ForEach(items) { itemButton(for: $0) }
                }
                .background(alignment: .topLeading) {
                    selectionSurface(radius: 7.5)
                        .erasedFrame(height: SettingsCategoryLabel.sidebarHeight)
                        .offset(y: CGFloat(selectedIndex) * (SettingsCategoryLabel.sidebarHeight + spacing))
                        .erasedAnimation(reduced ? nil : PanelMotion.tactile(reduced: reduced), value: selectedIndex)
                }
                Spacer(minLength: 0)
            }
            .padding(horizontal: 10, vertical: 12))
        }
        return AnyView(erasedZStack(alignment: .leading) {
            SlidingTrackHighlight(
                count: items.count,
                selectedIndex: selectedIndex,
                spacing: spacing,
                surface: selectionSurface(stroke: accentInk(0.35), lineWidth: 0.75)
            )

            erasedHStack(spacing: spacing) {
                ForEach(items) { itemButton(for: $0) }
            }
        }
        .erasedFixedSize(horizontal: false, vertical: true)
        .padding(horizontal: 10, vertical: 7))
    }

    @inline(never)
    private func itemButton(for item: SettingsCategory) -> AnyView {
        let selected = category == item
        return AnyView(erasedPlainButton {
            category = item
        } label: {
            SettingsCategoryLabel(item: item, selected: selected, isSidebar: style == .sidebar, language: L10n.resolved)
                .equatable()
        }
        .accessibilityAddTraits(selected ? .isSelected : []))
    }
}

private struct SettingsCategoryLabel: View, Equatable {
    static let sidebarHeight: CGFloat = 31
    let item: SettingsCategory
    let selected: Bool
    let isSidebar: Bool
    let language: AppLanguage.Resolved
    @ViewState private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.selected == rhs.selected && lhs.isSidebar == rhs.isSidebar
            && lhs.language == rhs.language
    }

    @inline(never)
    var body: AnyView {
        let isHovered = hovered && !selected
        return AnyView(itemLabel(isHovered: isHovered)
            .erasedAnimation(nil, value: selected)
            .erasedPadding(.horizontal, isSidebar ? 10 : 4)
            .erasedFrame(height: isSidebar ? Self.sidebarHeight : 25)
            .background { itemHoverBackground(isHovered: isHovered) }
            .erasedAnimation(selected ? nil : PanelMotion.quick(reduced: reduced), value: isHovered)
            .erasedContentRect()
            .erasedOnHover { hovered = $0 })
    }

    @inline(never)
    private func itemLabel(isHovered: Bool) -> AnyView {
        if isSidebar {
            let titleColor: Color = selected ? .primary : (isHovered ? primaryInk(0.9) : .secondary)
            return erasedHStack(spacing: 9) {
                uiIcon(item.icon, size: 12.5, weight: selected ? .semibold : .regular, color: selected ? .accentColor : (isHovered ? .primary : .secondary))
                    .erasedFrame(width: 18, alignment: .center)
                uiText(item.title, size: 12.5, weight: selected ? .semibold : .medium, color: titleColor, lineLimit: 1)
                Spacer(minLength: 0)
            }
        }
        let fg: Color = selected ? .accentColor : (isHovered ? .primary : .secondary)
        return erasedHStack(spacing: 3.5) {
            uiIcon(item.icon, size: 10, weight: selected ? .semibold : .regular, color: fg)
            uiText(item.title, size: 11, weight: selected ? .semibold : .medium, color: fg, lineLimit: 1, minScale: 0.85)
        }
        .erasedFlexFrame(minWidth: 0, maxWidth: .infinity)
    }

    private func itemHoverBackground(isHovered: Bool) -> AnyView {
        guard isHovered else { return AnyView(EmptyView()) }
        if isSidebar {
            return AnyView(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(primaryInk(0.05)))
        }
        return AnyView(Capsule(style: .continuous).fill(primaryInk(0.055)))
    }
}

/// The previous language's hierarchy can disappear after its replacement appears.
/// Only the current coordinator may stop playback and release the shared previews.
private struct SettingsPreviewCoordinator: View {
    private enum Preview: Equatable {
        case menu, tiles(TilePreviewDemand), general, inactive

        var tileDemand: TilePreviewDemand? {
            if case .tiles(let demand) = self { return demand }
            return nil
        }
    }
    let category: SettingsCategory
    let draft: SettingsDraft
    let previewSamples: PreviewSampleModel

    @ViewState private var owner = UUID()
    @ViewState private var extrasWork: DispatchWorkItem?

    private var preview: Preview {
        guard previewSamples.isSettingsVisible, draft.loaded else { return .inactive }
        if category == .menu { return .menu }
        if category == .general { return .general }
        if category == .panel, PanelOverviewLayout(configValue: draft.string(forKey: "panel.layout")) == .tiles {
            return .tiles(TilePreviewDemand(draft.panelTiles))
        }
        return .inactive
    }

    var body: some View {
        Color.clear
            .onChange(of: preview, initial: true) { _, next in
                let newOwner = previewSamples.settingsOwner != owner
                previewSamples.settingsOwner = owner
                previewSamples.isGeneralTabActive = next == .general
                previewSamples.setMenuTabActive(next == .menu)
                syncTiles(next.tileDemand, force: newOwner)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                guard let demand = preview.tileDemand else { return }
                let auth = OverviewExtras.bluetoothAuthState
                if previewSamples.bluetoothAuthState != auth { previewSamples.bluetoothAuthState = auth }
                syncTiles(demand, force: true)
            }
            .onDisappear {
                extrasWork?.cancel()
                guard previewSamples.settingsOwner == owner else { return }
                previewSamples.clearPreviews()
                MenuBarRunner.trimCache(clearThumbnails: true, relieveMemory: true)
            }
    }

    private func syncTiles(_ demand: TilePreviewDemand?, force: Bool = false) {
        let previous = previewSamples.tileDemand?.extras
        previewSamples.setTileDemand(demand)
        guard force || previous != demand?.extras else { return }
        extrasWork?.cancel()
        extrasWork = nil
        guard let extras = demand?.extras, extras != .init() else { return }
        if !force, let cached = previewSamples.lastExtras, cached.demand == extras,
           ProcessInfo.processInfo.systemUptime - cached.time < 15 { return }
        let work = DispatchWorkItem { [weak previewSamples, owner] in
            let net = extras.network ? NetworkProvider.activeInterfaceInfo() : nil
            let vols = extras.volumes ? OverviewExtras.mountedSecondaryVolumes() : []
            let auth = OverviewExtras.bluetoothAuthState
            var bt = extras.bluetooth ? OverviewExtras.scanBluetoothBatteries() : []
            bt.sort { ($0.minPercent, $0.name) < ($1.minPercent, $1.name) }
            DispatchQueue.main.async {
                MenuTrackingMonitor.shared.performAfterTracking(key: "settings.tiles") {
                    guard let previewSamples, previewSamples.settingsOwner == owner, previewSamples.tileDemand?.extras == extras else { return }
                    previewSamples.lastExtras = (extras, ProcessInfo.processInfo.systemUptime)
                    if previewSamples.bluetoothAuthState != auth { previewSamples.bluetoothAuthState = auth }
                    if previewSamples.tileNetwork != net { previewSamples.tileNetwork = net }
                    if previewSamples.tileVolumes != vols { previewSamples.tileVolumes = vols }
                    if previewSamples.tileBluetooth != bt { previewSamples.tileBluetooth = bt }
                }
            }
        }
        extrasWork = work
        overviewExtrasQueue.asyncAfter(deadline: .now() + PanelMotion.stageDuration, execute: work)
    }
}

private struct SettingsPaneKey: Hashable {
    let tab: SettingsCategory
    let isSettled: Bool
    let cardCount: Int
    let cardSpacing: CGFloat
    let constrainedWidth: CGFloat?
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let disabled: Bool
    let language: AppLanguage.Resolved
    let scrollFocus: SettingsDraft.FocusRequest?
}

/// Hosts only the active Settings category while preserving per-category scroll offsets.
private struct SettingsPaneDeck: NSViewRepresentable {
    let activeCategory: SettingsCategory
    let isSettled: Bool
    let cardCount: Int
    let cardSpacing: CGFloat
    let constrainedWidth: CGFloat?
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let verticalTransition: Bool
    let draft: SettingsDraft
    let previewSamples: PreviewSampleModel
    let disabled: Bool
    let reduced: Bool
    let language: AppLanguage.Resolved
    let scrollFocus: SettingsDraft.FocusRequest?
    let buildCard: (SettingsCategory, Int, Bool, Bool) -> SurfaceCard

    private func makeKey() -> SettingsPaneKey {
        SettingsPaneKey(
            tab: activeCategory,
            isSettled: isSettled,
            cardCount: cardCount,
            cardSpacing: cardSpacing,
            constrainedWidth: constrainedWidth,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            disabled: disabled,
            language: language,
            scrollFocus: scrollFocus
        )
    }

    private func makeRootView(coordinator: Coordinator) -> AnyView {
        let tab = activeCategory
        let settled = isSettled
        let builder = buildCard
        return AnyView(SettingsCategoryPane(
            tab: tab,
            cardCount: cardCount,
            cardSpacing: cardSpacing,
            constrainedWidth: constrainedWidth,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            draft: draft,
            previewSamples: previewSamples,
            disabled: disabled,
            language: language,
            scrollFocus: scrollFocus,
            savedOffset: { [weak coordinator] in coordinator?.scrollOffsets[tab] ?? 0 },
            onOffsetChanged: { [weak coordinator] y in coordinator?.scrollOffsets[tab] = y },
            buildCard: { index, paneReduced in
                builder(tab, index, settled, paneReduced)
            }
        ))
    }

    final class Coordinator {
        var lastCategory: SettingsCategory?
        var scrollOffsets: [SettingsCategory: CGFloat] = [:]
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> LayerSlotDeckView {
        LayerSlotDeckView()
    }

    // The overlay already has the viewport size. AppKit's default fitting pass
    // would otherwise solve constraints for every cached hosting view.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LayerSlotDeckView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func updateNSView(_ view: LayerSlotDeckView, context: Context) {
        let coord = context.coordinator
        let prev = coord.lastCategory
        coord.lastCategory = activeCategory
        let dir = prev.map { activeCategory.order >= $0.order ? 1 : -1 } ?? 1
        let slide: CGFloat = reduced ? 0 : (verticalTransition ? 6 : 12)
        let duration = reduced ? PanelMotion.microDuration : PanelMotion.stageDuration
        view.apply(
            id: activeCategory,
            key: makeKey(),
            direction: dir,
            vertical: verticalTransition,
            slideDistance: slide,
            duration: duration,
            keepWarm: { _ in false },
            makeContent: { makeRootView(coordinator: coord) }
        )
    }

    static func dismantleNSView(_ view: LayerSlotDeckView, coordinator: Coordinator) {
        view.teardownAll()
    }
}

private struct MenuBarPreviewOverlay: View, Equatable {
    let draft: SettingsDraft
    let previewSamples: PreviewSampleModel
    let constrainedWidth: CGFloat?
    let horizontalPadding: CGFloat
    let colorScheme: ColorScheme
    let language: AppLanguage.Resolved

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.draft === rhs.draft
            && lhs.previewSamples === rhs.previewSamples
            && lhs.constrainedWidth == rhs.constrainedWidth
            && lhs.horizontalPadding == rhs.horizontalPadding
            && lhs.colorScheme == rhs.colorScheme
            && lhs.language == rhs.language
    }

    @inline(never)
    var body: AnyView {
        AnyView(VStack(spacing: 0) {
            MenuBarPreviewCard(
                draft: draft,
                samples: previewSamples,
                language: language
            )
            .equatable()
            .frame(maxWidth: constrainedWidth ?? .infinity)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .center)
            SettingsDivider()
        }
        .background(SettingsBarBackground())
        .environment(\.panelGlassEnabled, false)
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.height
        } action: { next in
            if next > 20, abs(next - previewSamples.headerHeight) > 0.5 {
                previewSamples.headerHeight = next
            }
        })
    }
}

private struct MenuPreviewTopSpacer: View {
    let samples: PreviewSampleModel

    var body: AnyView {
        AnyView(Color.clear.frame(height: max(0, samples.headerHeight - 10)))
    }
}

/// Root SwiftUI view hosted inside each SettingsCategory's dedicated NSHostingView.
private struct SettingsCategoryPane: View {
    let tab: SettingsCategory
    let cardCount: Int
    let cardSpacing: CGFloat
    let constrainedWidth: CGFloat?
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let draft: SettingsDraft
    let previewSamples: PreviewSampleModel
    let disabled: Bool
    let language: AppLanguage.Resolved
    let scrollFocus: SettingsDraft.FocusRequest?
    let savedOffset: () -> CGFloat
    let onOffsetChanged: (CGFloat) -> Void
    let buildCard: (Int, Bool) -> SurfaceCard

    @ViewState private var scrollTracker = ScrollRowHoverTracker()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var colorScheme

    private func cards(_ range: Range<Int>, reduced: Bool) -> AnyView {
        AnyView(ForEach(range, id: \.self) { index in
            buildCard(index, reduced)
                .fixedSize(horizontal: false, vertical: true)
                .geometryGroup()
                .id(index)
        })
    }

    @inline(never)
    var body: AnyView {
        let paneReduced = reduced
        let scrollContent = ScrollViewReader { proxy in
            ScrollView {
                Group {
                    if tab == .menu {
                        VStack(alignment: .leading, spacing: cardSpacing) {
                            MenuPreviewTopSpacer(samples: previewSamples)
                            // The runner owns playback and library state even when scrolled offscreen.
                            cards(0..<2, reduced: paneReduced)
                            if cardCount > 2 {
                                LazyVStack(alignment: .leading, spacing: cardSpacing) {
                                    cards(2..<cardCount, reduced: paneReduced)
                                }
                            }
                        }
                    } else if tab == .panel || tab == .general {
                        LazyVStack(alignment: .leading, spacing: cardSpacing) {
                            cards(0..<cardCount, reduced: paneReduced)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: cardSpacing) {
                            cards(0..<cardCount, reduced: paneReduced)
                        }
                    }
                }
                .frame(maxWidth: constrainedWidth ?? .infinity, alignment: .leading)
                .padding(horizontal: horizontalPadding, vertical: verticalPadding)
                .frame(maxWidth: .infinity, alignment: .center)
                .trackScrollActivity(scrollTracker, savedOffset: savedOffset, onOffsetChanged: onOffsetChanged)
            }
            .task(id: scrollFocus) {
                guard let request = scrollFocus,
                      let cardIndex = request.cardIndex else { return }
                let minDelay: TimeInterval = paneReduced ? 0.03 : 0.07
                let delay = max(minDelay, previewSamples.remainingPauseDuration)
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, previewSamples.isSettingsVisible, draft.pendingFocus == request else { return }
                withAnimation(PanelMotion.standard(reduced: paneReduced)) {
                    proxy.scrollTo(cardIndex, anchor: tab == .menu ? .bottom : .top)
                }
                draft.pendingFocus = nil
            }
        }

        return AnyView(Color.clear.overlay {
            Group {
                if tab == .menu {
                    ZStack(alignment: .top) {
                        Color.clear.overlay { scrollContent }
                        MenuBarPreviewOverlay(
                            draft: draft,
                            previewSamples: previewSamples,
                            constrainedWidth: constrainedWidth,
                            horizontalPadding: horizontalPadding,
                            colorScheme: colorScheme,
                            language: language
                        )
                        .equatable()
                    }
                } else {
                    scrollContent
                }
            }
            .disabled(disabled)
        })
    }
}
