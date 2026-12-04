import AppKit
import Darwin
import IOKit.ps

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let sampler = Sampler()
    private var statusItem: StatusItem?
    @MainActor private var panel: PanelController?
    private var config = Config()
    private var configIssue: String?
    private var hotkeyIssue: String?
    private var issue: String? { configIssue ?? hotkeyIssue }
    private lazy var hotkeys = HotKeys()
    @MainActor private func open(_ page: PanelPage, byKeyboard: Bool = false) {
        if let button = statusItem?.button { showPanel(button, page: page, byKeyboard: byKeyboard) }
    }
    @MainActor private func openActivity(_ subPage: ActivitySubPage) {
        guard let button = statusItem?.button else { return }
        showPanel(button, page: .ports, byKeyboard: false, activity: subPage)
    }
    @MainActor private func showPanel(_ button: NSStatusBarButton, page: PanelPage? = nil, byKeyboard: Bool = false, activity: ActivitySubPage? = nil) {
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
                    let keys = panel.metrics.activeTrendKeys(for: panel.shell.cards)
                    panel.metrics.snapshot = self.sampler.store.snapshot(trendKeys: keys)
                case .history:
                    self.refreshHistory(in: panel)
                case .settings:
                    let snap = self.sampler.store.snapshot()
                    panel.updateLivePreview(values: snap.values, trends: snap.recent, force: true)
                default: break
                }
            }
            controller.onOverviewTrendKeys = { [weak self] keys in
                self?.sampler.setOverviewTrendKeys(keys)
            }
            controller.onActivitySubPage = { [weak self] subPage in
                self?.sampler.setPage(.ports, activity: subPage)
            }
            controller.history.onSelection = { [weak self] _, _ in
                guard let self, let panel = self.panel, panel.showing(.history) else { return }
                self.refreshHistory(in: panel)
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
            }
            controller.onDidClose = { [weak self] hasUnsavedDraft in
                guard let self, !hasUnsavedDraft else { return }
                self.panel = nil
                self.sampler.setOverviewTrendKeys(nil)
                DispatchQueue.main.async {
                    malloc_zone_pressure_relief(nil, 0)
                }
                // Reclaim CoreAnimation/AppKit popover window buffers released after the close fade completes.
                self.sampler.queue.asyncAfter(deadline: .now() + 0.35) {
                    malloc_zone_pressure_relief(nil, 0)
                }
            }
            controller.configure(config, issue: issue)
            panel = controller
        }
        panel?.show(relativeTo: button, page: page, byKeyboard: byKeyboard, activity: activity)
    }
    @MainActor private func refreshHistory(in panel: PanelController) {
        let metric = panel.history.metric, window = panel.history.window
        sampler.selectHistory(metric: metric, window: window) { [weak panel] snapshot in
            guard let panel, panel.showing(.history) else { return }
            panel.history.update(snapshot)
        }
    }

    private var observations: [(NotificationCenter, NSObjectProtocol)] = []
    private var powerSourceRunLoopSource: CFRunLoopSource?
    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        let item = StatusItem()
        statusItem = item
        item.onPorts = { [weak self] in self?.openActivity(.ports) }
        item.onProcesses = { [weak self] in self?.openActivity(.processes) }
        item.onHistory = { [weak self] in self?.open(.history) }
        item.onSettings = { [weak self] in self?.open(.settings) }
        item.onOpen = { [weak self] button, byKeyboard in self?.showPanel(button, byKeyboard: byKeyboard) }
        item.onToggleRunner = { [weak self] in
            self?.quickMutateConfig { document in
                var menu = document["menubar"] as? [String: Any] ?? [:]
                var runner = menu["runner"] as? [String: Any] ?? [:]
                runner["enabled"] = !(runner["enabled"] as? Bool ?? false)
                menu["runner"] = runner
                document["menubar"] = menu
            }
        }
        item.onSelectRunnerState = { [weak self] stateName in
            self?.quickMutateConfig { document in
                var menu = document["menubar"] as? [String: Any] ?? [:]
                var runner = menu["runner"] as? [String: Any] ?? [:]
                if let stateName, !stateName.isEmpty {
                    runner["activeState"] = stateName
                } else {
                    runner.removeValue(forKey: "activeState")
                }
                menu["runner"] = runner
                document["menubar"] = menu
            }
        }
        item.onSelectTheme = { [weak self] theme in
            self?.quickMutateConfig { $0["theme"] = theme }
        }
        item.onSelectPreset = { [weak self] preset in
            self?.quickMutateConfig { document in
                var menu = document["menubar"] as? [String: Any] ?? [:]
                let layout = preset.makeMenu()
                var font = menu["font"] as? [String: Any] ?? [:]
                font["name"] = layout.font.name
                font["size"] = layout.font.size
                font["weight"] = layout.font.weight
                menu["font"] = font
                menu["layout"] = layout.layout
                menu["separator"] = layout.separator
                menu["leftPadding"] = layout.leftPadding
                menu["rightPadding"] = layout.rightPadding
                menu["itemSpacing"] = layout.itemSpacing
                menu["items"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(layout.items))
                document["menubar"] = menu
            }
        }
        item.onSelectSavedPreset = { [weak self] name in
            guard let self, let saved = self.config.menubar.presets?.first(where: { $0.name == name }) else { return }
            self.quickMutateConfig { document in
                var menu = document["menubar"] as? [String: Any] ?? [:]
                menu["layout"] = saved.layout
                menu["font"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved.font))
                menu["separator"] = saved.separator
                menu["leftPadding"] = saved.leftPadding
                menu["rightPadding"] = saved.rightPadding
                menu["itemSpacing"] = saved.itemSpacing
                if let hideWhenIdle = saved.hideWhenIdle {
                    menu["hideWhenIdle"] = hideWhenIdle
                }
                menu["items"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved.items))
                if let runner = saved.runner {
                    menu["runner"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(runner))
                }
                document["menubar"] = menu
            }
        }
        sampler.onPorts = { [weak self] rows, forced in
            guard let panel = self?.panel, panel.showing(.ports), panel.shell.activitySubPage == .ports else { return }
            if let rows, forced || !panel.ports.isPaused { panel.ports.update(rows) }
            panel.ports.tick()
        }
        sampler.onProcesses = { [weak self] rows, forced in
            guard let panel = self?.panel, panel.showing(.ports), panel.shell.activitySubPage == .processes else { return }
            if let rows, forced || !panel.processes.isPaused { panel.processes.update(rows) }
            panel.processes.tick()
        }
        sampler.onConfig = { [weak self] config, issue in
            guard let self else { return }
            self.config = config
            self.configIssue = issue
            if L10n.shared.setLanguage(config.language) {
                self.installMainMenu()
                item.rebuildMenu()
            }
            self.configureHotkey()
            // Keep NSApp.appearance unset so the macOS status bar item always adapts to the
            // wallpaper behind the menu bar; apply Ticker's theme directly to popover & context menu.
            if NSApp.appearance != nil { NSApp.appearance = nil }
            item.configure(config.menubar, theme: config.theme)
            self.panel?.configure(config, issue: self.issue)
        }
        sampler.onRunnerFrame = { frame in
            item.updateRunnerFrame(frame)
        }
        sampler.onAlert = { AlertNotifications.post($0) }
        sampler.onSample = { [weak self] values, trends, idle, resolvedRunner, snapshot, history in
            item.update(values: values, trends: trends, idle: idle, resolvedRunner: resolvedRunner)
            if let history, self?.panel?.showing(.history) == true { self?.panel?.history.update(history) }
            if let snapshot, self?.panel?.showing(.metrics) == true { self?.panel?.metrics.snapshot = snapshot }
            if let panel = self?.panel, panel.showing(.ports) {
                if panel.shell.activitySubPage == .ports { panel.ports.tick() }
                else { panel.processes.tick() }
            }
            if self?.panel?.showing(.settings) == true { self?.panel?.updateLivePreview(values: values, trends: trends) }
            self?.panel?.checkIdleAutoClose()
        }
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
        if CommandLine.arguments.contains("--settings") { open(.settings) }
        if CommandLine.arguments.contains("--history") { open(.history) }
        if CommandLine.arguments.contains("--ports") { openActivity(.ports) }
        if CommandLine.arguments.contains("--processes") { openActivity(.processes) }
        if CommandLine.arguments.contains("--open-panel") {
            DispatchQueue.main.async { item.openPanel() }
        }
    }
    @MainActor private func quickMutateConfig(_ mutate: (inout [String: Any]) throws -> Void) {
        do {
            let baseline = try ConfigFile.contents()
            var next = try ConfigFile.rawDocument(try baseline ?? ConfigFile.defaults())
            try mutate(&next)
            let data = try JSONSerialization.data(withJSONObject: next, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            do { try ConfigFile.save(data, replacing: baseline) }
            catch let displaced as ConfigFile.Displaced {
                NSLog("Ticker: %@", displaced.localizedDescription)
            }
            sampler.reloadConfig()
        } catch {
            NSLog("Ticker quick config update failed: %@", error.localizedDescription)
        }
    }

    @MainActor private func configureHotkey() {
        let spec = panel?.isRecordingHotkey == true ? "" : config.hotkey
        hotkeyIssue = hotkeys.configure(spec) { [weak self] in self?.statusItem?.openPanel(byKeyboard: true) }
        statusItem?.setIssue(issue)
    }

    private func installMainMenu() {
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
        editMenu.addItem(withTitle: L("粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: L("视图"))
        for (title, action, key) in [
            (L("概览"), #selector(menuOpenMetrics), "1"),
            (L("活动"), #selector(menuOpenPorts), "2"),
            (L("历史"), #selector(menuOpenHistory), "3"),
            (L("设置"), #selector(menuOpenSettings), "4"),
        ] {
            let entry = viewMenu.addItem(withTitle: title, action: action, keyEquivalent: key)
            entry.target = self
        }
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        NSApp.mainMenu = main
    }

    @MainActor @objc private func menuOpenMetrics() { open(.metrics, byKeyboard: true) }
    @MainActor @objc private func menuOpenPorts() { open(.ports, byKeyboard: true) }
    @MainActor @objc private func menuOpenHistory() { open(.history, byKeyboard: true) }
    @MainActor @objc private func menuOpenSettings() { open(.settings, byKeyboard: true) }
    @MainActor @objc private func menuClosePanel() { panel?.close() }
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
    }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
