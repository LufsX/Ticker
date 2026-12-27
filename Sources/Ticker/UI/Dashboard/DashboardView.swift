import AppKit
import SwiftUI

struct DashboardView: View {
    weak var controller: DashboardWindowController?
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
    @ViewState private var hoveredTab: DashboardPage?
    @StateObject private var hoverState = DashboardHoverState()
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let scheme = model.colorScheme
        return AnyView(erasedZStack {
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
                controller?.close()
            }
        ))
    }

    @inline(never)
    private func fullWindowView(scheme: ColorScheme) -> AnyView {
        erasedVStack(spacing: 0) {
            topNavigationBar(scheme: scheme)
            uiDivider(0.38)

            issueBannerDisclosure(issue: model.issue, hidden: model.page == .settings, hPad: 22, topPad: 10) {
                onSelectPage(.settings, false)
            }

            stageContent
                .erasedFlexFrame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .erasedClipped()
                .erasedBackground(DashboardPalette.canvasTint(scheme))
        }
    }

    // MARK: - Top Navigation Bar (Clean, Centered Tabs Aligned with Traffic Lights)

    @inline(never)
    private func topBarLeading() -> AnyView {
        erasedZStack(alignment: .leading) {
            WindowDragArea()
            uiText("Ticker", size: 13, weight: .semibold, style: .primary)
                .erasedPadding(.leading, 80)
                .erasedAllowsHitTesting(false)
        }
        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @inline(never)
    private func topBarTabs(isDark: Bool) -> AnyView {
        erasedHStack(spacing: 4) {
            ForEach(DashboardPage.allCases) { item in
                topTabButton(item, isDark: isDark)
            }
        }
        .erasedFixedSize()
    }

    @inline(never)
    private func topBarUnpinButton() -> AnyView {
        erasedTactileButton(scale: 0.94) {
            withAnimation(PanelMotion.tactile(reduced: reduced)) { model.isPinned = false }
        } label: {
            uiIcon("pin.fill", size: 10.5, weight: .medium, color: .accentColor)
                .erasedFrame(width: 24, height: 24)
                .erasedRoundedFill(accentInk(0.12), radius: 6)
                .erasedContentRect()
        }
        .erasedHelp(L("取消窗口置顶"))
    }

    @inline(never)
    private func topBarTrailing() -> AnyView {
        erasedHStack(spacing: 6) {
            WindowDragArea()
            if model.page != .dashboard {
                if model.isPinned {
                    topBarUnpinButton()
                        .erasedTransition(.badge, reduced: reduced)
                }
                DashboardControlButton(icon: "pip.enter", help: L("迷你悬浮窗")) {
                    model.isCompactHUD = true
                }
                .erasedTransition(.badge, reduced: reduced)
                .erasedPadding(.trailing, 14)
            }
        }
        .erasedMotion(.tactile, reduced: reduced, value: model.page != .dashboard && model.isPinned)
        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @inline(never)
    private func topNavigationBar(scheme: ColorScheme) -> AnyView {
        let isDark = scheme == .dark
        return erasedHStack(spacing: 0) {
            topBarLeading()
            topBarTabs(isDark: isDark)
            topBarTrailing()
        }
        .erasedFrame(height: DashboardWindow.topBarHeight)
        .erasedBackground(DashboardPalette.chromeTint(scheme))
    }

    @inline(never)
    private func topTabButton(_ item: DashboardPage, isDark: Bool) -> AnyView {
        let selected = model.page == item
        let hovered = hoveredTab == item && !selected
        let dirty = item == .settings && (controller?.hasDirtySettings == true)
        let titleColor: Color = selected ? .primary : (hovered ? primaryInk(0.85) : .secondary)

        return AnyView(erasedPlainButton {
            onSelectPage(item, false)
        } label: {
            erasedHStack(spacing: 5) {
                uiText(item.title, size: 12.5, weight: selected ? .semibold : .medium, color: titleColor)
                if dirty {
                    uiDot(.orange, size: 5)
                        .erasedTransition(.badge, reduced: reduced)
                }
            }
            .erasedMotion(.micro, reduced: reduced, value: dirty)
            .padding(horizontal: 12, vertical: 4)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(primaryInk(isDark ? 0.14 : 0.085))
                        .matchedGeometryEffect(id: "dash-top-tab", in: tabNamespace)
                } else if hovered {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(primaryInk(0.045))
                }
            }
            .erasedMotion(.tactile, reduced: reduced, value: model.page)
            .erasedMotion(.micro, reduced: reduced, value: hovered)
            .erasedContentRect()
        }
        .erasedOnHover { over in hoveredTab = over ? item : (hoveredTab == item ? nil : hoveredTab) }
        .erasedHelp("\(item.title) (⌘\(item.shortcut.character))")
        .keyboardShortcut(item.shortcut, modifiers: .command))
    }

    // MARK: - Page Stage

    @inline(never)
    private var stageContent: AnyView {
        let pageKey: DashboardPageKey = {
            switch model.page {
            case .dashboard:
                return DashboardPageKey(
                    page: .dashboard, colorScheme: model.colorScheme, languageRevision: l10n.revision,
                    historyOriginMetric: nil, processesID: nil, settingsID: nil
                )
            case .processes:
                return DashboardPageKey(
                    page: .processes, colorScheme: model.colorScheme, languageRevision: l10n.revision,
                    historyOriginMetric: nil, processesID: controller?.processesModel.map(ObjectIdentifier.init), settingsID: nil
                )
            case .ports:
                return DashboardPageKey(
                    page: .ports, colorScheme: model.colorScheme, languageRevision: l10n.revision,
                    historyOriginMetric: nil, processesID: nil, settingsID: nil
                )
            case .history:
                return DashboardPageKey(
                    page: .history, colorScheme: model.colorScheme, languageRevision: l10n.revision,
                    historyOriginMetric: model.historyOriginMetric, processesID: nil, settingsID: nil
                )
            case .settings:
                let draftID = controller?.settingsDraft.map(ObjectIdentifier.init)
                return DashboardPageKey(
                    page: .settings, colorScheme: model.colorScheme, languageRevision: l10n.revision,
                    historyOriginMetric: nil, processesID: nil, settingsID: draftID
                )
            }
        }()
        return AnyView(
            Color.clear.overlay {
                DashboardPageDeck(
                    key: pageKey,
                    direction: model.direction,
                    keyboardTriggered: model.keyboardTriggered,
                    reduced: reduced,
                    isMiniaturized: model.isMiniaturized,
                    controller: controller,
                    model: model,
                    telemetry: telemetry,
                    hoverState: hoverState,
                    tabNamespace: tabNamespace,
                    onInspectMetric: onInspectMetric,
                    onInspectProcesses: onInspectProcesses,
                    onSelectProcess: onSelectProcess,
                    onReturnFromHistory: onReturnFromHistory,
                    onRecordingHotkey: onRecordingHotkey,
                    onPreviewTheme: onPreviewTheme,
                    onClearHistoryCache: onClearHistoryCache,
                    onSaved: onSaved
                )
            }
            .erasedFlexFrame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        )
    }
}

