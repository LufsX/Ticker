import AppKit
import Carbon
import ServiceManagement
import SwiftUI

// Settings controls built on frozen scalar primitives from ErasedViewBuilder.

struct FontWeightSelector: View {
    let currentWeight: MenuBarFontWeight
    let select: (MenuBarFontWeight) -> Void

    @inline(never)
    var body: AnyView {
        let weights = MenuBarFontWeight.allCases
        return AnyView(erasedHStack(spacing: 2) {
            ForEach(weights) { weight in
                let active = currentWeight == weight
                erasedPlainButton {
                    select(weight)
                } label: {
                    uiText(weight.title, size: 10.5, weight: weight.uiWeight, color: active ? .primary : .secondary, lineLimit: 1, minScale: 0.8)
                        .erasedFlexFrame(minWidth: 0, maxWidth: .infinity)
                        .erasedFrame(height: 21)
                        .erasedContentRect()
                }
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .background {
            SlidingTrackHighlight(count: weights.count, selectedIndex: weights.firstIndex(of: currentWeight) ?? 0, spacing: 2)
        }
        .erasedPadding(2)
        .background(SegmentSurface(radius: 7.5)))
    }
}

struct PresetTileButton: View {
    let title: String
    var subtitle: String? = nil
    let icon: String
    var active: Bool = false
    let action: () -> Void
    @ViewState private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        erasedTactileButton(scale: 0.975, action: action) {
            erasedVStack(spacing: 2.5) {
                erasedHStack(spacing: 5) {
                    uiIcon(icon, size: 11, weight: active ? .semibold : .medium, color: active || hovered ? .accentColor : .secondary)
                    uiText(title, size: 11.5, weight: active ? .semibold : .medium, color: active ? .accentColor : .primary, lineLimit: 1)
                }
                if let subtitle {
                    uiText(subtitle, size: 9.5, design: .monospaced, color: active ? accentInk(0.85) : .secondary, lineLimit: 1)
                }
            }
            .erasedFlexFrame(maxWidth: .infinity)
            .padding(horizontal: 8, vertical: subtitle == nil ? 6.5 : 6)
            .controlSurface(
                radius: 7.5,
                fill: active
                    ? accentInk(hovered ? 0.17 : 0.13)
                    : (hovered ? accentInk(0.09) : primaryInk(0.045)),
                stroke: active
                    ? accentInk(0.48)
                    : (hovered ? accentInk(0.32) : primaryInk(0.08)),
                tint: active ? accentInk(0.16) : nil
            )
            .erasedMotion(.micro, reduced: reduced, value: hovered)
            .erasedMotion(.micro, reduced: reduced, value: active)
            .erasedContentRect()
        }
        .erasedOnHover { hovered = $0 }
    }
}

struct LoginItemSetting: View {
    @ViewState private var status: SMAppService.Status = .notRegistered
    @ViewState private var error: String?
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
                    uiText(L("登录时启动"), size: 12.5, weight: .semibold)
                    uiCaption(L("无需保存，切换即生效"))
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
                    uiCaption(L("需在系统设置中允许"))
                    Spacer()
                    ActionButton(title: L("打开登录项"), mini: true, action: SMAppService.openSystemSettingsLoginItems)
                }
                .erasedTransition()
            }
            if let error {
                uiText(error, size: 11, color: .orange)
                    .erasedTransition()
            }
        }
        .erasedMotion(.snappy, reduced: reduced, value: status)
        .erasedMotion(.snappy, reduced: reduced, value: error)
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
    @ViewState private var sending = false
    @ViewState private var feedback: (ok: Bool, text: String)?
    @ViewState private var sendTask: Task<Void, Never>?

    @inline(never)
    var body: AnyView {
        return erasedVStack(alignment: .leading, spacing: 6) {
            erasedHStack(spacing: 8) {
                ActionButton(title: sending ? L("发送中…") : L("发送测试通知"), icon: "paperplane") {
                    guard !sending else { return }
                    sending = true
                    sendTask?.cancel()
                    sendTask = Task { @MainActor in
                        let res = await AlertNotifications.sendTestNotification()
                        guard !Task.isCancelled else { return }
                        sending = false
                        sendTask = nil
                        feedback = (res.ok, res.message)
                    }
                }
                .erasedDisabled(sending)

                if let feedback {
                    uiText(feedback.text, size: 11, color: feedback.ok ? .green : .orange, lineLimit: 2)
                }
                Spacer(minLength: 0)
            }
        }
        .erasedOnDisappear {
            sendTask?.cancel()
            sendTask = nil
            sending = false
        }
    }
}

