import Combine
import AppKit
import Observation
import SwiftUI

enum PanelPage: String, CaseIterable, Identifiable {
    case metrics
    case ports
    case history
    case settings

    var id: Self { self }

    var title: String {
        switch self {
        case .metrics: return L("概览")
        case .ports: return L("活动")
        case .history: return L("历史")
        case .settings: return L("设置")
        }
    }

    var icon: String {
        switch self {
        case .metrics: return "gauge.with.dots.needle.33percent"
        case .ports: return "waveform.path.ecg"
        case .history: return "chart.xyaxis.line"
        case .settings: return "slider.horizontal.3"
        }
    }

    var order: Int {
        switch self {
        case .metrics: return 0
        case .ports: return 1
        case .history: return 2
        case .settings: return 3
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .metrics: return "1"
        case .ports: return "2"
        case .history: return "3"
        case .settings: return "4"
        }
    }
}

@MainActor @Observable
final class PreviewSampleModel {
    var frame: (values: [String: Double], trends: [String: [MetricPoint]]) = ([:], [:])
    var previewAllAnimations = false
    let runnerFrame = CurrentValueSubject<Int, Never>(0)
    @ObservationIgnored var setRunnerPreview: ((RunnerPreviewPlayback?, ObjectIdentifier, Bool, @escaping (Int) -> Void) -> Void)?
}

@MainActor
final class PanelShellModel: ObservableObject {
    @Published var page: PanelPage = .metrics
    @Published var activitySubPage: ActivitySubPage = .ports
    @Published var direction: Int = 1
    @Published var keyboardTriggered = false
    @Published var historyOriginMetric: String?
    @Published var width: CGFloat = Config.Panel().width
    @Published var height: CGFloat = Config.Panel().height
    @Published var cards: [String] = Config.Panel().cards
    @Published var hiddenMetrics: Set<String> = []
    @Published var screenSize: CGSize = CGSize(width: 1280, height: 800)
    @Published var issue: String?
    @Published var colorScheme: ColorScheme = StatusItem.isDarkTheme("system") ? .dark : .light

    /// All four pages share one unified size so switching tabs NEVER triggers
    /// NSPopover window resizing, backdrop blur reallocation, or content reflow.
    var preferredSize: CGSize {
        let minWidth: CGFloat = 420
        let minHeight: CGFloat = 360
        let w = min(max(minWidth, width), max(minWidth, screenSize.width - 28))
        let maxHeight = max(minHeight, screenSize.height - 44)
        let h = min(max(minHeight, height), maxHeight)
        return CGSize(width: w, height: h)
    }
}

private struct PanelShellView: View {
    @ObservedObject var shell: PanelShellModel
    let metrics: PanelModel
    let ports: PortsModel
    let processes: ProcessesModel
    let history: HistoryModel
    @ObservedObject var settings: SettingsDraft
    let previewSamples: PreviewSampleModel
    let onSelectPage: (PanelPage, Bool) -> Void
    let onSelectActivitySubPage: (ActivitySubPage) -> Void
    let onReleaseActivitySubPage: (ActivitySubPage) -> Void
    let onOpenProcesses: (ProcessSort) -> Void
    let onOpenHistoryMetric: (String) -> Void
    let onReturnFromHistory: () -> Void
    let onReleasePage: (PanelPage) -> Void
    let onRecordingHotkey: (Bool) -> Void
    let onPreviewTheme: (String) -> Void
    let onClearHistoryCache: () async throws -> Void
    let onSaved: () -> Void

