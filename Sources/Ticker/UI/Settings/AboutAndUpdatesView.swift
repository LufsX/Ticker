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

    private var isChecking: Bool {
        if case .checking = updater.state { return true }
        return false
    }

    private var actionStateKey: Int {
        switch updater.state {
        case .idle, .upToDate, .failed: return 0
        case .checking, .downloading: return 1
        case .available: return 2
        case .installing: return 3
        case .readyToRelaunch: return 4
        }
    }

    @inline(never)
    var body: AnyView {
        let ver = AppVersion.current
        let labelWidth: CGFloat = L10n.resolved == .en ? 96 : 64
        let status = headerStatus
        return AnyView(AnyView(VStack(alignment: .leading, spacing: 9) {
            headerSection(displayVersion: ver.display, status: status)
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
    private func headerSection(displayVersion: String, status: (text: String, color: Color)?) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    versionTitleRow(displayVersion: displayVersion, status: status)
                    headerSubtitleRow
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                primaryActionControl
                    .frame(minHeight: 26, alignment: .trailing)
                    .animation(PanelMotion.quick(reduced: reduced), value: actionStateKey)
            }

            StagedDisclosure(isExpanded: hasBanner) {
                if let bannerState = Self.isBannerState(updater.state) ? updater.state : ui.lastBannerState {
                    updateBanner(for: bannerState)
                        .padding(.top, 9)
                }
            }
        })
    }

    @inline(never)
    private func versionTitleRow(displayVersion: String, status: (text: String, color: Color)?) -> AnyView {
        AnyView(HStack(alignment: .center, spacing: 6) {
            Button { copyVersion(displayVersion) } label: {
                HStack(spacing: 4) {
                    Text(displayVersion)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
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

            if let status {
                StatusPill(text: status.text, color: status.color)
                    .layoutPriority(1)
                    .transition(PanelMotion.badge(reduced: reduced))
            }
        }
        .frame(height: 20, alignment: .leading)
        .animation(PanelMotion.quick(reduced: reduced), value: status?.text))
    }

    @inline(never)
    private var headerSubtitleRow: AnyView {
        AnyView(HStack(spacing: 5) {
            if isChecking {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.72)
                    .frame(width: 11, height: 11)
                    .transition(PanelMotion.badge(reduced: reduced))
            }
            Text(headerSubtitle)
                .font(.caption2)
                .foregroundStyle(subtitleColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .contentTransition(.opacity)
        }
        .frame(height: 15, alignment: .leading)
        .animation(PanelMotion.quick(reduced: reduced), value: headerSubtitle))
    }

    @inline(never)
    private func updateSourceControls(labelWidth: CGFloat) -> AnyView {
        let busy = updater.isBusy
        return AnyView(VStack(alignment: .leading, spacing: 9) {
            FormRow(L("更新通道"), width: labelWidth, primary: true) {
                ChoiceChipStrip(
                    choices: UpdateChannel.allCases.map { ($0.rawValue, $0.title) },
                    selection: channelBinding
                )
            }

            FormRow(L("下载线路"), width: labelWidth, primary: true, alignment: .top, labelTopPadding: 4) {
                VStack(alignment: .leading, spacing: 0) {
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
                            Text(hint)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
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
        return AnyView(VStack(alignment: .leading, spacing: 0) {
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

    private static func isBannerState(_ state: AppUpdater.State) -> Bool {
        switch state {
        case .available, .downloading, .readyToRelaunch, .failed: return true
        default: return false
        }
    }

    private var hasBanner: Bool {
        Self.isBannerState(updater.state)
    }

    private var primaryActionControl: AnyView {
        if let button = primaryActionButton {
            return AnyView(button)
        }
        return AnyView(
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.8)
        )
    }

    private var primaryActionButton: ActionButton? {
        switch updater.state {
        case .idle, .upToDate, .failed:
            return ActionButton(title: L("检查更新"), icon: "arrow.triangle.2.circlepath") {
                updater.check(channel: selectedChannel, mirror: selectedMirror)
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
            erasedRadius: 7.5,
            fill: tint.opacity(muted ? 0.035 : 0.08),
            stroke: tint.opacity(muted ? 0.08 : 0.22),
            hPad: 8,
            vPad: 6,
            content: updateBannerContent(for: state)
        )
    }

    @inline(never)
    private func updateBannerContent(for state: AppUpdater.State) -> AnyView {
        switch state {
        case .available(let release):
            return AnyView(HStack(spacing: 6) {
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
                    updater.check(channel: selectedChannel, mirror: selectedMirror)
                }
            })
        case .downloading(_, _, let progress):
            return AnyView(HStack(spacing: 8) {
                MiniProgressBar(fraction: Double(progress) / 100, tint: .accentColor)
                Text("\(progress)%")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 32, alignment: .trailing)
            })
        case .readyToRelaunch(let version):
            return statusBannerRow(
                icon: "checkmark.circle.fill",
                iconColor: .green,
                text: L("关闭面板后将自动重启更新至 %@", version),
                textColor: .secondary,
                lineLimit: 1,
                releaseURL: nil
            )
        case .failed(let message, let releaseURL):
            return statusBannerRow(
                icon: "exclamationmark.triangle.fill",
                iconColor: .orange,
                text: message,
                textColor: .orange,
                lineLimit: 2,
                releaseURL: releaseURL
            )
        default:
            return AnyView(EmptyView())
        }
    }

    @inline(never)
    private func statusBannerRow(
        icon: String,
        iconColor: Color,
        text: String,
        textColor: Color,
        lineLimit: Int,
        releaseURL: URL?
    ) -> AnyView {
        AnyView(HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10.5))
                .foregroundStyle(iconColor)
            Text(text)
                .font(.caption)
                .foregroundStyle(textColor)
                .lineLimit(lineLimit)
                .truncationMode(lineLimit == 1 ? .middle : .tail)
            Spacer(minLength: lineLimit == 1 ? 0 : 4)
            if let releaseURL {
                ActionButton(title: L("前往下载"), icon: "arrow.up.right.square", mini: true) {
                    NSWorkspace.shared.open(releaseURL)
                }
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
