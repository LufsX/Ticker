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

    @Environment(\.usesPanelGlass) private var usesGlass
    @Namespace private var tabNamespace
    @ViewState private var hoveredTab: DashboardPage?
    @ViewState private var hoverState = DashboardHoverState()
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let scheme = model.colorScheme
        return AnyView(erasedZStack {
            WindowGlassBackground()
                .ignoresSafeArea()
                .allowsHitTesting(false)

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

            AwakeErrorBanner(hPad: 22, topPad: 10)
            issueBannerDisclosure(issue: model.issue, hidden: model.page == .settings, hPad: 22, topPad: 10) {
                onSelectPage(.settings, false)
            }

            stageContent
                .erasedFlexFrame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .erasedClipped()
                .erasedBackground(usesGlass ? .clear : DashboardPalette.canvasTint(scheme))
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
        .erasedPadding(usesGlass ? 3 : 0)
        .controlSurface(radius: 10)
    }

    @inline(never)
    private func topBarUnpinButton() -> AnyView {
        erasedTactileButton(scale: 0.94) {
            withAnimation(PanelMotion.tactile(reduced: reduced)) { model.isPinned = false }
        } label: {
            uiIcon("pin.fill", size: 10.5, weight: .medium, color: .accentColor)
                .erasedFrame(width: 24, height: 24)
                .controlSurface(radius: 6, fill: accentInk(0.12), tint: accentInk(0.16))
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
        .erasedBackground(usesGlass ? .clear : DashboardPalette.chromeTint(scheme))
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
                    AnyView(Color.clear)
                        .controlSurface(radius: 6.5, fill: primaryInk(isDark ? 0.14 : 0.085), tint: accentInk(0.18))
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

// MARK: - Overview Page

private extension AnyView {
    func dashboardSection(glass: Bool, equalHeight: Bool = false) -> AnyView {
        guard glass else { return self }
        let section = equalHeight ? erasedFlexFrame(maxHeight: .infinity, alignment: .top) : self
        return AnyView(section.padding(horizontal: 11, vertical: 6)
            .background(GlassCardBackground(
                radius: 12, fill: Color(nsColor: .controlBackgroundColor).opacity(0.7),
                stroke: primaryInk(0.08), lineWidth: 0.5
            )))
    }
}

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
    @Environment(\.usesPanelGlass) private var usesGlass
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
            DashboardBottomModules(
                telemetry: telemetry,
                hoverState: hoverState,
                onInspect: onInspectMetric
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
            erasedVStack(alignment: .leading, spacing: usesGlass ? 8 : 11) {
                deviceStripView().erasedPadding(.horizontal, usesGlass ? 6 : 0)
                if !usesGlass { uiDivider(0.38) }
                mainColumnsView()
                if !usesGlass { uiDivider(0.38) }
                bottomSectionView().dashboardSection(glass: usesGlass)
            }
            .padding(horizontal: usesGlass ? 11 : 22, top: usesGlass ? 8 : 10,
                     bottom: model.showProcesses ? 20 : (usesGlass ? 10 : 12))
            .erasedFlexFrame(maxWidth: .infinity, alignment: .topLeading)
            .trackScrollActivity(scrollTracker)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onAppear { [hoverState, telemetry] in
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
            hoverState.reset()
            telemetry.setScrolling(false)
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
                        AnyView(Color.clear)
                            .controlSurface(radius: thumbRadius, fill: activeFill, tint: accentInk(0.18))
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
        .controlSurface(radius: outerRadius, fill: primaryInk(scheme == .dark ? 0.08 : 0.055))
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
    @Environment(\.accessibilityReduceMotion) private var reduced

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

            DashboardAwakeControlButton()

            DashboardControlButton(
                icon: isPinned ? "pin.fill" : "pin",
                active: isPinned,
                iconRotation: isPinned ? 0 : 28,
                help: isPinned ? L("取消窗口置顶") : L("窗口置顶"),
                action: onTogglePin
            )

            DashboardControlButton(icon: "pip.enter", help: L("迷你悬浮窗"), action: onEnterCompactHUD)
        }
        .erasedMotion(.tactile, reduced: reduced, value: AwakeController.shared.isActive)
        .glassControlGroup()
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
            erasedHStack(spacing: iconOnly ? 0 : 4.5) {
                uiIcon(icon, size: iconOnly ? 10.5 : 9.5, weight: .semibold, color: fg)
                    .rotationEffect(.degrees(iconRotation))
                    .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                if let label {
                    uiText(label, size: 11, weight: active ? .semibold : .medium, color: fg, lineLimit: 1)
                        .contentTransition(reduced ? .identity : .numericText())
                        .erasedTransition(.badge, reduced: reduced)
                }
            }
            .padding(horizontal: iconOnly ? 0 : 8, vertical: 0)
            .erasedFlexFrame(minWidth: 24)
            .erasedFrame(height: 22)
            .controlSurface(
                radius: 6.5,
                fill: active ? tint.opacity(hovered ? 0.19 : 0.14) : primaryInk(hovered ? 0.085 : 0.045),
                stroke: active ? tint.opacity(0.32) : primaryInk(hovered ? 0.10 : 0.05),
                lineWidth: 0.5, tint: active ? tint.opacity(0.18) : nil
            )
            .erasedMotion(.tactile, reduced: reduced, value: iconRotation)
            .erasedMotion(.tactile, reduced: reduced, value: iconOnly)
            .erasedMotion(.micro, reduced: reduced, value: (active ? 2 : 0) | (hovered ? 1 : 0))
            .erasedContentRect()
        }
        .erasedOnHover { hovered = $0 }
        .erasedHelp(help)
    }
}

private struct DashboardAwakeControlButton: View {
    private let awake = AwakeController.shared
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let active = awake.isActive
        let summary = awake.statusSummary()
        return AnyView(DashboardControlButton(
            icon: active ? "cup.and.saucer.fill" : "cup.and.saucer",
            label: active ? L("唤醒中") : nil,
            active: active,
            tint: .orange,
            help: active ? L("点击停止 · %@（右键更多选项）", summary) : L("保持唤醒（右键选择定时与亮屏）"),
            action: {
                withAnimation(PanelMotion.tactile(reduced: reduced)) {
                    awake.toggle()
                }
            }
        )
        .contextMenu {
            AwakeContextMenuContent(showStop: active)
        })
    }
}

