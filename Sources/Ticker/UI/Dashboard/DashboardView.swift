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

    @inline(never)
    var body: AnyView {
        let scheme = model.colorScheme
        return AnyView(ZStack {
            WindowGlassBackground()
                .ignoresSafeArea()

            if model.isCompactHUD {
                compactHUDView()
            } else {
                fullWindowView(scheme: scheme)
            }
        }
        .id(l10n.revision)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, scheme)
        .preferredColorScheme(scheme)
        .focusEffectDisabled())
    }

    @inline(never)
    private func compactHUDView() -> AnyView {
        AnyView(DashboardCompactHUDView(
            chip: model.chip,
            telemetry: telemetry,
            isPaused: model.isPaused,
            onTogglePause: {
                withAnimation(PanelMotion.tactile(reduced: reduced)) {
                    model.isPaused.toggle()
                }
            },
            onExitHUD: {
                model.isCompactHUD = false
            },
            onClose: {
                controller.close()
            }
        ))
    }

    @inline(never)
    private func fullWindowView(scheme: ColorScheme) -> AnyView {
        let activeIssue = (model.page != .settings && !(model.issue?.isEmpty ?? true)) ? model.issue : nil
        return AnyView(VStack(spacing: 0) {
            topNavigationBar(scheme: scheme)
            Divider().opacity(0.38)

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
        })
    }

    // MARK: - Top Navigation Bar (Clean, Centered Tabs Aligned with Traffic Lights)

    @inline(never)
    private func topBarLeading() -> AnyView {
        AnyView(ZStack(alignment: .leading) {
            WindowDragArea()
            Text("Ticker")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .padding(.leading, 80)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity))
    }

    @inline(never)
    private func topBarTabs(isDark: Bool) -> AnyView {
        AnyView(HStack(spacing: 4) {
            ForEach(DashboardPage.allCases) { item in
                topTabButton(item, isDark: isDark)
            }
        }
        .fixedSize())
    }

    @inline(never)
    private func topBarUnpinButton() -> AnyView {
        AnyView(Button {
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
        .help(L("取消窗口置顶")))
    }

    @inline(never)
    private func topBarTrailing() -> AnyView {
        AnyView(HStack(spacing: 6) {
            WindowDragArea()
            if model.page != .dashboard {
                if model.isPinned {
                    topBarUnpinButton()
                        .transition(PanelMotion.badge(reduced: reduced))
                }
                DashboardCompactHUDButton {
                    model.isCompactHUD = true
                }
                .transition(PanelMotion.badge(reduced: reduced))
                .padding(.trailing, 14)
            }
        }
        .animation(PanelMotion.tactile(reduced: reduced), value: model.page != .dashboard && model.isPinned)
        .frame(maxWidth: .infinity, maxHeight: .infinity))
    }

    @inline(never)
    private func topNavigationBar(scheme: ColorScheme) -> AnyView {
        let isDark = scheme == .dark
        return AnyView(HStack(spacing: 0) {
            topBarLeading()
            topBarTabs(isDark: isDark)
            topBarTrailing()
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

    @inline(never)
    private func deviceStripView() -> AnyView {
        AnyView(DashboardDeviceStrip(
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
            },
            onEnterCompactHUD: {
                model.isCompactHUD = true
            }
        ))
    }

    @inline(never)
    private func mainColumnsView() -> AnyView {
        AnyView(DashboardMainColumns(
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
        ))
    }

    @inline(never)
    private func bottomSectionView() -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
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
        })
    }

    @inline(never)
    var body: AnyView {
        AnyView(ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                deviceStripView()
                Divider().opacity(0.38)
                mainColumnsView()
                Divider().opacity(0.38)
                bottomSectionView()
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
            scrollTracker.reset()
            scrollTracker.onScrollingChanged = nil
            hoverState.setScrolling(false)
            telemetry.setScrolling(false)
            hoverState.target = nil
        })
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
    private func segmentButton(idx: Int) -> AnyView {
        let active = selectedIndex == idx
        let isHovered = hovered == idx && !active
        let textColor: Color = active ? .primary : (isHovered ? .primary.opacity(0.85) : .secondary)
        let activeFill: Color = scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.85)
        let shadowColor: Color = Color.black.opacity(scheme == .dark ? 0.18 : 0.06)

        return AnyView(Button {
            onSelect(idx)
        } label: {
            Text(titles[idx])
                .font(.system(size: fontSize, weight: active ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(textColor)
                .padding(.horizontal, padH)
                .padding(.vertical, padV)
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
        })
    }

    @inline(never)
    var body: AnyView {
        AnyView(HStack(spacing: 1) {
            ForEach(titles.indices, id: \.self) { idx in
                segmentButton(idx: idx)
            }
        }
        .padding(outerPadding)
        .background(
            RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055))
        ))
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
    let onEnterCompactHUD: () -> Void

    @inline(never)
    private var chipHeader: AnyView {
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
        }
        .layoutPriority(1))
    }

    @inline(never)
    private var controlBar: AnyView {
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

            DashboardCompactHUDButton(action: onEnterCompactHUD)
        })
    }

    @inline(never)
    var body: AnyView {
        AnyView(HStack(alignment: .center, spacing: 10) {
            chipHeader
            Spacer(minLength: 12)
            controlBar
        })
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

    @inline(never)
    var body: AnyView {
        AnyView(Button(action: action) {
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
                RoundedCardSurface(
                    radius: 6.5,
                    fill: active ? tint.opacity(hovered ? 0.19 : 0.14) : Color.primary.opacity(hovered ? 0.085 : 0.045),
                    stroke: active ? tint.opacity(0.32) : Color.primary.opacity(hovered ? 0.10 : 0.05),
                    lineWidth: 0.5
                )
            )
            .animation(PanelMotion.micro(reduced: reduced), value: (active ? 2 : 0) | (hovered ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.95))
        .onHover { hovered = $0 }
        .help(help))
    }
}

