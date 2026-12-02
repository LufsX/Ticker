import AppKit

/// Draw inside a child view so updating the image never triggers menu bar relayout,
/// and intercept pointer clicks directly so NSStatusBarButtonCell does not paint a
/// white/translucent selection bezel around the status item on click.
private final class StatusDrawingView: NSView {
    var leftPadding: CGFloat = 0
    var content: NSImage? { didSet { needsDisplay = true } }
    var onPrimaryClick: (() -> Void)?
    var onContextClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            onContextClick?()
        } else {
            onPrimaryClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onContextClick?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let content else { return }
        let size = content.size
        let rect = NSRect(x: leftPadding, y: (bounds.height - size.height) / 2,
                          width: size.width, height: size.height)
        content.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
    }
}

final class StatusItem: NSObject {
    var onOpen: ((NSStatusBarButton, Bool) -> Void)?
    var onPorts: (() -> Void)?
    var onHistory: (() -> Void)?
    var onSettings: (() -> Void)?

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let drawing = StatusDrawingView()
    private var dsl = MenuDSL(Config.Menu())
    private var hideWhenIdle = false, idle = false, revealed = false
    private var values: [String: Double] = [:], trends: [String: [MetricPoint]] = [:]
    private var renderer = MenuBarRenderer(Config.Menu())
    private var horizontalPadding: CGFloat = 0
    var button: NSStatusBarButton? { item.button }

    private struct Environment: Equatable {
        let appearance: NSAppearance.Name, scale: CGFloat
    }
    private var environment: Environment?
    private var wasHidden = false
    private var displayed: [MenuBarSegment] = []

    override init() {
        super.init()
        if let button = item.button {
            button.target = self
            button.action = #selector(handleClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            (button.cell as? NSButtonCell)?.highlightsBy = []
            (button.cell as? NSButtonCell)?.showsStateBy = []
            button.focusRingType = .none
            button.setAccessibilityLabel("Ticker")
            drawing.frame = button.bounds
            drawing.autoresizingMask = [.width, .height]
            drawing.onPrimaryClick = { [weak self] in self?.openPanel() }
            drawing.onContextClick = { [weak self] in self?.showContextMenu() }
            button.addSubview(drawing)
        }
        add("概览…", #selector(openOverview))
        add("端口占用…", #selector(openPorts))
        add("历史曲线…", #selector(openHistory))
        add("设置…", #selector(openSettings), key: ",")
        menu.addItem(.separator())
        add("打开配置文件…", #selector(openConfigFile))
        menu.addItem(.separator())
        add("退出 Ticker", #selector(quit), key: "q")
        configure(Config.Menu())
    }

    private func add(_ title: String, _ action: Selector, key: String = "") {
        menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
    }

    func configure(_ config: Config.Menu) {
        dsl = MenuDSL(config)
        hideWhenIdle = config.hideWhenIdle
        renderer = MenuBarRenderer(config)
        drawing.leftPadding = CGFloat(config.leftPadding)
        horizontalPadding = CGFloat(config.leftPadding + config.rightPadding)
        environment = nil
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
        let env = Environment(appearance: appearance.name, scale: scale)
        let hidden = hideWhenIdle && idle && !revealed
        let segments = hidden ? [MenuBarSegment(text: "·")] : dsl.segments(values: values, trends: trends)
        guard environment != env || wasHidden != hidden || segments != displayed else { return }
        environment = env
        var image: NSImage?
        appearance.performAsCurrentDrawingAppearance {
            if hidden || renderer.width * scale > 16384 {
                image = NSImage(size: NSSize(width: 12, height: 18), flipped: false) { _ in
                    ((hidden ? "·" : "—") as NSString).draw(at: .zero, withAttributes: [.foregroundColor: NSColor.labelColor])
                    return true
                }
            } else { image = renderer.render(segments, scale: scale) }
        }
        // Avoid asking SystemUIServer to lay out the entire menu bar for every digit.
        if let image, item.length != image.size.width + horizontalPadding { item.length = image.size.width + horizontalPadding }
        wasHidden = hidden
        displayed = segments
        drawing.content = image
        button.setAccessibilityValue(hidden ? "Idle" : segments.map { $0.text }.joined(separator: " "))
    }

    /// Both the primary click and global hotkey reveal the metrics before anchoring the popover.
    public func openPanel(byKeyboard: Bool = false) {
        if hideWhenIdle && idle && !revealed { revealed = true; refresh() }
        if let button = item.button { onOpen?(button, byKeyboard) }
    }

    func setIssue(_ issue: String?) { item.button?.toolTip = issue }

    private func showContextMenu() {
        if let button = item.button {
            button.highlight(false)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
        }
    }

    @objc private func handleClick() {
        let event = NSApp.currentEvent
        item.button?.highlight(false)
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showContextMenu()
        } else { openPanel() }
    }

    @objc private func openOverview() { openPanel() }
    @objc private func openPorts() { onPorts?() }
    @objc private func openHistory() { onHistory?() }
    @objc private func openSettings() { onSettings?() }
    @objc private func openConfigFile() {
        guard let url = try? ConfigFile.ensureExists() else { return }
        if !NSWorkspace.shared.open(url) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
