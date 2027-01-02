import AppKit
import Darwin
import IOKit.ps

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let sampler = Sampler()
    private var statusItem: StatusItem?
    @MainActor private var panel: PanelController?
    @MainActor private var dashboard: DashboardWindowController?
    @MainActor private var closeMemoryRelief: DispatchWorkItem?
    @MainActor private var pendingReopenWorkItem: DispatchWorkItem?
    @MainActor private var pendingNotificationTarget: AlertNotifications.ActivationTarget?
    private var launchedAt: TimeInterval = 0
    private var autoCheckTick = 0
    private var startupActionPending = true
    @MainActor private var pendingURLs: [URL] = []
    private var receivedSample = false
    private var briefPending = false
    private weak var viewMenu: NSMenu?
    private var config = Config()
    private var configIssue: String?
    private var hotkeyIssue: String?
    private var issue: String? { configIssue ?? hotkeyIssue }
    private lazy var hotkeys = HotKeys()

    @MainActor private func syncActivationPolicy() {
        let target: NSApplication.ActivationPolicy = (dashboard?.isVisible == true) ? .regular : .accessory
        if NSApp.activationPolicy() != target {
            NSApp.setActivationPolicy(target)
        }
    }

    @MainActor private func cancelCloseMemoryRelief() {
        closeMemoryRelief?.cancel()
        closeMemoryRelief = nil
    }

    @MainActor private func reclaimClosedSurfaceMemory() {
        cancelCloseMemoryRelief()
        let work = DispatchWorkItem { malloc_zone_pressure_relief(nil, 0) }
        closeMemoryRelief = work
        // AppKit and Core Animation release closed-surface pages after the close animation finishes.
        sampler.queue.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    @MainActor private func openDashboard(page: DashboardPage? = nil, historyMetric: String? = nil, processSort: ProcessSort? = nil,
                                          settingsFocus: (SettingsCategory, Int?)? = nil, compact: Bool = false) {
        cancelCloseMemoryRelief()
        if viewMenu == nil { installMainMenu() }
        if dashboard == nil {
            let controller = DashboardWindowController { [sampler] in
                try await sampler.clearPersistedHistory()
            }
            controller.onSetRunnerPreview = { [sampler] playback, owner, restart, deliver in
                sampler.setRunnerPreview(playback, owner: owner, restart: restart, inDashboard: true, deliver: deliver)
            }
            controller.onTileDemandChange = { [weak self, weak controller] demand in
                guard let self else { return }
                self.syncSettingsTilePreview(demand, targetPanel: nil, targetDashboard: controller)
            }
            controller.onDemandChange = { [weak self] demand in
                guard let self, let dash = self.dashboard else { return }
                self.sampler.setDashboardDemand(demand)
                if demand.overview {
                    self.sampler.requestSnapshot(trendKeys: demand.trendKeys, window: demand.curveWindow) { [weak dash] snap in
                        guard let dash, dash.showing(.dashboard), !dash.model.isPaused,
                              dash.model.isCompactHUD == demand.compactHUD else { return }
                        dash.telemetry.deliver(snap)
                    }
                }
                if demand.settingsVisible {
                    self.ensureUpdaterConfigured()
                    let keys = self.previewKeys(dash.previewSamplesModel?.tileDemand)
                    let gen = dash.previewSamplesModel?.activationGeneration
                    let needsImmediate = (dash.previewSamplesModel?.frame.values.isEmpty ?? true)
                        || (dash.previewSamplesModel?.isTilesPreviewActive == true && (dash.previewSamplesModel?.tileFrame.values.isEmpty ?? true))
                    self.sampler.requestSnapshot(trendKeys: keys) { [weak dash] snap in
                        guard let dash, dash.showing(.settings),
                              let preview = dash.previewSamplesModel,
                              gen == nil || preview.activationGeneration == gen else { return }
                        dash.updateLivePreview(values: snap.values, trends: snap.recent, force: needsImmediate)
                    }
                }
            }
            controller.onRescanPorts = { [weak self] in self?.sampler.rescanPorts() }
            controller.onRescanProcesses = { [weak self] in self?.sampler.rescanProcesses() }
            controller.onSaved = { [weak self] in self?.sampler.reloadConfig() }
            controller.onRecordingHotkey = { [weak self] _ in self?.syncHotkeyState() }
            controller.onDidClose = { [weak self] in
                guard let self else { return }
                self.dashboard = nil
                self.syncSettingsTilePreview(nil, targetPanel: nil, targetDashboard: nil)
                self.syncActivationPolicy()
                if self.panel == nil, AppUpdater.isInitialized {
                    AppUpdater.shared.applyPendingInstallIfReady()
                }
                self.reclaimClosedSurfaceMemory()
            }
            controller.configure(config, issue: issue)
            dashboard = controller
        }
        let passive = compact && dashboard?.model.hudClickThrough == true
        let promotedFromAccessory = !passive && NSApp.activationPolicy() != .regular
        if promotedFromAccessory {
            NSApp.setActivationPolicy(.regular)
        }
        dashboard?.show(
            page: page,
            historyMetric: historyMetric,
            processSort: processSort,
            settingsFocus: settingsFocus,
            promotedFromAccessory: promotedFromAccessory, compact: compact
        )
    }

    @MainActor private func cancelPendingReopen() {
        pendingReopenWorkItem?.cancel()
        pendingReopenWorkItem = nil
    }

    @MainActor private func showDashboardExclusive(page: DashboardPage? = nil, historyMetric: String? = nil,
                                                   processSort: ProcessSort? = nil,
                                                   settingsFocus: (SettingsCategory, Int?)? = nil) {
        cancelPendingReopen()
        let present: () -> Void = { [weak self] in
            self?.openDashboard(page: page, historyMetric: historyMetric, processSort: processSort, settingsFocus: settingsFocus)
        }
        if let panel { panel.closeForDashboard(present) }
        else { present() }
    }

    @MainActor private func toggleDashboard() {
        cancelPendingReopen()
        let closeDashboard = dashboard?.isVisible == true && dashboard?.isKeyWindow == true
        let toggle = { [weak self] in
            guard let self else { return }
            if closeDashboard { self.dashboard?.close() }
            else { self.openDashboard() }
        }
        if let panel { panel.closeForDashboard(toggle) }
        else { toggle() }
    }

    @MainActor private func open(_ page: PanelPage, byKeyboard: Bool = false) {
        if let button = statusItem?.primaryButton {
            showPanel(button, page: page, byKeyboard: byKeyboard)
        } else {
            switch page {
            case .metrics: openDashboard(page: .dashboard)
            case .ports: openDashboard(page: .ports)
            case .history: openDashboard(page: .history)
            case .settings: openDashboard(page: .settings)
            }
        }
    }
    @MainActor private func openActivity(_ subPage: ActivitySubPage) {
        guard let button = statusItem?.primaryButton else {
            openDashboard(page: subPage == .ports ? .ports : .processes)
            return
        }
        showPanel(button, page: .ports, byKeyboard: false, activity: subPage)
    }
    @MainActor private func configureUpdater() {
        let updater = AppUpdater.shared
        updater.canAutoRelaunch = { [weak self] in self?.panel == nil && self?.dashboard == nil }
        updater.onWillRelaunch = { [weak self] in self?.sampler.stop() }
        updater.onRelaunchFailed = { [weak self] in self?.sampler.start() }
        updater.configure(config.updates)
    }

    @MainActor private func ensureUpdaterConfigured() {
        if !AppUpdater.isInitialized || AppUpdater.shared.onWillRelaunch == nil {
            configureUpdater()
        }
    }

    @MainActor private func syncHotkeyState() {
        configureHotkey()
        panel?.setIssue(issue)
        dashboard?.setIssue(issue)
    }

    @MainActor private func openUpdates(refreshIfIdle: Bool) {
        ensureUpdaterConfigured()
        let focus: (SettingsCategory, Int?) = (.general, SettingsCategory.aboutCardIndex)
        if dashboard?.isVisible == true {
            showDashboardExclusive(page: .settings, settingsFocus: focus)
        } else if let button = statusItem?.primaryButton {
            showPanel(button, page: .settings, settingsFocus: focus)
        } else {
            showDashboardExclusive(page: .settings, settingsFocus: focus)
        }
        if refreshIfIdle {
            AppUpdater.shared.checkIfIdle()
        }
    }

    @MainActor private func activateNotificationTarget(_ target: AlertNotifications.ActivationTarget) {
        cancelPendingReopen()
        if startupActionPending {
            pendingNotificationTarget = target
            return
        }
        switch target {
        case .updates(let refreshIfIdle):
            openUpdates(refreshIfIdle: refreshIfIdle)
        case .metric(let metric) where ConfigFile.isKnownMetric(metric):
            if dashboard?.isVisible == true {
                showDashboardExclusive(page: .history, historyMetric: metric)
            } else if let button = statusItem?.primaryButton {
                showPanel(button, page: .history, historyMetric: metric)
            } else {
                showDashboardExclusive(page: .history, historyMetric: metric)
            }
        default:
            if dashboard?.isVisible == true {
                showDashboardExclusive(page: .dashboard)
            } else {
                open(.metrics)
            }
        }
    }

    @MainActor private func showPanel(_ button: NSStatusBarButton, page: PanelPage? = nil, byKeyboard: Bool = false,
                                      activity: ActivitySubPage? = nil,
                                      historyMetric: String? = nil,
                                      settingsFocus: (SettingsCategory, Int?)? = nil) {
        statusItem?.reveal()
        cancelCloseMemoryRelief()
        if viewMenu == nil { installMainMenu() }
        if panel == nil {
            let controller = PanelController { [sampler] in
                try await sampler.clearPersistedHistory()
            }
            controller.containsStatusButton = { [weak self] point in
                self?.statusItem?.containsStatusButton(at: point) == true
            }
            controller.previewSamples.setRunnerPreview = { [sampler] playback, owner, restart, deliver in
                sampler.setRunnerPreview(playback, owner: owner, restart: restart, deliver: deliver)
            }
            controller.previewSamples.onTileDemandChange = { [weak self, weak controller] demand in
                guard let self else { return }
                self.syncSettingsTilePreview(demand, targetPanel: controller, targetDashboard: nil)
            }
            controller.onPage = { [weak self] page in
                guard let self, let panel = self.panel else { return }
                let keys = page == .metrics ? panel.activeOverviewTrendKeys() : []
                if page == .metrics {
                    self.sampler.setOverviewDemand(
                        trendKeys: keys,
                        processes: panel.wantsOverviewProcesses,
                        ports: panel.wantsOverviewPorts
                    )
                }
                self.sampler.setPage(page, activity: panel.shell.activitySubPage)
                switch page {
                case .metrics:
                    panel.metrics.setRequiredTrendKeys(keys)
                    if panel.metrics.snapshot == nil {
                        panel.metrics.deliver(self.sampler.store.snapshot(trendKeys: keys))
                    } else {
                        self.sampler.requestSnapshot(trendKeys: keys) { [weak panel] snap in
                            guard let panel, panel.showing(.metrics) else { return }
                            panel.metrics.deliver(snap)
                        }
                    }
                case .history:
                    self.refreshHistory(in: panel)
                case .settings:
                    self.ensureUpdaterConfigured()
                    let keys = self.previewKeys(panel.previewSamples.tileDemand)
                    let needsImmediate = panel.previewSamples.frame.values.isEmpty
                        || (panel.previewSamples.isTilesPreviewActive && panel.previewSamples.tileFrame.values.isEmpty)
                    if needsImmediate {
                        let snap = self.sampler.store.snapshot(trendKeys: keys)
                        panel.updateLivePreview(values: snap.values, trends: snap.recent, force: true)
                    } else {
                        let gen = panel.previewSamples.activationGeneration
                        self.sampler.requestSnapshot(trendKeys: keys) { [weak panel] snap in
                            guard let panel, panel.showing(.settings),
                                  panel.previewSamples.activationGeneration == gen else { return }
                            panel.updateLivePreview(values: snap.values, trends: snap.recent, force: false)
                        }
                    }
                default: break
                }
            }
            controller.onOverviewDemand = { [weak self, weak controller] keys, processes, ports in
                guard let self else { return }
                self.sampler.setOverviewDemand(trendKeys: keys, processes: processes, ports: ports)
                if let controller, controller.showing(.metrics),
                   let generation = controller.metrics.setRequiredTrendKeys(keys), !keys.isEmpty {
                    self.sampler.requestSnapshot(trendKeys: keys) { [weak controller] snap in
                        guard let controller, controller.showing(.metrics) else { return }
                        controller.metrics.backfillTrends(snap, generation: generation)
                    }
                }
            }
            controller.onQuickAction = { [weak self] action in
                self?.quickApplyConfig(action) ?? false
            }
            controller.onActivitySubPage = { [weak self] subPage in
                self?.sampler.setPage(.ports, activity: subPage)
            }
            controller.history.onSelection = { [weak self] _, _ in
                guard let self, let panel = self.panel, panel.showing(.history) else { return }
                self.refreshHistory(in: panel)
            }
            controller.history.onOverlaySelection = { [weak self] _, _ in
                guard let self, let panel = self.panel, panel.showing(.history) else { return }
                self.refreshHistoryOverlay(in: panel)
            }
            controller.history.onPauseChange = { [weak self] paused in
                guard let self, let panel = self.panel, panel.showing(.history) else { return }
                self.sampler.setHistoryPaused(paused)
                if !paused {
                    self.refreshHistory(in: panel)
                    self.refreshHistoryOverlay(in: panel)
                }
            }
            controller.ports.onRescan = { [weak self] in self?.sampler.rescanPorts() }
            controller.ports.onPausedChange = { [weak self] in self?.sampler.setPortsPaused($0) }
            controller.processes.onRescan = { [weak self] in self?.sampler.rescanProcesses() }
            controller.processes.onPausedChange = { [weak self] in self?.sampler.setProcessesPaused($0) }
            controller.onSaved = { [weak self] in self?.sampler.reloadConfig() }
            controller.onRecordingHotkey = { [weak self] in self?.syncHotkeyState() }
            controller.isDashboardVisible = { [weak self] in
                self?.dashboard?.isVisible == true
            }
            controller.suppressOffSpaceDashboardFocus = { [weak self] in
                guard let dash = self?.dashboard, dash.isVisible, !dash.isOnActiveSpace else { return }
                dash.setOffSpaceKeyFocusSuppressed(true)
            }
            controller.finishDashboardFocusSuppression = { [weak self] in
                guard let dash = self?.dashboard else { return false }
                dash.releaseOffSpaceKeyFocusSoon()
                return dash.isVisible && !dash.isOnActiveSpace
            }
            controller.onDidClose = { [weak self] hasUnsavedDraft in
                guard let self else { return }
                self.sampler.setOverviewDemand(trendKeys: nil, processes: false, ports: false)
                self.syncSettingsTilePreview(nil, targetPanel: nil, targetDashboard: nil)
                if !hasUnsavedDraft {
                    self.panel = nil
                    if self.dashboard == nil, AppUpdater.isInitialized {
                        AppUpdater.shared.applyPendingInstallIfReady()
                    }
                }
                self.reclaimClosedSurfaceMemory()
            }
            controller.configure(config, issue: issue)
            panel = controller
        }
        if page == .settings, let (category, cardIndex) = settingsFocus {
            panel?.settings.focus(category: category, cardIndex: cardIndex)
        }
        panel?.show(relativeTo: button, page: page, byKeyboard: byKeyboard, activity: activity, historyMetric: historyMetric)
    }

    @MainActor private func previewKeys(_ demand: TilePreviewDemand?) -> [String] {
        let menu = Sampler.extractMenuTrendKeys(from: config.menubar.items)
        return demand?.addingTrends(to: menu) ?? menu
    }

    @MainActor private func syncSettingsTilePreview(_ demand: TilePreviewDemand?, targetPanel: PanelController?, targetDashboard: DashboardWindowController?) {
        let panelDemand = targetPanel != nil ? demand : (panel?.showing(.settings) == true ? panel?.previewSamples.tileDemand : nil)
        let dashDemand = targetDashboard != nil ? demand : (dashboard?.showing(.settings) == true ? dashboard?.previewSamplesModel?.tileDemand : nil)
        sampler.setSettingsTilePreview(.combined(panelDemand, dashDemand))
        guard let demand else { return }
        if demand.processes, let targetPanel {
            let warmProcs = targetPanel.metrics.topProcesses.sample
            if !warmProcs.isEmpty, targetPanel.previewSamples.tileProcesses.rows.isEmpty {
                targetPanel.previewSamples.tileProcesses.update(warmProcs)
            }
        }
        let panelGen = targetPanel?.previewSamples.activationGeneration
        let dashGen = targetDashboard?.previewSamplesModel?.activationGeneration
        let keys = previewKeys(demand)
        sampler.requestSnapshot(trendKeys: keys) { [weak targetPanel, weak targetDashboard] snap in
            if let targetPanel, targetPanel.showing(.settings), targetPanel.previewSamples.tileDemand == demand,
               panelGen == nil || targetPanel.previewSamples.activationGeneration == panelGen {
                let needsImmediate = targetPanel.previewSamples.tileFrame.values.isEmpty
                targetPanel.updateLivePreview(values: snap.values, trends: snap.recent, force: needsImmediate)
            }
            if let targetDashboard, targetDashboard.showing(.settings),
               let preview = targetDashboard.previewSamplesModel, preview.tileDemand == demand,
               dashGen == nil || preview.activationGeneration == dashGen {
                let needsImmediate = preview.tileFrame.values.isEmpty
                targetDashboard.updateLivePreview(values: snap.values, trends: snap.recent, force: needsImmediate)
            }
        }
    }

    @MainActor private func refreshHistory(in panel: PanelController) {
        let metric = panel.history.metric, window = panel.history.window
        sampler.setHistoryPaused(panel.history.isPaused)
        sampler.selectHistory(metric: metric, window: window) { [weak panel] snapshot in
            guard let panel, panel.showing(.history) else { return }
            panel.history.update(snapshot)
        }
        refreshHistoryOverlay(in: panel)
    }

    @MainActor private func refreshHistoryOverlay(in panel: PanelController) {
        let overlay = panel.history.overlayMetric, window = panel.history.window
        let pausedUntil = panel.history.isPaused ? panel.history.snapshot?.timestamp : nil
        sampler.selectHistoryOverlay(metric: overlay, window: window, until: pausedUntil) { [weak panel] snapshot in
            guard let panel, panel.showing(.history) else { return }
            panel.history.updateOverlay(snapshot, forced: true)
        }
    }

    private var observations: [(NotificationCenter, NSObjectProtocol)] = []
    private var powerSourceRunLoopSource: CFRunLoopSource?
    func applicationDidFinishLaunching(_ notification: Notification) {
        launchedAt = ProcessInfo.processInfo.systemUptime
        AlertNotifications.onActivate = { [weak self] target in
            self?.activateNotificationTarget(target)
        }
        AlertNotifications.installDelegate()
        MainActor.assumeIsolated {
            let awake = AwakeController.shared
            awake.onWatchNeedChanged = { [weak self] in
                self?.sampler.syncAwakeWatch()
            }
            awake.onAutoStopped = { reason in
                let body: String
                switch reason {
                case .manual: return
                case .expired:
                    body = L("保持唤醒定时已到期，系统已恢复自动休眠。")
                case .lowBattery(let pct):
                    body = L("电量降至 %d%%，已自动停止保持唤醒。", pct)
                case .processExited(let name):
                    body = L("进程 %@ 已退出，已自动停止保持唤醒。", name)
                }
                AlertNotifications.post(AlertEvent(
                    title: L("保持唤醒已停止"),
                    body: body,
                    sound: false,
                    action: "idle"
                ))
            }
        }
        let item = StatusItem()
        statusItem = item
        item.onOpenDashboard = { [weak self] in self?.showDashboardExclusive() }
        item.onToggleDashboard = { [weak self] in
            MainActor.assumeIsolated {
                self?.toggleDashboard()
            }
        }
        item.onMuteAlerts = { duration in
            MainActor.assumeIsolated {
                if let duration, duration > 0 {
                    AlertCenter.shared.mute(for: duration)
                } else {
                    AlertCenter.shared.unmute()
                }
            }
        }
        item.onPorts = { [weak self] in self?.showPanel($0, page: .ports, activity: .ports) }
        item.onProcesses = { [weak self] in self?.showPanel($0, page: .ports, activity: .processes) }
        item.onHistory = { [weak self] in self?.showPanel($0, page: .history) }
        item.onSettings = { [weak self] in self?.showPanel($0, page: .settings) }
        item.onOpen = { [weak self] button, byKeyboard, action, metric in
            guard let self else { return }
            if action != .dashboard, self.panel?.anchored(to: button) == true {
                self.panel?.close()
                return
            }
            switch action {
            case .metrics, .auto:
                self.showPanel(button, page: .metrics, byKeyboard: byKeyboard)
            case .history:
                self.showPanel(button, page: .history, byKeyboard: byKeyboard, historyMetric: metric)
            case .ports, .processes:
                self.showPanel(button, page: .ports, byKeyboard: byKeyboard, activity: action == .ports ? .ports : .processes)
            case .settings:
                self.showPanel(button, page: .settings, byKeyboard: byKeyboard)
            case .dashboard:
                self.toggleDashboard()
            }
        }
        item.onToggleRunner = { [weak self] in
            self?.quickApplyConfig(.runnerEnabled(nil))
        }
        item.onSelectRunnerState = { [weak self] stateName in
            self?.quickApplyConfig(.runnerActiveState(stateName))
        }
        item.onSelectTheme = { [weak self] theme in
            self?.quickApplyConfig(.theme(theme))
        }
        item.onSelectPreset = { [weak self] preset in
            self?.quickApplyConfig(.builtinPreset(preset))
        }
        item.onSelectSavedPreset = { [weak self] name in
            guard let self, let saved = self.config.menubar.presets?.first(where: { $0.name == name }) else { return }
            self.quickApplyConfig(.savedPreset(saved))
        }
        item.onWillRemoveButton = { [weak self] removed, replacement in
            self?.panel?.willRemoveStatusButton(removed, replacement: replacement)
        }
        item.onReveal = { [sampler] in sampler.revealMenu() }
        item.onOcclusionChange = { [sampler] allHidden, runnerHidden in
            sampler.setMenuBarOccluded(allHidden)
            sampler.setRunnerOccluded(runnerHidden)
        }
        sampler.onPorts = { [weak self] rows, forced in
            if let panel = self?.panel {
                if panel.showing(.ports), panel.shell.activitySubPage == .ports {
                    if let rows, forced || !panel.ports.isPaused { panel.ports.update(rows) }
                    panel.ports.tick()
                }
                if panel.showing(.metrics), panel.wantsOverviewPorts, let rows {
                    panel.metrics.topPorts.update(rows)
                }
                if panel.showing(.settings), panel.previewSamples.tileDemand?.ports == true, let rows {
                    panel.previewSamples.tilePorts.update(rows)
                }
            }
            if let dash = self?.dashboard {
                if dash.showing(.ports), let ports = dash.portsModel {
                    if let rows, forced || !ports.isPaused { ports.update(rows) }
                    ports.tick()
                }
                if dash.showing(.settings), let preview = dash.previewSamplesModel, preview.tileDemand?.ports == true, let rows {
                    preview.tilePorts.update(rows)
                }
            }
        }
        sampler.onProcesses = { [weak self] rows, forced in
            if let panel = self?.panel {
                if panel.showing(.ports), panel.shell.activitySubPage == .processes {
                    if let rows, forced || !panel.processes.isPaused { panel.processes.update(rows) }
                    panel.processes.tick()
                }
                if panel.showing(.metrics), panel.wantsOverviewProcesses, let rows {
                    panel.metrics.topProcesses.update(rows)
                }
                if panel.showing(.settings), panel.previewSamples.tileDemand?.processes == true, let rows {
                    panel.previewSamples.tileProcesses.update(rows)
                }
            }
            self?.dashboard?.deliverProcesses(rows, forced: forced)
            if let dash = self?.dashboard, dash.showing(.settings),
               let preview = dash.previewSamplesModel, preview.tileDemand?.processes == true, let rows {
                preview.tileProcesses.update(rows)
            }
        }
        sampler.onConfig = { [weak self] config, issue in
            guard let self else { return }
            self.config = config
            self.configIssue = issue
            PanelGlass.shared.enabled = config.liquidGlass
            let langChanged = L10n.shared.setLanguage(config.language)
            if langChanged {
                if self.viewMenu != nil { self.installMainMenu() }
                item.rebuildMenu()
            }
            self.configureHotkey()
            // Keep NSApp.appearance unset so the macOS status bar item always adapts to the
            // wallpaper behind the menu bar; apply Ticker's theme directly to popover & context menu.
            if NSApp.appearance != nil { NSApp.appearance = nil }
            item.configure(config.menubar, theme: config.theme)
            AlertNotifications.configure(runner: config.menubar.runner)
            if config.updates.autoCheck || AppUpdater.isInitialized {
                self.configureUpdater()
            }
            self.panel?.configure(config, issue: self.issue)
            self.dashboard?.configure(config, issue: self.issue)
            if self.startupActionPending {
                self.startupActionPending = false
                self.openStartupViews()
                let urls = self.pendingURLs
                self.pendingURLs.removeAll()
                for url in urls { self.handleURL(url) }
            }
        }
        sampler.onRunnerFrame = { frame in
            item.updateRunnerFrame(frame)
        }
        sampler.onAlert = { [weak self] event in
            MainActor.assumeIsolated {
                AlertCenter.shared.record(event)
                guard let self else { return }
                switch event.ruleAction {
                case "preset":
                    guard let name = event.target, !name.isEmpty else { return }
                    if let saved = self.config.menubar.presets?.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                        guard !self.config.menubar.matchesSavedPreset(saved) else { return }
                        self.quickApplyConfig(.savedPreset(saved))
                    } else if let builtin = MenuBarPreset.allCases.first(where: {
                        $0.rawValue.caseInsensitiveCompare(name) == .orderedSame || $0.title == name
                    }) {
                        guard !builtin.matches(self.config.menubar) else { return }
                        self.quickApplyConfig(.builtinPreset(builtin))
                    } else {
                        NSLog("Ticker: alert preset target '%@' not found", name)
                    }
                case "awake":
                    AwakeController.shared.applyAlertTarget(event.target)
                case "command":
                    guard let cmd = event.target, !cmd.isEmpty,
                          AlertCommandAuthorization.isAuthorized(command: cmd) else {
                        return
                    }
                    AlertCommandRunner.run(command: cmd, event: event, expectedGeneration: AlertCommandAuthorization.currentGeneration)
                default:
                    AlertNotifications.post(event)
                }
            }
        }
        sampler.onHistoryOverlay = { [weak self] overlay in
            guard let panel = self?.panel, panel.showing(.history) else { return }
            panel.history.updateOverlay(overlay)
        }
        sampler.onSample = { [weak self] values, trends, idle, resolvedRunner, menuDue, snapshot, history in
            if self?.receivedSample == false, !values.isEmpty {
                self?.receivedSample = true
                if self?.briefPending == true {
                    self?.briefPending = false
                    self?.menuCopySystemBrief()
                }
            }
            if menuDue {
                item.update(values: values, trends: trends, idle: idle, resolvedRunner: resolvedRunner)
            }
            if let history, self?.panel?.showing(.history) == true { self?.panel?.history.update(history) }
            if let snapshot, self?.panel?.showing(.metrics) == true { self?.panel?.metrics.deliver(snapshot) }
            if let panel = self?.panel, panel.showing(.ports) {
                if panel.shell.activitySubPage == .ports { panel.ports.tick() }
                else { panel.processes.tick() }
            }
            let panelSettingsVisible = self?.panel?.showing(.settings) == true
            let dashboardSettingsVisible = self?.dashboard?.showing(.settings) == true
            if panelSettingsVisible || dashboardSettingsVisible {
                MainActor.assumeIsolated { AlertCenter.shared.refreshMuteDisplay() }
            }
            if panelSettingsVisible { self?.panel?.updateLivePreview(values: values, trends: trends) }
            if let dash = self?.dashboard {
                if dash.showing(.ports) { dash.portsModel?.tick() }
                else if dash.showing(.processes) { dash.processesModel?.tick() }
                if dashboardSettingsVisible { dash.updateLivePreview(values: values, trends: trends) }
            }
            self?.panel?.checkIdleAutoClose()
            if let self, self.config.updates.autoCheck {
                self.autoCheckTick &+= 1
                if self.autoCheckTick == 15 || self.autoCheckTick % 60 == 0 {
                    AppUpdater.shared.maybeAutoCheck()
                }
            }
        }
        sampler.onDashboardSample = { [weak self] snapshot, history in
            guard let dash = self?.dashboard else { return }
            if let snapshot, dash.showing(.dashboard), !dash.model.isPaused {
                dash.telemetry.deliver(snapshot)
            }
            if let history, dash.showing(.history) {
                dash.historyModel?.update(history)
            }
        }
        sampler.onDashboardHistoryOverlay = { [weak self] overlay in
            guard let dash = self?.dashboard, dash.showing(.history) else { return }
            dash.historyModel?.updateOverlay(overlay)
        }
        let defaultCenter = NotificationCenter.default
        observations.append((defaultCenter, defaultCenter.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.sampler.setThermalState(ProcessInfo.processInfo.thermalState)
        }))
        observations.append((defaultCenter, defaultCenter.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.sampler.setLowPowerMode(ProcessInfo.processInfo.isLowPowerModeEnabled)
        }))
        let workspace = NSWorkspace.shared.notificationCenter
        for (center, event) in [(workspace, NSWorkspace.didWakeNotification), (defaultCenter, NSApplication.didBecomeActiveNotification)] {
            observations.append((center, center.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dashboard?.resyncClickThrough() }
            }))
        }
        observe(workspace, NSWorkspace.willSleepNotification, "sleep", true)
        observe(workspace, NSWorkspace.didWakeNotification, "sleep", false)
        observe(workspace, NSWorkspace.screensDidSleepNotification, "display", true)
        observe(workspace, NSWorkspace.screensDidWakeNotification, "display", false)
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, .init("com.apple.screenIsLocked"), "lock", true)
        observe(distributed, .init("com.apple.screenIsUnlocked"), "lock", false)
        observations.append((distributed, distributed.addObserver(forName: .init("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.panel?.refreshSystemTheme()
                self?.dashboard?.refreshSystemTheme()
            }
        }))
        observations.append((distributed, distributed.addObserver(forName: AlertNotifications.cliNotifyName, object: nil, queue: .main) { note in
            if let info = note.userInfo, let event = AlertEvent(cliUserInfo: info) {
                AlertNotifications.post(event)
            }
        }))
        observations.append((distributed, distributed.addObserver(forName: AwakeController.cliAwakeNotification, object: AwakeController.configKey, queue: .main) { note in
            if let info = note.userInfo {
                MainActor.assumeIsolated {
                    AwakeController.shared.handleCLINotification(info)
                }
            }
        }))
        observations.append((distributed, distributed.addObserver(forName: CLI.openPanelNotification, object: nil, queue: .main) { [weak self] note in
            let target = ((note.userInfo?["page"] as? String) ?? "").lowercased()
            MainActor.assumeIsolated {
                switch target {
                case "dashboard": self?.showDashboardExclusive()
                case "ports": self?.openActivity(.ports)
                case "processes": self?.openActivity(.processes)
                case "history": self?.open(.history)
                case "settings": self?.open(.settings)
                default: self?.open(.metrics)
                }
            }
        }))
        let powerCtx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(ctx).takeUnretainedValue()
            delegate.sampler.notifyPowerSourceChanged()
        }, powerCtx)?.takeRetainedValue() {
            powerSourceRunLoopSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            sampler.setPowerNotificationInstalled(true)
        }
        let waitForPID: pid_t? = {
            guard let raw = ProcessInfo.processInfo.environment["TICKER_WAIT_PID"] else { return nil }
            unsetenv("TICKER_WAIT_PID")
            guard let pid = pid_t(raw), pid > 0, pid != getpid() else { return nil }
            return pid
        }()
        sampler.start(waitForPID: waitForPID)
    }

    @MainActor private func openStartupViews() {
        // Build the first view and its menu using the language loaded by the sampler.
        if CommandLine.arguments.contains("--dashboard") {
            DispatchQueue.main.async { self.openDashboard() }
        }
        if CommandLine.arguments.contains("--settings") { open(.settings) }
        if CommandLine.arguments.contains("--history") { open(.history) }
        if CommandLine.arguments.contains("--open-ports") { openActivity(.ports) }
        if CommandLine.arguments.contains("--open-processes") { openActivity(.processes) }
        if CommandLine.arguments.contains("--open-panel") {
            DispatchQueue.main.async { self.statusItem?.openPanel() }
        }
        if let target = pendingNotificationTarget {
            pendingNotificationTarget = nil
            activateNotificationTarget(target)
        }
        AppUpdater.deliverPostUpdateNotificationIfNeeded()
    }

    private static func isNotificationCenterReopenEvent() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value,
              pid > 0,
              let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.lowercased() else {
            return false
        }
        return bundleID.contains("notificationcenter") || bundleID.contains("usernoted")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Protect cold launch from duplicate launcher reopen events and avoid colliding with
        // Notification Center clicks, which deliver both a reopen AppleEvent and didReceive.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - launchedAt >= 0.8 else { return false }
        guard now - AlertNotifications.lastActivationUptime >= 1.2 else { return false }
        guard !Self.isNotificationCenterReopenEvent() else { return false }
        MainActor.assumeIsolated {
            if self.dashboard?.isVisible == true {
                self.showDashboardExclusive()
                return
            }
            self.cancelPendingReopen()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingReopenWorkItem = nil
                    guard ProcessInfo.processInfo.systemUptime - AlertNotifications.lastActivationUptime >= 1.2 else { return }
                    self.showDashboardExclusive()
                }
            }
            self.pendingReopenWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        }
        return true
    }
    @inline(never)
    @discardableResult
    @MainActor private func quickApplyConfig(_ action: ConfigFile.QuickAction) -> Bool {
        do {
            do {
                try ConfigFile.performQuickAction(
                    action,
                    onPanelSaved: { field, value, previous, saved in
                        self.panel?.settings.acceptSavedPanelField(field, value: value, replacing: previous, saved: saved)
                        self.dashboard?.settingsDraft?.acceptSavedPanelField(field, value: value, replacing: previous, saved: saved)
                    }
                )
            } catch let displaced as ConfigFile.Displaced {
                NSLog("Ticker: %@", displaced.localizedDescription)
            }
            sampler.reloadConfig()
            return true
        } catch {
            NSLog("Ticker quick config update failed: %@", error.localizedDescription)
            return false
        }
    }

    @MainActor private func toggleCompactHUD() {
        cancelPendingReopen()
        if let dash = dashboard, dash.isVisible, dash.model.isCompactHUD {
            dash.close()
            return
        }
        setCompactHUD(true)
    }

    @MainActor private func setCompactHUD(_ enabled: Bool) {
        if enabled {
            let openHUD: () -> Void = { [weak self] in self?.openDashboard(page: .dashboard, compact: true) }
            if let panel { panel.closeForDashboard(openHUD) }
            else { openHUD() }
        } else if let dash = dashboard, dash.model.isCompactHUD {
            dash.model.isCompactHUD = false
        }
    }

    @MainActor private func toggleAwakeShortcut() {
        AwakeController.shared.toggleDefault()
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    @MainActor private func configureHotkey() {
        let recording = panel?.isRecordingHotkey == true || dashboard?.isRecordingHotkey == true
        if recording {
            hotkeyIssue = hotkeys.configureAll([])
        } else {
            hotkeyIssue = hotkeys.configureAll([
                ("popover", config.hotkey, { [weak self] in self?.statusItem?.openPanel(byKeyboard: true) }),
                ("dashboard", config.hotkeyDashboard, { [weak self] in self?.toggleDashboard() }),
                ("hud", config.hotkeyHUD, { [weak self] in self?.toggleCompactHUD() }),
                ("awake", config.hotkeyAwake, { [weak self] in self?.toggleAwakeShortcut() }),
                ("brief", config.hotkeyBrief, { [weak self] in self?.menuCopySystemBrief() }),
            ])
        }
        statusItem?.setIssue(issue)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls where url.scheme?.lowercased() == "ticker" && url.absoluteString.utf8.count <= 2048 {
                if startupActionPending {
                    if pendingURLs.count < 16 { pendingURLs.append(url) }
                } else { handleURL(url) }
            }
        }
    }

    @MainActor private func handleURL(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), parts.user == nil, parts.password == nil,
              parts.port == nil, parts.fragment == nil else { return }
        let path = parts.path
        guard path.isEmpty || path.first == "/" else { return }
        let arg = String(path.dropFirst())
        guard !arg.contains("/"), !arg.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return }
        let mode = arg.lowercased()
        var query = [String: String]()
        if parts.query != nil {
            guard host == "awake", ["on", "true", "1"].contains(mode),
                  let items = parts.queryItems, !items.isEmpty else { return }
            for item in items {
                let name = item.name.lowercased()
                guard ["minutes", "seconds", "display", "minbattery"].contains(name),
                      let value = item.value?.lowercased(), !value.isEmpty, query[name] == nil else { return }
                query[name] = value
            }
        }

        switch host {
        case "open":
            switch mode {
            case "dashboard": showDashboardExclusive()
            case "ports": openActivity(.ports)
            case "processes": openActivity(.processes)
            case "history": open(.history)
            case "settings": open(.settings)
            case "", "metrics", "overview": open(.metrics)
            default: return
            }
        case "hud":
            switch mode {
            case "on", "1", "true": setCompactHUD(true)
            case "off", "0", "false": setCompactHUD(false)
            case "toggle": toggleCompactHUD()
            default: return
            }
        case "awake":
            switch mode {
            case "off", "0", "false": AwakeController.shared.deactivate()
            case "toggle": toggleAwakeShortcut()
            case "on", "1", "true":
                guard query["minutes"] == nil || query["seconds"] == nil else { return }
                var duration: Double?
                if let raw = query["minutes"] ?? query["seconds"] {
                    guard let value = Double(raw) else { return }
                    let seconds = value * (query["minutes"] == nil ? 1 : 60)
                    guard seconds.isFinite, (1...AwakeController.maxDurationSeconds).contains(seconds) else { return }
                    duration = seconds
                }
                var display: Bool?
                if let raw = query["display"] {
                    switch raw {
                    case "1", "true": display = true
                    case "0", "false": display = false
                    default: return
                    }
                }
                var floor: Int??
                if let raw = query["minbattery"] {
                    guard let pct = Int(raw), (5...95).contains(pct) else { return }
                    floor = .some(pct)
                }
                AwakeController.shared.activate(duration: duration, keepDisplayOn: display, minBatteryPercent: floor)
            default: return
            }
        case "preset":
            let name = arg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            if let saved = (config.menubar.presets ?? []).first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                quickApplyConfig(.savedPreset(saved))
            } else if let builtin = MenuBarPreset.allCases.first(where: {
                $0.rawValue.caseInsensitiveCompare(name) == .orderedSame || $0.title == name
            }) {
                quickApplyConfig(.builtinPreset(builtin))
            }
        case "theme":
            let next = arg.lowercased()
            if next == "system" || next == "light" || next == "dark" {
                quickApplyConfig(.theme(next))
            }
        case "brief" where arg.isEmpty:
            if receivedSample { menuCopySystemBrief() }
            else { briefPending = true }
        default:
            break
        }
    }

    @MainActor private func installMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Ticker")
        let prefs = appMenu.addItem(withTitle: L("设置…"), action: #selector(menuSelectTab(_:)), keyEquivalent: ",")
        prefs.target = self
        prefs.tag = 6
        let close = appMenu.addItem(withTitle: L("关闭窗口"), action: #selector(menuClosePanel), keyEquivalent: "w")
        close.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("退出 Ticker"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: L("编辑"))
        editMenu.addItem(withTitle: L("撤销"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: L("重做"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L("剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("拷贝"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        let copyBrief = editMenu.addItem(withTitle: L("拷贝系统简报"), action: #selector(menuCopySystemBrief), keyEquivalent: "c")
        copyBrief.keyEquivalentModifierMask = [.command, .shift]
        copyBrief.target = self
        editMenu.addItem(withTitle: L("粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: L("视图"))
        viewMenu.delegate = self
        self.viewMenu = viewMenu
        rebuildViewMenu(viewMenu)
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        NSApp.mainMenu = main
    }

    @MainActor private func rebuildViewMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let dashEntry = menu.addItem(withTitle: L("打开监控面板…"), action: #selector(menuOpenDashboard), keyEquivalent: "0")
        dashEntry.target = self
        if let dash = dashboard, dash.model.isCompactHUD, dash.model.hudClickThrough {
            let entry = menu.addItem(withTitle: L("关闭鼠标点击穿透"), action: #selector(disableClickThrough), keyEquivalent: "")
            entry.target = self
        }
        menu.addItem(.separator())
        let titles = dashboard?.isKeyWindow == true
            ? [L("概览"), L("进程"), L("端口"), L("历史"), L("设置")]
            : [L("概览"), L("活动"), L("历史"), L("设置")]
        for (index, title) in titles.enumerated() {
            let tag = index + 1
            let entry = menu.addItem(withTitle: title, action: #selector(menuSelectTab(_:)), keyEquivalent: String(tag))
            entry.target = self
            entry.tag = tag
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            if menu === viewMenu {
                rebuildViewMenu(menu)
            }
        }
    }

    @MainActor @objc private func disableClickThrough() { dashboard?.model.hudClickThrough = false }
    @MainActor @objc private func menuOpenDashboard() { showDashboardExclusive() }
    @MainActor @objc private func menuSelectTab(_ sender: NSMenuItem) {
        let isDash = dashboard?.isKeyWindow == true
        switch sender.tag {
        case 1: if isDash { dashboard?.selectPage(.dashboard, viaKeyboard: true) } else { open(.metrics, byKeyboard: true) }
        case 2: if isDash { dashboard?.selectPage(.processes, viaKeyboard: true) } else { open(.ports, byKeyboard: true) }
        case 3: if isDash { dashboard?.selectPage(.ports, viaKeyboard: true) } else { open(.history, byKeyboard: true) }
        case 4: if isDash { dashboard?.selectPage(.history, viaKeyboard: true) } else { open(.settings, byKeyboard: true) }
        case 5: if isDash { dashboard?.selectPage(.settings, viaKeyboard: true) }
        case 6: if isDash { dashboard?.selectPage(.settings, viaKeyboard: true) } else { open(.settings, byKeyboard: true) }
        default: break
        }
    }
    @MainActor @objc private func menuCopySystemBrief() {
        let topProcesses: [ProcessDisplayItem] = {
            if let procs = dashboard?.processesModel {
                let top = procs.computeTopCPUItems()
                if !top.isEmpty { return top }
            }
            if let procs = panel?.processes {
                let top = procs.computeTopCPUItems()
                if !top.isEmpty { return top }
            }
            return []
        }()
        let devPorts: [PortRow] = {
            let rows = (dashboard?.portsModel?.visibleRows.isEmpty == false)
                ? (dashboard?.portsModel?.visibleRows ?? [])
                : (panel?.ports.visibleRows ?? [])
            return rows.filter { $0.state == "LISTEN" || $0.state == "BOUND" }
        }()
        sampler.requestSnapshot(trendKeys: nil) { snap in
            MainActor.assumeIsolated {
                SystemBrief.copyToPasteboard(values: snap.values, topProcesses: topProcesses, devPorts: devPorts)
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                if NSWorkspace.shared.isVoiceOverEnabled {
                    NSAccessibility.post(
                        element: NSApp as Any,
                        notification: .announcementRequested,
                        userInfo: [
                            .announcement: L("已拷贝系统简报"),
                            .priority: NSAccessibilityPriorityLevel.medium.rawValue
                        ]
                    )
                }
            }
        }
    }
    @MainActor @objc private func menuClosePanel() {
        if dashboard?.isKeyWindow == true { dashboard?.close() }
        else if panel?.isKeyWindow == true { panel?.close() }
        else if let key = NSApp.keyWindow { key.performClose(nil) }
        else { panel?.close() }
    }
    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ reason: String, _ paused: Bool) {
        observations.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.sampler.setPaused(reason, paused) }))
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AwakeController.shared.deactivate()
        }
        AlertCommandRunner.terminateAllNow()
        if let src = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            powerSourceRunLoopSource = nil
        }
        for (center, token) in observations { center.removeObserver(token) }
        sampler.stop()
        TimelineTracker.shared.flush()
        if AppUpdater.isInitialized {
            AppUpdater.shared.applyPendingInstallOnQuit()
        }
    }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
