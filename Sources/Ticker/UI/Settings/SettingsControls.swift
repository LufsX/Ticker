import AppKit
import Carbon
import ServiceManagement
import SwiftUI

struct FontWeightSelector: View {
    let currentWeight: MenuBarFontWeight
    let select: (MenuBarFontWeight) -> Void
    @Namespace private var weightNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MenuBarFontWeight.allCases) { weight in
                let active = currentWeight == weight
                Button {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { select(weight) }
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
        .background(SegmentSurface(radius: 7.5))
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

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2.5) {
                HStack(spacing: 5) {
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
            .padding(.horizontal, 8)
            .padding(.vertical, subtitle == nil ? 6.5 : 6)
            .cardSurface(
                radius: 7.5,
                fill: active
                    ? Color.accentColor.opacity(hovered ? 0.17 : 0.13)
                    : (hovered ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.045)),
                stroke: active
                    ? Color.accentColor.opacity(0.48)
                    : (hovered ? Color.accentColor.opacity(0.32) : Color.primary.opacity(0.08))
            )
            .animation(PanelMotion.quick(reduced: reduced), value: hovered)
            .animation(PanelMotion.quick(reduced: reduced), value: active)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

struct LoginItemSetting: View {
    @State private var status: SMAppService.Status = .notRegistered
    @State private var error: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var isRegistered: Bool {
        status == .enabled || status == .requiresApproval
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                SectionIconBadge(icon: "power", tint: .accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("登录时启动")).font(.system(size: 12.5, weight: .semibold))
                    Text(L("开机自动运行，切换即生效"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(get: { isRegistered }, set: setRegistered))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel(L("登录时启动"))
            }

            if status == .requiresApproval {
                HStack(spacing: 8) {
                    Text(L("需在系统设置中允许"))
                        .font(.caption).foregroundStyle(.secondary)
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
        }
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

struct AboutAndUpdatesView: View {
    @Binding var autoCheck: Bool
    @Binding var autoInstall: Bool
    @Binding var channel: String
    @Binding var mirror: String

    @ObservedObject private var updater = AppUpdater.shared
    @State private var copiedVersion = false
    @State private var copyResetTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var selectedChannel: UpdateChannel {
        UpdateChannel(rawValue: channel.lowercased()) ?? .stable
    }

    private var selectedMirror: UpdateMirror {
        UpdateMirror(rawValue: mirror.lowercased()) ?? .direct
    }

    private var autoCheckBinding: Binding<Bool> {
        Binding(
            get: { autoCheck },
            set: { on in
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    autoCheck = on
                }
            }
        )
    }

    private var channelBinding: Binding<String> {
        Binding(
            get: { channel },
            set: { next in
                guard next != channel else { return }
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    channel = next
                    updater.resetResult()
                }
            }
        )
    }

    private var mirrorHint: String? {
        switch selectedMirror {
        case .direct: return nil
        case .auto: return L("先尝试 GitHub，失败后依次尝试加速镜像")
        case .ghproxy, .ghfast, .etc: return L("优先使用所选镜像下载，失败时自动回退 GitHub")
        }
    }

    private var headerSubtitle: String {
        switch updater.state {
        case .idle, .upToDate, .failed:
            return L("原生轻量 macOS 菜单栏系统监视器")
        case .checking:
            return L("正在检查更新…")
        case .available(let release):
            return L("发现新版本 %@", release.version)
        case .downloading(let release, let mirrorName, _):
            return L("正在通过 %@ 下载 %@…", mirrorName, release.version)
        case .installing(let version):
            return L("正在校验并安装 %@…", version)
        case .readyToRelaunch(let version):
            return L("新版本 %@ 已就绪", version)
        }
    }

    @inline(never)
    var body: some View {
        let ver = AppVersion.current
        let labelWidth: CGFloat = L10n.resolved == .en ? 96 : 64
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 5) {
                            Button { copyVersion(ver.display) } label: {
                                HStack(spacing: 4) {
                                    Text(ver.display)
                                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.primary)
                                    Image(systemName: copiedVersion ? "checkmark" : "doc.on.doc")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(copiedVersion ? Color.green : Color.secondary.opacity(0.75))
                                        .contentTransition(.symbolEffect(.replace))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(L("复制版本号"))

                            headerStatusPill
                        }

                        Text(headerSubtitle)
                            .font(.caption2)
                            .foregroundStyle(subtitleColor)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)

                    primaryActionControl
                }

                StagedDisclosure(isExpanded: hasBanner) {
                    updateBanner
                        .padding(.top, 9)
                        .fixedSize(horizontal: false, vertical: true)
                        .geometryGroup()
                        .compositingGroup()
                }
            }

            Divider().opacity(0.45)

            VStack(alignment: .leading, spacing: 0) {
                SwitchRow(
                    title: L("自动检查更新"),
                    detail: L("每天最多检查一次，发现新版时提醒"),
                    isOn: autoCheckBinding
                )

                StagedDisclosure(isExpanded: autoCheck) {
                    VStack(alignment: .leading, spacing: 9) {
                        SwitchRow(
                            title: L("自动安装更新"),
                            detail: L("后台静默下载校验，空闲或关闭面板后自动重启生效"),
                            isOn: $autoInstall
                        )

                        FormRow(L("更新通道"), width: labelWidth, primary: true) {
                            ChoiceChipStrip(
                                choices: UpdateChannel.allCases.map { ($0.rawValue, $0.title) },
                                selection: channelBinding
                            )
                        }

                        HStack(alignment: .top, spacing: 8) {
                            Text(L("下载线路"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.primary)
                                .frame(width: labelWidth, alignment: .leading)
                                .padding(.top, 4)
                            VStack(alignment: .leading, spacing: 5) {
                                FlowChipRow(spacing: 5) {
                                    ForEach(UpdateMirror.allCases) { item in
                                        FilterChipButton(title: item.title, active: selectedMirror == item) {
                                            withAnimation(PanelMotion.quick(reduced: reduced)) {
                                                mirror = item.rawValue
                                            }
                                        }
                                    }
                                }
                                if let mirrorHint {
                                    Text(mirrorHint)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .transition(.opacity)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.top, 9)
                    .fixedSize(horizontal: false, vertical: true)
                    .geometryGroup()
                    .compositingGroup()
                }
            }
        }
        .animation(PanelMotion.snappy(reduced: reduced), value: hasBanner)
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }

    @ViewBuilder
    private var headerStatusPill: some View {
        if let status = headerStatus {
            StatusPill(text: status.text, color: status.color)
        }
    }

    private var headerStatus: (text: String, color: Color)? {
        switch updater.state {
        case .upToDate:
            return (L("已是最新"), .green)
        case .available(let release):
            return (release.isNightly ? "Nightly" : L("新版"), .accentColor)
        case .readyToRelaunch:
            return (L("已就绪"), .green)
        default:
            return nil
        }
    }

    private var subtitleColor: Color {
        switch updater.state {
        case .available: return .accentColor
        case .readyToRelaunch: return .green
        default: return .secondary
        }
    }

    private var hasBanner: Bool {
        switch updater.state {
        case .available, .downloading, .readyToRelaunch, .failed: return true
        default: return false
        }
    }

    @ViewBuilder
    private var primaryActionControl: some View {
        if let button = primaryActionButton {
            button
        } else {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.8)
        }
    }

    private var primaryActionButton: ActionButton? {
        switch updater.state {
        case .idle, .upToDate, .failed:
            return ActionButton(title: L("检查更新"), icon: "arrow.triangle.2.circlepath") {
                updater.check(channel: selectedChannel)
            }
        case .checking, .downloading:
            return ActionButton(title: L("取消"), icon: "xmark") {
                updater.cancel()
            }
        case .available(let release):
            let canInstall = updater.canInstallInPlace
            return ActionButton(
                title: canInstall ? L("更新并重启") : L("前往下载"),
                icon: canInstall ? "arrow.down.circle" : "arrow.up.right.square",
                prominent: true
            ) {
                updater.install(release, mirror: selectedMirror)
            }
        case .installing:
            return nil
        case .readyToRelaunch:
            return ActionButton(title: L("立即重启"), icon: "arrow.clockwise.circle", prominent: true) {
                updater.relaunchReadyUpdate()
            }
        }
    }

    private var updateBanner: some View {
        let tint: Color
        let muted: Bool
        switch updater.state {
        case .available: (tint, muted) = (.accentColor, false)
        case .readyToRelaunch: (tint, muted) = (.green, false)
        case .failed: (tint, muted) = (.orange, false)
        default: (tint, muted) = (.primary, true)
        }
        return updateBannerContent
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .cardSurface(
                radius: 7.5,
                fill: tint.opacity(muted ? 0.035 : 0.08),
                stroke: tint.opacity(muted ? 0.08 : 0.22)
            )
    }

    @ViewBuilder
    private var updateBannerContent: some View {
        switch updater.state {
        case .available(let release):
            HStack(spacing: 6) {
                Text("\(AppVersion.current.display) → \(release.version)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                ActionButton(title: L("发布页"), icon: "arrow.up.right.square", mini: true) {
                    NSWorkspace.shared.open(release.htmlURL)
                }
                ActionButton(title: L("重新检查"), icon: "arrow.triangle.2.circlepath", mini: true) {
                    updater.check(channel: selectedChannel)
                }
            }
        case .downloading(_, _, let progress):
            HStack(spacing: 8) {
                MiniProgressBar(fraction: Double(progress) / 100, tint: .accentColor)
                Text("\(progress)%")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 32, alignment: .trailing)
            }
        case .readyToRelaunch(let version):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.green)
                Text(L("关闭面板后将自动重启更新至 %@", version))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
        case .failed(let message, let releaseURL):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if let releaseURL {
                    ActionButton(title: L("前往下载"), icon: "arrow.up.right.square", mini: true) {
                        NSWorkspace.shared.open(releaseURL)
                    }
                }
            }
        default:
            EmptyView()
        }
    }

    private func copyVersion(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            copiedVersion = true
        }
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(PanelMotion.quick(reduced: reduced)) {
                copiedVersion = false
            }
        }
    }
}