private struct DashboardPageKey: Hashable {
    let page: DashboardPage
    let colorScheme: ColorScheme
    let languageRevision: Int
    let historyOriginMetric: String?
    let processesID: ObjectIdentifier?
    let settingsID: ObjectIdentifier?
}

private struct DashboardPageDeck: NSViewRepresentable {
    let key: DashboardPageKey
    let direction: Int
    let keyboardTriggered: Bool
    let reduced: Bool
    let isMiniaturized: Bool
    weak var controller: DashboardWindowController?
    let model: DashboardModel
    let telemetry: DashboardTelemetry
    let hoverState: DashboardHoverState
    let tabNamespace: Namespace.ID
    let onInspectMetric: (String) -> Void
    let onInspectProcesses: (ProcessSort) -> Void
    let onSelectProcess: (ProcessRow) -> Void
    let onReturnFromHistory: () -> Void
    let onRecordingHotkey: (Bool) -> Void
    let onPreviewTheme: (String) -> Void
    let onClearHistoryCache: () async throws -> Void
    let onSaved: () -> Void

    private func makeRootView() -> AnyView {
        guard let controller else { return AnyView(EmptyView()) }
        let content: AnyView
        switch key.page {
        case .dashboard:
            content = AnyView(DashboardOverviewPage(
                controller: controller,
                model: model,
                telemetry: telemetry,
                hoverState: hoverState,
                onInspectMetric: onInspectMetric,
                onViewProcesses: { onInspectProcesses(.cpu) },
                onSelectProcess: onSelectProcess
            ))
        case .processes:
            content = AnyView(ProcessesSubView(model: controller.ensureProcesses(), windowMode: true))
        case .ports:
            content = AnyView(PortSubView(model: controller.ensurePorts(), windowMode: true))
        case .history:
            content = AnyView(HistoryView(
                model: controller.ensureHistory(),
                originMetric: key.historyOriginMetric,
                metricNamespace: tabNamespace,
                onReturnToMetrics: key.historyOriginMetric == nil ? nil : onReturnFromHistory,
                windowMode: true
            ))
        case .settings:
            let (draft, preview) = controller.ensureSettings()
            content = AnyView(SettingsDeckHost(
                draft: draft,
                previewSamples: preview,
                onRecordingHotkey: onRecordingHotkey,
                onPreviewTheme: onPreviewTheme,
                onClearHistoryCache: onClearHistoryCache,
                onSaved: onSaved,
                windowMode: true
            ))
        }
        return AnyView(
            content
                .environment(\.colorScheme, key.colorScheme)
                .preferredColorScheme(key.colorScheme)
                .focusEffectDisabled()
        )
    }

