import AppKit
import SwiftUI

@MainActor
final class PanelController: NSObject, NSPopoverDelegate {
    private let onClearHistoryCache: () async throws -> Void

    init(onClearHistoryCache: @escaping () async throws -> Void) {
        self.onClearHistoryCache = onClearHistoryCache
        super.init()
        metrics.onDemandChange = { [weak self] in
            guard let self else { return }
            self.syncOverviewDemands()
        }
        processes.onInspectPort = { [weak self] row in
            guard let self else { return }
            self.ports.focusPort(row)
            self.shell.activitySubPage = .ports
            self.onActivitySubPage?(.ports)
        }
    }

    var onPage: ((PanelPage?) -> Void)?
    var onActivitySubPage: ((ActivitySubPage) -> Void)?
    var onOverviewDemand: (([String], Bool, Bool) -> Void)?
    var onQuickAction: ((ConfigFile.QuickAction) -> Bool)?
    var onSaved: (() -> Void)?
    var onRecordingHotkey: (() -> Void)?
    var isDashboardVisible: (() -> Bool)?
    var suppressOffSpaceDashboardFocus: (() -> Void)?
    var finishDashboardFocusSuppression: (() -> Bool)?
    var onDidClose: ((_ hasUnsavedDraft: Bool) -> Void)?

    let ports = PortsModel()
    let processes = ProcessesModel()
    let history = HistoryModel()
    let settings = SettingsDraft()
    let metrics = PanelModel()
    let shell = PanelShellModel()
    let previewSamples = PreviewSampleModel()

    var isKeyWindow: Bool { popover?.contentViewController?.view.window?.isKeyWindow == true }
    var hasUnsavedDraft: Bool { settings.dirty }

    var containsStatusButton: ((NSPoint) -> Bool)?

    private struct Presentation {
        var button: NSStatusBarButton
        let page: PanelPage?
        let keyboard: Bool
        let activity: ActivitySubPage?
        let historyMetric: String?
    }

    // Non-nil throughout AppKit's close animation. Each new click replaces the destination.
    private enum AfterClose {
        case dismiss
        case panel(Presentation)
        case dashboard(() -> Void)
    }
    private var afterClose: AfterClose?
    private weak var anchorButton: NSStatusBarButton?
    private weak var previousApp: NSRunningApplication?
    private var openedViaKeyboard = false
    private(set) var isRecordingHotkey = false
    private var closeOnClickOutside = true
    private var autoCloseIdleSeconds = 60.0
    private var lastInteractionAt: TimeInterval = 0
    private var interactionMonitor: Any?
    private var globalClickMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private var workspaceActivateObserver: NSObjectProtocol?

    private var popover: NSPopover?
    private var host: NSHostingController<PanelGlassRoot<PanelShellView>?>?