// MARK: - Main Telemetry Columns

private struct DashboardMainColumns: View {
    let telemetry: DashboardTelemetry
    let hoverState: DashboardHoverState
    let curveWindow: Int
    let processorMode: ProcessorDisplayMode
    let reduced: Bool
    let onSelectProcessorMode: (ProcessorDisplayMode) -> Void
    let onInspectMetric: (String) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.usesPanelGlass) private var usesGlass

    @inline(never)
    private var processorModeToggle: AnyView {
        DashboardMiniSegmented(
            titles: ProcessorDisplayMode.allCases.map(\.title),
            selectedIndex: ProcessorDisplayMode.allCases.firstIndex(of: processorMode) ?? 0,
            fontSize: 10,
            padH: 6,
            padV: 2,
            outerPadding: 1.5,
            outerRadius: 5.5,
            thumbRadius: 4.5,
            onSelect: { onSelectProcessorMode(ProcessorDisplayMode.allCases[$0]) }
        )
        .erasedHelp(L("M = 频率 × 占用率。M% = M ÷ 最高频率。CPU 综合占用率按各组核心数和最高频率加权。"))
    }

    private struct ClusterRowSpec: Identifiable {
        let title: String
        let usageKey: String
        let freqKey: String
        let busyKey: String
        let mPercentKey: String
        let peakKey: String?
        let freqMinCeiling: Double
        let coreKeys: [String]
        let accent: Color
        let hoverTarget: DashboardHoverTarget
        let showDivider: Bool

        var id: String { usageKey }
    }

    @inline(never)
    private func processorHeader() -> AnyView {
        erasedHStack(alignment: .center, spacing: 8) {
            uiText(L("处理器"), size: 13, weight: .semibold, style: .primary)
            processorModeToggle
            Spacer(minLength: 6)
            DashboardReadout(telemetry: telemetry) { snapshot in
                if processorMode == .loadM || processorMode == .mPercent {
                    let mean = snapshot?.values["cpu.busyMHz"].map { MetricFormat.display("cpu.busyMHz", $0) } ?? "—"
                    let percent = snapshot?.values["cpu.mPct"].map { formatPercent($0, decimalBelowTen: true, zeroAsWhole: true) } ?? "—"
                    return uiText("CPU \(L("均值")) \(mean) · \(L("综合")) \(percent)", size: 12, weight: .medium, style: .secondary, monospacedDigit: true, lineLimit: 1, minScale: 0.8)
                }
                let total = snapshot?.values["cpu.usage"] ?? 0
                return uiText("CPU \(Int(total.rounded()))%", size: 12, weight: .medium, style: .secondary, monospacedDigit: true)
            }
        }
        .erasedPadding(.bottom, 6)
    }

    @inline(never)
    private func clusterRow(spec: ClusterRowSpec) -> AnyView {
        let metricKey: String
        switch processorMode {
        case .usage: metricKey = spec.usageKey
        case .frequency: metricKey = spec.freqKey
        case .loadM: metricKey = spec.busyKey
        case .mPercent: metricKey = spec.mPercentKey
        }
        return processorClusterRow(
            title: spec.title,
            telemetry: telemetry,
            usageKey: spec.usageKey,
            freqKey: spec.freqKey,
            peakKey: spec.peakKey,
            mode: processorMode,
            metricKey: metricKey,
            freqMinCeiling: spec.freqMinCeiling,
            coreKeys: spec.coreKeys,
            accent: spec.accent,
            windowSeconds: Double(curveWindow),
            reduced: reduced,
            onHoverChange: { hoverState.set(spec.hoverTarget, hovering: $0) },
            onTap: { onInspectMetric(metricKey) }
        )
    }

    @inline(never)
    private func cpuClusterSpecs() -> [ClusterRowSpec] {
        guard telemetry.hasClusterUsage else {
            return [ClusterRowSpec(
                title: "CPU",
                usageKey: "cpu.usage",
                freqKey: "cpu.freq",
                busyKey: "cpu.busyMHz",
                mPercentKey: "cpu.mPct",
                peakKey: ProcessorLoadM.singlePeakKey,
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
                usageKey: "cpu.usage.s",
                freqKey: "cpu.freq.s",
                busyKey: "cpu.busyMHz.s",
                mPercentKey: "cpu.mPct.s",
                peakKey: "cpu.maxMHz.s",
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
                usageKey: "cpu.usage.p",
                freqKey: "cpu.freq.p",
                busyKey: "cpu.busyMHz.p",
                mPercentKey: "cpu.mPct.p",
                peakKey: "cpu.maxMHz.p",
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
                usageKey: "cpu.usage.e",
                freqKey: "cpu.freq.e",
                busyKey: "cpu.busyMHz.e",
                mPercentKey: "cpu.mPct.e",
                peakKey: "cpu.maxMHz.e",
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
    private func leftColumn(axisStart: String) -> AnyView {
        let specs = cpuClusterSpecs()
        let gpuSpec = ClusterRowSpec(
            title: "GPU",
            usageKey: "gpu.usage",
            freqKey: "gpu.freq",
            busyKey: "gpu.busyMHz",
            mPercentKey: "gpu.mPct",
            peakKey: "gpu.maxMHz",
            freqMinCeiling: 1000,
            coreKeys: [],
            accent: DashboardPalette.gpuLavender(scheme),
            hoverTarget: .gpu,
            showDivider: false
        )
        return erasedVStack(alignment: .leading, spacing: 0) {
            processorHeader()
            ForEach(specs) { spec in
                if spec.showDivider { uiDivider(0.32) }
                clusterRow(spec: spec)
            }
            uiDivider(0.32)
            clusterRow(spec: gpuSpec)
            timeAxisRow(start: axisStart, leading: 114, trailing: 42, bottom: 12)
            dashboardMemorySection(
                telemetry: telemetry,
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
    private func inlinePowerSection(axisStart: String) -> AnyView {
        let win = Double(curveWindow)
        return erasedVStack(spacing: 5) {
            inlinePowerRow(
                label: "CPU", telemetry: telemetry, key: "cpu.power",
                tint: DashboardPalette.perfBlue(scheme), minCeiling: 10, windowSeconds: win,
                onHoverChange: { hoverState.set(.cpuPower, hovering: $0) }, onTap: { onInspectMetric("cpu.power") }
            )
            inlinePowerRow(
                label: "GPU", telemetry: telemetry, key: "gpu.power",
                tint: DashboardPalette.gpuLavender(scheme), minCeiling: 2, windowSeconds: win,
                onHoverChange: { hoverState.set(.gpuPower, hovering: $0) }, onTap: { onInspectMetric("gpu.power") }
            )
            inlinePowerRow(
                label: "ANE", telemetry: telemetry, key: "ane.power",
                tint: DashboardPalette.effMint(scheme), minCeiling: 1, windowSeconds: win,
                onHoverChange: { hoverState.set(.anePower, hovering: $0) }, onTap: { onInspectMetric("ane.power") }
            )
            timeAxisRow(start: axisStart, leading: 132, trailing: 40, bottom: 0)
        }
        .erasedPadding(.top, 8)
    }

    @inline(never)
    private func rightColumn(axisStart: String) -> AnyView {
        let win = Double(curveWindow)
        return erasedVStack(alignment: .leading, spacing: 0) {
            powerHeader()
            if telemetry.hasSystemPower {
                powerChartRow(
                    title: L("整机功耗"), telemetry: telemetry, key: "battery.systemLoad",
                    valueColor: .primary, stroke: DashboardPalette.systemLine(scheme), minCeiling: 15, windowSeconds: win,
                    onHoverChange: { hoverState.set(.systemPower, hovering: $0) }, onTap: { onInspectMetric("battery.systemLoad") }
                )
                uiDivider(0.32)
            }
            powerChartRow(
                title: L("计算功耗"), telemetry: telemetry, key: "power.total",
                valueColor: DashboardPalette.perfBlue(scheme), stroke: DashboardPalette.perfBlue(scheme), minCeiling: 10, windowSeconds: win,
                onHoverChange: { hoverState.set(.computePower, hovering: $0) }, onTap: { onInspectMetric("power.total") }
            )
            uiDivider(0.32)
            inlinePowerSection(axisStart: axisStart)
        }
        .erasedFlexFrame(maxWidth: .infinity, alignment: .topLeading)
    }

    @inline(never)
    var body: AnyView {
        let axisStart = curveWindow <= 60 ? "-60s" : "-5m"

        let left = leftColumn(axisStart: axisStart)
        let right = rightColumn(axisStart: axisStart)
        if usesGlass {
            return AnyView(EqualColumnLayout(gap: 10) {
                left.dashboardSection(glass: true, equalHeight: true)
                right.dashboardSection(glass: true, equalHeight: true)
            })
        }
        return erasedHStack(alignment: .top, spacing: 22) {
            left
            uiDivider(0.4)
            right
        }
        .erasedFixedSize(horizontal: false, vertical: true)
    }
}
