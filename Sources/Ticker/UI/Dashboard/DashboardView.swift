import AppKit
import SwiftUI

struct DashboardView: View {
    unowned let controller: DashboardWindowController
    @ObservedObject var model: DashboardModel
    let telemetry: DashboardTelemetry
    let onSelectPage: (DashboardPage, Bool) -> Void
    let onInspectMetric: (String) -> Void
    let onReturnFromHistory: () -> Void
    let onInspectProcesses: (ProcessSort) -> Void
    let onRecordingHotkey: (Bool) -> Void
    let onPreviewTheme: (String) -> Void
    let onClearHistoryCache: () async throws -> Void
    let onSaved: () -> Void

    @Namespace private var tabNamespace
    @State private var hoveredTab: DashboardPage?
    @StateObject private var hoverState = DashboardHoverState()
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let scheme = model.colorScheme
        ZStack {
            WindowGlassBackground()
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topNavigationBar(scheme: scheme)
                Divider().opacity(0.38)

                let activeIssue = (model.page != .settings && !(model.issue?.isEmpty ?? true)) ? model.issue : nil
                StagedDisclosure(isExpanded: activeIssue != nil) {
                    if let issue = activeIssue {
                        IssueBanner(message: issue, actionTitle: L("查看设置")) {
                            onSelectPage(.settings, false)
                        }
                        .padding(.horizontal, 22)
                        .padding(.top, 10)
                    }
                }

                stageContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .clipped()
                    .background(DashboardPalette.canvasTint(scheme))
            }
        }
        .id(l10n.revision)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, scheme)
        .preferredColorScheme(scheme)
        .focusEffectDisabled()
    }

    // MARK: - Top Navigation Bar (Clean, Centered Tabs Aligned with Traffic Lights)

    private func topNavigationBar(scheme: ColorScheme) -> some View {
        let isDark = scheme == .dark
        return ZStack {
            HStack(spacing: 4) {
                ForEach(DashboardPage.allCases) { item in
                    topTabButton(item, isDark: isDark)
                }
            }

            HStack(spacing: 8) {
                Text("Ticker")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .padding(.leading, 80)

                Spacer(minLength: 16)

                if model.page != .dashboard && model.isPinned {
                    Button {
                        withAnimation(PanelMotion.tactile(reduced: reduced)) { model.isPinned = false }
                    } label: {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 24, height: 24)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TactilePressStyle(scale: 0.94))
                    .transition(PanelMotion.badge(reduced: reduced))
                    .help(L("取消窗口置顶"))
                }
            }
            .animation(PanelMotion.tactile(reduced: reduced), value: model.page != .dashboard && model.isPinned)
            .padding(.trailing, 14)
        }
        .frame(height: DashboardWindow.topBarHeight)
        .background(DashboardPalette.chromeTint(scheme))
    }

    private func topTabButton(_ item: DashboardPage, isDark: Bool) -> some View {
        let selected = model.page == item
        let hovered = hoveredTab == item && !selected
        let dirty = item == .settings && controller.hasDirtySettings
        let titleColor: Color = selected ? .primary : (hovered ? .primary.opacity(0.85) : .secondary)

        return Button {
            onSelectPage(item, false)
        } label: {
            HStack(spacing: 5) {
                Text(item.title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(titleColor)
                if dirty {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5, height: 5)
                        .transition(PanelMotion.badge(reduced: reduced))
                }
            }
            .animation(PanelMotion.micro(reduced: reduced), value: dirty)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(Color.primary.opacity(isDark ? 0.14 : 0.085))
                        .matchedGeometryEffect(id: "dash-top-tab", in: tabNamespace)
                } else if hovered {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                }
            }
            .animation(PanelMotion.tactile(reduced: reduced), value: model.page)
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(item.shortcut, modifiers: .command)
        .onHover { over in hoveredTab = over ? item : (hoveredTab == item ? nil : hoveredTab) }
        .help("\(item.title) (⌘\(item.shortcut.character))")
    }

    // MARK: - Page Stage

    @ViewBuilder
    private var stageContent: some View {
        let transition = PanelMotion.slide(direction: model.direction, distance: 12, reduced: reduced)
        ZStack(alignment: .topLeading) {
            pageBody(for: model.page)
                .id(model.page)
                .transition(transition)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(PanelMotion.stage(reduced: reduced, keyboard: model.keyboardTriggered), value: model.page)
    }

    @ViewBuilder
    private func pageBody(for page: DashboardPage) -> some View {
        switch page {
        case .dashboard:
            DashboardOverviewPage(
                controller: controller,
                model: model,
                telemetry: telemetry,
                hoverState: hoverState,
                onInspectMetric: onInspectMetric,
                onViewProcesses: { onInspectProcesses(.cpu) }
            )
        case .processes:
            ProcessesSubView(model: controller.ensureProcesses())
                .padding(.horizontal, 6)
                .padding(.vertical, 10)
        case .ports:
            PortSubView(model: controller.ensurePorts())
                .padding(.horizontal, 6)
                .padding(.vertical, 10)
        case .history:
            HistoryView(
                model: controller.ensureHistory(),
                originMetric: model.historyOriginMetric,
                metricNamespace: tabNamespace,
                onReturnToMetrics: model.historyOriginMetric == nil ? nil : onReturnFromHistory
            )
            .padding(6)
        case .settings:
            let (draft, preview) = controller.ensureSettings()
            SettingsView(
                draft: draft,
                previewSamples: preview,
                onRecordingHotkey: onRecordingHotkey,
                onPreviewTheme: onPreviewTheme,
                onClearHistoryCache: onClearHistoryCache,
                onSaved: onSaved
            )
        }
    }
}

