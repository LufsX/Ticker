import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum SettingsCategory: String, CaseIterable, Identifiable {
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
    @ObservedObject var draft: SettingsDraft
    let previewSamples: PreviewSampleModel
    let onRecordingHotkey: (Bool) -> Void
    let onPreviewTheme: (String) -> Void
    let onClearHistoryCache: () async throws -> Void
    let onSaved: () -> Void

    @State private var category: SettingsCategory = .menu
    @State private var categoryDirection: Int = 1
    @State private var hoveredCategory: SettingsCategory?
    @State private var confirmReload = false
    @State var confirmImport = false
    @State private var previewHeight: CGFloat = 104
    @Namespace private var categoryNamespace
    @Environment(\.accessibilityReduceMotion) var reduced
    @Environment(\.colorScheme) private var colorScheme

    func stringBinding(_ key: String, default fallback: String = "") -> Binding<String> {
        Binding(
            get: { draft.values[key] as? String ?? fallback },
            set: { draft.values[key] = $0 }
        )
    }

    func boolBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { (draft.values[key] as? String) == "true" },
            set: { draft.values[key] = $0 ? "true" : "false" }
        )
    }

    func doubleBinding(_ key: String, default fallback: Double) -> Binding<Double> {
        Binding(
            get: {
                guard let value = Double(draft.values[key] as? String ?? ""), value.isFinite else { return fallback }
                return value
            },
            set: {
                let scaled = $0 * 100
                let rounded = scaled.isFinite ? scaled.rounded() / 100 : $0
                draft.values[key] = Int(exactly: rounded).map { String($0) } ?? String(rounded)
            }
        )
    }

    func intBinding(_ key: String, default fallback: Int) -> Binding<Int> {
        Binding(
            get: { Int(Double(draft.values[key] as? String ?? "") ?? Double(fallback)) },
            set: { draft.values[key] = String($0) }
        )
    }

    func anyBinding(_ key: String, fallback: Any) -> Binding<Any> {
        Binding(
            get: { draft.values[key] ?? fallback },
            set: { draft.values[key] = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            mainStage
            Divider().opacity(0.6)
            footerBar
        }
        .alert(L("放弃未保存的更改并重新载入？"), isPresented: $confirmReload) {
            Button(L("取消"), role: .cancel) {}
            Button(L("放弃并重载"), role: .destructive) {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    draft.load()
                    if let theme = draft.values["theme"] as? String { onPreviewTheme(theme) }
                }
            }
        } message: {
            Text(L("当前编辑中的改动将被丢弃，并恢复为磁盘上的配置。"))
        }
    }

    private var mainStage: AnyView {
        if draft.repair {
            return AnyView(repairView)
        }
        let slide: AnyTransition = reduced
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(x: CGFloat(categoryDirection) * 10)),
                removal: .opacity
            )
        let showPreview = category == .menu
        return AnyView(VStack(spacing: 0) {
            categoryBar
                .zIndex(2)
            Divider().opacity(0.5)
                .zIndex(2)
            ZStack(alignment: .top) {
                // Keep ScrollView at constant full height so NSScrollView NEVER reflows/resizes during tab switches.
                ZStack(alignment: .topLeading) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if category == .menu {
                                Color.clear.frame(height: max(0, previewHeight - 10))
                            }
                            categoryContent
                        }
                        .padding(12)
                        .animation(PanelMotion.snappy(reduced: reduced), value: draft.loadRevision)
                    }
                    .id(category)
                    .transition(slide)
                }
                .animation(PanelMotion.quick(reduced: reduced), value: category)
                .disabled(!draft.loaded)

                // Floating preview header animates with pure GPU transform + opacity (zero ScrollView layout thrash)
                // and keeps MenuBarPreviewCache warm while immediately pausing playback when inactive.
                VStack(spacing: 0) {
                    MenuBarPreviewCard(
                        config: draft.previewMenuConfig(),
                        samples: previewSamples,
                        previewRunnerState: $draft.previewRunnerState,
                        isActive: showPreview
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    Divider().opacity(0.45)
                }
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
                .scaleEffect(showPreview || reduced ? 1 : 0.98, anchor: .top)
                .offset(y: showPreview || reduced ? 0 : -16)
                .allowsHitTesting(showPreview)
                .accessibilityHidden(!showPreview)
                .animation(PanelMotion.snappy(reduced: reduced), value: showPreview)
            }
            .clipped()
            .onPreferenceChange(PreviewHeightKey.self) { next in
                if next > 20, abs(next - previewHeight) > 0.5 {
                    previewHeight = next
                }
            }
            .onChange(of: showPreview) { _, visible in
                if !visible { MenuBarRunner.trimCache() }
            }
        })
    }

    private var categoryBar: some View {
        HStack(spacing: 3) {
            ForEach(SettingsCategory.allCases) { item in
                let selected = category == item
                let isHovered = hoveredCategory == item && !selected
                Button {
                    let all = SettingsCategory.allCases
                    let oldIdx = all.firstIndex(of: category) ?? 0
                    let newIdx = all.firstIndex(of: item) ?? 0
                    categoryDirection = newIdx >= oldIdx ? 1 : -1
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        category = item
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: item.icon)
                            .font(.system(size: 10, weight: selected ? .semibold : .regular))
                        Text(item.title)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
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

    private var categoryContent: AnyView {
        switch category {
        case .general: return AnyView(generalSection)
        case .menu: return AnyView(menuSection)
        case .panel: return AnyView(panelSection)
        case .sampling: return AnyView(samplingSection)
        case .ports: return AnyView(portsSection)
        case .alerts: return AnyView(alertsSection)
        }
    }

    // MARK: Repair & Footer

    private var repairView: some View {
        EmptyStateView(
            icon: "wrench.and.screwdriver",
            title: L("配置文件格式异常"),
            detail: draft.message.isEmpty ? L("配置文件无法解析。可一键恢复默认设置，原文件会自动保留为 .bak 备份。") : draft.message
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @inline(never)
    private var footerBar: some View {
        let errorText = [draft.runtimeIssue, draft.message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let statusKey = "\(draft.dirty):\(draft.savedBanner):\(draft.repair):\(errorText)"
        return HStack(spacing: 8) {
            statusIndicator(errorText: errorText)
            Spacer(minLength: 6)
            Button(L("还原")) {
                if draft.dirty {
                    confirmReload = true
                } else {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { draft.load() }
                }
            }
            .buttonStyle(TickerButtonStyle())
            .disabled(!draft.loaded)

            Button {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    if draft.save() { onSaved() }
                }
            } label: {
                Text(draft.repair ? L("恢复默认") : L("保存"))
            }
            .buttonStyle(TickerButtonStyle(prominent: true))
            .keyboardShortcut("s")
            .disabled(!draft.dirty && !draft.repair)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
        .animation(PanelMotion.snappy(reduced: reduced), value: statusKey)
    }

    @ViewBuilder
    private func statusIndicator(errorText: String) -> some View {
        let state: (icon: String?, text: String, color: Color)? = {
            if !errorText.isEmpty { return ("exclamationmark.triangle.fill", errorText, .orange) }
            if draft.dirty { return (nil, L("未保存（⌘S）"), .secondary) }
            if draft.savedBanner { return ("checkmark.circle.fill", L("已保存"), .green) }
            return nil
        }()
        if let state {
            HStack(spacing: 5) {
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
            .transition(reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.92, anchor: .leading)))
        }
    }

    func sectionCard<Content: View>(
        title: String,
        icon: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> SurfaceCard {
        makeSettingsSectionCard(title: title, icon: icon, subtitle: subtitle, bodyContent: AnyView(content()))
    }
}

private struct PreviewHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 104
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
