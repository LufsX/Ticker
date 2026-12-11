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

struct SettingsView: View {
    let draft: SettingsDraft
    let previewSamples: PreviewSampleModel
    let onRecordingHotkey: (Bool) -> Void
    let onPreviewTheme: (String) -> Void
    let onClearHistoryCache: () async throws -> Void
    let onSaved: () -> Void
    var windowMode: Bool = false

    @State private var category: SettingsCategory
    @State private var categoryDirection: Int = 1
    @State private var mountPreview: Bool
    @State private var confirmReload = false
    @State var confirmImport = false
    @State private var scrollTracker = ScrollRowHoverTracker()
    @Environment(\.accessibilityReduceMotion) var reduced
    @Environment(\.colorScheme) private var colorScheme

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
        _category = State(initialValue: initialCategory)
        _mountPreview = State(initialValue: initialCategory == .menu)
    }

    func stringBinding(_ key: String, default fallback: String = "") -> Binding<String> {
        draft.stringBinding(key, default: fallback)
    }

    func boolBinding(_ key: String) -> Binding<Bool> {
        draft.boolBinding(key)
    }

    func doubleBinding(_ key: String, default fallback: Double) -> Binding<Double> {
        draft.doubleBinding(key, default: fallback)
    }

    func intBinding(_ key: String, default fallback: Int) -> Binding<Int> {
        draft.intBinding(key, default: fallback)
    }

    func anyBinding(_ key: String, fallback: Any) -> Binding<Any> {
        draft.anyBinding(key, fallback: fallback)
    }

    @inline(never)
    var body: AnyView {
        return AnyView(Group {
            if windowMode {
                windowLayout
            } else {
                erasedVStack(spacing: 0) {
                    mainStage
                    Divider().opacity(0.6)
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
        .onChange(of: draft.pendingFocus) { _, request in
            guard let request else { return }
            if draft.repair {
                draft.pendingFocus = nil
                return
            }
            if category != request.category {
                let all = SettingsCategory.allCases
                let oldIdx = all.firstIndex(of: category) ?? 0
                let newIdx = all.firstIndex(of: request.category) ?? 0
                categoryDirection = newIdx >= oldIdx ? 1 : -1
                withAnimation(PanelMotion.tactile(reduced: reduced)) {
                    category = request.category
                }
            }
            if request.cardIndex == nil {
                draft.pendingFocus = nil
            }
        })
    }

    @inline(never)
    private var windowLayout: AnyView {
        AnyView(erasedHStack(spacing: 0) {
            SettingsWindowSidebar(category: $category, categoryDirection: $categoryDirection)
                .frame(width: 184)
                .frame(maxHeight: .infinity, alignment: .top)
            Divider().opacity(0.38)
            erasedVStack(spacing: 0) {
                if draft.repair {
                    repairView.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    settingsContentStage(constrainedWidth: 640, horizontalPadding: 24, verticalPadding: 14, verticalTransition: true)
                }
                Divider().opacity(0.45)
                SettingsFooterBar(
                    draft: draft,
                    confirmReload: $confirmReload,
                    onSaved: onSaved,
                    horizontalPadding: 20
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        })
    }

    private var mainStage: AnyView {
        if draft.repair {
            return AnyView(repairView.frame(maxWidth: .infinity, maxHeight: .infinity))
        }
        return AnyView(erasedVStack(spacing: 0) {
            SettingsCategoryBar(category: $category, categoryDirection: $categoryDirection)
                .zIndex(2)
            Divider().opacity(0.5)
                .zIndex(2)
            settingsContentStage(constrainedWidth: nil, horizontalPadding: 12, verticalPadding: 12, verticalTransition: false)
        })
    }

    @inline(never)
    private func settingsContentStage(
        constrainedWidth: CGFloat?,
        horizontalPadding: CGFloat,
        verticalPadding: CGFloat,
        verticalTransition: Bool
    ) -> AnyView {
        let transition: AnyTransition = verticalTransition
            ? PanelMotion.card(reduced: reduced)
            : PanelMotion.slide(direction: categoryDirection, distance: 14, reduced: reduced)
        let activeCategory = category
        let showPreview = activeCategory == .menu
        return AnyView(ZStack(alignment: .top) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: verticalTransition ? 12 : 10) {
                        if showPreview {
                            Color.clear.frame(height: max(0, previewSamples.headerHeight - 10))
                        }
                        ForEach(0..<cardCount(for: activeCategory), id: \.self) { index in
                            categoryCard(activeCategory, index: index)
                                .id(index)
                        }
                    }
                    .frame(maxWidth: constrainedWidth ?? .infinity, alignment: .leading)
                    .padding(horizontal: horizontalPadding, vertical: verticalPadding)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .trackScrollActivity(scrollTracker)
                }
                .task(id: draft.pendingFocus) {
                    guard let request = draft.pendingFocus,
                          request.category == activeCategory else { return }
                    if let cardIndex = request.cardIndex {
                        try? await Task.sleep(for: .milliseconds(reduced ? 30 : 70))
                        guard !Task.isCancelled else { return }
                        withAnimation(PanelMotion.standard(reduced: reduced)) {
                            proxy.scrollTo(cardIndex, anchor: .bottom)
                        }
                    }
                    if draft.pendingFocus?.id == request.id {
                        draft.pendingFocus = nil
                    }
                }
            }
            .id(activeCategory)
            .transition(transition)
            .disabled(!draft.loaded)

            // Floating preview header animates with pure GPU transform + opacity and unmounts
            // after fade-out when viewing other tabs so its MenuBarRenderer/backing store are reclaimed.
            if mountPreview {
                AnyView(erasedVStack(spacing: 0) {
                    MenuBarPreviewCard(
                        draft: draft,
                        samples: previewSamples,
                        isActive: showPreview
                    )
                    .frame(maxWidth: constrainedWidth ?? .infinity)
                    .padding(horizontal: horizontalPadding, vertical: 8)
                    .frame(maxWidth: .infinity, alignment: .center)
                    Divider().opacity(0.45)
                })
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
                .opacity(showPreview ? 1 : 0)
                .offset(y: showPreview || reduced ? 0 : -12)
                .allowsHitTesting(showPreview)
                .accessibilityHidden(!showPreview)
                .animation(PanelMotion.stage(reduced: reduced), value: showPreview)
            }
        }
        .clipped()
        .onChange(of: showPreview, initial: true) { _, visible in
            previewSamples.isMenuTabActive = visible
            if visible {
                mountPreview = true
            } else {
                previewSamples.frame = ([:], [:])
            }
        }
        .task(id: showPreview) {
            guard !showPreview, mountPreview else { return }
            try? await Task.sleep(nanoseconds: 320_000_000)
            guard !Task.isCancelled else { return }
            mountPreview = false
            MenuBarRunner.trimCache(clearThumbnails: true, relieveMemory: true)
        })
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
    private func categoryCard(_ category: SettingsCategory, index: Int) -> SurfaceCard {
        switch category {
        case .general: return generalCard(at: index)
        case .menu: return menuCard(at: index)
        case .panel: return panelCard(at: index)
        case .sampling: return samplingCard(at: index)
        case .ports: return portsCard(at: index)
        case .alerts: return alertsCard(at: index)
        }
    }

    // MARK: Repair & Footer

    private var repairView: EmptyStateView {
        EmptyStateView(
            icon: "wrench.and.screwdriver",
            title: L("配置文件格式异常"),
            detail: draft.message.isEmpty ? L("配置文件无法解析。可一键恢复默认设置，原文件会自动保留为 .bak 备份。") : draft.message
        )
    }

    @inline(__always)
    func sectionCard<Content: View>(
        title: String,
        icon: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> SurfaceCard {
        makeSettingsSectionCard(title: title, icon: icon, subtitle: subtitle, bodyContent: AnyView(content()))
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
        return AnyView(erasedHStack(spacing: 8) {
            statusIndicator(errorText: errorText)
            Spacer(minLength: 6)
            Button(L("还原")) {
                if draft.dirty {
                    confirmReload = true
                } else {
                    withAnimation(PanelMotion.standard(reduced: reduced)) { draft.load() }
                }
            }
            .buttonStyle(TickerButtonStyle())
            .disabled(!draft.loaded)

            Button {
                withAnimation(PanelMotion.standard(reduced: reduced)) {
                    if draft.save() { onSaved() }
                }
            } label: {
                Text(draft.repair ? L("恢复默认") : L("保存"))
            }
            .buttonStyle(TickerButtonStyle(prominent: true))
            .keyboardShortcut("s")
            .disabled(!draft.dirty && !draft.repair)
        }
        .padding(horizontal: horizontalPadding, vertical: 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
        .animation(PanelMotion.micro(reduced: reduced), value: statusKey))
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
        return AnyView(erasedHStack(spacing: 5) {
            if let icon = state.icon {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(state.color)
            } else {
                Circle().fill(Color.orange).frame(width: 6, height: 6)
            }
            Text(state.text)
                .font(.caption)
                .foregroundStyle(!errorText.isEmpty ? .primary : state.color)
                .lineLimit(2)
        }
        .transition(PanelMotion.badge(reduced: reduced)))
    }
}

@inline(never)
private func makeSettingsSectionCard(title: String, icon: String, subtitle: String?, bodyContent: AnyView) -> SurfaceCard {
    SurfaceCard(padding: 11, cornerRadius: 10) {
        erasedVStack(alignment: .leading, spacing: 9) {
            erasedHStack(alignment: .center, spacing: 7) {
                SectionIconBadge(icon: icon, tint: .accentColor)
                erasedVStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                    if let subtitle, !subtitle.isEmpty {
                        settingsText(subtitle, font: .system(size: 10.5), style: .secondary, lineLimit: 2)
                            .truncationMode(.middle)
                    }
                }
            }
            bodyContent
        }
    }
}

private struct SettingsWindowSidebar: View {
    @Binding var category: SettingsCategory
    @Binding var categoryDirection: Int
    @State private var hoveredCategory: SettingsCategory?
    @Namespace private var categoryNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        return AnyView(erasedVStack(alignment: .leading, spacing: 3) {
            ForEach(SettingsCategory.allCases) { item in
                let selected = category == item
                let isHovered = hoveredCategory == item && !selected
                let titleColor: Color = selected ? .primary : (isHovered ? .primary.opacity(0.9) : .secondary)
                Button {
                    let all = SettingsCategory.allCases
                    let oldIdx = all.firstIndex(of: category) ?? 0
                    let newIdx = all.firstIndex(of: item) ?? 0
                    categoryDirection = newIdx >= oldIdx ? 1 : -1
                    withAnimation(PanelMotion.tactile(reduced: reduced)) {
                        category = item
                    }
                } label: {
                    AnyView(erasedHStack(spacing: 9) {
                        Image(systemName: item.icon)
                            .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.accentColor : (isHovered ? Color.primary : Color.secondary))
                            .frame(width: 18, alignment: .center)
                        Text(item.title)
                            .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(titleColor)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    })
                    .padding(horizontal: 10, vertical: 7.5)
                    .background {
                        if selected {
                            RoundedCardSurface(radius: 7.5, fill: Color.accentColor.opacity(0.14), stroke: Color.accentColor.opacity(0.28), lineWidth: 0.6)
                                .matchedGeometryEffect(id: "settings-sidebar-pill", in: categoryNamespace)
                        } else if isHovered {
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .fill(Color.primary.opacity(0.05))
                        }
                    }
                    .animation(PanelMotion.quick(reduced: reduced), value: isHovered)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { over in hoveredCategory = over ? item : (hoveredCategory == item ? nil : hoveredCategory) }
            }
            Spacer(minLength: 0)
        }
        .padding(horizontal: 10, vertical: 12)
        .animation(PanelMotion.tactile(reduced: reduced), value: category))
    }
}

private struct SettingsCategoryBar: View {
    @Binding var category: SettingsCategory
    @Binding var categoryDirection: Int
    @State private var hoveredCategory: SettingsCategory?
    @Namespace private var categoryNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        return AnyView(erasedHStack(spacing: 3) {
            ForEach(SettingsCategory.allCases) { item in
                let selected = category == item
                let isHovered = hoveredCategory == item && !selected
                Button {
                    let all = SettingsCategory.allCases
                    let oldIdx = all.firstIndex(of: category) ?? 0
                    let newIdx = all.firstIndex(of: item) ?? 0
                    categoryDirection = newIdx >= oldIdx ? 1 : -1
                    withAnimation(PanelMotion.tactile(reduced: reduced)) {
                        category = item
                    }
                } label: {
                    AnyView(erasedHStack(spacing: 3.5) {
                        Image(systemName: item.icon)
                            .font(.system(size: 10, weight: selected ? .semibold : .regular))
                        Text(item.title)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    })
                    .foregroundStyle(selected ? Color.accentColor : (isHovered ? Color.primary : Color.secondary))
                    .frame(maxWidth: .infinity)
                    .padding(horizontal: 4, vertical: 5.5)
                    .background {
                        if selected {
                            CapsuleSurface(fill: Color.accentColor.opacity(0.14), stroke: Color.accentColor.opacity(0.35))
                                .matchedGeometryEffect(id: "settings-cat-pill", in: categoryNamespace)
                        } else if isHovered {
                            Capsule(style: .continuous).fill(Color.primary.opacity(0.055))
                        }
                    }
                    .animation(PanelMotion.quick(reduced: reduced), value: isHovered)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { over in hoveredCategory = over ? item : (hoveredCategory == item ? nil : hoveredCategory) }
            }
        }
        .padding(horizontal: 10, vertical: 7))
    }
}