// MARK: - Overview Page (Translucent Borderless Layout + Floating Hover Inspector)

private struct DashboardOverviewPage: View {
    unowned let controller: DashboardWindowController
    @ObservedObject var model: DashboardModel
    let telemetry: DashboardTelemetry
    let hoverState: DashboardHoverState
    let onInspectMetric: (String) -> Void
    let onViewProcesses: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                DashboardDeviceStrip(
                    chip: model.chip,
                    telemetry: telemetry,
                    curveWindow: model.curveWindow,
                    isPaused: model.isPaused,
                    isPinned: model.isPinned,
                    showProcesses: model.showProcesses,
                    onSelectWindow: { sec in
                        withAnimation(PanelMotion.tactile(reduced: reduced)) {
                            model.curveWindow = sec
                        }
                    },
                    onTogglePause: {
                        withAnimation(PanelMotion.tactile(reduced: reduced)) {
                            model.isPaused.toggle()
                        }
                    },
                    onToggleProcesses: {
                        withAnimation(PanelMotion.standard(reduced: reduced)) {
                            model.showProcesses.toggle()
                        }
                    },
                    onTogglePin: {
                        withAnimation(PanelMotion.tactile(reduced: reduced)) {
                            model.isPinned.toggle()
                        }
                    }
                )

                Divider().opacity(0.38)

                DashboardMainColumns(
                    telemetry: telemetry,
                    hoverState: hoverState,
                    curveWindow: model.curveWindow,
                    processorMode: model.processorMode,
                    onSelectProcessorMode: { mode in
                        withAnimation(PanelMotion.tactile(reduced: reduced)) {
                            model.processorMode = mode
                        }
                    },
                    onInspectMetric: onInspectMetric
                )

                Divider().opacity(0.38)

                DashboardBottomStripHost(
                    telemetry: telemetry,
                    hoverState: hoverState,
                    onInspectMetric: onInspectMetric
                )

                StagedDisclosure(isExpanded: model.showProcesses) {
                    VStack(alignment: .leading, spacing: 10) {
                        Divider().opacity(0.35)
                        DashboardOptionalProcessesStrip(
                            processes: controller.ensureProcesses(),
                            onViewAll: onViewProcesses
                        )
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .padding(.bottom, 34)
        }
        .overlay(alignment: .bottom) {
            DashboardFloatingInspectorPill(
                hover: hoverState,
                telemetry: telemetry,
                scheme: scheme
            )
        }
        .onDisappear {
            hoverState.target = nil
        }
    }
}

// MARK: - Device Identity & Unified Animated Control Bar

private struct DashboardDeviceStrip: View {
    let chip: ChipProfile
    @ObservedObject var telemetry: DashboardTelemetry
    let curveWindow: Int
    let isPaused: Bool
    let isPinned: Bool
    let showProcesses: Bool
    let onSelectWindow: (Int) -> Void
    let onTogglePause: () -> Void
    let onToggleProcesses: () -> Void
    let onTogglePin: () -> Void

    @Namespace private var windowNamespace
    @State private var hoveredWindow: Int?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var statusText: String {
        let vals = telemetry.snapshot?.values ?? [:]
        let hasBattery = vals["battery.pct"] != nil
        if hasBattery {
            let state = Int(vals["battery.state"] ?? 0)
            let prefix: String = state == 1 ? L("充电中") : (state == 2 ? L("电源供电") : L("使用电池"))
            if let mins = vals["battery.time"], mins > 0 {
                return "\(prefix) \(L10n.duration(Int(mins.rounded()) * 60))"
            }
            return prefix
        }
        return L("运行 %@", L10n.duration(OverviewExtras.systemUptimeSeconds()))
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(chip.brand)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(chip.specLine)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text("·")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)

