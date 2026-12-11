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
    @State private var ui = AboutUIState()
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
        return AnyView(AnyView(erasedVStack(alignment: .leading, spacing: 9) {
            headerSection(displayVersion: ver.display)
            SettingsDivider()
            updateSourceControls(labelWidth: labelWidth)
            SettingsDivider()
            autoUpdateControls
        })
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
        AnyView(erasedVStack(alignment: .leading, spacing: 0) {
            erasedHStack(alignment: .center, spacing: 10) {
                erasedVStack(alignment: .leading, spacing: 2) {
                    versionTitleRow(displayVersion: displayVersion)
                    headerSubtitleRow
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                headerActionControl
                    .frame(minHeight: 26, alignment: .trailing)
                    .animation(PanelMotion.quick(reduced: reduced), value: headerActionKey)
            }

            StagedDisclosure(isExpanded: hasBanner) {
                if let bannerState = Self.isBannerState(updater.state) ? updater.state : ui.lastBannerState {
                    updateBanner(for: bannerState)
                        .padding(.top, 9)
                }
            }
            .animation(PanelMotion.standard(reduced: reduced), value: bannerStateKey)
        })
    }

    @inline(never)
    private func versionTitleRow(displayVersion: String) -> AnyView {
        AnyView(erasedHStack(alignment: .center, spacing: 6) {
            Button { copyVersion(displayVersion) } label: {
                erasedHStack(spacing: 4) {
                    settingsText(displayVersion, font: .system(size: 11.5, weight: .semibold, design: .monospaced), style: .primary, lineLimit: 1)
                        .truncationMode(.middle)
                    Image(systemName: ui.copiedVersion ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(ui.copiedVersion ? Color.green : Color.secondary.opacity(0.75))
                        .contentTransition(.symbolEffect(.replace))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("复制版本号"))

            if isUpToDate {
                StatusPill(text: L("已是最新"), color: .green)
                    .layoutPriority(1)
                    .transition(PanelMotion.badge(reduced: reduced))
            }
        }
        .frame(height: 20, alignment: .leading)
        .animation(PanelMotion.quick(reduced: reduced), value: isUpToDate))
    }

    @inline(never)
    private var headerSubtitleRow: AnyView {
        AnyView(erasedHStack(spacing: 5) {
            if isChecking {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.72)
                    .frame(width: 11, height: 11)
                    .transition(PanelMotion.badge(reduced: reduced))
            }
            Text(headerSubtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .contentTransition(.opacity)
        }
        .frame(height: 15, alignment: .leading)
        .animation(PanelMotion.quick(reduced: reduced), value: isChecking))
    }

    @inline(never)
    private var headerActionControl: AnyView {
        switch updater.state {
        case .idle, .upToDate, .failed:
            return AnyView(ActionButton(title: L("检查更新"), icon: "arrow.triangle.2.circlepath") {
                updater.check(channel: selectedChannel, mirror: selectedMirror)
            })
        case .available, .readyToRelaunch:
            return AnyView(ActionButton(title: L("重新检查"), icon: "arrow.triangle.2.circlepath") {
                updater.check(channel: selectedChannel, mirror: selectedMirror)
            })
        case .checking, .downloading:
            return AnyView(ActionButton(title: L("取消"), icon: "xmark") {
                updater.cancel()
            })
        case .installing:
            return AnyView(EmptyView())
        }
    }

    @inline(never)
    private func updateBanner(for state: AppUpdater.State) -> CardBox {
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
            return AnyView(erasedVStack(alignment: .leading, spacing: 8) {
                erasedHStack(alignment: .center, spacing: 6) {
                    StatusPill(text: release.isNightly ? "Nightly" : L("新版"), color: .accentColor)
                    Text(release.version)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    if let sizeText = Self.formatAssetSize(release.assetSize) {
                        Text(sizeText)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }

                if !release.notes.isEmpty {
                    erasedVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(release.notes.enumerated()), id: \.offset) { _, line in
                            Text("• \(line)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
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
            })

        case .downloading(let release, let mirrorName, let progress):
            return AnyView(erasedVStack(alignment: .leading, spacing: 6) {
                erasedHStack(spacing: 6) {
                    Text(L("正在通过 %@ 下载 %@…", mirrorName, release.version))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text("\(progress)%")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                MiniProgressBar(fraction: Double(progress) / 100, tint: .accentColor)
            })

        case .installing(let version):
            return AnyView(erasedHStack(spacing: 7) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.72)
                    .frame(width: 13, height: 13)
                Text(L("正在校验并安装 %@…", version))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            })

        case .readyToRelaunch(let version):
            return AnyView(erasedHStack(alignment: .center, spacing: 8) {
                erasedVStack(alignment: .leading, spacing: 3) {
                    erasedHStack(spacing: 6) {
                        StatusPill(text: L("已就绪"), color: .green)
                        Text(version)
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(L("关闭面板后将自动重启生效"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                ActionButton(title: L("立即重启"), icon: "arrow.clockwise.circle", prominent: true) {
                    updater.relaunchReadyUpdate()
                }
            })

        case .failed(let message, let releaseURL):
            return AnyView(erasedHStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if let releaseURL {
                    ActionButton(title: L("前往下载"), icon: "arrow.up.right.square") {
                        NSWorkspace.shared.open(releaseURL)
                    }
                }
            })

        default:
            return AnyView(EmptyView())
        }
    }

    @inline(never)
    private func updateSourceControls(labelWidth: CGFloat) -> AnyView {
        let busy = updater.isBusy
        return AnyView(erasedVStack(alignment: .leading, spacing: 9) {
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
                            settingsText(hint, font: .caption2, style: .secondary)
                                .padding(.top, 5)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .disabled(busy)
        .opacity(busy ? 0.55 : 1)
        .animation(PanelMotion.quick(reduced: reduced), value: busy))
    }

    @inline(never)
    private var autoUpdateControls: AnyView {
        let canInstall = updater.canInstallInPlace
        return AnyView(erasedVStack(alignment: .leading, spacing: 0) {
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
                .disabled(!canInstall)
                .opacity(canInstall ? 1 : 0.6)
                .padding(.top, 9)
            }
        })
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
