import AppKit
import Carbon
import ServiceManagement
import SwiftUI

// Keep the recurring label and symbol modifier chains out of Settings view builders.
@inline(never)
func settingsText(_ title: String, font: Font, style: HierarchicalShapeStyle) -> Text {
    Text(title).font(font).foregroundStyle(style)
}

@inline(never)
func settingsText(_ title: String, font: Font, style: HierarchicalShapeStyle, lineLimit: Int) -> some View {
    settingsText(title, font: font, style: style).lineLimit(lineLimit)
}

@inline(never)
func settingsSymbol(_ name: String, font: Font, style: HierarchicalShapeStyle) -> some View {
    Image(systemName: name).font(font).foregroundStyle(style)
}

@inline(never)
func settingsSymbol(_ name: String, font: Font, tint: Color) -> some View {
    Image(systemName: name).font(font).foregroundStyle(tint)
}

struct FontWeightSelector: View {
    let currentWeight: MenuBarFontWeight
    let select: (MenuBarFontWeight) -> Void
    @Namespace private var weightNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        return AnyView(erasedHStack(spacing: 2) {
            ForEach(MenuBarFontWeight.allCases) { weight in
                let active = currentWeight == weight
                Button {
                    withAnimation(PanelMotion.tactile(reduced: reduced)) { select(weight) }
                } label: {
                    Text(weight.title)
                        .font(.system(size: 10.5, weight: weight.swiftUIWeight))
                        .foregroundStyle(active ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background {
                            if active {
                                SegmentSurface(radius: 5.5, selected: true)
                                    .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "menubar-weight-pill", in: weightNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(SegmentSurface(radius: 7.5)))
    }
}

struct PresetTileButton: View {
    let title: String
    var subtitle: String? = nil
    let icon: String
    var active: Bool = false
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        return AnyView(Button(action: action) {
            erasedVStack(spacing: 2.5) {
                erasedHStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                        .foregroundStyle(active || hovered ? Color.accentColor : Color.secondary)
                    Text(title)
                        .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Color.accentColor : Color.primary)
                        .lineLimit(1)
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(active ? Color.accentColor.opacity(0.85) : .secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(horizontal: 8, vertical: subtitle == nil ? 6.5 : 6)
            .cardSurface(
                radius: 7.5,
                fill: active
                    ? Color.accentColor.opacity(hovered ? 0.17 : 0.13)
                    : (hovered ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.045)),
                stroke: active
                    ? Color.accentColor.opacity(0.48)
                    : (hovered ? Color.accentColor.opacity(0.32) : Color.primary.opacity(0.08))
            )
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .animation(PanelMotion.micro(reduced: reduced), value: active)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.975))
        .onHover { hovered = $0 })
    }
}

struct LoginItemSetting: View {
    @State private var status: SMAppService.Status = .notRegistered
    @State private var error: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var isRegistered: Bool {
        status == .enabled || status == .requiresApproval
    }

    @inline(never)
    var body: AnyView {
        return AnyView(erasedVStack(alignment: .leading, spacing: 7) {
            erasedHStack(alignment: .center, spacing: 8) {
                SectionIconBadge(icon: "power", tint: .accentColor)
                erasedVStack(alignment: .leading, spacing: 1) {
                    Text(L("登录时启动")).font(.system(size: 12.5, weight: .semibold))
                    settingsText(L("开机自动运行，切换即生效"), font: .caption, style: .secondary)
                }
                Spacer(minLength: 8)
                SettingsSwitch(
                    isOn: Binding(get: { isRegistered }, set: setRegistered),
                    mini: false,
                    accessibilityLabel: L("登录时启动")
                )
            }

            if status == .requiresApproval {
                erasedHStack(spacing: 8) {
                    settingsText(L("需在系统设置中允许"), font: .caption, style: .secondary)
                    Spacer()
                    ActionButton(title: L("打开登录项"), mini: true, action: SMAppService.openSystemSettingsLoginItems)
                }
                .transition(.opacity)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .transition(.opacity)
            }
        }
        .animation(PanelMotion.snappy(reduced: reduced), value: status)
        .animation(PanelMotion.snappy(reduced: reduced), value: error)
        .onAppear(perform: refreshStatus)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStatus()
        })
    }

    private func refreshStatus() {
        let current = SMAppService.mainApp.status
        if status != current { error = nil }
        status = current
    }

    private func setRegistered(_ enabled: Bool) {
        refreshStatus()
        guard enabled != isRegistered else { return }
        let service = SMAppService.mainApp
        error = nil
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
        } catch {
            self.error = L("无法更改登录项。%@", error.localizedDescription)
        }
        status = service.status
    }
}

struct TestNotificationControl: View {
    @State private var sending = false
    @State private var feedback: (ok: Bool, text: String)?