    func makeNSView(context: Context) -> LayerSlotDeckView {
        LayerSlotDeckView()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LayerSlotDeckView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func updateNSView(_ view: LayerSlotDeckView, context: Context) {
        let duration = reduced ? PanelMotion.microDuration : (keyboardTriggered ? PanelMotion.keyboardDuration : PanelMotion.stageDuration)
        view.apply(
            id: key.page,
            key: key,
            direction: direction,
            vertical: false,
            slideDistance: reduced ? 0 : 12,
            duration: duration,
            keepWarm: { !isMiniaturized && ($0 as? DashboardPage) == .dashboard },
            makeContent: makeRootView
        )
        if isMiniaturized {
            view.evictInactiveSlots()
        }
    }

    static func dismantleNSView(_ view: LayerSlotDeckView, coordinator: ()) {
        view.teardownAll()
    }
}

// MARK: - Overview Page (Translucent Borderless Layout + Floating Hover Inspector)

private struct DashboardOverviewPage: View {
    weak var controller: DashboardWindowController?
    @ObservedObject var model: DashboardModel
    let telemetry: DashboardTelemetry
    let hoverState: DashboardHoverState
    let onInspectMetric: (String) -> Void
    let onViewProcesses: () -> Void
    let onSelectProcess: (ProcessRow) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ViewState private var scrollTracker = ScrollRowHoverTracker()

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
                telemetry.freezeForDisclosure(reduced: reduced)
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
            reduced: reduced,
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
        erasedVStack(alignment: .leading, spacing: 0) {
            DashboardBottomStripHost(
                telemetry: telemetry,
                hoverState: hoverState,
                onInspectMetric: onInspectMetric
            )

            StagedDisclosure(isExpanded: model.showProcesses) {
                if let controller {
                    erasedVStack(alignment: .leading, spacing: 10) {
                        uiDivider(0.35)
                        DashboardOptionalProcessesStrip(
                            processes: controller.ensureProcesses(),
                            onViewAll: onViewProcesses,
                            onSelectProcess: onSelectProcess
                        )
                    }
                    .erasedPadding(.top, 11)
                }
            }
        }
    }

