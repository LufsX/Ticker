import AppKit
import QuartzCore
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

struct SettingsView: View {
    private struct Session: Hashable {
        let draft: ObjectIdentifier
        let samples: ObjectIdentifier
    }

    let draft: SettingsDraft
    let previewSamples: PreviewSampleModel
    let onRecordingHotkey: (Bool) -> Void
    let onPreviewTheme: (String) -> Void
    let onClearHistoryCache: () async throws -> Void
    let onSaved: () -> Void
    var windowMode: Bool = false

    @State private var category: SettingsCategory
    @State private var settledCategories: Set<SettingsCategory>
    @State private var hasSwitchedCategory = false
    @State private var confirmReload = false
    @Environment(\.accessibilityReduceMotion) var reduced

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
        let needsImmediateFull = draft.pendingFocus?.cardIndex != nil
        _category = State(initialValue: initialCategory)
        _settledCategories = State(initialValue: needsImmediateFull || !Self.usesProgressiveMount(initialCategory) ? [initialCategory] : [])
    }

    private static func usesProgressiveMount(_ category: SettingsCategory) -> Bool {
        category == .menu || category == .panel
    }

    private func selectCategory(_ next: SettingsCategory, immediateFull: Bool = false) {
        guard category != next || (immediateFull && !settledCategories.contains(next)) else { return }
        previewSamples.pauseLiveUpdates(for: 0.32)
        if (immediateFull || !Self.usesProgressiveMount(next)) && !settledCategories.contains(next) {
            settledCategories.insert(next)
        }
        guard category != next else { return }
        hasSwitchedCategory = true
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
                selectCategory(request.category, immediateFull: request.cardIndex != nil)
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
        let isSettled = settledCategories.contains(activeCategory)
        let cardCount = visibleCardCount(for: activeCategory, settled: isSettled)
        let language = L10n.resolved
        let request = draft.pendingFocus
        let scrollFocus = isSettled && request?.category == activeCategory && request?.cardIndex != nil ? request : nil

        return AnyView(Color.clear.overlay {
            SettingsPaneDeck(
                activeCategory: activeCategory,
                isSettled: isSettled,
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
        .task(id: activeCategory) {
            guard !settledCategories.contains(activeCategory) else { return }
            let delay = hasSwitchedCategory ? (reduced ? PanelMotion.microDuration : PanelMotion.stageDuration) : 0.10
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, category == activeCategory, !settledCategories.contains(activeCategory) else { return }
            settledCategories.insert(activeCategory)
        })
    }

    private func visibleCardCount(for category: SettingsCategory, settled: Bool) -> Int {
        if !settled {
            switch category {
            case .menu: return 2
            case .panel: return 3
            default: break
            }
        }
        return cardCount(for: category)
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
        case .menu: return menuCard(at: index)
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

private struct SettingsFooterBar: View {
    let draft: SettingsDraft
    @Binding var confirmReload: Bool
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
                if draft.dirty {
                    confirmReload = true
                } else {
                    withAnimation(PanelMotion.standard(reduced: reduced)) { draft.load() }
                }
            }
            .erasedDisabled(!draft.loaded)

            ActionButton(title: draft.repair ? L("恢复默认") : L("保存"), prominent: true) {
                withAnimation(PanelMotion.standard(reduced: reduced)) {
                    if draft.save() { onSaved() }
                }
            }
            .keyboardShortcut("s")
            .erasedDisabled(!draft.dirty && !draft.repair)
        }
        .padding(horizontal: horizontalPadding, vertical: 9)
        .erasedBackground(Color(nsColor: .controlBackgroundColor).opacity(0.45))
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
                    RoundedCardSurface(radius: 7.5, fill: accentInk(0.14), stroke: accentInk(0.28), lineWidth: 0.6)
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
                surface: AnyView(CapsuleSurface(fill: accentInk(0.14), stroke: accentInk(0.35)))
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
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.selected == rhs.selected && lhs.isSidebar == rhs.isSidebar
            && lhs.language == rhs.language
    }

    var body: some View {
        let isHovered = hovered && !selected
        itemLabel(isHovered: isHovered)
            .animation(nil, value: selected)
            .erasedPadding(.horizontal, isSidebar ? 10 : 4)
            .erasedFrame(height: isSidebar ? Self.sidebarHeight : 25)
            .background { itemHoverBackground(isHovered: isHovered) }
            .erasedAnimation(selected ? nil : PanelMotion.quick(reduced: reduced), value: isHovered)
            .erasedContentRect()
            .erasedOnHover { hovered = $0 }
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

    @ViewBuilder
    private func itemHoverBackground(isHovered: Bool) -> some View {
        if isHovered {
            if isSidebar {
                RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(primaryInk(0.05))
            } else {
                Capsule(style: .continuous).fill(primaryInk(0.055))
            }
        }
    }
}

/// The previous language's hierarchy can disappear after its replacement appears.
/// Only the current coordinator may stop playback and release the shared previews.
private struct SettingsPreviewCoordinator: View {
    private enum Preview { case menu, tiles, general, inactive }
    let category: SettingsCategory
    let draft: SettingsDraft
    let previewSamples: PreviewSampleModel

    @State private var owner = UUID()
    @State private var extrasWork: DispatchWorkItem?

    private var preview: Preview {
        guard draft.loaded else { return .inactive }
        if category == .menu { return .menu }
        if category == .general { return .general }
        if category == .panel, PanelOverviewLayout(configValue: draft.string(forKey: "panel.layout")) == .tiles {
            return .tiles
        }
        return .inactive
    }

    var body: some View {
        Color.clear
            .onChange(of: preview, initial: true) { _, next in
                previewSamples.settingsOwner = owner
                previewSamples.isGeneralTabActive = next == .general
                previewSamples.setMenuTabActive(next == .menu)
                syncTiles(next == .tiles)
            }
            .onDisappear {
                extrasWork?.cancel()
                guard previewSamples.settingsOwner == owner else { return }
                previewSamples.clearPreviews()
                MenuBarRunner.trimCache(clearThumbnails: true, relieveMemory: true)
            }
    }

    private func syncTiles(_ active: Bool) {
        previewSamples.setTilesPreviewActive(active)
        extrasWork?.cancel()
        extrasWork = nil
        guard active, ProcessInfo.processInfo.systemUptime - previewSamples.tileExtrasFetchedAt >= 15 else { return }
        let work = DispatchWorkItem { [weak previewSamples, owner] in
            let net = NetworkProvider.activeInterfaceInfo()
            let vols = OverviewExtras.mountedSecondaryVolumes()
            var bt = OverviewExtras.scanBluetoothBatteries()
            bt.sort { ($0.minPercent, $0.name) < ($1.minPercent, $1.name) }
            DispatchQueue.main.async {
                guard let previewSamples, previewSamples.settingsOwner == owner, previewSamples.isTilesPreviewActive else { return }
                previewSamples.tileExtrasFetchedAt = ProcessInfo.processInfo.systemUptime
                if previewSamples.tileNetwork != net { previewSamples.tileNetwork = net }
                if previewSamples.tileVolumes != vols { previewSamples.tileVolumes = vols }
                if previewSamples.tileBluetooth != bt { previewSamples.tileBluetooth = bt }
            }
        }
        extrasWork = work
        overviewExtrasQueue.asyncAfter(deadline: .now() + PanelMotion.stageDuration, execute: work)
    }
}

private struct SettingsPaneKey: Equatable {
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

/// Keep each visited pane's scroll position and editor state across layer transitions.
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

    private func makeRootView() -> SettingsCategoryPane {
        let tab = activeCategory
        let settled = isSettled
        let builder = buildCard
        return SettingsCategoryPane(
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
            buildCard: { index, paneReduced in
                builder(tab, index, settled, paneReduced)
            }
        )
    }

    final class PaneSlotView: NSView {
        var isInteractive = true
        var lastKey: SettingsPaneKey?
        let hostingView: NSHostingView<SettingsCategoryPane>

        override var isFlipped: Bool { true }

        init(rootView: SettingsCategoryPane) {
            hostingView = NSHostingView(rootView: rootView)
            hostingView.sizingOptions = []
            hostingView.autoresizingMask = [.width, .height]
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = false
            addSubview(hostingView)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? {
            isInteractive ? super.hitTest(point) : nil
        }

        override func layout() {
            super.layout()
            if hostingView.frame != bounds {
                hostingView.frame = bounds
            }
        }

        func teardown() {
            layer?.removeAllAnimations()
            hostingView.removeFromSuperview()
            removeFromSuperview()
        }
    }

    final class DeckView: NSView {
        private var slots: [SettingsCategory: PaneSlotView] = [:]
        private var currentCategory: SettingsCategory?
        private var transitionToken = 0

        override var isFlipped: Bool { true }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = true
        }

        required init?(coder: NSCoder) { nil }

        override func accessibilityChildren() -> [Any]? {
            guard let current = currentCategory, let active = slots[current] else { return [] }
            return NSAccessibility.unignoredChildrenForOnlyChild(from: active)
        }

        override func layout() {
            super.layout()
            // Only resize visible slots; hidden tabs catch up lazily if revisited.
            for slot in slots.values where !slot.isHidden {
                if slot.frame != bounds {
                    slot.frame = bounds
                }
            }
        }

        func apply(_ deck: SettingsPaneDeck) {
            let tab = deck.activeCategory
            let key = deck.makeKey()
            let nextSlot: PaneSlotView
            if let existing = slots[tab] {
                nextSlot = existing
                if existing.lastKey != key {
                    existing.lastKey = key
                    existing.hostingView.rootView = deck.makeRootView()
                }
            } else {
                let created = PaneSlotView(rootView: deck.makeRootView())
                created.lastKey = key
                created.frame = bounds
                created.layer?.opacity = 0
                addSubview(created)
                slots[tab] = created
                nextSlot = created
            }

            if nextSlot.frame != bounds {
                nextSlot.frame = bounds
            }

            guard let prev = currentCategory else {
                currentCategory = tab
                nextSlot.isHidden = false
                nextSlot.isInteractive = true
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                nextSlot.layer?.zPosition = 1
                nextSlot.layer?.opacity = 1
                nextSlot.layer?.transform = CATransform3DIdentity
                CATransaction.commit()
                return
            }

            guard prev != tab else { return }

            let prevSlot = slots[prev]
            if let prevSlot, let fr = window?.firstResponder as? NSView, fr.isDescendant(of: prevSlot) {
                window?.makeFirstResponder(nil)
            }

            currentCategory = tab
            transitionToken &+= 1
            let token = transitionToken

            let wasVisible = !nextSlot.isHidden && nextSlot.layer?.animation(forKey: "settingsDeck.opacity") != nil
            nextSlot.isHidden = false
            nextSlot.isInteractive = true
            for (otherTab, slot) in slots where otherTab != tab {
                slot.isInteractive = false
            }

            guard window != nil else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                nextSlot.layer?.removeAllAnimations()
                nextSlot.layer?.zPosition = 1
                nextSlot.layer?.opacity = 1
                nextSlot.layer?.transform = CATransform3DIdentity
                for (otherTab, slot) in slots where otherTab != tab {
                    slot.layer?.removeAllAnimations()
                    slot.layer?.zPosition = 0
                    slot.layer?.opacity = 0
                    slot.layer?.transform = CATransform3DIdentity
                    slot.isHidden = true
                }
                CATransaction.commit()
                return
            }

            let slide: CGFloat = deck.reduced ? 0 : (deck.verticalTransition ? 6 : 12)
            let forward = tab.order >= prev.order
            let inTx: CGFloat = deck.verticalTransition ? 0 : (forward ? slide : -slide)
            let inTy: CGFloat = deck.verticalTransition ? slide : 0
            let outTx: CGFloat = deck.verticalTransition ? 0 : (forward ? -slide : slide)
            let outTy: CGFloat = deck.verticalTransition ? -slide : 0
            let duration = deck.reduced ? PanelMotion.microDuration : PanelMotion.stageDuration

            let inStartTransform = CATransform3DMakeTranslation(inTx, inTy, 0)
            let outEndTransform = CATransform3DMakeTranslation(outTx, outTy, 0)

            let nextPres = wasVisible ? nextSlot.layer?.presentation() : nil
            let nextFromOpacity: Float = nextPres?.opacity ?? 0
            let nextFromTransform = nextPres?.transform ?? inStartTransform

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.transitionToken == token else { return }
                    for (otherTab, slot) in self.slots where otherTab != self.currentCategory {
                        slot.layer?.removeAllAnimations()
                        slot.layer?.zPosition = 0
                        slot.layer?.opacity = 0
                        slot.layer?.transform = CATransform3DIdentity
                        slot.isHidden = true
                    }
                }
            }

            if let layer = nextSlot.layer {
                layer.removeAllAnimations()
                layer.zPosition = 1
                layer.opacity = 1
                layer.transform = CATransform3DIdentity
                Self.addAnimation(to: layer, keyPath: "opacity", from: nextFromOpacity, to: Float(1), duration: duration)
                if slide > 0 || !CATransform3DEqualToTransform(nextFromTransform, CATransform3DIdentity) {
                    Self.addAnimation(to: layer, keyPath: "transform", from: nextFromTransform, to: CATransform3DIdentity, duration: duration)
                }
            }

            if let prevSlot, !prevSlot.isHidden, let layer = prevSlot.layer {
                let prevPres = layer.presentation()
                let prevFromOpacity = prevPres?.opacity ?? layer.opacity
                let prevFromTransform = prevPres?.transform ?? layer.transform
                layer.removeAllAnimations()
                layer.zPosition = 0
                layer.opacity = 0
                layer.transform = outEndTransform
                Self.addAnimation(to: layer, keyPath: "opacity", from: prevFromOpacity, to: Float(0), duration: duration)
                if slide > 0 || !CATransform3DEqualToTransform(prevFromTransform, outEndTransform) {
                    Self.addAnimation(to: layer, keyPath: "transform", from: prevFromTransform, to: outEndTransform, duration: duration)
                }
            }

            for (otherTab, slot) in slots where otherTab != tab && otherTab != prev && !slot.isHidden {
                slot.layer?.removeAllAnimations()
                slot.layer?.zPosition = 0
                slot.layer?.opacity = 0
                slot.layer?.transform = CATransform3DIdentity
                slot.isHidden = true
            }

            CATransaction.commit()
        }

        private static func addAnimation(to layer: CALayer, keyPath: String, from: Any, to: Any, duration: CFTimeInterval) {
            let anim = CABasicAnimation(keyPath: keyPath)
            anim.fromValue = from
            anim.toValue = to
            anim.duration = duration
            anim.timingFunction = PanelMotion.caTimingFunction
            anim.fillMode = .backwards
            layer.add(anim, forKey: "settingsDeck.\(keyPath)")
        }

        func teardownAll() {
            transitionToken &+= 1
            for slot in slots.values {
                slot.teardown()
            }
            slots.removeAll()
            currentCategory = nil
        }
    }

    func makeNSView(context: Context) -> DeckView {
        DeckView()
    }

    // The overlay already has the viewport size. AppKit's default fitting pass
    // would otherwise solve constraints for every cached hosting view.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DeckView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func updateNSView(_ view: DeckView, context: Context) {
        view.apply(self)
    }

    static func dismantleNSView(_ view: DeckView, coordinator: ()) {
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

    var body: some View {
        VStack(spacing: 0) {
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
        .background(
            Color(nsColor: .windowBackgroundColor)
                .opacity(colorScheme == .light ? 0.88 : 0.78)
        )
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.height
        } action: { next in
            if next > 20, abs(next - previewSamples.headerHeight) > 0.5 {
                previewSamples.headerHeight = next
            }
        }
    }
}

