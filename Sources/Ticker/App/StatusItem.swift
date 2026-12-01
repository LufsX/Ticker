import AppKit

/// Keep the system button as the click target. Updating its title or image can
/// trigger layout of adjacent menu extras even when our reserved width is fixed.
private final class StatusDrawingView: NSView {
    var content: NSImage? { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let content else { return }
        let size = content.size
        let rect = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                          width: size.width, height: size.height)
        content.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
    }
}

final class StatusItem: NSObject {
    var onOpen: ((NSStatusBarButton) -> Void)?
    var onPorts: (() -> Void)?
    var onHistory: (() -> Void)?
    var onSettings: (() -> Void)?

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let drawing = StatusDrawingView()
    private var dsl = MenuDSL(Config.Menu())
    private var hideWhenIdle = false, idle = false, revealed = false
    private var values: [String: Double] = [:], trends: [String: [MetricPoint]] = [:]
    private var font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

    private struct Environment: Equatable {
        let appearance: NSAppearance.Name, scale: CGFloat, font: NSFont
    }
    private var environment: Environment?
    private var reservedWidth: CGFloat = 0
    private var wasHidden = false
    private var displayed: [MenuBarSegment] = []
    private var images: [[MenuBarSegment]: NSImage] = [:]

    override init() {
        super.init()
        if let button = item.button {
            button.target = self
            button.action = #selector(handleClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.setAccessibilityLabel("Ticker")
            drawing.frame = button.bounds
            drawing.autoresizingMask = [.width, .height]
            button.addSubview(drawing)
        }
        add("Ports…", #selector(openPorts))
        add("History…", #selector(openHistory))
        add("Settings…", #selector(openSettings), key: ",")
        menu.addItem(.separator())
        add("Quit Ticker", #selector(quit), key: "q")
        configure(Config.Menu())
    }

    private func add(_ title: String, _ action: Selector, key: String = "") {
        menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
    }

    func configure(_ config: Config.Menu) {
        reservedWidth = 0
        dsl = MenuDSL(config)
        hideWhenIdle = config.hideWhenIdle
        let size = CGFloat(min(MenuBarRenderer.barHeight - 2, max(6, config.font.size)))
        font = NSFont(name: config.font.name, size: size) ?? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium)
        refresh()
    }

    func update(values: [String: Double], trends: [String: [MetricPoint]], idle: Bool) {
        self.values = values; self.trends = trends
        if !idle { revealed = false }
        self.idle = idle
        refresh()
    }

    private func refresh() {
        guard let button = item.button else { return }
        let appearance = button.effectiveAppearance
        let scale = button.window?.backingScaleFactor ?? 2
        let env = Environment(appearance: appearance.name, scale: scale, font: font)
        let hidden = hideWhenIdle && idle && !revealed
        let segments = hidden ? [MenuBarSegment(text: "·")] : dsl.segments(values: values, trends: trends)
        if environment != env { images.removeAll(); environment = env }
        else if segments == displayed { return }
        var image = images[segments]
        if image == nil {
            appearance.performAsCurrentDrawingAppearance {
                image = MenuBarRenderer.render(segments, font: font, scale: scale)
                    ?? MenuBarRenderer.render([.init(text: "--")], font: font, scale: scale)
            }
            // Keep recurring readings cheap without retaining a history of bitmaps.
            if images.count >= 32 { images.removeAll(keepingCapacity: true) }
            images[segments] = image
        }
        // Avoid asking SystemUIServer to lay out the entire menu bar for every digit.
        if wasHidden != hidden { reservedWidth = 0; wasHidden = hidden }
        if let image, image.size.width + 8 > reservedWidth {
            reservedWidth = image.size.width + 8
            item.length = reservedWidth
        }
        displayed = segments
        drawing.content = image
        button.setAccessibilityValue(hidden ? "Idle" : segments.map { $0.text }.joined())
    }

    /// Both the primary click and global hotkey reveal the metrics before anchoring the popover.
    public func openPanel() {
        if hideWhenIdle && idle && !revealed { revealed = true; refresh() }
        if let button = item.button { onOpen?(button) }
    }

    func setIssue(_ issue: String?) { item.button?.toolTip = issue }

    @objc private func handleClick() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
        } else { openPanel() }
    }

    @objc private func openPorts() { onPorts?() }
    @objc private func openHistory() { onHistory?() }
    @objc private func openSettings() { onSettings?() }
    @objc private func quit() { NSApp.terminate(nil) }
}
