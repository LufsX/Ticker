import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
private final class AboutUIState {
    var copiedVersion = false
    var copyResetTask: Task<Void, Never>?
    var lastBannerState: AppUpdater.State?
    var lastMirrorHint: String?
}

struct AboutAndUpdatesView: View {
    @Binding var autoCheck: Bool
    @Binding var autoInstall: Bool
    @Binding var channel: String
    @Binding var mirror: String

    @ObservedObject private var updater = AppUpdater.shared
    @ViewState private var ui = AboutUIState()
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
                withAnimation(PanelMotion.standard(reduced: reduced)) {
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
                withAnimation(PanelMotion.standard(reduced: reduced)) {
                    channel = next
                    updater.resetResult()
                }
            }
        )
    }

    private var mirrorHint: String? {
        switch selectedMirror {
        case .direct: return nil
        case .auto: return L("自动选择可用线路")
        case .ghproxy, .ghfast, .etc: return L("优先使用所选镜像下载，失败时自动回退 GitHub")
        }
    }

    private static func formatAssetSize(_ bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var isChecking: Bool {
        if case .checking = updater.state { return true }
        return false
    }

    private var isUpToDate: Bool {
        if case .upToDate = updater.state { return true }
        return false
    }

    private var headerSubtitle: String {
        isChecking ? L("正在检查更新…") : L("原生轻量 macOS 菜单栏系统监视器")
    }

    private var headerActionKey: Int {
        switch updater.state {
        case .idle, .upToDate, .failed: return 0
        case .available, .readyToRelaunch: return 1
        case .checking, .downloading: return 2
        case .installing: return 3
        }
    }

    private var bannerStateKey: Int {
        switch updater.state {
        case .available: return 1
        case .downloading: return 2
        case .installing: return 3
        case .readyToRelaunch: return 4
        case .failed: return 5
        default: return 0
        }
    }

    private static func isBannerState(_ state: AppUpdater.State) -> Bool {
        switch state {
        case .available, .downloading, .installing, .readyToRelaunch, .failed: return true
        default: return false
        }
    }

    private var hasBanner: Bool {
        Self.isBannerState(updater.state)
    }

    @inline(never)
    var body: AnyView {
        let ver = AppVersion.current
        let labelWidth: CGFloat = L10n.resolved == .en ? 96 : 64
        return AnyView(erasedVStack(alignment: .leading, spacing: 9) {
            headerSection(displayVersion: ver.display)
            SettingsDivider()
            updateSourceControls(labelWidth: labelWidth)
            SettingsDivider()
            autoUpdateControls
        }
        .onReceive(updater.$state) { next in
            if Self.isBannerState(next) {
                ui.lastBannerState = next
            }
        }
        .onAppear {
            if Self.isBannerState(updater.state) { ui.lastBannerState = updater.state }
            if let hint = mirrorHint { ui.lastMirrorHint = hint }
        }
        .onChange(of: mirror) { _, _ in
            if let hint = mirrorHint { ui.lastMirrorHint = hint }
        }
        .onDisappear {
            ui.copyResetTask?.cancel()
            ui.copyResetTask = nil
        })
    }

    @inline(never)
    private func headerSection(displayVersion: String) -> AnyView {
        erasedVStack(alignment: .leading, spacing: 0) {
            erasedHStack(alignment: .center, spacing: 10) {
                erasedVStack(alignment: .leading, spacing: 2) {
                    versionTitleRow(displayVersion: displayVersion)
                    headerSubtitleRow
                }
                .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)

                headerActionControl
                    .erasedFlexFrame(minHeight: 26, alignment: .trailing)
                    .erasedMotion(.quick, reduced: reduced, value: headerActionKey)
            }

            StagedDisclosure(isExpanded: hasBanner) {
                if let bannerState = Self.isBannerState(updater.state) ? updater.state : ui.lastBannerState {
                    updateBanner(for: bannerState)
                        .erasedPadding(.top, 9)
                }
            }
            .erasedMotion(.standard, reduced: reduced, value: bannerStateKey)
        }
    }

    @inline(never)
    private func versionTitleRow(displayVersion: String) -> AnyView {
        erasedHStack(alignment: .center, spacing: 6) {
            erasedPlainButton { copyVersion(displayVersion) } label: {
                erasedHStack(spacing: 4) {
                    uiText(displayVersion, size: 11.5, weight: .semibold, design: .monospaced, lineLimit: 1, truncation: .middle)
                    Image(systemName: ui.copiedVersion ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(ui.copiedVersion ? Color.green : Color.secondary.opacity(0.75))
                        .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                }
                .erasedContentRect()
            }
            .erasedHelp(L("复制版本号"))

            if isUpToDate {
                StatusPill(text: L("已是最新"), color: .green)
                    .layoutPriority(1)
                    .erasedTransition(.badge, reduced: reduced)
            }
        }
        .erasedFrame(height: 20, alignment: .leading)
        .erasedMotion(.quick, reduced: reduced, value: isUpToDate)
    }

    @inline(never)
    private var headerSubtitleRow: AnyView {
        erasedHStack(spacing: 5) {
            if isChecking {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.72)
                    .erasedFrame(width: 11, height: 11)
                    .erasedTransition(.badge, reduced: reduced)
            }
            Text(headerSubtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .contentTransition(reduced ? .identity : .opacity)
        }
        .erasedFrame(height: 15, alignment: .leading)
        .erasedMotion(.quick, reduced: reduced, value: isChecking)
    }

    @inline(never)
    private var headerActionControl: AnyView {
        let title: String
        switch updater.state {
        case .idle, .upToDate, .failed: title = L("检查更新")
        case .available, .readyToRelaunch: title = L("重新检查")
        case .checking, .downloading:
            return ActionButton(title: L("取消"), icon: "xmark") { updater.cancel() }
        case .installing:
            return AnyView(EmptyView())
        }
        return ActionButton(title: title, icon: "arrow.triangle.2.circlepath") {
            updater.check(channel: selectedChannel, mirror: selectedMirror)
        }
    }

    @inline(never)
    private func updateBanner(for state: AppUpdater.State) -> AnyView {
        let tint: Color
        let muted: Bool
        switch state {
        case .available: (tint, muted) = (.accentColor, false)
        case .readyToRelaunch: (tint, muted) = (.green, false)
        case .failed: (tint, muted) = (.orange, false)
        default: (tint, muted) = (.primary, true)
        }
        return CardBox(
            erasedRadius: 8.5,
            fill: tint.opacity(muted ? 0.035 : 0.075),
            stroke: tint.opacity(muted ? 0.09 : 0.22),
            hPad: 10,
            vPad: 9,
            content: updateBannerContent(for: state)
        )
    }

    @inline(never)
    private func updateBannerContent(for state: AppUpdater.State) -> AnyView {
        switch state {
        case .available(let release):
            let canInstall = updater.canInstallInPlace
            return erasedVStack(alignment: .leading, spacing: 8) {
                erasedHStack(alignment: .center, spacing: 6) {
                    StatusPill(text: release.isNightly ? "Nightly" : L("新版"), color: .accentColor)
                    uiText(release.version, size: 11.5, weight: .semibold, design: .monospaced, lineLimit: 1, truncation: .middle)
                    Spacer(minLength: 6)
                    if let sizeText = Self.formatAssetSize(release.assetSize) {
                        uiText(sizeText, size: 10.5, weight: .medium, design: .monospaced, style: .secondary)
                            .erasedFixedSize()
                    }
                }

                if !release.notes.isEmpty {
                    erasedVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(release.notes.enumerated()), id: \.offset) { _, line in
                            uiCaption("• \(line)", lineLimit: 2)
                                .erasedFixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                erasedHStack(spacing: 6) {
                    if canInstall {
                        ActionButton(title: L("发布页"), icon: "arrow.up.right.square") {
                            NSWorkspace.shared.open(release.htmlURL)
                        }
                    }
                    ActionButton(title: L("跳过"), icon: "forward.end") {
                        updater.skip(release)
                    }
                    Spacer(minLength: 6)
                    ActionButton(
                        title: canInstall ? L("更新并重启") : L("前往下载"),
                        icon: canInstall ? "arrow.down.circle" : "arrow.up.right.square",
                        prominent: true
                    ) {
                        updater.install(release, mirror: selectedMirror)
                    }
                }
            }

        case .downloading(let release, let mirrorName, let progress):
            return erasedVStack(alignment: .leading, spacing: 6) {
                erasedHStack(spacing: 6) {
                    uiText(L("正在通过 %@ 下载 %@…", mirrorName, release.version), size: 11, style: .secondary, lineLimit: 1, truncation: .middle)
                    Spacer(minLength: 6)
                    uiText("\(progress)%", size: 10.5, weight: .medium, design: .monospaced, style: .secondary)
                        .erasedFixedSize()
                }
                MiniProgressBar(fraction: Double(progress) / 100, tint: .accentColor)
            }

        case .installing(let version):
            return erasedHStack(spacing: 7) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.72)
                    .erasedFrame(width: 13, height: 13)
                uiText(L("正在校验并安装 %@…", version), size: 11, style: .secondary, lineLimit: 1, truncation: .middle)
                Spacer(minLength: 0)
            }

        case .readyToRelaunch(let version):
            return erasedHStack(alignment: .center, spacing: 8) {
                erasedVStack(alignment: .leading, spacing: 3) {
                    erasedHStack(spacing: 6) {
                        StatusPill(text: L("已就绪"), color: .green)
                        uiText(version, size: 11.5, weight: .semibold, design: .monospaced, lineLimit: 1, truncation: .middle)
                    }
                    uiCaption(L("关闭面板后将自动重启生效"), small: true, lineLimit: 1)
                }
                .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)

                ActionButton(title: L("立即重启"), icon: "arrow.clockwise.circle", prominent: true) {
                    updater.relaunchReadyUpdate()
                }
            }

        case .failed(let message, let releaseURL):
            return erasedHStack(spacing: 7) {
                uiIcon("exclamationmark.triangle.fill", size: 11, color: .orange)
                uiText(message, size: 11, color: .orange, lineLimit: 2)
                    .erasedFixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if let releaseURL {
                    ActionButton(title: L("前往下载"), icon: "arrow.up.right.square") {
                        NSWorkspace.shared.open(releaseURL)
                    }
                }
            }

        default:
            return AnyView(EmptyView())
        }
    }

    @inline(never)
    private func updateSourceControls(labelWidth: CGFloat) -> AnyView {
        let busy = updater.isBusy
        return erasedVStack(alignment: .leading, spacing: 9) {
            FormRow(L("更新通道"), width: labelWidth, primary: true) {
                ChoiceChipStrip(
                    choices: UpdateChannel.allCases.map { ($0.rawValue, $0.title) },
                    selection: channelBinding
                )
            }

            FormRow(L("下载线路"), width: labelWidth, primary: true, alignment: .top, labelTopPadding: 4) {
                erasedVStack(alignment: .leading, spacing: 0) {
                    FlowChipRow(spacing: 5) {
                        ForEach(UpdateMirror.allCases) { item in
                            FilterChipButton(title: item.title, active: selectedMirror == item) {
                                withAnimation(PanelMotion.standard(reduced: reduced)) {
                                    mirror = item.rawValue
                                }
                            }
                        }
                    }
                    StagedDisclosure(isExpanded: mirrorHint != nil) {
                        if let hint = mirrorHint ?? ui.lastMirrorHint {
                            uiCaption(hint, small: true)
                                .erasedPadding(.top, 5)
                        }
                    }
                }
                .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .erasedDisabled(busy)
        .erasedOpacity(busy ? 0.55 : 1)
        .erasedMotion(.quick, reduced: reduced, value: busy)
    }

    @inline(never)
    private var autoUpdateControls: AnyView {
        let canInstall = updater.canInstallInPlace
        return erasedVStack(alignment: .leading, spacing: 0) {
            SwitchRow(
                title: L("自动检查更新"),
                detail: L("每天最多检查一次，发现新版时提醒"),
                isOn: autoCheckBinding
            )

            StagedDisclosure(isExpanded: autoCheck) {
                SwitchRow(
                    title: L("自动安装更新"),
                    detail: canInstall
                        ? L("后台静默下载校验，空闲或关闭面板后自动重启生效")
                        : L("当前运行位置不可写入，请移至「应用程序」目录后启用"),
                    isOn: canInstall ? $autoInstall : .constant(false)
                )
                .erasedDisabled(!canInstall)
                .erasedOpacity(canInstall ? 1 : 0.6)
                .erasedPadding(.top, 9)
            }
        }
    }

    private func copyVersion(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            ui.copiedVersion = true
        }
        ui.copyResetTask?.cancel()
        ui.copyResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(PanelMotion.quick(reduced: reduced)) {
                ui.copiedVersion = false
            }
        }
    }
}