    @inline(never)
    var body: AnyView {
        AnyView(ScrollView {
            erasedVStack(alignment: .leading, spacing: 11) {
                deviceStripView()
                uiDivider(0.38)
                mainColumnsView()
                uiDivider(0.38)
                bottomSectionView()
            }
            .padding(horizontal: 22, top: 10, bottom: model.showProcesses ? 20 : 12)
            .erasedFlexFrame(maxWidth: .infinity, alignment: .topLeading)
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
    @ViewState private var hovered: Int?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    private func segmentButton(idx: Int) -> AnyView {
        let active = selectedIndex == idx
        let isHovered = hovered == idx && !active
        let textColor: Color = active ? .primary : (isHovered ? primaryInk(0.85) : .secondary)
        let activeFill: Color = scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.85)
        let shadowColor: Color = Color.black.opacity(scheme == .dark ? 0.18 : 0.06)

        return erasedPlainButton {
            onSelect(idx)
        } label: {
            uiText(titles[idx], size: fontSize, weight: active ? .semibold : .medium, color: textColor, monospacedDigit: true)
                .padding(horizontal: padH, vertical: padV)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: thumbRadius, style: .continuous)
                            .fill(activeFill)
                            .shadow(color: shadowColor, radius: 1.8, y: 0.8)
                            .matchedGeometryEffect(id: "seg-thumb", in: thumbNamespace)
                    } else if isHovered {
                        RoundedRectangle(cornerRadius: thumbRadius, style: .continuous)
                            .fill(primaryInk(0.045))
                    }
                }
                .erasedMotion(.tactile, reduced: reduced, value: selectedIndex)
                .erasedMotion(.micro, reduced: reduced, value: isHovered)
                .erasedContentRect()
        }
        .erasedOnHover { over in
            hovered = over ? idx : (hovered == idx ? nil : hovered)
        }
    }

    @inline(never)
    var body: AnyView {
        erasedHStack(spacing: 1) {
            ForEach(titles.indices, id: \.self) { idx in
                segmentButton(idx: idx)
            }
        }
        .erasedPadding(outerPadding)
        .erasedRoundedFill(primaryInk(scheme == .dark ? 0.08 : 0.055), radius: outerRadius)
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
        AnyView(erasedHStack(alignment: .firstTextBaseline, spacing: 8) {
            uiText(chip.brand, size: 15, weight: .semibold, style: .primary, lineLimit: 1)
            uiText(chip.specLine, size: 12, style: .secondary, monospacedDigit: true, lineLimit: 1)
            uiText("·", size: 11.5, style: .tertiary)
            uiText(status.text, size: 11.5, weight: .medium, style: .secondary, monospacedDigit: true, lineLimit: 1)
        }
        .layoutPriority(1))
    }

    @inline(never)
    private var controlBar: AnyView {
        erasedHStack(spacing: 6) {
            DashboardMiniSegmented(
                titles: ["60s", "5m"],
                selectedIndex: curveWindow <= 60 ? 0 : 1,
                onSelect: { onSelectWindow($0 == 0 ? 60 : 300) }
            )

            Rectangle()
                .fill(primaryInk(0.11))
                .erasedFrame(width: 1, height: 13)
                .erasedPadding(.horizontal, 1)

            DashboardControlButton(
                icon: isPaused ? "play.fill" : "pause.fill",
                label: isPaused ? L("继续") : L("暂停"),
                active: isPaused,
                tint: .orange,
                help: L("暂停或恢复刷新"),
                action: onTogglePause
            )

            DashboardControlButton(
                icon: showProcesses ? "list.bullet.rectangle.fill" : "list.bullet.rectangle",
                label: L("进程"),
                active: showProcesses,
                help: L("显示高占用进程"),
                action: onToggleProcesses
            )

            DashboardControlButton(
                icon: isPinned ? "pin.fill" : "pin",
                active: isPinned,
                iconRotation: isPinned ? 0 : 28,
                help: isPinned ? L("取消窗口置顶") : L("窗口置顶"),
                action: onTogglePin
            )

            DashboardControlButton(icon: "pip.enter", help: L("迷你悬浮窗"), action: onEnterCompactHUD)
        }
    }

    @inline(never)
    var body: AnyView {
        erasedHStack(alignment: .center, spacing: 10) {
            chipHeader
            Spacer(minLength: 12)
            controlBar
        }
    }
}

private struct DashboardControlButton: View {
    let icon: String
    var label: String? = nil
    var active: Bool = false
    var tint: Color = .accentColor
    var iconRotation: Double = 0
    let help: String
    let action: () -> Void