struct SavedMenuPresetsSection: View {
    let draft: SettingsDraft
    @ViewState private var presetName = ""
    @ViewState private var showSaveField = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func summary(for entry: [String: Any]) -> String {
        let items = entry["items"] as? [[String: Any]] ?? []
        let count = items.filter { $0.string("metric") != Config.Menu.Item.runnerMetric }.count
        let layout = entry.string("layout") == "single" ? L("单行") : L("双行")
        var parts = [L("%d 项", count), layout]
        if let runner = entry.object("runner"), (runner["enabled"] as? Bool) == true {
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
                uiText(L("我的预设"), size: 11, weight: .semibold, style: .secondary)
                uiCaption(L("含动态图标，保存后可在菜单栏右键切换"), small: true)
            }

            if showSaveField {
                erasedHStack(spacing: 6) {
                    TextField(L("预设名称（如 工作 / 专注）"), text: $presetName)
                        .tickerTextField()
                        .font(.system(size: 11.5))
                        .onSubmit {
                            savePreset()
                            if presetName.isEmpty { showSaveField = false }
                        }
                    ActionButton(title: L("保存"), icon: "bookmark.fill", prominent: true) {
                        savePreset()
                        if presetName.isEmpty { showSaveField = false }
                    }
                    .erasedDisabled(trimmed.isEmpty)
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
                            .erasedTransition(.card, reduced: reduced)
                    }
                }
            }
        }
    }

    @inline(never)
    private func savedPresetRow(index i: Int, entry: [String: Any]) -> AnyView {
        let name = entry.string("name") ?? ""
        return CardBox(
            radius: 7.5,
            fill: Color(nsColor: .controlBackgroundColor).opacity(0.72),
            stroke: primaryInk(0.09),
            hPad: 8,
            vPad: 6
        ) {
            erasedHStack(spacing: 7) {
                uiIcon("bookmark.fill", size: 10.5, color: .accentColor)
                erasedVStack(alignment: .leading, spacing: 1) {
                    uiText(name, size: 11.5, weight: .semibold, lineLimit: 1)
                    uiCaption(summary(for: entry), small: true, lineLimit: 1)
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
                .erasedHelp(L("用当前菜单栏和动态图标更新此预设"))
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
enum ModalPanelGuard {
    private static var activeCount = 0
    private static var graceDeadline: TimeInterval = 0

    static var isPresenting: Bool { activeCount > 0 }

    static var isActive: Bool {
        activeCount > 0 || ProcessInfo.processInfo.systemUptime < graceDeadline
    }

    static func begin() {
        activeCount += 1
    }

    static func end() {
        activeCount = max(0, activeCount - 1)
        // Brief grace period while focus returns from out-of-process open/save panel or TCC prompt.
        graceDeadline = ProcessInfo.processInfo.systemUptime + 0.35
    }
}

@MainActor
@inline(never)
func presentModalPanel(_ panel: NSSavePanel, onOK: @escaping () -> Void) {
    guard !ModalPanelGuard.isPresenting else { return }
    let keyWindow = NSApp.keyWindow
    // Only attach sheets to regular titled windows (e.g. Dashboard). Attaching an XPC file
    // sheet to an NSPopover's _NSPopoverWindow clips to the popover and tears down the panel
    // if focus shifts during first-launch XPC warm-up or a macOS TCC folder permission prompt.
    let sheetHost: NSWindow? = keyWindow.flatMap { win in
        !(win is NSPanel) && win.styleMask.contains(.titled) ? win : nil
    }
    if let appearance = keyWindow?.effectiveAppearance {
        panel.appearance = appearance
    }
    ModalPanelGuard.begin()
    let finish: (NSApplication.ModalResponse) -> Void = { response in
        ModalPanelGuard.end()
        if response == .OK { onOK() }
        if let keyWindow, keyWindow.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            keyWindow.makeKeyAndOrderFront(nil)
        }
    }
    if let sheetHost {
        panel.beginSheetModal(for: sheetHost, completionHandler: finish)
    } else {
        let baseLevel = keyWindow?.level.rawValue ?? NSWindow.Level.modalPanel.rawValue
        panel.level = NSWindow.Level(rawValue: max(NSWindow.Level.modalPanel.rawValue, baseLevel + 1))
        panel.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
        NSApp.activate(ignoringOtherApps: true)
        panel.begin(completionHandler: finish)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        DispatchQueue.main.async {
            guard ModalPanelGuard.isPresenting else { return }
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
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
                    .fill(primaryInk(0.025))
                )
        }
    }
}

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

@inline(never)
func EditorIconButton(
    systemName: String,
    help: String,
    disabled: Bool = false,
    destructive: Bool = false,
    action: @escaping () -> Void
) -> AnyView {
    erasedPlainButton(action: action) {
        uiIcon(systemName, size: 10.5, color: disabled ? Color.secondary.opacity(0.35) : (destructive ? Color.red.opacity(0.8) : Color.secondary))
            .erasedFrame(width: 20, height: 20)
            .controlSurface(radius: 6, tint: destructive ? Color.red.opacity(0.10) : nil)
            .erasedContentRect()
    }
    .erasedDisabled(disabled)
    .erasedHelp(help)
}

@inline(never)
func ReorderStepButtons(
    index: Int,
    total: Int,
    onMove: @escaping (Int, Int) -> Void
) -> AnyView {
    erasedGroup {
        EditorIconButton(systemName: "chevron.up", help: L("上移"), disabled: index == 0) { onMove(index, index - 1) }
        EditorIconButton(systemName: "chevron.down", help: L("下移"), disabled: index + 1 == total) { onMove(index, index + 1) }
    }
}

@inline(__always)
func SettingsDivider(opacity: Double = 0.45) -> AnyView {
    uiDivider(opacity)
}

@inline(never)
func SettingsSwitch(
    isOn: Binding<Bool>,
    mini: Bool = true,
    accessibilityLabel: String? = nil
) -> AnyView {
    let toggle = Toggle("", isOn: isOn)
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(mini ? .mini : .small)
        .background {
            // Leave dragging, keyboard focus and accessibility to the native switch.
            AnyView(Color.clear)
                .controlSurface(tint: isOn.wrappedValue ? accentInk(0.22) : nil, interactive: false)
                .padding(-1.5)
                .allowsHitTesting(false)
        }
    if let accessibilityLabel {
        return AnyView(toggle.accessibilityLabel(accessibilityLabel))
    }
    return AnyView(toggle)
}

@inline(never)
func SettingsChevron(
    expanded: Bool,
    size: CGFloat = 10,
    color: Color? = nil,
    width: CGFloat? = nil,
    height: CGFloat? = nil
) -> AnyView {
    uiIcon("chevron.right", size: size, weight: .semibold, color: color ?? (expanded ? .accentColor : .secondary))
        .rotationEffect(.degrees(expanded ? 90 : 0))
        .erasedFrame(width: width, height: height)
}

@inline(never)
func SettingsDragHandle(help: String, size: CGFloat = 10.5) -> AnyView {
    uiIcon("line.3.horizontal", size: size, style: .tertiary)
        .erasedHelp(help)
}

@inline(never)
func SettingsInspectorButton(
    expanded: Bool,
    help: String,
    action: @escaping () -> Void
) -> AnyView {
    erasedPlainButton(action: action) {
        uiIcon("slider.horizontal.3", size: 10.5, weight: .medium, color: expanded ? .accentColor : .secondary)
            .erasedFrame(width: 22, height: 22)
            .controlSurface(radius: 5, fill: expanded ? accentInk(0.14) : .clear,
                            tint: expanded ? accentInk(0.18) : nil)
    }
    .erasedHelp(help)
}

@inline(never)
func SettingsFieldLabel(
    title: String,
    width: CGFloat,
    size: CGFloat = 11,
    weight: UIWeight = .regular
) -> AnyView {
    uiText(title, size: size, weight: weight, style: .secondary)
        .erasedFrame(width: width, alignment: .leading)
}

@inline(never)
func SettingsNumberField(
    placeholder: String,
    text: Binding<String>,
    width: CGFloat = 48
) -> AnyView {
    AnyView(TextField(placeholder, text: text)
        .tickerTextField()
        .erasedFrame(width: width)
        .monospacedDigit())
}

@inline(never)
func MetricOperatorPicker(selection: Binding<String>) -> AnyView {
    Picker(L("条件"), selection: selection) {
        ForEach([">", ">=", "==", "!=", "<=", "<"], id: \.self) { Text($0).tag($0) }
    }
    .labelsHidden()
    .erasedFrame(width: 62)
}

@inline(never)
func SettingsDurationControls(
    value: Binding<Double>,
    fieldWidth: CGFloat,
    hint: String,
    smallHint: Bool = true,
    spacing: CGFloat = 5
) -> AnyView {
    erasedHStack(spacing: spacing) {
        DoubleTextField(placeholder: "0", value: value, width: fieldWidth)
        Stepper("", value: value, in: 0...3600, step: 5).labelsHidden()
        uiCaption(hint, small: smallHint, style: .tertiary)
    }
}

@inline(never)
func RemovableChipPill(
    title: String,
    accented: Bool = false,
    onRemove: (() -> Void)? = nil
) -> AnyView {
    erasedHStack(spacing: 4) {
        uiText(title, size: 11.5, weight: .medium, monospacedDigit: true)
        if let onRemove {
            erasedPlainButton(action: onRemove) {
                uiIcon("xmark", size: 8.5, weight: .bold, style: .secondary)
            }
        }
    }
    .padding(horizontal: accented ? 9 : 8, vertical: 4)
    .controlSurface(
        fill: accented ? accentInk(0.13) : primaryInk(0.06),
        stroke: accented ? accentInk(0.32) : primaryInk(0.10),
        tint: accented ? accentInk(0.14) : nil
    )
}

struct SlidingTrackHighlight: View {
    let count: Int
    let selectedIndex: Int
    let spacing: CGFloat
    var surface = AnyView(SegmentSurface(radius: 5.5, selected: true)
        .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5))
    var keyboardTriggered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(GeometryReader { geo in
            let slots = max(1, count)
            let slotWidth = max(1, (geo.size.width - spacing * CGFloat(slots - 1)) / CGFloat(slots))
            surface
                .erasedFrame(width: slotWidth, height: geo.size.height)
                .offset(x: CGFloat(selectedIndex) * (slotWidth + spacing))
                .erasedAnimation(reduced ? nil : PanelMotion.tactile(reduced: reduced, keyboard: keyboardTriggered), value: selectedIndex)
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
) -> AnyView {
    let ctrl = Color(nsColor: .controlBackgroundColor)
    let fill: Color
    let stroke: Color
    switch tone {
    case .accent:
        fill = expanded ? ctrl.opacity(0.95) : accentInk(hovered ? 0.085 : 0.045)
        stroke = dropTargeted ? Color.accentColor : accentInk(expanded ? 0.48 : (hovered ? 0.36 : 0.22))
    case .muted:
        fill = expanded ? ctrl.opacity(0.92) : ctrl.opacity(0.30)
        stroke = dropTargeted ? Color.accentColor : (expanded ? accentInk(0.4) : primaryInk(0.04))
    case .standard:
        fill = expanded ? ctrl.opacity(0.92) : ctrl.opacity(hovered ? 0.76 : 0.60)
        stroke = dropTargeted ? Color.accentColor : (expanded ? accentInk(0.4) : primaryInk(hovered ? 0.15 : 0.085))
    }
    let lineWidth: CGFloat = dropTargeted ? 1.5 : (tone == .accent ? 0.9 : 0.75)
    return CardBox(
        erasedRadius: radius,
        fill: fill,
        stroke: stroke,
        lineWidth: lineWidth,
        content: erasedVStack(alignment: .leading, spacing: 0) {
            header
            if let drawer {
                _expandableCardDrawer(isExpanded: expanded, radius: radius, padding: drawerPadding, content: drawer)
            }
        }
        .erasedMotion(.micro, reduced: reduced, value: hovered)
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
    fixVertical: Bool,
    isDropTarget: Bool,
    updateDropTarget: @escaping (Bool?) -> Void,
    allPayloads: @escaping () -> [String],
    onMove: @escaping (Int, Int) -> Void
) -> AnyView {
    let sized = fixVertical ? AnyView(content.fixedSize(horizontal: false, vertical: true)) : content
    return AnyView(sized
        // Move the entire row when a preceding inspector opens or closes.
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
    func settingsScrollHover(isHovered: Binding<Bool>) -> AnyView {
        _settingsScrollHover(AnyView(self)) { over in
            if isHovered.wrappedValue != over { isHovered.wrappedValue = over }
        }
    }

    @inline(__always)
    func settingsScrollHover<ID: Equatable>(_ id: ID, hovered: Binding<ID?>) -> AnyView {
        _settingsScrollHover(AnyView(self)) { over in
            if over { hovered.wrappedValue = id }
            else if hovered.wrappedValue == id { hovered.wrappedValue = nil }
        }
    }

    @inline(__always)
    func settingsReorderable<ID: Equatable>(
        id: ID,
        payload: String,
        dragTitle: String,
        dragIcon: String = "line.3.horizontal",
        elevated: Bool,
        fixVertical: Bool = true,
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
            fixVertical: fixVertical,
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
    let isActive: () -> Bool
    let onRecordingChanged: (Bool) -> Void
    @ViewState private var recording = false
    @ViewState private var monitor: Any?
    @ViewState private var clickMonitor: Any?
    @ViewState private var hint: String?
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
        return erasedVStack(alignment: .leading, spacing: 6) {
            erasedHStack(spacing: 8) {
                erasedPlainButton {
                    if recording { stopRecording() } else { startRecording() }
                } label: {
                    erasedHStack(spacing: 5) {
                        if recording {
                            uiDot(.accentColor, size: 7)
                            uiText(L("按下组合键（Esc 取消）"), size: 12, weight: .medium, color: .accentColor)
                        } else if tokens.isEmpty {
                            uiText(L("点击录制快捷键"), size: 12, style: .secondary)
                        } else {
                            ForEach(Array(tokens.enumerated()), id: \.offset) { _, badge in
                                uiText(badge, size: 11.5, weight: .semibold)
                                    .padding(horizontal: 6, vertical: 2.5)
                                    .cardSurface(radius: 5, fill: primaryInk(0.08), stroke: primaryInk(0.14), lineWidth: 0.5)
                            }
                        }
                        Spacer(minLength: 4)
                        if !recording && !tokens.isEmpty {
                            uiCaption(L("更改"))
                        }
                    }
                    .padding(horizontal: 10, vertical: 7)
                    .controlSurface(
                        radius: 8,
                        fill: recording ? accentInk(0.08) : Color(nsColor: .textBackgroundColor).opacity(0.7),
                        stroke: recording ? Color.accentColor : (!isValid ? Color.red.opacity(0.6) : primaryInk(0.12)),
                        lineWidth: recording ? 1.25 : 0.75, tint: recording ? accentInk(0.14) : nil
                    )
                }

                if !spec.isEmpty {
                    erasedPlainButton {
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            stopRecording()
                            spec = ""
                            hint = nil
                        }
                    } label: {
                        uiIcon("xmark.circle.fill", size: 13, style: .secondary)
                    }
                    .erasedTransition(.badge, reduced: reduced)
                    .erasedHelp(L("停用全局快捷键"))
                }
            }

            if let hint {
                uiText(hint, size: 11, color: .orange)
                    .erasedTransition()
            } else if !isValid {
                uiText(L("当前快捷键「%@」格式不受支持，请重新录制。", spec), size: 11, color: .red)
                    .erasedTransition()
            }
        }
        .erasedMotion(.quick, reduced: reduced, value: recording)
        .erasedMotion(.quick, reduced: reduced, value: spec.isEmpty)
        .erasedMotion(.quick, reduced: reduced, value: hint)
        .onChange(of: recording && !isActive()) { _, cancel in
            if cancel { stopRecording() }
        }
        .erasedOnDisappear { stopRecording() }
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
