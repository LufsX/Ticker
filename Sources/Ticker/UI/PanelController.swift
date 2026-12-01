import AppKit
import SwiftUI

@MainActor
final class PanelController: NSObject, NSPopoverDelegate {
    var onHistory: (() -> Void)?
    var onSettings: (() -> Void)?
    var onPorts: (() -> Void)?
    var onVisibility: ((Bool) -> Void)?

    private lazy var popover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        return popover
    }()
    private var host: NSHostingController<MetricsPanel>?
    private let model = PanelModel()
    private var visible = false
    private var width = 320.0
    private var cards = ["cpu", "memory", "network"]
    private var screenSize = CGSize(width: 1024, height: 768)

    nonisolated override init() { super.init() }

    func configure(width: Double, cards: [String]) {
        let newWidth = width.isFinite ? max(240, width) : 320
        let supported = ["cpu", "memory", "swap", "network", "gpu", "thermal", "disk", "battery", "fan"]
        var seen = Set<String>()
        let newCards = cards.filter { supported.contains($0) && seen.insert($0).inserted }
        guard newWidth != self.width || newCards != self.cards else { return }
        self.width = newWidth
        self.cards = newCards
        if visible { render() }
    }

    func show(relativeTo button: NSStatusBarButton, snapshot: @autoclosure () -> PanelSnapshot) {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        model.snapshot = snapshot()
        if let screen = button.window?.screen { screenSize = screen.visibleFrame.size }
        render()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    func update(_ snapshot: PanelSnapshot) {
        guard visible, snapshot.timestamp >= (model.snapshot?.timestamp ?? 0) else { return }
        model.snapshot = snapshot
    }

    func popoverDidShow(_ notification: Notification) {
        visible = true
        onVisibility?(true)
    }

    func popoverDidClose(_ notification: Notification) {
        visible = false
        onVisibility?(false)
        popover.contentViewController = nil
        host = nil
        model.snapshot = nil
    }

    private func render() {
        let panel = MetricsPanel(onHistory: { [weak self] in self?.popover.performClose(nil); self?.onHistory?() }, onSettings: { [weak self] in self?.popover.performClose(nil); self?.onSettings?() }, onPorts: { [weak self] in self?.popover.performClose(nil); self?.onPorts?() }, model: model, cards: cards, width: min(width, screenSize.width - 24),
                                 heightLimit: screenSize.height - 40)
        if let host {
            host.rootView = panel
        } else {
            let controller = NSHostingController(rootView: panel)
            controller.sizingOptions = [.preferredContentSize]
            host = controller
            popover.contentViewController = controller
        }
    }
}