    @ViewState private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let iconOnly = label == nil
        let fg: Color = active ? tint : (hovered ? .primary : .secondary)
        return erasedTactileButton(scale: iconOnly ? 0.92 : 0.95, action: action) {
            erasedGroup {
                if let label {
                    erasedHStack(spacing: 4.5) {
                        uiIcon(icon, size: 9.5, weight: .semibold, color: fg)
                            .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                        uiText(label, size: 11, weight: active ? .semibold : .medium, color: fg)
                            .contentTransition(reduced ? .identity : .numericText())
                    }
                    .padding(horizontal: 8, vertical: 4)
                } else {
                    uiIcon(icon, size: 10.5, weight: .semibold, color: fg)
                        .rotationEffect(.degrees(iconRotation))
                        .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                        .erasedFrame(width: 24, height: 22)
                }
            }
            .cardSurface(
                radius: 6.5,
                fill: active ? tint.opacity(hovered ? 0.19 : 0.14) : primaryInk(hovered ? 0.085 : 0.045),
                stroke: active ? tint.opacity(0.32) : primaryInk(hovered ? 0.10 : 0.05),
                lineWidth: 0.5
            )
            .erasedMotion(.tactile, reduced: reduced, value: iconRotation)
            .erasedMotion(.micro, reduced: reduced, value: (active ? 2 : 0) | (hovered ? 1 : 0))
            .erasedContentRect()
        }
        .erasedOnHover { hovered = $0 }
        .erasedHelp(help)
    }
}

// MARK: - Main 2-Column Borderless Telemetry Split

private struct DashboardMainColumns: View {
    @ObservedObject var telemetry: DashboardTelemetry
    let hoverState: DashboardHoverState
    let curveWindow: Int
    let processorMode: ProcessorDisplayMode
    let reduced: Bool
    let onSelectProcessorMode: (ProcessorDisplayMode) -> Void
    let onInspectMetric: (String) -> Void

    @Environment(\.colorScheme) private var scheme

