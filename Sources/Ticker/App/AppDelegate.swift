import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let sampler = Sampler()
    private var statusItem: StatusItem?
    private lazy var panel = PanelController()
    private lazy var hotkeys = HotKeys()
    private var history: HistoryWindow?
    private var settings: SettingsWindow?
    private var runtimeIssue: String?
    private var windows = Config.Panel().curveWindow
    @MainActor private func openHistory() {
        if history == nil {
            let window = HistoryWindow()
            window.onVisibility = { [weak self] in self?.sampler.setHistoryOpen($0) }
            history = window
        }
        history?.configure(windows)
        history?.show()
        history?.update(sampler.store.snapshot(includingHistory: true))
    }
    @MainActor private func openSettings() {
        if settings == nil {
            let window = SettingsWindow()
            window.onSaved = { [weak self] in self?.sampler.reloadConfig() }
            settings = window
        }
        settings?.show()
        settings?.setRuntimeIssue(runtimeIssue)
    }
    private var ports: PortsWindow?
    private var portConfig = Config.Ports()
    @MainActor private func openPorts() {
        if ports == nil {
            let window = PortsWindow()
            window.onVisibility = { [weak self] in self?.sampler.setPortsOpen($0) }
            window.onRescan = { [weak self] in self?.sampler.rescanPorts() }
            ports = window
        }
        ports?.configure(portConfig)
        ports?.show()
    }
    private var observations: [(NotificationCenter, NSObjectProtocol)] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = StatusItem()
        statusItem = item
        item.onPorts = { [weak self] in self?.openPorts() }
        item.onHistory = { [weak self] in self?.openHistory() }
        item.onSettings = { [weak self] in self?.openSettings() }
        panel.onHistory = item.onHistory
        panel.onSettings = item.onSettings
        panel.onPorts = item.onPorts
        sampler.onPorts = { [weak self] rows in
            if let rows { self?.ports?.update(rows) }
            self?.ports?.tick()
        }
        panel.onVisibility = { [weak self] in self?.sampler.setPanelOpen($0) }
        item.onOpen = { [weak self] button in
            guard let self else { return }
            self.panel.show(relativeTo: button, snapshot: self.sampler.store.snapshot())
        }
        sampler.onConfig = { [weak self] config, issue in
            let hotkeyIssue = self?.hotkeys.configure(config.hotkey) { [weak item] in item?.openPanel() }
            self?.windows = config.panel.curveWindow
            self?.history?.configure(config.panel.curveWindow)
            self?.settings?.configurationChanged()
            NSApp.appearance = config.theme == "dark" ? NSAppearance(named: .darkAqua) : config.theme == "light" ? NSAppearance(named: .aqua) : nil
            item.configure(config.menubar)
            self?.portConfig = config.ports
            self?.ports?.configure(config.ports)
            let panel = config.panel
            self?.panel.configure(width: panel.width, cards: panel.cards.filter { !panel.hiddenCards.contains($0) })
            let diagnostic = issue ?? hotkeyIssue
            self?.runtimeIssue = diagnostic
            self?.settings?.setRuntimeIssue(diagnostic)
            item.setIssue(diagnostic)
        }
        sampler.onAlert = { AlertNotifications.post($0) }
        sampler.onSample = { [weak self] values, trends, idle, snapshot, history in
            item.update(values: values, trends: trends, idle: idle)
            if let history { self?.history?.update(history) }
            if let snapshot { self?.panel.update(snapshot) }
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
        if CommandLine.arguments.contains("--settings") { openSettings() }
        if CommandLine.arguments.contains("--history") { openHistory() }
        if CommandLine.arguments.contains("--ports") { openPorts() }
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