    @Namespace private var tabNamespace
    @State private var hoveredTab: PanelPage?
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isLight = shell.colorScheme == .light
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.6)
            if let issue = shell.issue, !issue.isEmpty, shell.page != .settings {
                IssueBanner(message: issue, actionTitle: L("查看设置")) {
                    onSelectPage(.settings, false)
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .transition(.opacity)
            }
            pageStage
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
        }
        .id(l10n.revision)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor).opacity(isLight ? 0.42 : 0.22))
        .environment(\.colorScheme, shell.colorScheme)
        .preferredColorScheme(shell.colorScheme)
        .focusEffectDisabled()
    }

    private var headerBar: some View {
        let pages = PanelPage.allCases
        let selectedIndex = pages.firstIndex(of: shell.page) ?? 0
        return ZStack(alignment: .leading) {
            headerIndicator(count: pages.count, selectedIndex: selectedIndex)

            HStack(spacing: 3) {
                ForEach(pages) { item in
                    headerTabButton(item)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(3)
        .background(SegmentSurface(radius: 9.5))
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func headerIndicator(count: Int, selectedIndex: Int) -> some View {
        GeometryReader { geo in
            let spacing: CGFloat = 3
            let slotWidth = max(1, (geo.size.width - spacing * CGFloat(count - 1)) / CGFloat(count))
            SegmentSurface(radius: 7, selected: true)
                .shadow(color: Color.black.opacity(0.09), radius: 2, y: 1)
                .frame(width: slotWidth, height: geo.size.height)
                .offset(x: CGFloat(selectedIndex) * (slotWidth + spacing))
                .animation(
                    reduced ? nil : PanelMotion.snappy(reduced: false, keyboard: shell.keyboardTriggered),
                    value: selectedIndex
                )
        }
    }

    private func headerTabButton(_ item: PanelPage) -> some View {
        let selected = shell.page == item
        let isHovered = hoveredTab == item && !selected
        let iconColor: Color = selected ? .accentColor : (isHovered ? .primary : .secondary)
        let titleColor: Color = selected ? .primary : (isHovered ? .primary.opacity(0.85) : .secondary)
        return Button {
            onSelectPage(item, false)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: item.icon)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(iconColor)
                Text(item.title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                if item == .settings && settings.dirty {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5.5, height: 5.5)
                        .transition(reduced ? .opacity : .scale.combined(with: .opacity))
                }
            }
            .animation(PanelMotion.snappy(reduced: reduced), value: settings.dirty)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.045) : Color.clear)
            )
            .animation(PanelMotion.quick(reduced: reduced), value: isHovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in hoveredTab = over ? item : (hoveredTab == item ? nil : hoveredTab) }
        .help("\(item.title) (⌘\(item.shortcut.character))")
    }

    @ViewBuilder
    private var pageStage: some View {
        let transition: AnyTransition = reduced
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(x: CGFloat(shell.direction) * 12)),
                removal: .opacity.combined(with: .offset(x: CGFloat(-shell.direction) * 8))
            )

        let page = shell.page
        ZStack(alignment: .topLeading) {
            pageView(for: page)
                .id(page)
                .transition(transition)
                .onDisappear {
                    if shell.page != page { onReleasePage(page) }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(PanelMotion.snappy(reduced: reduced, keyboard: shell.keyboardTriggered), value: shell.page)
    }

    private func pageView(for page: PanelPage) -> AnyView {
        switch page {
        case .metrics:
            return AnyView(MetricsPanel(
                model: metrics,
                cards: shell.cards,
                hiddenMetrics: shell.hiddenMetrics,
                matchedMetric: shell.historyOriginMetric,
                metricNamespace: tabNamespace,
                onInspectMetric: onOpenHistoryMetric,
                onInspectProcesses: onOpenProcesses,
                onOpenSettings: { onSelectPage(.settings, false) }
            ))
        case .ports:
            return AnyView(PortsView(
                model: ports,
                processes: processes,
                subPage: shell.activitySubPage,
                onSelectSubPage: onSelectActivitySubPage,
                onReleaseSubPage: onReleaseActivitySubPage
            ))
        case .history:
            return AnyView(HistoryView(
                model: history,
                originMetric: shell.historyOriginMetric,
                metricNamespace: tabNamespace,
                onReturnToMetrics: shell.historyOriginMetric == nil ? nil : onReturnFromHistory
            ))
        case .settings:
            return AnyView(SettingsView(
                draft: settings,
                previewSamples: previewSamples,
                onRecordingHotkey: onRecordingHotkey,
                onPreviewTheme: onPreviewTheme,
                onClearHistoryCache: onClearHistoryCache,
                onSaved: onSaved
            ))
        }
    }
}

