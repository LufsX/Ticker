import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let sampler = Sampler()
    private var statusItem: StatusItem?
    @MainActor private var panel: PanelController?
    private var config = Config()
    private var issue: String?
    private lazy var hotkeys = HotKeys()
    @MainActor private func open(_ page: PanelPage) {
        if let button = statusItem?.button { showPanel(button, page: page) }
    }
    @MainActor private func showPanel(_ button: NSStatusBarButton, page: PanelPage? = nil) {
        if panel == nil {
            let controller = PanelController()
            controller.onPage = { [weak self] page in
                guard let self, let panel = self.panel else { return }
                self.sampler.setPage(page)
                switch page {
                case .metrics: panel.metrics.snapshot = self.sampler.store.snapshot()
                case .history: panel.history.update(self.sampler.store.historySnapshot(for: panel.history.metric))
                default: break
                }
            }
            controller.history.onSelection = { [weak self] key in
                guard let self, let panel = self.panel, panel.showing(.history) else { return }
                self.sampler.selectHistoryMetric(key)
                panel.history.update(self.sampler.store.historySnapshot(for: key))
            }
            controller.ports.onRescan = { [weak self] in self?.sampler.rescanPorts() }
            controller.onSaved = { [weak self] in self?.sampler.reloadConfig() }
            controller.configure(config, issue: issue)
            panel = controller
        }
        panel?.show(relativeTo: button, page: page)
    }
    private var observations: [(NotificationCenter, NSObjectProtocol)] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = StatusItem()
        statusItem = item
        item.onPorts = { [weak self] in self?.open(.ports) }
        item.onHistory = { [weak self] in self?.open(.history) }
        item.onSettings = { [weak self] in self?.open(.settings) }
        item.onOpen = { [weak self] in self?.showPanel($0) }
        sampler.onPorts = { [weak self] rows in
            guard let panel = self?.panel, panel.showing(.ports) else { return }
            if let rows { panel.ports.update(rows) }
            panel.ports.tick()
        }
        sampler.onConfig = { [weak self] config, issue in
            let hotkeyIssue = self?.hotkeys.configure(config.hotkey) { [weak item] in item?.openPanel() }
            NSApp.appearance = config.theme == "dark" ? NSAppearance(named: .darkAqua) : config.theme == "light" ? NSAppearance(named: .aqua) : nil
            item.configure(config.menubar)
            self?.config = config
            self?.issue = issue ?? hotkeyIssue
            self?.panel?.configure(config, issue: issue ?? hotkeyIssue)
            item.setIssue(issue ?? hotkeyIssue)
        }
        sampler.onAlert = { AlertNotifications.post($0) }
        sampler.onSample = { [weak self] values, trends, idle, snapshot, history in
            item.update(values: values, trends: trends, idle: idle)
            if let history, self?.panel?.showing(.history) == true { self?.panel?.history.update(history) }
            if let snapshot, self?.panel?.showing(.metrics) == true { self?.panel?.metrics.snapshot = snapshot }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification, "sleep", true)
        observe(workspace, NSWorkspace.didWakeNotification, "sleep", false)
        observe(workspace, NSWorkspace.screensDidSleepNotification, "display", true)
        observe(workspace, NSWorkspace.screensDidWakeNotification, "display", false)
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, .init("com.apple.screenIsLocked"), "lock", true)
        observe(distributed, .init("com.apple.screenIsUnlocked"), "lock", false)
        sampler.start()
        if CommandLine.arguments.contains("--settings") { open(.settings) }
        if CommandLine.arguments.contains("--history") { open(.history) }
        if CommandLine.arguments.contains("--ports") { open(.ports) }
        if CommandLine.arguments.contains("--open-panel") {
            DispatchQueue.main.async { item.openPanel() }
        }
    }
    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ reason: String, _ paused: Bool) {
        observations.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.sampler.setPaused(reason, paused) }))
    }
    func applicationWillTerminate(_ notification: Notification) {
        for (center, token) in observations { center.removeObserver(token) }
        sampler.stop()
    }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
