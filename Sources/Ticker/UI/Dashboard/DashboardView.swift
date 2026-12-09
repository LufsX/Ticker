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
    let onSelectProcess: (ProcessRow) -> Void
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
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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

    @inline(never)
    private func topNavigationBar(scheme: ColorScheme) -> AnyView {
        let isDark = scheme == .dark
        return AnyView(HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                WindowDragArea()
                Text("Ticker")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .padding(.leading, 80)
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 4) {
                ForEach(DashboardPage.allCases) { item in
                    topTabButton(item, isDark: isDark)
                }
            }
            .fixedSize()

            HStack(spacing: 0) {
                WindowDragArea()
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
                    .padding(.trailing, 14)
                }
            }
            .animation(PanelMotion.tactile(reduced: reduced), value: model.page != .dashboard && model.isPinned)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: DashboardWindow.topBarHeight)
        .background(DashboardPalette.chromeTint(scheme)))
    }

    @inline(never)
    private func topTabButton(_ item: DashboardPage, isDark: Bool) -> AnyView {
        let selected = model.page == item
        let hovered = hoveredTab == item && !selected
        let dirty = item == .settings && controller.hasDirtySettings
        let titleColor: Color = selected ? .primary : (hovered ? .primary.opacity(0.85) : .secondary)

        return AnyView(Button {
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
        .help("\(item.title) (⌘\(item.shortcut.character))"))
    }

    // MARK: - Page Stage

    @inline(never)
    private var stageContent: AnyView {
        let transition = PanelMotion.slide(direction: model.direction, distance: 12, reduced: reduced)
        return AnyView(ZStack(alignment: .topLeading) {
            pageBody(for: model.page)
                .id(model.page)
                .transition(transition)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(PanelMotion.stage(reduced: reduced, keyboard: model.keyboardTriggered), value: model.page))
    }

    @inline(never)
    private func pageBody(for page: DashboardPage) -> AnyView {
        switch page {
        case .dashboard:
            return AnyView(DashboardOverviewPage(
                controller: controller,
                model: model,
                telemetry: telemetry,
                hoverState: hoverState,
                onInspectMetric: onInspectMetric,
                onViewProcesses: { onInspectProcesses(.cpu) },
                onSelectProcess: onSelectProcess
            ))
        case .processes:
            return AnyView(ProcessesSubView(model: controller.ensureProcesses(), windowMode: true))
        case .ports:
            return AnyView(PortSubView(model: controller.ensurePorts(), windowMode: true))
        case .history:
            return AnyView(HistoryView(
                model: controller.ensureHistory(),
                originMetric: model.historyOriginMetric,
                metricNamespace: tabNamespace,
                onReturnToMetrics: model.historyOriginMetric == nil ? nil : onReturnFromHistory,
                windowMode: true
            ))
        case .settings:
            let (draft, preview) = controller.ensureSettings()
            return AnyView(SettingsView(
                draft: draft,
                previewSamples: preview,
                onRecordingHotkey: onRecordingHotkey,
                onPreviewTheme: onPreviewTheme,
                onClearHistoryCache: onClearHistoryCache,
                onSaved: onSaved,
                windowMode: true
            ))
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
    let onSelectProcess: (ProcessRow) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var scrollTracker = ScrollRowHoverTracker()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                DashboardDeviceStrip(
                    chip: model.chip,
                    status: telemetry.status,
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

                VStack(alignment: .leading, spacing: 0) {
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
                                onViewAll: onViewProcesses,
                                onSelectProcess: onSelectProcess
                            )
                        }
                        .padding(.top, 11)
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .padding(.bottom, model.showProcesses ? 20 : 12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .trackScrollActivity(scrollTracker)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onAppear {
            scrollTracker.onScrollingChanged = { [weak hoverState, weak telemetry] scrolling in
                hoverState?.setScrolling(scrolling)
                telemetry?.setScrolling(scrolling)
            }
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

private struct DashboardMiniSegmented: View {
    let titles: [String]
    let selectedIndex: Int
    var fontSize: CGFloat = 10.5
    var padH: CGFloat = 7
    var padV: CGFloat = 3
    var outerPadding: CGFloat = 2
    var outerRadius: CGFloat = 7
    var thumbRadius: CGFloat = 5
    let onSelect: (Int) -> Void

    @Namespace private var thumbNamespace
    @State private var hovered: Int?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: some View {
        HStack(spacing: 1) {
            ForEach(titles.indices, id: \.self) { idx in
                let active = selectedIndex == idx
                let isHovered = hovered == idx && !active
                let textColor: Color = active ? .primary : (isHovered ? .primary.opacity(0.85) : .secondary)
                let activeFill: Color = scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.85)
                let shadowColor: Color = Color.black.opacity(scheme == .dark ? 0.18 : 0.06)

                Button {
                    onSelect(idx)
                } label: {
                    AnyView(Text(titles[idx])
                        .font(.system(size: fontSize, weight: active ? .semibold : .medium).monospacedDigit())
                        .foregroundStyle(textColor)
                        .padding(.horizontal, padH)
                        .padding(.vertical, padV))
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: thumbRadius, style: .continuous)
                                    .fill(activeFill)
                                    .shadow(color: shadowColor, radius: 1.8, y: 0.8)
                                    .matchedGeometryEffect(id: "seg-thumb", in: thumbNamespace)
                            } else if isHovered {
                                RoundedRectangle(cornerRadius: thumbRadius, style: .continuous)
                                    .fill(Color.primary.opacity(0.045))
                            }
                        }
                        .animation(PanelMotion.tactile(reduced: reduced), value: selectedIndex)
                        .animation(PanelMotion.micro(reduced: reduced), value: isHovered)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { over in
                    hovered = over ? idx : (hovered == idx ? nil : hovered)
                }
            }
        }
        .padding(outerPadding)
        .background(
            RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055))
        )
    }
}

private struct DashboardDeviceStrip: View {
    let chip: ChipProfile
    @ObservedObject var status: DashboardStatusModel
    let curveWindow: Int
    let isPaused: Bool
    let isPinned: Bool
    let showProcesses: Bool
    let onSelectWindow: (Int) -> Void
    let onTogglePause: () -> Void
    let onToggleProcesses: () -> Void
    let onTogglePin: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            AnyView(HStack(alignment: .firstTextBaseline, spacing: 8) {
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

                Text(status.text)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            })
            .layoutPriority(1)

            Spacer(minLength: 12)

            AnyView(HStack(spacing: 6) {
                DashboardMiniSegmented(
                    titles: ["60s", "5m"],
                    selectedIndex: curveWindow <= 60 ? 0 : 1,
                    onSelect: { onSelectWindow($0 == 0 ? 60 : 300) }
                )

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
            })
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
        AnyView(Button(action: action) {
            AnyView(HStack(spacing: 4.5) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                Text(label)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                    .contentTransition(.numericText())
            })
            .foregroundStyle(active ? tint : (hovered ? .primary : .secondary))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedCardSurface(
                    radius: 6.5,
                    fill: active ? tint.opacity(hovered ? 0.19 : 0.14) : Color.primary.opacity(hovered ? 0.085 : 0.045),
                    stroke: active ? tint.opacity(0.32) : Color.primary.opacity(hovered ? 0.10 : 0.05),
                    lineWidth: 0.5
                )
            )
            .animation(PanelMotion.micro(reduced: reduced), value: (active ? 2 : 0) | (hovered ? 1 : 0))
            .contentShape(Rectangle())
        })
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
        AnyView(Button(action: action) {
            AnyView(Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isPinned ? Color.accentColor : (hovered ? .primary : .secondary))
                .rotationEffect(.degrees(isPinned ? 0 : 28))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 24, height: 22))
                .background(
                    RoundedCardSurface(
                        radius: 6.5,
                        fill: isPinned ? Color.accentColor.opacity(hovered ? 0.19 : 0.14) : Color.primary.opacity(hovered ? 0.085 : 0.045),
                        stroke: isPinned ? Color.accentColor.opacity(0.32) : Color.primary.opacity(hovered ? 0.10 : 0.05),
                        lineWidth: 0.5
                    )
                )
                .animation(PanelMotion.tactile(reduced: reduced), value: isPinned)
                .animation(PanelMotion.micro(reduced: reduced), value: hovered)
                .contentShape(Rectangle())
        })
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

    @Environment(\.colorScheme) private var scheme

    @inline(never)
    private var processorModeToggle: AnyView {
        AnyView(DashboardMiniSegmented(
            titles: ["%", "MHz"],
            selectedIndex: processorMode == .usage ? 0 : 1,
            fontSize: 10,
            padH: 6,
            padV: 2,
            outerPadding: 1.5,
            outerRadius: 5.5,
            thumbRadius: 4.5,
            onSelect: { onSelectProcessorMode($0 == 0 ? .usage : .frequency) }
        )
        .help(L("切换占用率与频率视图")))
    }

    @inline(never)
    var body: some View {
        let snap = telemetry.snapshot
        let vals = snap?.values ?? [:]
        let recent = snap?.recent ?? [:]

        let cpuTotal = vals["cpu.usage"] ?? 0
        let clusters = DashboardModel.clusterKinds
        let hasSuper = clusters.contains(3)
        let hasPerf = clusters.contains(2)
        let hasEff = clusters.contains(1)
        let gpuUsage = vals["gpu.usage"] ?? 0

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
            AnyView(VStack(alignment: .leading, spacing: 0) {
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

                if CPUProvider.hasClusterUsage(in: vals) {
                    if hasSuper {
                        ProcessorClusterRow(
                            title: L("超级核"),
                            percent: vals["cpu.usage.s"],
                            freqMHz: vals["cpu.freq.s"],
                            showFrequency: showFreq,
                            freqMinCeiling: 2400,
                            coreKeys: telemetry.superCoreKeys,
                            values: vals,
                            points: recent[showFreq ? "cpu.freq.s" : "cpu.usage.s"] ?? [],
                            accent: DashboardPalette.superCoral(scheme),
                            windowSeconds: Double(curveWindow),
                            onHoverChange: { hoverState.set(.superCores, hovering: $0) },
                            onTap: { onInspectMetric(showFreq ? "cpu.freq.s" : "cpu.usage.s") }
                        )
                        if hasPerf || hasEff { Divider().opacity(0.32) }
                    }
                    if hasPerf {
                        ProcessorClusterRow(
                            title: L("性能核"),
                            percent: vals["cpu.usage.p"],
                            freqMHz: vals["cpu.freq.p"],
                            showFrequency: showFreq,
                            freqMinCeiling: 2000,
                            coreKeys: telemetry.perfCoreKeys,
                            values: vals,
                            points: recent[showFreq ? "cpu.freq.p" : "cpu.usage.p"] ?? [],
                            accent: DashboardPalette.perfBlue(scheme),
                            windowSeconds: Double(curveWindow),
                            onHoverChange: { hoverState.set(.perfCores, hovering: $0) },
                            onTap: { onInspectMetric(showFreq ? "cpu.freq.p" : "cpu.usage.p") }
                        )
                        if hasEff { Divider().opacity(0.32) }
                    }
                    if hasEff {
                        ProcessorClusterRow(
                            title: L("能效核"),
                            percent: vals["cpu.usage.e"],
                            freqMHz: vals["cpu.freq.e"],
                            showFrequency: showFreq,
                            freqMinCeiling: 1500,
                            coreKeys: telemetry.effCoreKeys,
                            values: vals,
                            points: recent[showFreq ? "cpu.freq.e" : "cpu.usage.e"] ?? [],
                            accent: DashboardPalette.effMint(scheme),
                            windowSeconds: Double(curveWindow),
                            onHoverChange: { hoverState.set(.effCores, hovering: $0) },
                            onTap: { onInspectMetric(showFreq ? "cpu.freq.e" : "cpu.usage.e") }
                        )
                    }
                } else {
                    ProcessorClusterRow(
                        title: "CPU",
                        percent: cpuTotal,
                        freqMHz: vals["cpu.freq"],
                        showFrequency: showFreq,
                        freqMinCeiling: 2000,
                        coreKeys: telemetry.coreKeys,
                        values: vals,
                        points: recent[showFreq ? "cpu.freq" : "cpu.usage"] ?? [],
                        accent: DashboardPalette.perfBlue(scheme),
                        windowSeconds: Double(curveWindow),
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
                    coreKeys: [],
                    values: vals,
                    points: recent[showFreq ? "gpu.freq" : "gpu.usage"] ?? [],
                    accent: DashboardPalette.gpuLavender(scheme),
                    windowSeconds: Double(curveWindow),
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
            })
            .frame(maxWidth: .infinity, alignment: .topLeading)

            Divider().opacity(0.4)

            // RIGHT COLUMN: Power Curves (Borderless) + CPU / GPU / ANE Inline
            AnyView(VStack(alignment: .leading, spacing: 0) {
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
                        windowSeconds: Double(curveWindow),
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
                    windowSeconds: Double(curveWindow),
                    onHoverChange: { hoverState.set(.computePower, hovering: $0) },
                    onTap: { onInspectMetric("power.total") }
                )

                Divider().opacity(0.32)

                AnyView(VStack(spacing: 5) {
                    InlinePowerRow(
                        label: "CPU",
                        watts: cpuW,
                        points: recent["cpu.power"] ?? [],
                        tint: DashboardPalette.perfBlue(scheme),
                        minCeiling: 10,
                        windowSeconds: Double(curveWindow),
                        onHoverChange: { hoverState.set(.cpuPower, hovering: $0) },
                        onTap: { onInspectMetric("cpu.power") }
                    )
                    InlinePowerRow(
                        label: "GPU",
                        watts: gpuW,
                        points: recent["gpu.power"] ?? [],
                        tint: DashboardPalette.gpuLavender(scheme),
                        minCeiling: 2,
                        windowSeconds: Double(curveWindow),
                        onHoverChange: { hoverState.set(.gpuPower, hovering: $0) },
                        onTap: { onInspectMetric("gpu.power") }
                    )
                    InlinePowerRow(
                        label: "ANE",
                        watts: aneW,
                        points: recent["ane.power"] ?? [],
                        tint: DashboardPalette.effMint(scheme),
                        minCeiling: 1,
                        windowSeconds: Double(curveWindow),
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
                })
                .padding(.top, 8)
            })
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

private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize":
                    window.performMiniaturize(nil)
                case "None":
                    break
                default:
                    window.performZoom(nil)
                }
                return
            }
            window.performDrag(with: event)
        }
    }
}