@MainActor
final class PanelController: NSObject, NSPopoverDelegate {
    private let onClearHistoryCache: () async throws -> Void

    init(onClearHistoryCache: @escaping () async throws -> Void) {
        self.onClearHistoryCache = onClearHistoryCache
        super.init()
        metrics.onCollapsedChange = { [weak self] in
            guard let self else { return }
            self.onOverviewTrendKeys?(self.metrics.activeTrendKeys(for: self.shell.cards, hiddenMetrics: self.shell.hiddenMetrics))
        }
    }

    var onPage: ((PanelPage?) -> Void)?
    var onActivitySubPage: ((ActivitySubPage) -> Void)?
    var onOverviewTrendKeys: (([String]) -> Void)?
    var onSaved: (() -> Void)?
    var onRecordingHotkey: (() -> Void)?
    var onDidClose: ((_ hasUnsavedDraft: Bool) -> Void)?

    let ports = PortsModel()
    let processes = ProcessesModel()
    let history = HistoryModel()
    let settings = SettingsDraft()
    let metrics = PanelModel()
    let shell = PanelShellModel()
    let previewSamples = PreviewSampleModel()

    var hasUnsavedDraft: Bool { settings.dirty }

    private weak var anchorButton: NSStatusBarButton?
    private var openedViaKeyboard = false
    private(set) var isRecordingHotkey = false
    private var closeOnClickOutside = true
    private var autoCloseIdleSeconds = 60.0
    private var lastInteractionAt: TimeInterval = 0
    private var interactionMonitor: Any?
    private var globalClickMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?

