import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum SettingsCategory: String, CaseIterable, Identifiable {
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

    @State private var category: SettingsCategory = .menu
    @State private var categoryDirection: Int = 1
    @State private var mountPreview = true
    @State private var confirmReload = false
    @State var confirmImport = false
    @State private var scrollTracker = ScrollRowHoverTracker()
    @Environment(\.accessibilityReduceMotion) var reduced
    @Environment(\.colorScheme) private var colorScheme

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

    var body: some View {
        Group {
            if windowMode {
                windowLayout
            } else {
                VStack(spacing: 0) {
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
    }

    @inline(never)
    private var windowLayout: AnyView {
        AnyView(HStack(spacing: 0) {
            SettingsWindowSidebar(category: $category, categoryDirection: $categoryDirection)
                .frame(width: 184)
                .frame(maxHeight: .infinity, alignment: .top)
            Divider().opacity(0.38)
            VStack(spacing: 0) {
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
        return AnyView(VStack(spacing: 0) {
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
        let showPreview = category == .menu
        return AnyView(AnyView(ZStack(alignment: .top) {
            // Keep ScrollView at constant full height so NSScrollView NEVER reflows/resizes during tab switches.
            ZStack(alignment: .topLeading) {
                ScrollView {
                    AnyView(LazyVStack(alignment: .leading, spacing: verticalTransition ? 12 : 10) {
                        if category == .menu {
                            Color.clear.frame(height: max(0, previewSamples.headerHeight - 10))
                        }
                        ForEach(0..<cardCount(for: category), id: \.self) { index in
                            categoryCard(category, index: index)
                        }
                    })
                    .frame(maxWidth: constrainedWidth ?? .infinity, alignment: .leading)
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, verticalPadding)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .containerRelativeFrame(.horizontal, alignment: .top)
                    .trackScrollActivity(scrollTracker)
                }
                .id(category)
                .transition(transition)
            }
            .disabled(!draft.loaded)

            // Floating preview header animates with pure GPU transform + opacity and unmounts
            // after fade-out when viewing other tabs so its MenuBarRenderer/backing store are reclaimed.
            if mountPreview {
                AnyView(VStack(spacing: 0) {
                    MenuBarPreviewCard(
                        draft: draft,
                        samples: previewSamples,
                        isActive: showPreview
                    )
                    .frame(maxWidth: constrainedWidth ?? .infinity)
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .center)
                    Divider().opacity(0.45)
                })
                .background(
                    Color(nsColor: .windowBackgroundColor)
                        .opacity(colorScheme == .light ? 0.88 : 0.78)
                )
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: PreviewHeightKey.self, value: geo.size.height)
                    }
                )
                .opacity(showPreview ? 1 : 0)
                .offset(y: showPreview || reduced ? 0 : -12)
                .allowsHitTesting(showPreview)
                .accessibilityHidden(!showPreview)
                .animation(PanelMotion.stage(reduced: reduced), value: showPreview)
            }
        })
        .clipped()
        .onAppear {
            previewSamples.isMenuTabActive = showPreview
            if showPreview { mountPreview = true }
        }
        .onPreferenceChange(PreviewHeightKey.self) { next in
            if next > 20, abs(next - previewSamples.headerHeight) > 0.5 {
                previewSamples.headerHeight = next
            }
        }
        .onChange(of: showPreview) { _, visible in
            previewSamples.isMenuTabActive = visible
            if visible {
                mountPreview = true
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                    if category != .menu {
                        mountPreview = false
                        previewSamples.frame = ([:], [:])
                        MenuBarRunner.trimCache(clearThumbnails: true, relieveMemory: true)
                    }
                }
            }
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

    var body: some View {
        let errorText = [draft.runtimeIssue, draft.message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let statusKey = "\(draft.dirty):\(draft.savedBanner):\(draft.repair):\(errorText)"
        HStack(spacing: 8) {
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
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
        .animation(PanelMotion.micro(reduced: reduced), value: statusKey)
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
        return AnyView(HStack(spacing: 5) {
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

private struct PreviewHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 20 { value = next }
    }
}

@inline(never)
private func makeSettingsSectionCard(title: String, icon: String, subtitle: String?, bodyContent: AnyView) -> SurfaceCard {
    SurfaceCard(padding: 11, cornerRadius: 10) {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 7) {
                SectionIconBadge(icon: icon, tint: .accentColor)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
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
                    AnyView(HStack(spacing: 9) {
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
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7.5)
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
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .animation(PanelMotion.tactile(reduced: reduced), value: category)
    }
}

private struct SettingsCategoryBar: View {
    @Binding var category: SettingsCategory
    @Binding var categoryDirection: Int
    @State private var hoveredCategory: SettingsCategory?
    @Namespace private var categoryNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 3) {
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
                    AnyView(HStack(spacing: 3.5) {
                        Image(systemName: item.icon)
                            .font(.system(size: 10, weight: selected ? .semibold : .regular))
                        Text(item.title)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    })
                    .foregroundStyle(selected ? Color.accentColor : (isHovered ? Color.primary : Color.secondary))
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 5.5)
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
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }
}
