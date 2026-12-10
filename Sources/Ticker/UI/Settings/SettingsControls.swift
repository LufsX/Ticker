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
                Toggle("", isOn: Binding(get: { isRegistered }, set: setRegistered))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel(L("登录时启动"))
            }

            if status == .requiresApproval {
                erasedHStack(spacing: 8) {
                    settingsText(L("需在系统设置中允许"), font: .caption, style: .secondary)
                    Spacer()
                    Button(L("打开登录项"), action: SMAppService.openSystemSettingsLoginItems)
                        .buttonStyle(TickerButtonStyle(mini: true))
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
        return AnyView(erasedVStack(alignment: .leading, spacing: 6) {
            erasedHStack(spacing: 8) {
                Button {
                    guard !sending else { return }
                    sending = true
                    Task {
                        let res = await AlertNotifications.sendTestNotification()
                        sending = false
                        feedback = (res.ok, res.message)
                    }
                } label: {
                    Label(sending ? L("发送中…") : L("发送测试通知"), systemImage: "paperplane")
                }
                .buttonStyle(TickerButtonStyle())
                .disabled(sending)

                if let feedback {
                    Text(feedback.text)
                        .font(.caption)
                        .foregroundStyle(feedback.ok ? .green : .orange)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
        })
    }
}

struct SavedMenuPresetsSection: View {
    let draft: SettingsDraft
    @State private var presetName = ""
    @State private var showSaveField = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func summary(for entry: [String: Any]) -> String {
        let count = (entry["items"] as? [[String: Any]])?.count ?? 0
        let layout = (entry["layout"] as? String) == "single" ? L("单行") : L("双行")
        var parts = [L("%d 项", count), layout]
        if let runner = entry["runner"] as? [String: Any], (runner["enabled"] as? Bool) == true {
            let stateCount = (runner["states"] as? [[String: Any]])?.count ?? 0
            parts.append(stateCount > 0 ? L("动态图标 · %d 状态", stateCount) : L("动态图标"))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let list = draft.savedMenuPresets
        let trimmed = presetName.trimmingCharacters(in: .whitespacesAndNewlines)

        erasedVStack(alignment: .leading, spacing: 7) {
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
                    Button {
                        savePreset()
                        if presetName.isEmpty { showSaveField = false }
                    } label: {
                        Label(L("保存"), systemImage: "bookmark.fill")
                    }
                    .buttonStyle(TickerButtonStyle(prominent: true))
                    .disabled(trimmed.isEmpty)
                    ActionButton(title: L("取消")) {
                        presetName = ""
                        showSaveField = false
                    }
                }
            } else {
                HStack {
                    Button {
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            showSaveField = true
                        }
                    } label: {
                        Label(L("存为预设"), systemImage: "bookmark.fill")
                    }
                    .buttonStyle(TickerButtonStyle())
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
private func _expandableCardDrawer(isExpanded: Bool, radius: CGFloat, padding: CGFloat, content: @escaping () -> AnyView) -> StagedDisclosure {
    StagedDisclosure(isExpanded: isExpanded) {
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

@inline(__always)
func expandableCardDrawer<Content: View>(
    isExpanded: Bool,
    radius: CGFloat = 9,
    padding: CGFloat = 10,
    @ViewBuilder content: @escaping () -> Content
) -> StagedDisclosure {
    _expandableCardDrawer(isExpanded: isExpanded, radius: radius, padding: padding) {
        AnyView(content())
    }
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
        return AnyView(AnyView(erasedVStack(alignment: .leading, spacing: 6) {
            erasedHStack(spacing: 8) {
                Button {
                    if recording { stopRecording() } else { startRecording() }
                } label: {
                    AnyView(erasedHStack(spacing: 5) {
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
                    })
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
        })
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
