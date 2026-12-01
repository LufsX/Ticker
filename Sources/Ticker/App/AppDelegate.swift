import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let sampler = Sampler()
    private var statusItem: StatusItem?
    private lazy var panel = PanelController()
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
            self?.portConfig = config.ports
            self?.ports?.configure(config.ports)
            let panel = config.panel
            self?.panel.configure(width: panel.width, cards: panel.cards.filter { !panel.hiddenCards.contains($0) })
            item.setIssue(issue)
        }
        sampler.onSample = { [weak self] load, snapshot in
            if load.isMeasured { item.showCPU(load) }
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