    @inline(never)
    private var processorModeToggle: AnyView {
        DashboardMiniSegmented(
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
        .erasedHelp(L("切换占用率与频率视图"))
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
        erasedHStack(alignment: .center, spacing: 8) {
            uiText(L("处理器"), size: 13, weight: .semibold, style: .primary)
            processorModeToggle
            Spacer(minLength: 6)
            uiText("CPU \(Int(cpuTotal.rounded()))%", size: 12, weight: .medium, style: .secondary, monospacedDigit: true)
        }
        .erasedPadding(.bottom, 6)
    }

    @inline(never)
    private func clusterRow(
        spec: ClusterRowSpec,
        vals: [String: Double],
        recent: [String: [MetricPoint]],
        showFreq: Bool
    ) -> AnyView {
        let metricKey = showFreq ? spec.freqKey : spec.usageKey
        return processorClusterRow(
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
            reduced: reduced,
            onHoverChange: { hoverState.set(spec.hoverTarget, hovering: $0) },
            onTap: { onInspectMetric(metricKey) }
        )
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
        erasedHStack {
            uiText(start, size: 9.5, style: .tertiary, monospacedDigit: true)
            Spacer()
            uiText(L("现在"), size: 9.5, style: .tertiary, monospacedDigit: true)
        }
        .erasedPadding(top: 2, leading: leading, bottom: bottom, trailing: trailing)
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
        return erasedVStack(alignment: .leading, spacing: 0) {
            processorHeader(cpuTotal: cpuTotal)
            ForEach(specs) { spec in
                if spec.showDivider { uiDivider(0.32) }
                clusterRow(spec: spec, vals: vals, recent: recent, showFreq: showFreq)
            }
            uiDivider(0.32)
            clusterRow(spec: gpuSpec, vals: vals, recent: recent, showFreq: showFreq)
            timeAxisRow(start: axisStart, leading: 114, trailing: 42, bottom: 12)
            dashboardMemorySection(
                snapshot: snap,
                scheme: scheme,
                onHoverChange: { hoverState.set(.memory, hovering: $0) },
                onInspect: onInspectMetric
            )
        }
        .erasedFlexFrame(maxWidth: .infinity, alignment: .topLeading)
    }

    @inline(never)
    private func powerHeader() -> AnyView {
        erasedHStack(alignment: .firstTextBaseline) {
            uiText(L("功耗"), size: 13, weight: .semibold, style: .primary)
            Spacer(minLength: 6)
        }
        .erasedPadding(.bottom, 6)
    }

    @inline(never)
    private func inlinePowerSection(
        vals: [String: Double],
        recent: [String: [MetricPoint]],
        axisStart: String
    ) -> AnyView {
        let win = Double(curveWindow)
        return erasedVStack(spacing: 5) {
            inlinePowerRow(
                label: "CPU", watts: (vals["cpu.power"] ?? 0) / 1000, points: recent["cpu.power"] ?? [],
                tint: DashboardPalette.perfBlue(scheme), minCeiling: 10, windowSeconds: win,
                onHoverChange: { hoverState.set(.cpuPower, hovering: $0) }, onTap: { onInspectMetric("cpu.power") }
            )
            inlinePowerRow(
                label: "GPU", watts: (vals["gpu.power"] ?? 0) / 1000, points: recent["gpu.power"] ?? [],
                tint: DashboardPalette.gpuLavender(scheme), minCeiling: 2, windowSeconds: win,
                onHoverChange: { hoverState.set(.gpuPower, hovering: $0) }, onTap: { onInspectMetric("gpu.power") }
            )
            inlinePowerRow(
                label: "ANE", watts: (vals["ane.power"] ?? 0) / 1000, points: recent["ane.power"] ?? [],
                tint: DashboardPalette.effMint(scheme), minCeiling: 1, windowSeconds: win,
                onHoverChange: { hoverState.set(.anePower, hovering: $0) }, onTap: { onInspectMetric("ane.power") }
            )
            timeAxisRow(start: axisStart, leading: 132, trailing: 40, bottom: 0)
        }
        .erasedPadding(.top, 8)
    }

    @inline(never)
    private func rightColumn(
        vals: [String: Double],
        recent: [String: [MetricPoint]],
        axisStart: String
    ) -> AnyView {
        let sysPower = vals["battery.systemLoad"]
        let computePower = vals["power.total"]
        let win = Double(curveWindow)
        return erasedVStack(alignment: .leading, spacing: 0) {
            powerHeader()
            if sysPower != nil {
                powerChartRow(
                    title: L("整机功耗"), currentWatts: sysPower, points: recent["battery.systemLoad"] ?? [],
                    valueColor: .primary, stroke: DashboardPalette.systemLine(scheme), minCeiling: 15, windowSeconds: win,
                    onHoverChange: { hoverState.set(.systemPower, hovering: $0) }, onTap: { onInspectMetric("battery.systemLoad") }
                )
                uiDivider(0.32)
            }
            powerChartRow(
                title: L("计算功耗"), currentWatts: computePower, points: recent["power.total"] ?? [],
                valueColor: DashboardPalette.perfBlue(scheme), stroke: DashboardPalette.perfBlue(scheme), minCeiling: 10, windowSeconds: win,
                onHoverChange: { hoverState.set(.computePower, hovering: $0) }, onTap: { onInspectMetric("power.total") }
            )
            uiDivider(0.32)
            inlinePowerSection(vals: vals, recent: recent, axisStart: axisStart)
        }
        .erasedFlexFrame(maxWidth: .infinity, alignment: .topLeading)
    }

    @inline(never)
    var body: AnyView {
        let snap = telemetry.snapshot
        let vals = snap?.values ?? [:]
        let recent = snap?.recent ?? [:]
        let showFreq = processorMode == .frequency
        let axisStart = curveWindow <= 60 ? "-60s" : "-5m"

        return erasedHStack(alignment: .top, spacing: 22) {
            leftColumn(snap: snap, vals: vals, recent: recent, showFreq: showFreq, axisStart: axisStart)
            uiDivider(0.4)
            rightColumn(vals: vals, recent: recent, axisStart: axisStart)
        }
        .erasedFixedSize(horizontal: false, vertical: true)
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