    @inline(never)
    var body: AnyView {
        return erasedVStack(alignment: .leading, spacing: 6) {
            erasedHStack(spacing: 8) {
                ActionButton(title: sending ? L("发送中…") : L("发送测试通知"), icon: "paperplane") {
                    guard !sending else { return }
                    sending = true
                    Task {
                        let res = await AlertNotifications.sendTestNotification()
                        sending = false
                        feedback = (res.ok, res.message)
                    }
                }
                .disabled(sending)

                if let feedback {
                    Text(feedback.text)
                        .font(.caption)
                        .foregroundStyle(feedback.ok ? .green : .orange)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct SavedMenuPresetsSection: View {
    let draft: SettingsDraft
    @State private var presetName = ""
    @State private var showSaveField = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func summary(for entry: [String: Any]) -> String {
        let items = entry["items"] as? [[String: Any]] ?? []
        let count = items.filter { $0["metric"] as? String != Config.Menu.Item.runnerMetric }.count
        let layout = (entry["layout"] as? String) == "single" ? L("单行") : L("双行")
        var parts = [L("%d 项", count), layout]
        if let runner = entry["runner"] as? [String: Any], (runner["enabled"] as? Bool) == true {
            let stateCount = (runner["states"] as? [[String: Any]])?.count ?? 0
            parts.append(stateCount > 0 ? L("动态图标（%d 个状态）", stateCount) : L("动态图标"))
        }
        return parts.dropFirst().reduce(parts[0]) { L("%@、%@", $0, $1) }
    }

    @inline(never)
    var body: AnyView {
        let list = draft.savedMenuPresets
        let trimmed = presetName.trimmingCharacters(in: .whitespacesAndNewlines)

        return erasedVStack(alignment: .leading, spacing: 7) {
            erasedVStack(alignment: .leading, spacing: 1.5) {
                settingsText(L("我的预设"), font: .system(size: 11, weight: .semibold), style: .secondary)
                settingsText(L("同时保存菜单栏与动态图标，保存设置后可在状态栏右键快速切换"), font: .caption2, style: .secondary)
            }

            if showSaveField {
                erasedHStack(spacing: 6) {
                    TextField(L("给当前方案起个名字，如 工作 / 专注"), text: $presetName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5))
                        .onSubmit {
                            savePreset()
                            if presetName.isEmpty { showSaveField = false }
                        }
                    ActionButton(title: L("保存"), icon: "bookmark.fill", prominent: true) {
                        savePreset()
                        if presetName.isEmpty { showSaveField = false }
                    }
                    .disabled(trimmed.isEmpty)
                    ActionButton(title: L("取消")) {
                        presetName = ""
                        showSaveField = false
                    }
                }
            } else {
                erasedHStack {
                    ActionButton(title: L("存为预设"), icon: "bookmark.fill") {
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            showSaveField = true
                        }
                    }
                    Spacer(minLength: 0)
                }
            }

            if !list.isEmpty {
                erasedVStack(alignment: .leading, spacing: 5) {
                    ForEach(list.indices, id: \.self) { i in
                        savedPresetRow(index: i, entry: list[i])
                            .transition(PanelMotion.card(reduced: reduced))
                    }
                }
            }
        }
    }

    @inline(never)
    private func savedPresetRow(index i: Int, entry: [String: Any]) -> CardBox {
        let name = entry["name"] as? String ?? ""
        return CardBox(
            radius: 7.5,
            fill: Color(nsColor: .controlBackgroundColor).opacity(0.72),
            stroke: Color.primary.opacity(0.09),
            hPad: 8,
            vPad: 6
        ) {
            erasedHStack(spacing: 7) {
                settingsSymbol("bookmark.fill", font: .system(size: 10.5), tint: Color.accentColor)
                erasedVStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                    settingsText(summary(for: entry), font: .caption2, style: .secondary, lineLimit: 1)
                }
                Spacer(minLength: 4)
                ActionButton(title: L("使用"), mini: true) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        draft.applySavedMenuPreset(at: i)
                    }
                }
                ActionButton(title: L("覆盖"), mini: true) {
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        draft.saveCurrentMenuPreset(named: name)
                    }
                }
                .help(L("用当前菜单栏和动态图标更新此预设"))
                EditorIconButton(systemName: "trash", help: L("删除预设"), destructive: true) {
                    withAnimation(PanelMotion.reorder(reduced: reduced)) {
                        draft.deleteSavedMenuPreset(at: i)
                    }
                }
            }
        }
    }