struct TestNotificationControl: View {
    @State private var sending = false
    @State private var feedback: (ok: Bool, text: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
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
        }
    }
}

struct SavedMenuPresetsSection: View {
    @ObservedObject var draft: SettingsDraft
    @State private var presetName = ""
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

        VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(L("我的预设"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(L("同时保存菜单栏与动态图标，保存设置后可在状态栏右键快速切换"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                TextField(L("给当前方案起个名字，如 工作 / 专注"), text: $presetName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5))
                    .onSubmit(savePreset)
                Button(action: savePreset) {
                    Label(L("存为预设"), systemImage: "bookmark.fill")
                }
                .buttonStyle(TickerButtonStyle(prominent: true))
                .disabled(trimmed.isEmpty)
            }

            if !list.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(list.indices, id: \.self) { i in
                        let entry = list[i]
                        let name = entry["name"] as? String ?? ""
                        HStack(spacing: 7) {
                            Image(systemName: "bookmark.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(name)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .lineLimit(1)
                                Text(summary(for: entry))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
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
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .cardSurface(
                            radius: 7.5,
                            fill: Color(nsColor: .controlBackgroundColor).opacity(0.72),
                            stroke: Color.primary.opacity(0.09)
                        )
                        .transition(reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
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
func expandableCardDrawer(isExpanded: Bool, radius: CGFloat = 9, padding: CGFloat = 10, content: @escaping () -> AnyView) -> some View {
    StagedDisclosure(isExpanded: isExpanded) {
        VStack(alignment: .leading, spacing: 0) {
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
func settingsDragPill(_ title: String, icon: String = "line.3.horizontal") -> some View {
    Label(title, systemImage: icon)
        .font(.system(size: 11.5, weight: .medium))
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
        .scaleEffect(0.84)
}


// MARK: - Interactive Hotkey Recorder

struct HotkeyRecorderControl: View {
    @Binding var spec: String
    let onRecordingChanged: (Bool) -> Void
    @State private var recording = false
    @State private var monitor: Any?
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    if recording { stopRecording() } else { startRecording() }
                } label: {
                    HStack(spacing: 5) {
                        if recording {
                            Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                            Text(L("按下组合键（Esc 取消）"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                        } else if tokens.isEmpty {
                            Text(L("点击录制快捷键"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(tokens.enumerated()), id: \.offset) { _, badge in
                                Text(badge)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .cardSurface(radius: 5, fill: Color.primary.opacity(0.08), stroke: Color.primary.opacity(0.14), lineWidth: 0.5)
                            }
                        }
                        Spacer(minLength: 4)
                        Text(recording ? L("录制中") : L("更改"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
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
                    .transition(reduced ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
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
        .onDisappear { stopRecording() }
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
    }

    private func stopRecording() {
        let wasRecording = recording
        recording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if wasRecording { onRecordingChanged(false) }
    }
}