                Text(statusText)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)

            Spacer(minLength: 12)

            HStack(spacing: 6) {
                windowSelector

                Rectangle()
                    .fill(Color.primary.opacity(0.11))
                    .frame(width: 1, height: 13)
                    .padding(.horizontal, 1)

                DashboardActionPill(
                    icon: isPaused ? "play.fill" : "pause.fill",
                    label: isPaused ? L("继续") : L("暂停"),
                    active: isPaused,
                    tint: .orange,
                    help: L("暂停或恢复实时数据刷新"),
                    action: onTogglePause
                )

                DashboardActionPill(
                    icon: showProcesses ? "list.bullet.rectangle.fill" : "list.bullet.rectangle",
                    label: L("进程"),
                    active: showProcesses,
                    tint: .accentColor,
                    help: L("在概览显示 Top 进程"),
                    action: onToggleProcesses
                )

                DashboardPinToggleButton(
                    isPinned: isPinned,
                    action: onTogglePin
                )
            }
        }
    }

    private var windowSelector: some View {
        HStack(spacing: 1) {
            windowOption(seconds: 60, title: "60s")
            windowOption(seconds: 300, title: "5m")
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055))
        )
    }

    private func windowOption(seconds: Int, title: String) -> some View {
        let active = (seconds <= 60) ? (curveWindow <= 60) : (curveWindow > 60)
        let hovered = hoveredWindow == seconds && !active
        let textColor: Color = active ? .primary : (hovered ? .primary.opacity(0.85) : .secondary)
        let activeFill: Color = scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.85)
        let shadowColor: Color = Color.black.opacity(scheme == .dark ? 0.18 : 0.06)

        return Button {
            onSelectWindow(seconds)
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: active ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(textColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(activeFill)
                            .shadow(color: shadowColor, radius: 2, y: 1)
                            .matchedGeometryEffect(id: "dash-win-thumb", in: windowNamespace)
                    } else if hovered {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.primary.opacity(0.045))
                    }
                }
                .animation(PanelMotion.tactile(reduced: reduced), value: curveWindow)
                .animation(PanelMotion.micro(reduced: reduced), value: hovered)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in
            hoveredWindow = over ? seconds : (hoveredWindow == seconds ? nil : hoveredWindow)
        }
    }
}

private struct DashboardActionPill: View {
    let icon: String
    let label: String
    let active: Bool
    let tint: Color
    let help: String
    let action: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                Text(label)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                    .contentTransition(.numericText())
            }
            .foregroundStyle(active ? tint : (hovered ? .primary : .secondary))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(active ? tint.opacity(hovered ? 0.19 : 0.14) : Color.primary.opacity(hovered ? 0.085 : 0.045))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .strokeBorder(active ? tint.opacity(0.32) : Color.primary.opacity(hovered ? 0.10 : 0.05), lineWidth: 0.5)
                    )
            )
            .animation(PanelMotion.micro(reduced: reduced), value: (active ? 2 : 0) | (hovered ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.95))
        .onHover { hovered = $0 }
        .help(help)
    }
}

private struct DashboardPinToggleButton: View {
    let isPinned: Bool
    let action: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: action) {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isPinned ? Color.accentColor : (hovered ? .primary : .secondary))
                .rotationEffect(.degrees(isPinned ? 0 : 28))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(isPinned ? Color.accentColor.opacity(hovered ? 0.19 : 0.14) : Color.primary.opacity(hovered ? 0.085 : 0.045))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .strokeBorder(isPinned ? Color.accentColor.opacity(0.32) : Color.primary.opacity(hovered ? 0.10 : 0.05), lineWidth: 0.5)
                        )
                )
                .animation(PanelMotion.tactile(reduced: reduced), value: isPinned)
                .animation(PanelMotion.micro(reduced: reduced), value: hovered)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.92))
        .onHover { hovered = $0 }
        .help(isPinned ? L("取消窗口置顶") : L("窗口置顶"))
    }
}

// MARK: - Main 2-Column Borderless Telemetry Split

private struct DashboardMainColumns: View {
    @ObservedObject var telemetry: DashboardTelemetry
    let hoverState: DashboardHoverState
    let curveWindow: Int
    let processorMode: ProcessorDisplayMode
    let onSelectProcessorMode: (ProcessorDisplayMode) -> Void
    let onInspectMetric: (String) -> Void

