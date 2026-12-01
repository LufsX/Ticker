import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: StatusItem?
    private var cpu = CPUProvider()
    private var interval = Sampler.baseInterval

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = StatusItem()
        statusItem = item

        Sampler.shared.onCPU = { [weak item] load in
            item?.showCPU(load)
        }
        Sampler.shared.addStage("cpu", period: 1) { [weak self] in
            guard let self else { return }
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .init(rawValue: ~0)!)
            let nextInterval = idle >= 60 ? 5.0 : Sampler.baseInterval
            if self.interval != nextInterval {
                self.interval = nextInterval
                Sampler.shared.setBaseInterval(nextInterval)
            }
            let load = self.cpu.sample()
            let cb = Sampler.shared.onCPU
            DispatchQueue.main.async { cb?(load) }
        }
        Sampler.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Sampler.shared.stop()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}