private struct DashboardPinToggleButton: View {
    let isPinned: Bool
    let action: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(Button(action: action) {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isPinned ? Color.accentColor : (hovered ? .primary : .secondary))
                .rotationEffect(.degrees(isPinned ? 0 : 28))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 24, height: 22)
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
        }
        .buttonStyle(TactilePressStyle(scale: 0.92))
        .onHover { hovered = $0 }
        .help(isPinned ? L("取消窗口置顶") : L("窗口置顶")))
    }
}

private struct DashboardCompactHUDButton: View {
    let action: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(Button(action: action) {
            Image(systemName: "pip.enter")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(hovered ? .primary : .secondary)
                .frame(width: 24, height: 22)
                .background(
                    RoundedCardSurface(
                        radius: 6.5,
                        fill: Color.primary.opacity(hovered ? 0.085 : 0.045),
                        stroke: Color.primary.opacity(hovered ? 0.10 : 0.05),
                        lineWidth: 0.5
                    )
                )
                .animation(PanelMotion.micro(reduced: reduced), value: hovered)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.92))
        .onHover { hovered = $0 }
        .help(L("迷你悬浮窗")))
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

    private struct ClusterRowSpec: Identifiable {
        let title: String
        let percent: Double?
        let usageKey: String
        let freqKey: String
        let freqMinCeiling: Double
        let coreKeys: [String]
        let accent: Color
        let hoverTarget: DashboardHoverTarget
        let showDivider: Bool

        var id: String { usageKey }
    }

    @inline(never)
    private func processorHeader(cpuTotal: Double) -> AnyView {
        AnyView(HStack(alignment: .center, spacing: 8) {
            Text(L("处理器"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
            processorModeToggle
            Spacer(minLength: 6)
            Text("CPU \(Int(cpuTotal.rounded()))%")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.bottom, 6))
    }

    @inline(never)
    private func clusterRow(
        spec: ClusterRowSpec,
        vals: [String: Double],
        recent: [String: [MetricPoint]],
        showFreq: Bool
    ) -> AnyView {
        let metricKey = showFreq ? spec.freqKey : spec.usageKey
        return AnyView(ProcessorClusterRow(
            title: spec.title,
            percent: spec.percent,
            freqMHz: vals[spec.freqKey],
            showFrequency: showFreq,
            freqMinCeiling: spec.freqMinCeiling,
            coreKeys: spec.coreKeys,
            values: vals,
            points: recent[metricKey] ?? [],
            accent: spec.accent,
            windowSeconds: Double(curveWindow),
            onHoverChange: { hoverState.set(spec.hoverTarget, hovering: $0) },
            onTap: { onInspectMetric(metricKey) }
        ))
    }

    @inline(never)
    private func cpuClusterSpecs(vals: [String: Double], cpuTotal: Double) -> [ClusterRowSpec] {
        guard CPUProvider.hasClusterUsage(in: vals) else {
            return [ClusterRowSpec(
                title: "CPU",
                percent: cpuTotal,
                usageKey: "cpu.usage",
                freqKey: "cpu.freq",
                freqMinCeiling: 2000,
                coreKeys: telemetry.coreKeys,
                accent: DashboardPalette.perfBlue(scheme),
                hoverTarget: .cpu,
                showDivider: false
            )]
        }
        let clusters = DashboardModel.clusterKinds
        var specs: [ClusterRowSpec] = []
        if clusters.contains(3) {
            specs.append(ClusterRowSpec(
                title: L("超级核"),
                percent: vals["cpu.usage.s"],
                usageKey: "cpu.usage.s",
                freqKey: "cpu.freq.s",
                freqMinCeiling: 2400,
                coreKeys: telemetry.superCoreKeys,
                accent: DashboardPalette.superCoral(scheme),
                hoverTarget: .superCores,
                showDivider: false
            ))
        }
        if clusters.contains(2) {
            specs.append(ClusterRowSpec(
                title: L("性能核"),
                percent: vals["cpu.usage.p"],
                usageKey: "cpu.usage.p",
                freqKey: "cpu.freq.p",
                freqMinCeiling: 2000,
                coreKeys: telemetry.perfCoreKeys,
                accent: DashboardPalette.perfBlue(scheme),
                hoverTarget: .perfCores,
                showDivider: !specs.isEmpty
            ))
        }
        if clusters.contains(1) {
            specs.append(ClusterRowSpec(
                title: L("能效核"),
                percent: vals["cpu.usage.e"],
                usageKey: "cpu.usage.e",
                freqKey: "cpu.freq.e",
                freqMinCeiling: 1500,
                coreKeys: telemetry.effCoreKeys,
                accent: DashboardPalette.effMint(scheme),
                hoverTarget: .effCores,
                showDivider: !specs.isEmpty
            ))
        }
        return specs
    }

    @inline(never)
    private func timeAxisRow(start: String, leading: CGFloat, trailing: CGFloat, bottom: CGFloat) -> AnyView {
        AnyView(HStack {
            Text(start)
            Spacer()
            Text(L("现在"))
        }
        .font(.system(size: 9.5).monospacedDigit())
        .foregroundStyle(.tertiary)
        .padding(.leading, leading)
        .padding(.trailing, trailing)
        .padding(.top, 2)
        .padding(.bottom, bottom))
    }

    @inline(never)
    private func leftColumn(
        snap: PanelSnapshot?,
        vals: [String: Double],
        recent: [String: [MetricPoint]],
        showFreq: Bool,
        axisStart: String
    ) -> AnyView {
        let cpuTotal = vals["cpu.usage"] ?? 0
        let specs = cpuClusterSpecs(vals: vals, cpuTotal: cpuTotal)
        let gpuSpec = ClusterRowSpec(
            title: "GPU",
            percent: vals["gpu.usage"] ?? 0,
            usageKey: "gpu.usage",
            freqKey: "gpu.freq",
            freqMinCeiling: 1000,
            coreKeys: [],
            accent: DashboardPalette.gpuLavender(scheme),
            hoverTarget: .gpu,
            showDivider: false
        )
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            processorHeader(cpuTotal: cpuTotal)
            ForEach(specs) { spec in
                if spec.showDivider { Divider().opacity(0.32) }
                clusterRow(spec: spec, vals: vals, recent: recent, showFreq: showFreq)
            }
            Divider().opacity(0.32)
            clusterRow(spec: gpuSpec, vals: vals, recent: recent, showFreq: showFreq)
            timeAxisRow(start: axisStart, leading: 114, trailing: 42, bottom: 12)
            DashboardMemorySection(
                snapshot: snap,
                onHoverChange: { hoverState.set(.memory, hovering: $0) },
                onInspect: onInspectMetric
            )
        }
        .frame(maxWidth: .infinity, alignment: .topLeading))
    }

    @inline(never)
    private func powerHeader() -> AnyView {
        AnyView(HStack(alignment: .firstTextBaseline) {
            Text(L("功耗"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
            Spacer(minLength: 6)
            Text(L("均值 / 峰值"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
        .padding(.bottom, 6))
    }

    @inline(never)
    private func powerChartRow(
        title: String,
        currentWatts: Double?,
        metricKey: String,
        recent: [String: [MetricPoint]],
        valueColor: Color,
        stroke: Color,
        minCeiling: Double,
        hoverTarget: DashboardHoverTarget
    ) -> AnyView {
        AnyView(PowerChartRow(
            title: title,
            currentWatts: currentWatts,
            points: recent[metricKey] ?? [],
            valueColor: valueColor,
            stroke: stroke,
            minCeiling: minCeiling,
            windowSeconds: Double(curveWindow),
            onHoverChange: { hoverState.set(hoverTarget, hovering: $0) },
            onTap: { onInspectMetric(metricKey) }
        ))
    }

    @inline(never)
    private func inlinePowerRow(
        label: String,
        watts: Double,
        metricKey: String,
        recent: [String: [MetricPoint]],
        tint: Color,
        minCeiling: Double,
        hoverTarget: DashboardHoverTarget
    ) -> AnyView {
        AnyView(InlinePowerRow(
            label: label,
            watts: watts,
            points: recent[metricKey] ?? [],
            tint: tint,
            minCeiling: minCeiling,
            windowSeconds: Double(curveWindow),
            onHoverChange: { hoverState.set(hoverTarget, hovering: $0) },
            onTap: { onInspectMetric(metricKey) }
        ))
    }

    @inline(never)
    private func inlinePowerSection(
        vals: [String: Double],
        recent: [String: [MetricPoint]],
        axisStart: String
    ) -> AnyView {
        let cpuW = (vals["cpu.power"] ?? 0) / 1000
        let gpuW = (vals["gpu.power"] ?? 0) / 1000
        let aneW = (vals["ane.power"] ?? 0) / 1000
        return AnyView(VStack(spacing: 5) {
            inlinePowerRow(label: "CPU", watts: cpuW, metricKey: "cpu.power", recent: recent, tint: DashboardPalette.perfBlue(scheme), minCeiling: 10, hoverTarget: .cpuPower)
            inlinePowerRow(label: "GPU", watts: gpuW, metricKey: "gpu.power", recent: recent, tint: DashboardPalette.gpuLavender(scheme), minCeiling: 2, hoverTarget: .gpuPower)
            inlinePowerRow(label: "ANE", watts: aneW, metricKey: "ane.power", recent: recent, tint: DashboardPalette.effMint(scheme), minCeiling: 1, hoverTarget: .anePower)
            timeAxisRow(start: axisStart, leading: 132, trailing: 40, bottom: 0)
        }
        .padding(.top, 8))
    }

    @inline(never)
    private func rightColumn(
        vals: [String: Double],
        recent: [String: [MetricPoint]],
        axisStart: String
    ) -> AnyView {
        let sysPower = vals["battery.systemLoad"]
        let computePower = vals["power.total"]
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            powerHeader()
            if sysPower != nil {
                powerChartRow(
                    title: L("整机功耗"),
                    currentWatts: sysPower,
                    metricKey: "battery.systemLoad",
                    recent: recent,
                    valueColor: .primary,
                    stroke: DashboardPalette.systemLine(scheme),
                    minCeiling: 15,
                    hoverTarget: .systemPower
                )
                Divider().opacity(0.32)
            }
            powerChartRow(
                title: L("计算功耗"),
                currentWatts: computePower,
                metricKey: "power.total",
                recent: recent,
                valueColor: DashboardPalette.perfBlue(scheme),
                stroke: DashboardPalette.perfBlue(scheme),
                minCeiling: 10,
                hoverTarget: .computePower
            )
            Divider().opacity(0.32)
            inlinePowerSection(vals: vals, recent: recent, axisStart: axisStart)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading))
    }

    @inline(never)
    var body: AnyView {
        let snap = telemetry.snapshot
        let vals = snap?.values ?? [:]
        let recent = snap?.recent ?? [:]
        let showFreq = processorMode == .frequency
        let axisStart = curveWindow <= 60 ? "-60s" : "-5m"

        return AnyView(HStack(alignment: .top, spacing: 22) {
            leftColumn(snap: snap, vals: vals, recent: recent, showFreq: showFreq, axisStart: axisStart)
            Divider().opacity(0.4)
            rightColumn(vals: vals, recent: recent, axisStart: axisStart)
        }
        .fixedSize(horizontal: false, vertical: true))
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
