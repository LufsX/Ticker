import AppKit
import Darwin
import SwiftUI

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
        processes.onInspectPort = { [weak self] row in
            guard let self else { return }
            self.ports.focusPort(row)
            self.shell.activitySubPage = .ports
            self.onActivitySubPage?(.ports)
        }
    }

    var onPage: ((PanelPage?) -> Void)?
    var onActivitySubPage: ((ActivitySubPage) -> Void)?
    var onOverviewTrendKeys: (([String]) -> Void)?
    var onSaved: (() -> Void)?
    var onRecordingHotkey: (() -> Void)?
    var isDashboardVisible: (() -> Bool)?
    var onWillOpen: (() -> Void)?
    var onWillClose: (() -> Bool)?
    var onDidFinishClose: (() -> Void)?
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

    private weak var anchorButton: NSStatusBarButton?
    private weak var previousApp: NSRunningApplication?
    private var closedByOutsideClick = false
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
    private var host: NSHostingController<PanelShellView>?
    private var memoryReliefWorkItem: DispatchWorkItem?

    private func ensurePopover() -> NSPopover {
        if let popover { return popover }
        let created = NSPopover()
        created.behavior = closeOnClickOutside ? .transient : .applicationDefined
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
        shell.cards = selection
        shell.hiddenMetrics = Set(config.panel.hiddenMetrics)
        let nextScheme: ColorScheme = StatusItem.isDarkTheme(config.theme) ? .dark : .light
        let nextAppearance = StatusItem.resolvedThemeAppearance(for: config.theme)
        onOverviewTrendKeys?(metrics.activeTrendKeys(for: selection, hiddenMetrics: shell.hiddenMetrics))
        closeOnClickOutside = config.panel.closeOnClickOutside
        autoCloseIdleSeconds = config.panel.autoCloseIdleSeconds
        popover?.behavior = closeOnClickOutside ? .transient : .applicationDefined
        // Apply Ticker's explicit theme appearance with a smooth crossfade when already visible,
        // and never inherit a dark menu bar wallpaper when Light or System Light mode is active.
        applyThemeAppearance(nextAppearance, colorScheme: nextScheme)
        history.configure(HistoryWindows.bounded(config.panel.curveWindow))
        ports.configure(config.ports)
        processes.configure(config.ports)
        setIssue(issue)
        if showing(.settings) { settings.checkDisk() }
        if popover?.isShown == true {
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
        let previousName = popover?.appearance?.bestMatch(from: [.darkAqua, .aqua])
        let nextName = next?.bestMatch(from: [.darkAqua, .aqua])
        guard let activePopover = popover, activePopover.isShown, previousName != nextName,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let contentView = activePopover.contentViewController?.view.window?.contentView,
              let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds) else {
            popover?.appearance = next
            host?.view.appearance = next
            shell.colorScheme = colorScheme
            return
        }
        contentView.cacheDisplay(in: contentView.bounds, to: rep)
        guard let snapshot = rep.cgImage else {
            activePopover.appearance = next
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

        activePopover.appearance = next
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
        NSApp.modalWindow != nil || NSApp.windows.contains { $0 is NSSavePanel && $0.isVisible }
    }

    func checkIdleAutoClose() {
        guard let activePopover = popover, activePopover.isShown, autoCloseIdleSeconds > 0 else { return }
        if isRecordingHotkey || hasActiveModalOrFilePanel || settings.dirty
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
            if let btn = self.anchorButton, let btnWin = btn.window {
                let rectInWin = btn.convert(btn.bounds, to: nil)
                let screenRect = btnWin.convertToScreen(rectInWin)
                if screenRect.contains(pt) { return }
            }
            self.closedByOutsideClick = true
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
                self.closedByOutsideClick = true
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
        guard popover?.isShown == true, autoCloseIdleSeconds > 0 else { return }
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
        guard force || (showing(.settings) && previewSamples.isMenuTabActive) else { return }
        previewSamples.frame = (values, trends)
    }

    func showing(_ target: PanelPage) -> Bool { popover?.isShown == true && shell.page == target }

    func close() {
        if let activePopover = popover, activePopover.isShown { activePopover.performClose(nil) }
    }

    func show(relativeTo button: NSStatusBarButton, page target: PanelPage? = nil, byKeyboard: Bool = false,
              activity: ActivitySubPage? = nil) {
        memoryReliefWorkItem?.cancel()
        memoryReliefWorkItem = nil
        if let activePopover = popover, activePopover.isShown {
            if let target { selectPage(target, viaKeyboard: byKeyboard, activity: activity) } else { activePopover.performClose(nil) }
            return
        }
        anchorButton = button
        openedViaKeyboard = byKeyboard
        closedByOutsideClick = false
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = front
        } else {
            previousApp = nil
        }
        shell.page = target ?? .metrics
        shell.historyOriginMetric = nil
        if let screen = button.window?.screen { shell.screenSize = screen.visibleFrame.size }
        activatePage(shell.page, activity: activity)
        let activePopover = ensurePopover()
        ensureHost(for: activePopover)
        let showTheme = settings.dirty ? (settings.rawValue(forKey: "theme") as? String ?? activeTheme) : activeTheme
        shell.colorScheme = StatusItem.isDarkTheme(showTheme) ? .dark : .light
        let showAppearance = StatusItem.resolvedThemeAppearance(for: showTheme)
        activePopover.appearance = showAppearance
        host?.view.appearance = showAppearance
        activePopover.behavior = closeOnClickOutside ? .transient : .applicationDefined
        activePopover.contentSize = shell.preferredSize
        activePopover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        onWillOpen?()
        activePopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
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
                if !byKeyboard && !NSWorkspace.shared.isVoiceOverEnabled {
                    popWin.makeFirstResponder(nil)
                }
            } else if !hasDashboard {
                NSApp.activate(ignoringOtherApps: true)
            }
            updateIdleMonitor()
            updateOutsideCloseMonitors()
        } else {
            onPage?(nil)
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
        activePopover.contentViewController = controller
    }

    private func updatePopoverSize(animated: Bool) {
        let target = shell.preferredSize
        host?.preferredContentSize = target
        guard let activePopover = popover, activePopover.contentSize != target else { return }
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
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
            if settings.savedBanner { settings.savedBanner = false }
            if !settings.dirty { settings.releaseSavedValues() }
            previewSamples.frame = ([:], [:])
            MenuBarRunner.trimCache(clearThumbnails: true, relieveMemory: true)
        }
    }

    func popoverWillClose(_ notification: Notification) {
        guard onWillClose?() == true else { return }
        let targetApp = previousApp
        let outsideClick = closedByOutsideClick
        if !outsideClick, NSApp.isActive {
            if let prev = targetApp, !prev.isTerminated {
                NSApp.yieldActivation(to: prev)
                prev.activate()
            } else {
                NSApp.deactivate()
            }
        } else if outsideClick {
            // If the outside click landed on a non-activating surface (e.g. menu bar blank area)
            // and Ticker stayed active, yield back to the previous app on this Space instead of
            // letting macOS jump back to the Dashboard's Space.
            DispatchQueue.main.async {
                guard NSApp.isActive else { return }
                if let prev = targetApp, !prev.isTerminated {
                    NSApp.yieldActivation(to: prev)
                    prev.activate()
                } else {
                    NSApp.deactivate()
                }
            }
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
        if let host {
            host.view.window?.makeFirstResponder(nil)
            host.view.removeFromSuperview()
        }
        if let activePopover = popover {
            activePopover.contentViewController = nil
            activePopover.delegate = nil
        }
        popover = nil
        host = nil
        settings.releaseSavedValues()
        metrics.scrollOffset = 0
        for p in PanelPage.allCases { releasePage(p) }
        FontFamilyPicker.releaseTransientCaches()
        Killer.clearProtectedCache()
        MenuBarRunner.trimCache(clearThumbnails: true)
        CATransaction.flush()
        memoryReliefWorkItem?.cancel()
        let relief = DispatchWorkItem {
            malloc_zone_pressure_relief(nil, 0)
        }
        memoryReliefWorkItem = relief
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: relief)
        if (openedViaKeyboard || NSWorkspace.shared.isVoiceOverEnabled), let button = anchorButton {
            button.window?.makeFirstResponder(button)
        }
        anchorButton = nil
        previousApp = nil
        closedByOutsideClick = false
        openedViaKeyboard = false
        onDidFinishClose?()
        onDidClose?(hasUnsavedDraft)
    }
}