    private func savePreset() {
        let trimmed = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            draft.saveCurrentMenuPreset(named: trimmed)
            presetName = ""
        }
    }
}

@MainActor
@inline(never)
func presentModalPanel(_ panel: NSSavePanel, onOK: @escaping () -> Void) {
    if let window = NSApp.keyWindow {
        panel.appearance = window.effectiveAppearance
        panel.beginSheetModal(for: window) { if $0 == .OK { onOK() } }
    } else if panel.runModal() == .OK {
        onOK()
    }
}

@inline(never)
private func _expandableCardDrawer(isExpanded: Bool, radius: CGFloat, padding: CGFloat, freezeOnCollapse: Bool = false, content: @escaping () -> AnyView) -> StagedDisclosure {
    StagedDisclosure(isExpanded: isExpanded, freezeOnCollapse: freezeOnCollapse) {
        erasedVStack(alignment: .leading, spacing: 0) {
            Divider().opacity(0.45).padding(.horizontal, 9)
            content()
                .padding(padding)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0, bottomLeadingRadius: radius,
                        bottomTrailingRadius: radius, topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(Color.primary.opacity(0.025))
                )
        }
    }
}

@inline(never)
func expandableCardDrawer(
    isExpanded: Bool,
    radius: CGFloat = 9,
    padding: CGFloat = 10,
    freezeOnCollapse: Bool = false,
    @ErasedViewBuilder content: @escaping () -> AnyView
) -> StagedDisclosure {
    _expandableCardDrawer(isExpanded: isExpanded, radius: radius, padding: padding, freezeOnCollapse: freezeOnCollapse, content: content)
}

@inline(never)
func settingsDragPill(_ title: String, icon: String = "line.3.horizontal") -> AnyView {
    AnyView(
        Label(title, systemImage: icon)
            .font(.system(size: 11.5, weight: .medium))
            .padding(horizontal: 9, vertical: 5)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
            .scaleEffect(0.84)
    )
}

// MARK: - Shared Settings Editor Primitives

func syncStableUUIDs(_ current: [UUID], count: Int) -> [UUID] {
    if current.count == count { return current }
    if current.count > count { return Array(current.prefix(count)) }
    return current + (0..<(count - current.count)).map { _ in UUID() }
}

func nextAvailableMetric(
    preferred: [String],
    excluding: Set<String>,
    prefer current: String? = nil,
    fallback: String
) -> String {
    if let current, !excluding.contains(current), ConfigFile.isKnownMetric(current) { return current }
    if let hit = preferred.first(where: { !excluding.contains($0) && ConfigFile.isKnownMetric($0) }) { return hit }
    for group in TickerMeta.metricGroups(includeCores: false) {
        if let hit = group.keys.first(where: { !excluding.contains($0) && ConfigFile.isKnownMetric($0) }) { return hit }
    }
    return current ?? fallback
}