    private func ensurePopover() -> NSPopover {
        if let popover { return popover }
        let created = NSPopover()
        // Transient popovers can close before a different status button receives mouseDown.
        // The outside-click monitors below recognize all of our anchors.
        created.behavior = .applicationDefined
        created.delegate = self
        popover = created
        return created
    }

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
        let hidden = Set(config.panel.hiddenMetrics)
        let layout = config.panel.resolvedLayout
        shell.overviewState.coreDisplay = config.panel.coreDisplay
        if shell.overviewState.compactList != config.panel.compactList || shell.layout != layout || shell.tiles != config.panel.tiles || shell.cards != selection || shell.hiddenMetrics != hidden {
            shell.overviewState.compactList = config.panel.compactList
            shell.layout = layout
            shell.tiles = config.panel.tiles
            shell.cards = selection
            shell.hiddenMetrics = hidden
            if showing(.metrics) { syncOverviewDemands() }
        }
        closeOnClickOutside = config.panel.closeOnClickOutside
        autoCloseIdleSeconds = config.panel.autoCloseIdleSeconds
        // Apply Ticker's explicit theme appearance with a smooth crossfade when already visible,
        // and never inherit a dark menu bar wallpaper when Light or System Light mode is active.
        applyThemeAppearance(for: config.theme)
        history.configure(HistoryWindows.bounded(config.panel.curveWindow))
        ports.configure(config.ports)
        processes.configure(config.ports)
        setIssue(issue)
        if showing(.settings) { settings.checkDisk() }
        if afterClose == nil, popover?.isShown == true {
            updatePopoverSize()
            updateIdleMonitor()
            updateOutsideCloseMonitors()
        }
    }

    func refreshSystemTheme() {
        guard activeTheme == "system" else { return }
        applyThemeAppearance(for: "system")
    }

    private func applyThemeAppearance(for theme: String) {
        let resolved = StatusItem.resolvedTheme(theme)
        let next = resolved.appearance
        func commit() {
            popover?.appearance = next
            host?.view.appearance = next
            shell.colorScheme = resolved.colorScheme
        }
        let previousName = popover?.appearance?.bestMatch(from: [.darkAqua, .aqua])
        let nextName = next?.bestMatch(from: [.darkAqua, .aqua])
        guard afterClose == nil, let activePopover = popover, activePopover.isShown, previousName != nextName,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let contentView = activePopover.contentViewController?.view.window?.contentView,
              let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds) else {
            commit()
            return
        }
        contentView.cacheDisplay(in: contentView.bounds, to: rep)
        guard let snapshot = rep.cgImage else {
            commit()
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

        commit()
        contentView.layoutSubtreeIfNeeded()

        DispatchQueue.main.async {
            CATransaction.begin()
            CATransaction.setCompletionBlock {
                overlay.removeFromSuperlayer()
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1.0
            fade.toValue = 0.0
            fade.duration = PanelMotion.stageDuration
            fade.timingFunction = PanelMotion.caTimingFunction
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
        ModalPanelGuard.isActive
            || NSApp.modalWindow != nil
            || host?.view.window?.attachedSheet != nil
            || NSApp.windows.contains { $0 is NSSavePanel && $0.isVisible }
    }

    func checkIdleAutoClose() {
        guard afterClose == nil, let activePopover = popover, activePopover.isShown, autoCloseIdleSeconds > 0 else { return }
        if isRecordingHotkey || hasActiveModalOrFilePanel || settings.dirty
            || MenuTrackingMonitor.shared.isTracking
            || ports.processAction.isBusy || processes.processAction.isBusy
            || !(host?.view.window?.childWindows?.isEmpty ?? true) {
            lastInteractionAt = ProcessInfo.processInfo.systemUptime
            return
        }
        if ProcessInfo.processInfo.systemUptime - lastInteractionAt >= autoCloseIdleSeconds {
            activePopover.performClose(nil)
        }
    }

    private func updateOutsideCloseMonitors() {
        removeOutsideCloseMonitors()
        guard popover?.isShown == true, closeOnClickOutside else { return }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            guard let self, let activePopover = self.popover, activePopover.isShown,
                  self.closeOnClickOutside, !self.hasActiveModalOrFilePanel else { return }
            let pt = NSEvent.mouseLocation
            if let win = self.host?.view.window {
                if win.frame.contains(pt) { return }
                if let children = win.childWindows, children.contains(where: { $0.isVisible && $0.frame.contains(pt) }) {
                    return
                }
            }
            if self.containsStatusButton?(pt) == true { return }
            activePopover.performClose(nil)
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let activePopover = self.popover, activePopover.isShown,
                      self.closeOnClickOutside, !self.hasActiveModalOrFilePanel else { return }
                activePopover.performClose(nil)
            }
        }
        workspaceActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                guard let self, let activePopover = self.popover, activePopover.isShown,
                      self.closeOnClickOutside, !self.hasActiveModalOrFilePanel,
                      pid != ProcessInfo.processInfo.processIdentifier else { return }
                activePopover.performClose(nil)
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
        if let observer = workspaceActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            workspaceActivateObserver = nil
        }
    }

    private func updateIdleMonitor() {
        removeIdleMonitor()
        guard popover?.isShown == true, autoCloseIdleSeconds > 0 || closeOnClickOutside else { return }
        lastInteractionAt = ProcessInfo.processInfo.systemUptime
        interactionMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]
        ) { [weak self] event in
            guard let self else { return event }
            self.lastInteractionAt = ProcessInfo.processInfo.systemUptime
            guard self.closeOnClickOutside, event.type != .mouseMoved, event.type != .scrollWheel,
                  let window = self.host?.view.window, let clicked = event.window,
                  !self.hasActiveModalOrFilePanel else { return event }
            if event.type == .keyDown && event.keyCode == 53 && clicked === window && !self.isRecordingHotkey
                && !(window.firstResponder is NSTextView) && (window.childWindows ?? []).isEmpty {
                self.close()
                return nil
            }
            guard event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown,
                  clicked !== window, clicked.parent !== window, clicked.level == .normal,
                  self.containsStatusButton?(NSEvent.mouseLocation) != true else { return event }
            self.close()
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
        guard force || (showing(.settings) && (
            previewSamples.isMenuTabActive
                || previewSamples.isTilesPreviewActive
                || previewSamples.remainingPauseDuration > 0
        )) else { return }
        previewSamples.deliverLiveFrame(values: values, trends: trends, force: force)
    }

    func showing(_ target: PanelPage) -> Bool {
        afterClose == nil && popover?.isShown == true && shell.page == target
    }

    func anchored(to button: NSStatusBarButton) -> Bool {
        if case .panel(let next) = afterClose { return next.button === button }
        return afterClose == nil && anchorButton === button && popover?.isShown == true
    }

    func willRemoveStatusButton(_ button: NSStatusBarButton, replacement: NSStatusBarButton?) {
        guard anchored(to: button) else { return }
        guard let replacement else { close(); return }
        if case .panel(var next) = afterClose {
            next.button = replacement
            afterClose = .panel(next)
        } else {
            show(relativeTo: replacement, byKeyboard: openedViaKeyboard, activity: shell.activitySubPage)
        }
    }

    func close() { close(then: .dismiss) }

    func closeForDashboard(_ toggle: @escaping () -> Void) {
        if afterClose != nil || popover?.isShown == true {
            close(then: .dashboard(toggle))
        } else {
            toggle()
        }
    }

    private func close(then destination: AfterClose) {
        if afterClose != nil {
            afterClose = destination
            return
        }
        guard let activePopover = popover, activePopover.isShown else { return }
        afterClose = destination
        // A switch already animates the incoming popover at its new anchor.
        switch destination {
        case .dismiss: activePopover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        case .panel, .dashboard: activePopover.animates = false
        }
        // Unlike performClose, close also dismisses nested popovers and cannot be vetoed.
        activePopover.close()
    }

    func show(relativeTo button: NSStatusBarButton, page target: PanelPage? = nil, byKeyboard: Bool = false,
              activity: ActivitySubPage? = nil, historyMetric: String? = nil) {
        let request = Presentation(button: button, page: target, keyboard: byKeyboard,
                                   activity: activity, historyMetric: historyMetric)
        if afterClose != nil || (popover?.isShown == true && anchorButton !== button) {
            // Showing an already visible NSPopover on another status window moves it instantly.
            close(then: .panel(request))
            return
        }
        if popover?.isShown == true {
            guard let target else { close(); return }
            if target == .history, let historyMetric {
                if history.metric != historyMetric { history.metric = historyMetric }
                else if showing(.history) { onPage?(.history) }
            }
            selectPage(target, viaKeyboard: byKeyboard, activity: activity)
            if isDashboardVisible?() ?? false {
                host?.view.window?.makeKey()
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
            return
        }
        present(request, continuing: false)
    }

    private func present(_ request: Presentation, continuing: Bool) {
        let button = request.button
        guard button.window != nil else {
            endSession()
            return
        }
        if !continuing, let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = front
        }
        anchorButton = button
        openedViaKeyboard = request.keyboard
        shell.keyboardTriggered = request.keyboard
        // A reload can move the current page without selecting a new one.
        if !continuing || request.page != nil {
            shell.page = request.page ?? .metrics
            shell.historyOriginMetric = nil
            if shell.page == .history, let metric = request.historyMetric, history.metric != metric {
                history.snapshot = nil
                history.metric = metric
            }
        }
        if let screen = button.window?.screen { shell.screenSize = screen.visibleFrame.size }
        activatePage(shell.page, activity: request.activity)
        previewSamples.isSettingsVisible = (shell.page == .settings)
        metrics.setPageVisible(shell.page == .metrics)
        let activePopover = ensurePopover()
        ensureHost(for: activePopover)
        let showTheme = settings.dirty ? (settings.rawValue(forKey: "theme") as? String ?? activeTheme) : activeTheme
        let resolved = StatusItem.resolvedTheme(showTheme)
        shell.colorScheme = resolved.colorScheme
        activePopover.appearance = resolved.appearance
        host?.view.appearance = resolved.appearance
        activePopover.contentSize = shell.preferredSize
        activePopover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        suppressOffSpaceDashboardFocus?()
        activePopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        guard afterClose == nil else { return }
        if activePopover.isShown {
            let hasDashboard = isDashboardVisible?() ?? false
            if let popWin = host?.view.window {
                // Float the menu bar popover across all Spaces and full-screen apps.
                popWin.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
                if hasDashboard {
                    // _NSPopoverWindow is already a .nonactivatingPanel NSPanel: make it key
                    // WITHOUT activating NSApp so a background Dashboard window never floats up
                    // over the currently focused app or triggers a Space switch.
                    popWin.makeKey()
                } else {
                    NSApp.activate(ignoringOtherApps: true)
                }
                // Preserve keyboard/VoiceOver initial focus for accessibility (§5),
                // while avoiding unwanted mouse-click focus bezels.
                if !request.keyboard && !NSWorkspace.shared.isVoiceOverEnabled {
                    popWin.makeFirstResponder(nil)
                }
            } else if !hasDashboard {
                NSApp.activate(ignoringOtherApps: true)
            }
            updateIdleMonitor()
            updateOutsideCloseMonitors()
        } else {
            detachPopover(activePopover)
            endSession()
        }
    }

    private func ensureHost(for activePopover: NSPopover) {
        guard host == nil else {
            if activePopover.contentViewController !== host { activePopover.contentViewController = host }
            return
        }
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
            onOpenProcesses: { [weak self] column, row in
                guard let self else { return }
                self.processes.selectSortColumn(column)
                let sample = self.metrics.topProcesses.sample
                if !sample.isEmpty, !self.processes.isPaused { self.processes.update(sample) }
                if let row { self.processes.focusOverviewProcess(row) }
                self.navigate(.ports, activity: .processes)
            },
            onOpenPort: { [weak self] row, devOnly in
                guard let self else { return }
                if let row { self.ports.focusPort(row, devOnly: devOnly) }
                else { self.ports.applyScope(devOnly: devOnly) }
                self.navigate(.ports, activity: .ports)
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
            onChangeOverviewTiles: { [weak self] next in
                guard let self, self.shell.tiles != next, self.onQuickAction?(.panelTiles(next)) == true else { return }
                self.shell.tiles = next
                self.syncOverviewDemands()
            },
            onOpenSettingsTab: { [weak self] category, cardIndex in
                guard let self else { return }
                self.settings.focus(category: category, cardIndex: cardIndex)
                self.navigate(.settings, viaKeyboard: false)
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
                self?.applyThemeAppearance(for: theme)
            },
            onClearHistoryCache: onClearHistoryCache,
            onSaved: { [weak self] in self?.onSaved?() }
        )
        let controller = NSHostingController(rootView: Optional(PanelGlassRoot(content: root)))
        controller.sizingOptions = []
        controller.preferredContentSize = shell.preferredSize
        controller.view.focusRingType = .none
        host = controller
        activePopover.contentViewController = controller
    }

    private func updatePopoverSize() {
        let target = shell.preferredSize
        host?.preferredContentSize = target
        guard let activePopover = popover, activePopover.contentSize != target else { return }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = PanelMotion.standardDuration
                ctx.timingFunction = PanelMotion.caTimingFunction
                activePopover.contentSize = target
            }
        } else {
            activePopover.contentSize = target
        }
    }

    private func activatePage(_ target: PanelPage, activity: ActivitySubPage?) {
        if target == .ports { selectActivitySubPage(activity ?? defaultActivitySubPage) }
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
        let slideFreeze = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? 0 : (viaKeyboard ? PanelMotion.keyboardDuration : PanelMotion.stageDuration) + 0.04
        if target == .settings {
            previewSamples.pauseLiveUpdates(for: max(0.32, slideFreeze))
            previewSamples.isSettingsVisible = true
        } else if shell.page == .settings {
            previewSamples.isSettingsVisible = false
            if settings.savedBanner { settings.savedBanner = false }
        }
        metrics.setPageVisible(target == .metrics)
        if target == .metrics, metrics.snapshot != nil, slideFreeze > 0 {
            metrics.freezeForTransition(duration: slideFreeze)
        }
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
        guard shell.activitySubPage != subPage || shell.page != .ports else { return }
        if subPage == .ports { ports.close() } else { processes.close() }
    }

    func activeOverviewTrendKeys() -> [String] {
        metrics.activeTrendKeys(
            for: shell.cards,
            hiddenMetrics: shell.hiddenMetrics,
            layout: shell.layout,
            tiles: shell.tiles,
            compact: shell.overviewState.compactList
        )
    }

    var wantsOverviewProcesses: Bool { metrics.topProcesses.inViewport && shell.wantsOverviewProcesses }
    var wantsOverviewPorts: Bool { metrics.topPorts.inViewport && shell.wantsOverviewPorts }

    private func syncOverviewDemands() {
        if !shell.wantsOverviewProcesses { metrics.topProcesses.clear() }
        if !shell.wantsOverviewPorts { metrics.topPorts.clear() }
        onOverviewDemand?(activeOverviewTrendKeys(), wantsOverviewProcesses, wantsOverviewPorts)
    }

    private func releasePage(_ target: PanelPage, includeSharedCaches: Bool = true) {
        switch target {
        case .metrics:
            metrics.resetBuffer()
            metrics.snapshot = nil
        case .ports:
            ports.close()
            processes.close()
            if includeSharedCaches { ProcessIconCache.shared.clear() }
        case .history:
            history.snapshot = nil
            if includeSharedCaches { HistoryTextMetrics.clearCache() }
        case .settings:
            if settings.savedBanner { settings.savedBanner = false }
            if !settings.dirty { settings.releaseSavedValues() }
            previewSamples.clearPreviews()
            if includeSharedCaches { MenuBarRunner.trimCache(clearThumbnails: true, relieveMemory: true) }
        }
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        guard popover === self.popover else { return true }
        return !hasActiveModalOrFilePanel
    }

    func popoverWillClose(_ notification: Notification) {
        guard let closingPopover = notification.object as? NSPopover, closingPopover === popover else { return }
        if afterClose == nil { afterClose = .dismiss }
        suppressOffSpaceDashboardFocus?()
        removeIdleMonitor()
        removeOutsideCloseMonitors()
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closingPopover = notification.object as? NSPopover, closingPopover === popover else { return }
        detachPopover(closingPopover)
        // A nonanimated close can finish inside StatusItem.configure, before AppKit
        // has removed the retired slots and laid out their replacements.
        DispatchQueue.main.async { [weak self] in
            self?.finishClose()
        }
    }

    private func detachPopover(_ closingPopover: NSPopover) {
        closingPopover.delegate = nil
        if isRecordingHotkey {
            isRecordingHotkey = false
            onRecordingHotkey?()
        }
        if let host {
            host.view.window?.makeFirstResponder(nil)
            // Apply the empty root before AppKit detaches the view and stops its layout passes.
            host.rootView = nil
            host.view.needsLayout = true
            host.view.layoutSubtreeIfNeeded()
            host.view.removeFromSuperview()
        }
        closingPopover.contentViewController = nil
        popover = nil
        host = nil
    }

    private func finishClose() {
        let destination = afterClose
        afterClose = nil
        switch destination {
        case .panel(let next):
            if let target = next.page, target != shell.page {
                releasePage(shell.page, includeSharedCaches: false)
            }
            present(next, continuing: true)
        case .dashboard(let toggle):
            endSession(openDashboard: toggle)
        case .dismiss, nil:
            endSession()
        }
    }

    private func endSession(openDashboard: (() -> Void)? = nil) {
        onPage?(nil)
        metrics.scrollOffset = 0
        metrics.setPageVisible(true)
        for p in PanelPage.allCases { releasePage(p, includeSharedCaches: false) }
        releaseTransientUICaches(relieveMemory: true)
        let offSpace = finishDashboardFocusSuppression?() == true
        if openDashboard == nil {
            if (openedViaKeyboard || NSWorkspace.shared.isVoiceOverEnabled), let button = anchorButton {
                button.window?.makeFirstResponder(button)
            }
            // Decide only after the animation, when a later slot click can no longer
            // turn this dismissal into a handoff to another popover or the Dashboard.
            if offSpace && NSApp.isActive {
                if let prev = previousApp, !prev.isTerminated {
                    NSApp.yieldActivation(to: prev)
                    prev.activate()
                } else {
                    NSApp.deactivate()
                }
            }
        }
        anchorButton = nil
        previousApp = nil
        openedViaKeyboard = false
        openDashboard?()
        onDidClose?(hasUnsavedDraft)
    }
}