private struct MenuPreviewTopSpacer: View {
    let samples: PreviewSampleModel

    var body: some View {
        Color.clear.frame(height: max(0, samples.headerHeight - 10))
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
    let buildCard: (Int, Bool) -> SurfaceCard

    @State private var scrollTracker = ScrollRowHoverTracker()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var colorScheme

    private func cards(_ range: Range<Int>, reduced: Bool) -> some View {
        ForEach(range, id: \.self) { index in
            buildCard(index, reduced)
                .fixedSize(horizontal: false, vertical: true)
                .geometryGroup()
                .id(index)
        }
    }

    @inline(never)
    var body: some View {
        let paneReduced = reduced
        let scrollContent = ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: cardSpacing) {
                    if tab == .menu {
                        MenuPreviewTopSpacer(samples: previewSamples)
                        // The runner owns playback and library state even when scrolled offscreen.
                        cards(0..<2, reduced: paneReduced)
                        if cardCount > 2 {
                            LazyVStack(alignment: .leading, spacing: cardSpacing) {
                                cards(2..<cardCount, reduced: paneReduced)
                            }
                        }
                    } else {
                        cards(0..<cardCount, reduced: paneReduced)
                    }
                }
                .frame(maxWidth: constrainedWidth ?? .infinity, alignment: .leading)
                .padding(horizontal: horizontalPadding, vertical: verticalPadding)
                .frame(maxWidth: .infinity, alignment: .center)
                .trackScrollActivity(scrollTracker)
            }
            .task(id: scrollFocus) {
                guard let request = scrollFocus,
                      let cardIndex = request.cardIndex else { return }
                try? await Task.sleep(for: .milliseconds(paneReduced ? 30 : 70))
                guard !Task.isCancelled, draft.pendingFocus == request else { return }
                withAnimation(PanelMotion.standard(reduced: paneReduced)) {
                    proxy.scrollTo(cardIndex, anchor: tab == .menu ? .bottom : .top)
                }
                draft.pendingFocus = nil
            }
        }

        Color.clear.overlay {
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
        }
    }
}