    private lazy var popover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = closeOnClickOutside ? .transient : .applicationDefined
        popover.delegate = self
        return popover
    }()
    private var host: NSHostingController<PanelShellView>?

    private var defaultActivitySubPage: ActivitySubPage = .ports
    private var activeTheme = "system"

    func configure(_ config: Config, issue: String?) {
        defaultActivitySubPage = ActivitySubPage(rawValue: config.ports.defaultSubPage) ?? .ports
        activeTheme = config.theme
        let supported = Set(Config.Panel().cards + ["swap"])
        var seen = Set<String>()
        let selection = config.panel.cards.filter {
            supported.contains($0) && !config.panel.hiddenCards.contains($0) && seen.insert($0).inserted
        }
        shell.width = config.panel.width
        shell.height = config.panel.height
        shell.cards = selection
        shell.hiddenMetrics = Set(config.panel.hiddenMetrics)
        let nextScheme: ColorScheme = StatusItem.isDarkTheme(config.theme) ? .dark : .light
        let nextAppearance = StatusItem.resolvedThemeAppearance(for: config.theme)
        onOverviewTrendKeys?(metrics.activeTrendKeys(for: selection, hiddenMetrics: shell.hiddenMetrics))
        closeOnClickOutside = config.panel.closeOnClickOutside
        autoCloseIdleSeconds = config.panel.autoCloseIdleSeconds
        popover.behavior = closeOnClickOutside ? .transient : .applicationDefined
        // Apply Ticker's explicit theme appearance with a smooth crossfade when already visible,
        // and never inherit a dark menu bar wallpaper when Light or System Light mode is active.
        applyThemeAppearance(nextAppearance, colorScheme: nextScheme)
        history.configure(HistoryWindows.bounded(config.panel.curveWindow))
        ports.configure(config.ports)
        processes.configure(config.ports)
        setIssue(issue)
        if showing(.settings) { settings.checkDisk() }
        if popover.isShown {
            updatePopoverSize(animated: true)
            updateIdleMonitor()
            updateOutsideCloseMonitors()
        }
    }

    func refreshSystemTheme() {
        guard activeTheme == "system" else { return }
        let scheme: ColorScheme = StatusItem.isDarkTheme("system") ? .dark : .light
        applyThemeAppearance(StatusItem.resolvedThemeAppearance(for: "system"), colorScheme: scheme)
    }

    private func applyThemeAppearance(_ next: NSAppearance?, colorScheme: ColorScheme) {
        let previousName = popover.appearance?.bestMatch(from: [.darkAqua, .aqua])
        let nextName = next?.bestMatch(from: [.darkAqua, .aqua])
        guard popover.isShown, previousName != nextName,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let contentView = popover.contentViewController?.view.window?.contentView,
              let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds) else {
            popover.appearance = next
            host?.view.appearance = next
            shell.colorScheme = colorScheme
            return
        }
        contentView.cacheDisplay(in: contentView.bounds, to: rep)
        guard let snapshot = rep.cgImage else {
            popover.appearance = next
            host?.view.appearance = next
            shell.colorScheme = colorScheme
            return
        }
        contentView.wantsLayer = true
        let overlay = CALayer()
        overlay.frame = contentView.bounds
        overlay.contents = snapshot
        overlay.contentsGravity = .resize
        overlay.zPosition = 1000
        overlay.opacity = 1
        contentView.layer?.addSublayer(overlay)

        popover.appearance = next
        host?.view.appearance = next
        shell.colorScheme = colorScheme
        contentView.layoutSubtreeIfNeeded()

        DispatchQueue.main.async {
            CATransaction.begin()
            CATransaction.setCompletionBlock {
                overlay.removeFromSuperlayer()
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1.0
            fade.toValue = 0.0
            fade.duration = 0.28
            fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
            overlay.opacity = 0
            overlay.add(fade, forKey: "themeCrossfade")
            CATransaction.commit()
        }
    }

    func setIssue(_ issue: String?) {
        if shell.issue != issue { shell.issue = issue }
        if settings.runtimeIssue != issue { settings.runtimeIssue = issue }
    }

    private var hasActiveModalOrFilePanel: Bool {
        NSApp.modalWindow != nil || NSApp.windows.contains { $0 is NSSavePanel && $0.isVisible }
    }

    func checkIdleAutoClose() {
        guard popover.isShown, autoCloseIdleSeconds > 0 else { return }
        if isRecordingHotkey || hasActiveModalOrFilePanel || settings.dirty
            || ports.processAction.isBusy || processes.processAction.isBusy
            || !(host?.view.window?.childWindows?.isEmpty ?? true) {
            lastInteractionAt = ProcessInfo.processInfo.systemUptime
            return
        }
        if ProcessInfo.processInfo.systemUptime - lastInteractionAt >= autoCloseIdleSeconds {
            popover.performClose(nil)
        }
    }

    private func updateOutsideCloseMonitors() {
        removeOutsideCloseMonitors()
        guard popover.isShown, closeOnClickOutside else { return }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            guard let self, self.popover.isShown, self.closeOnClickOutside, !self.hasActiveModalOrFilePanel else { return }
            let pt = NSEvent.mouseLocation
            if let win = self.host?.view.window {
                if win.frame.contains(pt) { return }
                if let children = win.childWindows, children.contains(where: { $0.isVisible && $0.frame.contains(pt) }) {
                    return
                }
            }
            if let btn = self.anchorButton, let btnWin = btn.window {
                let rectInWin = btn.convert(btn.bounds, to: nil)
                let screenRect = btnWin.convertToScreen(rectInWin)
                if screenRect.contains(pt) { return }
            }
            self.popover.performClose(nil)
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.popover.isShown, self.closeOnClickOutside, !self.hasActiveModalOrFilePanel else { return }
                self.popover.performClose(nil)
            }
        }
    }

    private func removeOutsideCloseMonitors() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let observer = resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            resignActiveObserver = nil
        }
    }

    private func updateIdleMonitor() {
        removeIdleMonitor()
        guard popover.isShown, autoCloseIdleSeconds > 0 else { return }
        lastInteractionAt = ProcessInfo.processInfo.systemUptime
        interactionMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]
        ) { [weak self] event in
            self?.lastInteractionAt = ProcessInfo.processInfo.systemUptime
            return event
        }
    }

    private func removeIdleMonitor() {
        if let monitor = interactionMonitor {
            NSEvent.removeMonitor(monitor)
            interactionMonitor = nil
        }
    }

    func updateLivePreview(values: [String: Double], trends: [String: [MetricPoint]], force: Bool = false) {
        guard force || showing(.settings) else { return }
        previewSamples.frame = (values, trends)
    }

    func showing(_ target: PanelPage) -> Bool { popover.isShown && shell.page == target }

    func close() {
        if popover.isShown { popover.performClose(nil) }
    }

    func show(relativeTo button: NSStatusBarButton, page target: PanelPage? = nil, byKeyboard: Bool = false,
              activity: ActivitySubPage? = nil) {
        if popover.isShown {
            if let target { selectPage(target, viaKeyboard: byKeyboard, activity: activity) } else { popover.performClose(nil) }
            return
        }
        anchorButton = button
        openedViaKeyboard = byKeyboard
        shell.page = target ?? .metrics
        shell.historyOriginMetric = nil
        if let screen = button.window?.screen { shell.screenSize = screen.visibleFrame.size }
        activatePage(shell.page, activity: activity)
        ensureHost()
        let showTheme = settings.dirty ? (settings.values["theme"] as? String ?? activeTheme) : activeTheme
        shell.colorScheme = StatusItem.isDarkTheme(showTheme) ? .dark : .light
        let showAppearance = StatusItem.resolvedThemeAppearance(for: showTheme)
        popover.appearance = showAppearance
        host?.view.appearance = showAppearance
        popover.behavior = closeOnClickOutside ? .transient : .applicationDefined
        popover.contentSize = shell.preferredSize
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if popover.isShown {
            NSApp.activate(ignoringOtherApps: true)
            updateIdleMonitor()
            updateOutsideCloseMonitors()
            // Preserve keyboard/VoiceOver initial focus for accessibility (§5),
            // while avoiding unwanted mouse-click focus bezels.
            if !byKeyboard && !NSWorkspace.shared.isVoiceOverEnabled {
                host?.view.window?.makeFirstResponder(nil)
            }
        } else {
            onPage?(nil)
        }
    }

    private func ensureHost() {
        guard host == nil else { return }
        let root = PanelShellView(
            shell: shell,
            metrics: metrics,
            ports: ports,
            processes: processes,
            history: history,
            settings: settings,
            previewSamples: previewSamples,
            onSelectPage: { [weak self] page, keyboard in
                self?.selectPage(page, viaKeyboard: keyboard)
            },
            onSelectActivitySubPage: { [weak self] subPage in
                self?.selectActivitySubPage(subPage)
            },
            onReleaseActivitySubPage: { [weak self] subPage in
                self?.releaseActivitySubPage(subPage)
            },
            onOpenProcesses: { [weak self] sort in
                self?.openProcesses(sort: sort)
            },
            onOpenHistoryMetric: { [weak self] metric in
                guard let self else { return }
                self.shell.historyOriginMetric = metric
                self.history.metric = metric
                self.navigate(.history, viaKeyboard: false)
            },
            onReturnFromHistory: { [weak self] in
                guard let self else { return }
                self.navigate(.metrics, viaKeyboard: false)
            },
            onReleasePage: { [weak self] departed in
                guard let self, self.shell.page != departed else { return }
                self.releasePage(departed)
            },
            onRecordingHotkey: { [weak self] recording in
                guard let self, self.isRecordingHotkey != recording else { return }
                self.isRecordingHotkey = recording
                self.onRecordingHotkey?()
            },
            onPreviewTheme: { [weak self] theme in
                guard let self else { return }
                let scheme: ColorScheme = StatusItem.isDarkTheme(theme) ? .dark : .light
                self.applyThemeAppearance(StatusItem.resolvedThemeAppearance(for: theme), colorScheme: scheme)
            },
            onClearHistoryCache: onClearHistoryCache,
            onSaved: { [weak self] in self?.onSaved?() }
        )
        let controller = NSHostingController(rootView: root)
        controller.sizingOptions = []
        controller.preferredContentSize = shell.preferredSize
        controller.view.focusRingType = .none
        host = controller
        popover.contentViewController = controller
    }

    private func updatePopoverSize(animated: Bool) {
        let target = shell.preferredSize
        host?.preferredContentSize = target
        guard popover.contentSize != target else { return }
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                popover.contentSize = target
            }
        } else {
            popover.contentSize = target
        }
    }

    private func activatePage(_ target: PanelPage, activity: ActivitySubPage?) {
        if target == .ports { selectActivitySubPage(activity ?? defaultActivitySubPage) }
        if target == .settings { settings.checkDisk() }
        onPage?(target)
    }

    private func selectPage(_ page: PanelPage, viaKeyboard: Bool, activity: ActivitySubPage? = nil) {
        if shell.historyOriginMetric != nil { shell.historyOriginMetric = nil }
        navigate(page, viaKeyboard: viaKeyboard, activity: activity)
    }

    private func navigate(_ target: PanelPage, viaKeyboard: Bool = false, activity: ActivitySubPage? = nil) {
        guard target != shell.page else {
            if target == .ports, let activity { selectActivitySubPage(activity) }
            return
        }
        lastInteractionAt = ProcessInfo.processInfo.systemUptime
        let dir = target.order >= shell.page.order ? 1 : -1
        activatePage(target, activity: activity)
        shell.keyboardTriggered = viaKeyboard
        shell.direction = dir
        shell.page = target
    }

    func selectActivitySubPage(_ subPage: ActivitySubPage) {
        let previous = shell.activitySubPage
        guard previous != subPage else { return }
        shell.activitySubPage = subPage
        if showing(.ports) {
            onActivitySubPage?(subPage)
        } else {
            releaseActivitySubPage(previous)
        }
    }

    private func releaseActivitySubPage(_ subPage: ActivitySubPage) {
        guard shell.activitySubPage != subPage || !showing(.ports) else { return }
        if subPage == .ports { ports.close() } else { processes.close() }
    }

    func openProcesses(sort: ProcessSort) {
        processes.sort = sort
        navigate(.ports, activity: .processes)
    }

    private func releasePage(_ target: PanelPage) {
        switch target {
        case .metrics: metrics.snapshot = nil
        case .ports:
            ports.close()
            processes.close()
            ProcessIconCache.shared.clear()
        case .history:
            history.snapshot = nil
            HistoryTextMetrics.clearCache()
        case .settings:
            settings.releaseSavedValues()
            previewSamples.frame = ([:], [:])
            MenuBarRunner.trimCache(clearThumbnails: true)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if isRecordingHotkey {
            isRecordingHotkey = false
            onRecordingHotkey?()
        }
        removeIdleMonitor()
        removeOutsideCloseMonitors()
        onPage?(nil)
        popover.contentViewController = nil
        host = nil
        for p in PanelPage.allCases { releasePage(p) }
        CATransaction.flush()
        if (openedViaKeyboard || NSWorkspace.shared.isVoiceOverEnabled), let button = anchorButton {
            button.window?.makeFirstResponder(button)
        }
        anchorButton = nil
        openedViaKeyboard = false
        onDidClose?(hasUnsavedDraft)
    }
}