    @Namespace private var procModeNamespace
    @State private var hoveredProcMode: ProcessorDisplayMode?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var processorModeToggle: some View {
        HStack(spacing: 1) {
            processorModeOption(.usage, title: "%")
            processorModeOption(.frequency, title: "MHz")
        }
        .padding(1.5)
        .background(
            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055))
        )
        .help(L("切换占用率与频率视图"))
    }

    private func processorModeOption(_ mode: ProcessorDisplayMode, title: String) -> some View {
        let active = processorMode == mode
        let hovered = hoveredProcMode == mode && !active
        let textColor: Color = active ? .primary : (hovered ? .primary.opacity(0.85) : .secondary)
        let activeFill: Color = scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.85)
        let shadowColor: Color = Color.black.opacity(scheme == .dark ? 0.18 : 0.06)

        return Button {
            onSelectProcessorMode(mode)
        } label: {
            Text(title)
                .font(.system(size: 10, weight: active ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(textColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(activeFill)
                            .shadow(color: shadowColor, radius: 1.5, y: 0.5)
                            .matchedGeometryEffect(id: "dash-proc-mode", in: procModeNamespace)
                    } else if hovered {
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(Color.primary.opacity(0.045))
                    }
                }
                .animation(PanelMotion.tactile(reduced: reduced), value: processorMode)
                .animation(PanelMotion.micro(reduced: reduced), value: hovered)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in
            hoveredProcMode = over ? mode : (hoveredProcMode == mode ? nil : hoveredProcMode)
        }
    }

    @inline(never)
    var body: some View {
        let snap = telemetry.snapshot
        let vals = snap?.values ?? [:]
        let recent = snap?.recent ?? [:]

        let cpuTotal = vals["cpu.usage"] ?? 0
        let hasClusters = vals["cpu.usage.p"] != nil && vals["cpu.usage.e"] != nil
        let perfUsage = vals["cpu.usage.p"] ?? cpuTotal
        let effUsage = vals["cpu.usage.e"] ?? cpuTotal
        let gpuUsage = vals["gpu.usage"] ?? 0

        let pFreqMHz = vals["cpu.freq.p"]
        let eFreqMHz = vals["cpu.freq.e"]
        let gFreqMHz = vals["gpu.freq"]
        let showFreq = processorMode == .frequency

        let sysPower = vals["battery.systemLoad"]
        let computePower = vals["power.total"]
        let cpuW = (vals["cpu.power"] ?? 0) / 1000
        let gpuW = (vals["gpu.power"] ?? 0) / 1000
        let aneW = (vals["ane.power"] ?? 0) / 1000

        let axisStart = curveWindow <= 60 ? "-60s" : "-5m"

        HStack(alignment: .top, spacing: 22) {
            // LEFT COLUMN: Processors (Borderless) + Unified Memory
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 8) {
                    Text(L("处理器"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    processorModeToggle
                    Spacer(minLength: 6)
                    Text("CPU \(Int(cpuTotal.rounded()))%")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 6)

                if hasClusters {
                    ProcessorClusterRow(
                        title: L("性能核"),
                        percent: perfUsage,
                        freqMHz: pFreqMHz,
                        showFrequency: showFreq,
                        freqMinCeiling: 2000,
                        corePercents: telemetry.perfCoreKeys.map { vals[$0] ?? 0 },
                        points: recent[showFreq ? "cpu.freq.p" : "cpu.usage.p"] ?? [],
                        accent: DashboardPalette.perfBlue(scheme),
                        onHoverChange: { hoverState.set(.perfCores, hovering: $0) },
                        onTap: { onInspectMetric(showFreq ? "cpu.freq.p" : "cpu.usage.p") }
                    )

                    Divider().opacity(0.32)

                    ProcessorClusterRow(
                        title: L("能效核"),
                        percent: effUsage,
                        freqMHz: eFreqMHz,
                        showFrequency: showFreq,
                        freqMinCeiling: 1500,
                        corePercents: telemetry.effCoreKeys.map { vals[$0] ?? 0 },
                        points: recent[showFreq ? "cpu.freq.e" : "cpu.usage.e"] ?? [],
                        accent: DashboardPalette.effMint(scheme),
                        onHoverChange: { hoverState.set(.effCores, hovering: $0) },
                        onTap: { onInspectMetric(showFreq ? "cpu.freq.e" : "cpu.usage.e") }
                    )
                } else {
                    ProcessorClusterRow(
                        title: "CPU",
                        percent: cpuTotal,
                        freqMHz: vals["cpu.freq"] ?? pFreqMHz ?? eFreqMHz,
                        showFrequency: showFreq,
                        freqMinCeiling: 2000,
                        corePercents: telemetry.coreKeys.map { vals[$0] ?? 0 },
                        points: recent[showFreq ? "cpu.freq" : "cpu.usage"] ?? [],
                        accent: DashboardPalette.perfBlue(scheme),
                        onHoverChange: { hoverState.set(.cpu, hovering: $0) },
                        onTap: { onInspectMetric(showFreq ? "cpu.freq" : "cpu.usage") }
                    )
                }

                Divider().opacity(0.32)

                ProcessorClusterRow(
                    title: "GPU",
                    percent: gpuUsage,
                    freqMHz: gFreqMHz,
                    showFrequency: showFreq,
                    freqMinCeiling: 1000,
                    corePercents: [],
                    points: recent[showFreq ? "gpu.freq" : "gpu.usage"] ?? [],
                    accent: DashboardPalette.gpuLavender(scheme),
                    onHoverChange: { hoverState.set(.gpu, hovering: $0) },
                    onTap: { onInspectMetric(showFreq ? "gpu.freq" : "gpu.usage") }
                )

                HStack {
                    Text(axisStart)
                    Spacer()
                    Text(L("现在"))
                }
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundStyle(.tertiary)
                .padding(.leading, 114)
                .padding(.trailing, 42)
                .padding(.top, 2)
                .padding(.bottom, 12)

                DashboardMemorySection(
                    snapshot: snap,
                    onHoverChange: { hoverState.set(.memory, hovering: $0) },
                    onInspect: onInspectMetric
                )
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)

            Divider().opacity(0.4)

            // RIGHT COLUMN: Power Curves (Borderless) + CPU / GPU / ANE Inline
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L("功耗"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 6)
                    Text(L("均值 / 峰值"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 6)

                if sysPower != nil {
                    PowerChartRow(
                        title: L("整机功耗"),
                        currentWatts: sysPower,
                        points: recent["battery.systemLoad"] ?? [],
                        valueColor: .primary,
                        stroke: DashboardPalette.systemLine(scheme),
                        minCeiling: 15,
                        onHoverChange: { hoverState.set(.systemPower, hovering: $0) },
                        onTap: { onInspectMetric("battery.systemLoad") }
                    )
                    Divider().opacity(0.32)
                }

                PowerChartRow(
                    title: L("计算功耗"),
                    currentWatts: computePower,
                    points: recent["power.total"] ?? [],
                    valueColor: DashboardPalette.perfBlue(scheme),
                    stroke: DashboardPalette.perfBlue(scheme),
                    minCeiling: 10,
                    onHoverChange: { hoverState.set(.computePower, hovering: $0) },
                    onTap: { onInspectMetric("power.total") }
                )

                Divider().opacity(0.32)

                VStack(spacing: 5) {
                    InlinePowerRow(
                        label: "CPU",
                        watts: cpuW,
                        points: recent["cpu.power"] ?? [],
                        tint: DashboardPalette.perfBlue(scheme),
                        minCeiling: 10,
                        onHoverChange: { hoverState.set(.cpuPower, hovering: $0) },
                        onTap: { onInspectMetric("cpu.power") }
                    )
                    InlinePowerRow(
                        label: "GPU",
                        watts: gpuW,
                        points: recent["gpu.power"] ?? [],
                        tint: DashboardPalette.gpuLavender(scheme),
                        minCeiling: 2,
                        onHoverChange: { hoverState.set(.gpuPower, hovering: $0) },
                        onTap: { onInspectMetric("gpu.power") }
                    )
                    InlinePowerRow(
                        label: "ANE",
                        watts: aneW,
                        points: recent["ane.power"] ?? [],
                        tint: DashboardPalette.effMint(scheme),
                        minCeiling: 1,
                        onHoverChange: { hoverState.set(.anePower, hovering: $0) },
                        onTap: { onInspectMetric("ane.power") }
                    )

                    HStack {
                        Text(axisStart)
                        Spacer()
                        Text(L("现在"))
                    }
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 132)
                    .padding(.trailing, 40)
                    .padding(.top, 2)
                }
                .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct DashboardBottomStripHost: View {
    @ObservedObject var telemetry: DashboardTelemetry
    let hoverState: DashboardHoverState
    let onInspectMetric: (String) -> Void

    var body: some View {
        DashboardBottomModules(
            snapshot: telemetry.snapshot,
            hoverState: hoverState,
            onInspect: onInspectMetric
        )
    }
}