enum StableRowList {
    @discardableResult
    static func move<T>(_ items: inout [T], ids: inout [UUID], from source: Int, to destination: Int) -> Bool {
        ids = syncStableUUIDs(ids, count: items.count)
        guard items.indices.contains(source), items.indices.contains(destination), source != destination else { return false }
        items.insert(items.remove(at: source), at: destination)
        ids.insert(ids.remove(at: source), at: destination)
        return true
    }

    @discardableResult
    static func remove<T>(_ items: inout [T], ids: inout [UUID], at index: Int) -> (item: T, id: UUID)? {
        ids = syncStableUUIDs(ids, count: items.count)
        guard items.indices.contains(index) else { return nil }
        return (items.remove(at: index), ids.remove(at: index))
    }

    @discardableResult
    static func duplicate<T>(_ items: inout [T], ids: inout [UUID], at index: Int, transform: ((inout T) -> Void)? = nil) -> UUID? {
        ids = syncStableUUIDs(ids, count: items.count)
        guard items.indices.contains(index) else { return nil }
        var copy = items[index]
        transform?(&copy)
        let newID = UUID()
        items.insert(copy, at: index + 1)
        ids.insert(newID, at: index + 1)
        return newID
    }

    @discardableResult
    static func append<T>(_ items: inout [T], ids: inout [UUID], item: T) -> UUID {
        ids = syncStableUUIDs(ids, count: items.count)
        let newID = UUID()
        items.append(item)
        ids.append(newID)
        return newID
    }
}

struct EditorIconButton: View {
    let systemName: String
    let help: String
    var disabled = false
    var destructive = false
    let action: () -> Void

    @inline(never)
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.35) : (destructive ? Color.red.opacity(0.8) : Color.secondary))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }
}

struct ReorderStepButtons: View {
    let index: Int
    let total: Int
    let onMove: (Int, Int) -> Void

    @inline(never)
    @ViewBuilder var body: some View {
        EditorIconButton(systemName: "chevron.up", help: L("上移"), disabled: index == 0) { onMove(index, index - 1) }
        EditorIconButton(systemName: "chevron.down", help: L("下移"), disabled: index + 1 == total) { onMove(index, index + 1) }
    }
}

struct SettingsDivider: View {
    var opacity: Double = 0.45

    @inline(never)
    var body: some View {
        Divider().opacity(opacity)
    }
}

struct SettingsSwitch: View {
    @Binding var isOn: Bool
    var mini: Bool = true
    var accessibilityLabel: String? = nil

    @inline(never)
    var body: AnyView {
        let toggle = Toggle("", isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(mini ? .mini : .small)
        if let accessibilityLabel {
            return AnyView(toggle.accessibilityLabel(accessibilityLabel))
        }
        return AnyView(toggle)
    }
}

struct SettingsChevron: View {
    let expanded: Bool
    var size: CGFloat = 10
    var color: Color? = nil
    var width: CGFloat? = nil
    var height: CGFloat? = nil

    @inline(never)
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(color ?? (expanded ? Color.accentColor : Color.secondary))
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .frame(width: width, height: height)
    }
}

struct SettingsDragHandle: View {
    let help: String
    var size: CGFloat = 10.5

    @inline(never)
    var body: some View {
        settingsSymbol("line.3.horizontal", font: .system(size: size), style: .tertiary)
            .help(help)
    }
}

struct SettingsInspectorButton: View {
    let expanded: Bool
    let help: String
    let action: () -> Void

    @inline(never)
    var body: some View {
        Button(action: action) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(expanded ? Color.accentColor : Color.secondary)
                .frame(width: 22, height: 22)
                .background(expanded ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct SettingsFieldLabel: View {
    let title: String
    let width: CGFloat
    var size: CGFloat = 11
    var weight: Font.Weight = .regular

    @inline(never)
    var body: some View {
        settingsText(title, font: .system(size: size, weight: weight), style: .secondary)
            .frame(width: width, alignment: .leading)
    }
}

struct SettingsNumberField: View {
    let placeholder: String
    @Binding var text: String
    var width: CGFloat = 48

    @inline(never)
    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.roundedBorder)
            .frame(width: width)
            .monospacedDigit()
    }
}

struct MetricOperatorPicker: View {
    @Binding var selection: String

