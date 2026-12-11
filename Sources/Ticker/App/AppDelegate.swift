import AppKit
import Darwin
import IOKit.ps

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let sampler = Sampler()
    private var statusItem: StatusItem?
    @MainActor private var panel: PanelController?
    @MainActor private var dashboard: DashboardWindowController?
    @MainActor private var closeMemoryRelief: DispatchWorkItem?
    private var launchedAt: TimeInterval = 0
    private var autoCheckTick = 0
    private var startupActionPending = true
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
        DispatchQueue.main.async {
            if !work.isCancelled { malloc_zone_pressure_relief(nil, 0) }
        }
        // AppKit and Core Animation can release more pages after the close animation.
        sampler.queue.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    @MainActor private func openDashboard(page: DashboardPage? = nil, historyMetric: String? = nil, processSort: ProcessSort? = nil,
                                          settingsFocus: (SettingsCategory, Int?)? = nil) {
        cancelCloseMemoryRelief()
        if viewMenu == nil { installMainMenu() }
        if dashboard == nil {
            let controller = DashboardWindowController { [sampler] in
                try await sampler.clearPersistedHistory()
            }
            controller.onSetRunnerPreview = { [sampler] playback, owner, restart, deliver in
                sampler.setRunnerPreview(playback, owner: owner, restart: restart, inDashboard: true, deliver: deliver)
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
                    let keys = Sampler.extractMenuTrendKeys(from: self.config.menubar.items)
                    self.sampler.requestSnapshot(trendKeys: keys) { [weak dash] snap in
                        guard let dash, dash.showing(.settings) else { return }
                        dash.updateLivePreview(values: snap.values, trends: snap.recent, force: true)
                    }
                }
            }
            controller.onRescanPorts = { [weak self] in self?.sampler.rescanPorts() }
            controller.onRescanProcesses = { [weak self] in self?.sampler.rescanProcesses() }
            controller.onSaved = { [weak self] in self?.sampler.reloadConfig() }
            controller.onRecordingHotkey = { [weak self] _ in
                guard let self else { return }
                self.configureHotkey()
                self.panel?.setIssue(self.issue)
                self.dashboard?.setIssue(self.issue)
            }
            controller.onDidClose = { [weak self] in
                guard let self else { return }
                self.dashboard = nil
                self.syncActivationPolicy()
                if self.panel == nil, AppUpdater.isInitialized {
                    AppUpdater.shared.applyPendingInstallIfReady()
                }
                self.reclaimClosedSurfaceMemory()
            }
            controller.configure(config, issue: issue)
            dashboard = controller
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        dashboard?.show(page: page, historyMetric: historyMetric, processSort: processSort, settingsFocus: settingsFocus)
    }

    @MainActor private func toggleDashboard() {
        if let dash = dashboard, dash.isVisible, dash.isKeyWindow {
            dash.close()
        } else {
            panel?.close()
            openDashboard()
        }
    }

    @MainActor private func open(_ page: PanelPage, byKeyboard: Bool = false) {
        if let button = statusItem?.button { showPanel(button, page: page, byKeyboard: byKeyboard) }
    }
    @MainActor private func openActivity(_ subPage: ActivitySubPage) {
        guard let button = statusItem?.button else { return }
        showPanel(button, page: .ports, byKeyboard: false, activity: subPage)
    }
    @MainActor private func openUpdates(refreshIfIdle: Bool) {
        if !AppUpdater.isInitialized {
            AppUpdater.shared.canAutoRelaunch = { [weak self] in self?.panel == nil && self?.dashboard == nil }
            AppUpdater.shared.configure(config.updates)
        }
        let focus: (SettingsCategory, Int?) = (.general, SettingsCategory.aboutCardIndex)
        if dashboard?.isVisible == true {
            openDashboard(page: .settings, settingsFocus: focus)
        } else if let button = statusItem?.button {
            showPanel(button, page: .settings, settingsFocus: focus)
        } else {
            openDashboard(page: .settings, settingsFocus: focus)
        }
        if refreshIfIdle {
            AppUpdater.shared.checkIfIdle()
        }
    }

    @MainActor private func showPanel(_ button: NSStatusBarButton, page: PanelPage? = nil, byKeyboard: Bool = false,
                                      activity: ActivitySubPage? = nil,
                                      settingsFocus: (SettingsCategory, Int?)? = nil) {
        cancelCloseMemoryRelief()
        if viewMenu == nil { installMainMenu() }
        if panel == nil {
            let controller = PanelController { [sampler] in
                try await sampler.clearPersistedHistory()
            }
            controller.previewSamples.setRunnerPreview = { [sampler] playback, owner, restart, deliver in
                sampler.setRunnerPreview(playback, owner: owner, restart: restart, deliver: deliver)
            }
            controller.onPage = { [weak self] page in
                guard let self, let panel = self.panel else { return }
                self.sampler.setPage(page, activity: panel.shell.activitySubPage)
                switch page {
                case .metrics:
                    let keys = panel.metrics.activeTrendKeys(for: panel.shell.cards, hiddenMetrics: panel.shell.hiddenMetrics)
                    panel.metrics.setRequiredTrendKeys(keys)
                    panel.metrics.deliver(self.sampler.store.snapshot(trendKeys: keys))
                case .history:
                    self.refreshHistory(in: panel)
                case .settings:
                    let keys = Sampler.extractMenuTrendKeys(from: self.config.menubar.items)
                    let snap = self.sampler.store.snapshot(trendKeys: keys)
                    panel.updateLivePreview(values: snap.values, trends: snap.recent, force: true)
                default: break
                }
            }
            controller.onOverviewTrendKeys = { [weak self, weak controller] keys in
                guard let self else { return }
                controller?.metrics.setRequiredTrendKeys(keys)
                self.sampler.setOverviewTrendKeys(keys)
                if let controller, controller.showing(.metrics) {
                    controller.metrics.deliver(self.sampler.store.snapshot(trendKeys: keys))
                }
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
            controller.onRecordingHotkey = { [weak self] in
                guard let self else { return }
                self.configureHotkey()
                self.panel?.setIssue(self.issue)
                self.dashboard?.setIssue(self.issue)
            }
            controller.isDashboardVisible = { [weak self] in
                self?.dashboard?.isVisible == true
            }
            controller.onWillOpen = { [weak self] in
                guard let dash = self?.dashboard, dash.isVisible, !dash.isOnActiveSpace else { return }
                dash.setOffSpaceKeyFocusSuppressed(true)
            }
            controller.onWillClose = { [weak self] in
                guard let dash = self?.dashboard, dash.isVisible, !dash.isOnActiveSpace else { return false }
                dash.setOffSpaceKeyFocusSuppressed(true)
                return true
            }
            controller.onDidFinishClose = { [weak self] in
                self?.dashboard?.releaseOffSpaceKeyFocusSoon()
            }
            controller.onDidClose = { [weak self] hasUnsavedDraft in
                guard let self else { return }
                self.sampler.setOverviewTrendKeys(nil)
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
        panel?.show(relativeTo: button, page: page, byKeyboard: byKeyboard, activity: activity)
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
        sampler.selectHistoryOverlay(metric: overlay, window: window) { [weak panel] snapshot in
            guard let panel, panel.showing(.history) else { return }
            panel.history.updateOverlay(snapshot)
        }
    }

    private var observations: [(NotificationCenter, NSObjectProtocol)] = []
    private var powerSourceRunLoopSource: CFRunLoopSource?
    func applicationDidFinishLaunching(_ notification: Notification) {
        launchedAt = ProcessInfo.processInfo.systemUptime
        AlertNotifications.onActivate = { [weak self] target in
            guard let self else { return }
            switch target {
            case .updates(let refreshIfIdle):
                self.openUpdates(refreshIfIdle: refreshIfIdle)
            case .metric(let metric) where ConfigFile.isKnownMetric(metric):
                if self.dashboard?.isVisible == true {
                    self.openDashboard(page: .history, historyMetric: metric)
                } else if let button = self.statusItem?.button {
                    self.showPanel(button, page: .history)
                    self.panel?.history.metric = metric
                    if let panel = self.panel { self.refreshHistory(in: panel) }
                }
            default:
                if self.dashboard?.isVisible == true {
                    self.openDashboard(page: .dashboard)
                } else {
                    self.open(.metrics)
                }
            }
        }
        AlertNotifications.installDelegate()
        let item = StatusItem()
        statusItem = item
        item.onOpenDashboard = { [weak self] in self?.openDashboard() }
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
        item.onPorts = { [weak self] in self?.openActivity(.ports) }
        item.onProcesses = { [weak self] in self?.openActivity(.processes) }
        item.onHistory = { [weak self] in self?.open(.history) }
        item.onSettings = { [weak self] in self?.open(.settings) }
        item.onOpen = { [weak self] button, byKeyboard in self?.showPanel(button, byKeyboard: byKeyboard) }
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
        item.onOcclusionChange = { [weak self] occluded in
            self?.sampler.setMenuBarOccluded(occluded)
        }
        sampler.onPorts = { [weak self] rows, forced in
            if let panel = self?.panel, panel.showing(.ports), panel.shell.activitySubPage == .ports {
                if let rows, forced || !panel.ports.isPaused { panel.ports.update(rows) }
                panel.ports.tick()
            }
            if let dash = self?.dashboard, dash.showing(.ports), let ports = dash.portsModel {
                if let rows, forced || !ports.isPaused { ports.update(rows) }
                ports.tick()
            }
        }
        sampler.onProcesses = { [weak self] rows, forced in
            if let panel = self?.panel, panel.showing(.ports), panel.shell.activitySubPage == .processes {
                if let rows, forced || !panel.processes.isPaused { panel.processes.update(rows) }
                panel.processes.tick()
            }
            self?.dashboard?.deliverProcesses(rows, forced: forced)
        }
        sampler.onConfig = { [weak self] config, issue in
            guard let self else { return }
            self.config = config
            self.configIssue = issue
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
                AppUpdater.shared.canAutoRelaunch = { [weak self] in self?.panel == nil && self?.dashboard == nil }
                AppUpdater.shared.configure(config.updates)
            }
            self.panel?.configure(config, issue: self.issue)
            self.dashboard?.configure(config, issue: self.issue)
            if self.startupActionPending {
                self.startupActionPending = false
                self.openStartupViews()
            }
        }
        sampler.onRunnerFrame = { frame in
            item.updateRunnerFrame(frame)
        }
        sampler.onAlert = { event in
            MainActor.assumeIsolated {
                AlertCenter.shared.record(event)
            }
            AlertNotifications.post(event)
        }
        sampler.onHistoryOverlay = { [weak self] overlay in
            guard let panel = self?.panel, panel.showing(.history) else { return }
            panel.history.updateOverlay(overlay)
        }
        sampler.onSample = { [weak self] values, trends, idle, resolvedRunner, menuDue, snapshot, history in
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
            guard let info = note.userInfo else { return }
            let title = (info["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let body = (info["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let subtitle = (info["subtitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty || !body.isEmpty else { return }
            let sound = (info["sound"] as? Bool) ?? true
            let action = (info["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let icon = (info["icon"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let attachIcon = (info["attachIcon"] as? Bool) ?? true
            AlertNotifications.post(AlertEvent(
                title: title.isEmpty ? "Ticker" : title,
                body: body,
                subtitle: subtitle,
                sound: sound,
                action: (action?.isEmpty == false) ? action : nil,
                icon: (icon?.isEmpty == false) ? icon : nil,
                attachIcon: attachIcon
            ))
        }))
        observations.append((distributed, distributed.addObserver(forName: CLI.openPanelNotification, object: nil, queue: .main) { [weak self] note in
            let target = ((note.userInfo?["page"] as? String) ?? "").lowercased()
            MainActor.assumeIsolated {
                switch target {
                case "dashboard": self?.openDashboard()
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
        sampler.start()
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
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Protect cold launch from duplicate launcher reopen events; all subsequent opens show the Dashboard.
        guard ProcessInfo.processInfo.systemUptime - launchedAt >= 0.8 else { return false }
        MainActor.assumeIsolated {
            self.openDashboard()
        }
        return true
    }
    @inline(never)
    @MainActor private func quickApplyConfig(_ action: ConfigFile.QuickAction) {
        do {
            do { try ConfigFile.performQuickAction(action) }
            catch let displaced as ConfigFile.Displaced {
                NSLog("Ticker: %@", displaced.localizedDescription)
            }
            sampler.reloadConfig()
        } catch {
            NSLog("Ticker quick config update failed: %@", error.localizedDescription)
        }
    }

    @MainActor private func configureHotkey() {
        let recording = panel?.isRecordingHotkey == true || dashboard?.isRecordingHotkey == true
        let spec = recording ? "" : config.hotkey
        hotkeyIssue = hotkeys.configure(spec) { [weak self] in self?.statusItem?.openPanel(byKeyboard: true) }
        statusItem?.setIssue(issue)
    }

    @MainActor private func installMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Ticker")
        let prefs = appMenu.addItem(withTitle: L("设置…"), action: #selector(menuOpenSettings), keyEquivalent: ",")
        prefs.target = self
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
        menu.addItem(.separator())
        let entries: [(String, Selector, String)]
        if dashboard?.isKeyWindow == true {
            entries = [
                (L("概览"), #selector(menuOpenMetrics), "1"),
                (L("进程"), #selector(menuOpenPorts), "2"),
                (L("端口"), #selector(menuOpenHistory), "3"),
                (L("历史"), #selector(menuOpenTab4), "4"),
                (L("设置"), #selector(menuOpenTab5), "5"),
            ]
        } else {
            entries = [
                (L("概览"), #selector(menuOpenMetrics), "1"),
                (L("活动"), #selector(menuOpenPorts), "2"),
                (L("历史"), #selector(menuOpenHistory), "3"),
                (L("设置"), #selector(menuOpenTab4), "4"),
            ]
        }
        for (title, action, key) in entries {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            entry.target = self
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            if menu === viewMenu {
                rebuildViewMenu(menu)
            }
        }
    }

    @MainActor @objc private func menuOpenDashboard() { openDashboard() }
    @MainActor @objc private func menuOpenMetrics() {
        if dashboard?.isKeyWindow == true { dashboard?.selectPage(.dashboard, viaKeyboard: true) }
        else { open(.metrics, byKeyboard: true) }
    }
    @MainActor @objc private func menuOpenPorts() {
        if dashboard?.isKeyWindow == true { dashboard?.selectPage(.processes, viaKeyboard: true) }
        else { open(.ports, byKeyboard: true) }
    }
    @MainActor @objc private func menuOpenHistory() {
        if dashboard?.isKeyWindow == true { dashboard?.selectPage(.ports, viaKeyboard: true) }
        else { open(.history, byKeyboard: true) }
    }
    @MainActor @objc private func menuOpenTab4() {
        if dashboard?.isKeyWindow == true { dashboard?.selectPage(.history, viaKeyboard: true) }
        else { open(.settings, byKeyboard: true) }
    }
    @MainActor @objc private func menuOpenTab5() {
        if dashboard?.isKeyWindow == true { dashboard?.selectPage(.settings, viaKeyboard: true) }
    }
    @MainActor @objc private func menuOpenSettings() {
        if dashboard?.isKeyWindow == true { dashboard?.selectPage(.settings, viaKeyboard: true) }
        else { open(.settings, byKeyboard: true) }
    }
    @MainActor @objc private func menuCopySystemBrief() {
        let topProcesses: [ProcessDisplayItem] = {
            if let procs = dashboard?.processesModel {
                if procs.hasOverviewSample || !procs.topCPUItems.isEmpty { return procs.topCPUItems }
                if !procs.items.isEmpty { return procs.items }
            }
            if let procs = panel?.processes {
                if !procs.topCPUItems.isEmpty { return procs.topCPUItems }
                if !procs.items.isEmpty { return procs.items }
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
        if let src = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            powerSourceRunLoopSource = nil
        }
        for (center, token) in observations { center.removeObserver(token) }
        sampler.stop()
        AppUpdater.shared.applyPendingInstallOnQuit()
    }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