    @inline(never)
    var body: some View {
        Picker(L("条件"), selection: $selection) {
            ForEach([">", ">=", "==", "!=", "<=", "<"], id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden()
        .frame(width: 62)
    }
}

struct SettingsDurationControls: View {
    @Binding var value: Double
    let fieldWidth: CGFloat
    let hint: String
    var hintFont: Font = .caption2
    var spacing: CGFloat = 5

    @inline(never)
    var body: some View {
        erasedHStack(spacing: spacing) {
            DoubleTextField(placeholder: "0", value: $value, width: fieldWidth)
            Stepper("", value: $value, in: 0...3600, step: 5).labelsHidden()
            settingsText(hint, font: hintFont, style: .tertiary)
        }
    }
}

struct RemovableChipPill: View {
    let title: String
    var accented: Bool = false
    var onRemove: (() -> Void)? = nil

    @inline(never)
    var body: AnyView {
        AnyView(erasedHStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            if let onRemove {
                Button(action: onRemove) {
                    settingsSymbol("xmark", font: .system(size: 8.5, weight: .bold), style: .secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(horizontal: accented ? 9 : 8, vertical: 4)
        .background(CapsuleSurface(
            fill: accented ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.06),
            stroke: accented ? Color.accentColor.opacity(0.32) : Color.primary.opacity(0.10)
        )))
    }
}

struct SlidingTrackHighlight: View {
    let count: Int
    let selectedIndex: Int
    let spacing: CGFloat
    let surface: AnyView
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(GeometryReader { geo in
            let slots = max(1, count)
            let slotWidth = max(1, (geo.size.width - spacing * CGFloat(slots - 1)) / CGFloat(slots))
            surface
                .frame(width: slotWidth, height: geo.size.height)
                .offset(x: CGFloat(selectedIndex) * (slotWidth + spacing))
                .animation(PanelMotion.tactile(reduced: reduced), value: selectedIndex)
        })
    }
}

enum ExpandableCardTone { case standard, muted, accent }

@inline(never)
func makeExpandableSettingsCard(
    expanded: Bool,
    hovered: Bool = false,
    dropTargeted: Bool = false,
    tone: ExpandableCardTone = .standard,
    radius: CGFloat = 9,
    drawerPadding: CGFloat = 10,
    reduced: Bool = false,
    header: AnyView,
    drawer: (() -> AnyView)? = nil
) -> CardBox {
    let ctrl = Color(nsColor: .controlBackgroundColor)
    let fill: Color
    let stroke: Color
    switch tone {
    case .accent:
        fill = expanded ? ctrl.opacity(0.95) : Color.accentColor.opacity(hovered ? 0.085 : 0.045)
        stroke = dropTargeted ? Color.accentColor : Color.accentColor.opacity(expanded ? 0.48 : (hovered ? 0.36 : 0.22))
    case .muted:
        fill = expanded ? ctrl.opacity(0.92) : ctrl.opacity(0.30)
        stroke = dropTargeted ? Color.accentColor : (expanded ? Color.accentColor.opacity(0.4) : Color.primary.opacity(0.04))
    case .standard:
        fill = expanded ? ctrl.opacity(0.92) : ctrl.opacity(hovered ? 0.76 : 0.60)
        stroke = dropTargeted ? Color.accentColor : (expanded ? Color.accentColor.opacity(0.4) : Color.primary.opacity(hovered ? 0.15 : 0.085))
    }
    let lineWidth: CGFloat = dropTargeted ? 1.5 : (tone == .accent ? 0.9 : 0.75)
    return CardBox(
        erasedRadius: radius,
        fill: fill,
        stroke: stroke,
        lineWidth: lineWidth,
        content: AnyView(erasedVStack(alignment: .leading, spacing: 0) {
            header
            if let drawer {
                _expandableCardDrawer(isExpanded: expanded, radius: radius, padding: drawerPadding, content: drawer)
            }
        }
        .animation(PanelMotion.micro(reduced: reduced), value: hovered))
    )
}

private struct SettingsScrollHoverModifier: ViewModifier {
    let onChange: (Bool) -> Void
    @Environment(\.scrollRowHoverTracker) private var scrollTracker

    func body(content: Content) -> some View {
        content.onHover { over in
            onChange(scrollTracker?.isScrolling == true ? false : over)
        }
    }
}

@inline(never)
private func _settingsReorderable(
    _ content: AnyView,
    payload: String,
    dragTitle: String,
    dragIcon: String,
    elevated: Bool,
    isDropTarget: Bool,
    updateDropTarget: @escaping (Bool?) -> Void,
    allPayloads: @escaping () -> [String],
    onMove: @escaping (Int, Int) -> Void
) -> AnyView {
    AnyView(content
        // Move the entire row when a preceding inspector opens or closes.
        .fixedSize(horizontal: false, vertical: true)
        .geometryGroup()
        .zIndex(elevated || isDropTarget ? 2 : 0)
        .draggable(payload) { settingsDragPill(dragTitle, icon: dragIcon) }
        .dropDestination(for: String.self) { payloads, _ in
            updateDropTarget(nil)
            let list = allPayloads()
            guard let first = payloads.first,
                  let src = list.firstIndex(of: first),
                  let dst = list.firstIndex(of: payload) else { return false }
            onMove(src, dst)
            return true
        } isTargeted: { targeted in
            updateDropTarget(targeted)
        })
}

@inline(never)
private func _settingsScrollHover(_ content: AnyView, onChange: @escaping (Bool) -> Void) -> AnyView {
    AnyView(content.modifier(SettingsScrollHoverModifier(onChange: onChange)))
}

extension View {
    @inline(__always)
    func settingsScrollHover<ID: Equatable>(_ id: ID, hovered: Binding<ID?>) -> AnyView {
        _settingsScrollHover(AnyView(self)) { over in
            if over { hovered.wrappedValue = id }
            else if hovered.wrappedValue == id { hovered.wrappedValue = nil }
        }
    }

    @inline(__always)
    func settingsScrollHover(isHovered: Binding<Bool>) -> AnyView {
        _settingsScrollHover(AnyView(self)) { over in
            if isHovered.wrappedValue != over { isHovered.wrappedValue = over }
        }
    }

    @inline(__always)
    func settingsReorderable<ID: Equatable>(
        id: ID,
        payload: String,
        dragTitle: String,
        dragIcon: String = "line.3.horizontal",
        elevated: Bool,
        dropTarget: Binding<ID?>,
        allPayloads: @escaping () -> [String],
        onMove: @escaping (Int, Int) -> Void
    ) -> AnyView {
        _settingsReorderable(
            AnyView(self),
            payload: payload,
            dragTitle: dragTitle,
            dragIcon: dragIcon,
            elevated: elevated,
            isDropTarget: dropTarget.wrappedValue == id,
            updateDropTarget: { state in
                switch state {
                case nil: dropTarget.wrappedValue = nil
                case true?: dropTarget.wrappedValue = id
                case false?:
                    if dropTarget.wrappedValue == id { dropTarget.wrappedValue = nil }
                }
            },
            allPayloads: allPayloads,
            onMove: onMove
        )
    }
}


// MARK: - Interactive Hotkey Recorder

struct HotkeyRecorderControl: View {
    @Binding var spec: String
    let onRecordingChanged: (Bool) -> Void
    @State private var recording = false
    @State private var monitor: Any?
    @State private var clickMonitor: Any?
    @State private var hint: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var tokens: [String] {
        guard !spec.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return spec.lowercased().split(separator: "+").map { part in
            switch part.trimmingCharacters(in: .whitespaces) {
            case "ctrl", "control": return "⌃"
            case "opt", "option", "alt": return "⌥"
            case "shift": return "⇧"
            case "cmd", "command": return "⌘"
            case "space": return "Space"
            case "return": return "↩"
            case "tab": return "⇥"
            case "escape": return "⎋"
            case "left": return "←"
            case "right": return "→"
            case "up": return "↑"
            case "down": return "↓"
            default: return part.uppercased()
            }
        }
    }

    private var isValid: Bool {
        spec.isEmpty || HotKeys.parse(spec) != nil
    }

    @inline(never)
    var body: AnyView {
        return AnyView(erasedVStack(alignment: .leading, spacing: 6) {
            erasedHStack(spacing: 8) {
                Button {
                    if recording { stopRecording() } else { startRecording() }
                } label: {
                    erasedHStack(spacing: 5) {
                        if recording {
                            Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                            Text(L("按下组合键（Esc 取消）"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                        } else if tokens.isEmpty {
                            settingsText(L("点击录制快捷键"), font: .system(size: 12), style: .secondary)
                        } else {
                            ForEach(Array(tokens.enumerated()), id: \.offset) { _, badge in
                                Text(badge)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .padding(horizontal: 6, vertical: 2.5)
                                    .cardSurface(radius: 5, fill: Color.primary.opacity(0.08), stroke: Color.primary.opacity(0.14), lineWidth: 0.5)
                            }
                        }
                        Spacer(minLength: 4)
                        settingsText(recording ? L("录制中") : L("更改"), font: .caption, style: .secondary)
                    }
                    .padding(horizontal: 10, vertical: 7)
                    .cardSurface(
                        radius: 8,
                        fill: recording ? Color.accentColor.opacity(0.08) : Color(nsColor: .textBackgroundColor).opacity(0.7),
                        stroke: recording ? Color.accentColor : (!isValid ? Color.red.opacity(0.6) : Color.primary.opacity(0.12)),
                        lineWidth: recording ? 1.25 : 0.75
                    )
                }
                .buttonStyle(.plain)

                if !spec.isEmpty {
                    Button {
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            stopRecording()
                            spec = ""
                            hint = nil
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .transition(PanelMotion.badge(reduced: reduced))
                    .help(L("停用全局快捷键"))
                }
            }

            if let hint {
                Text(hint).font(.caption).foregroundStyle(.orange)
                    .transition(.opacity)
            } else if !isValid {
                Text(L("当前快捷键「%@」格式不受支持，请重新录制。", spec)).font(.caption).foregroundStyle(.red)
                    .transition(.opacity)
            }
        }
        .animation(PanelMotion.quick(reduced: reduced), value: recording)
        .animation(PanelMotion.quick(reduced: reduced), value: spec.isEmpty)
        .animation(PanelMotion.quick(reduced: reduced), value: hint)
        .onDisappear { stopRecording() })
    }

    private func startRecording() {
        stopRecording()
        recording = true
        onRecordingChanged(true)
        hint = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape), event.modifierFlags.intersection([.control, .option, .command, .shift]).isEmpty {
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection([.control, .option, .command, .shift])
            guard !flags.isEmpty else {
                hint = L("请至少搭配一个修饰键（⌃ ⌥ ⇧ ⌘）")
                return nil
            }
            guard let keyName = HotKeys.keyName(for: event.keyCode) else {
                hint = L("此按键暂不支持作为全局快捷键")
                return nil
            }
            var parts: [String] = []
            if flags.contains(.control) { parts.append("ctrl") }
            if flags.contains(.option) { parts.append("opt") }
            if flags.contains(.shift) { parts.append("shift") }
            if flags.contains(.command) { parts.append("cmd") }
            parts.append(keyName)
            let candidate = parts.joined(separator: "+")
            if HotKeys.parse(candidate) != nil {
                spec = candidate
                hint = nil
                stopRecording()
            } else {
                hint = L("无法识别组合键 %@", candidate)
            }
            return nil
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            stopRecording()
            return event
        }
    }

    private func stopRecording() {
        let wasRecording = recording
        recording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        if wasRecording { onRecordingChanged(false) }
    }
}
