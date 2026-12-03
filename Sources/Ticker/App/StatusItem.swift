import AppKit

/// Draw inside a child view so updating readings never triggers menu bar relayout,
/// and intercept pointer clicks directly so NSStatusBarButtonCell does not paint a
/// white/translucent selection bezel around the status item on click.
private final class StatusDrawingView: NSView {
    var leftPadding: CGFloat = 0
    var renderer = MenuBarRenderer(Config.Menu())
    var segments: [MenuBarSegment] = []
    var runnerFrame = 0
    var runnerRGB: UInt32?
    var placeholder: String?
    var scale: CGFloat = 1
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
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let height: CGFloat = placeholder == nil ? MenuBarRenderer.barHeight : 18
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: leftPadding, y: (bounds.height - height) / 2)
        if let placeholder {
            (placeholder as NSString).draw(at: .zero, withAttributes: [.foregroundColor: NSColor.labelColor])
        } else {
            renderer.draw(segments, scale: scale, runnerFrame: runnerFrame, runnerRGB: runnerRGB,
                          dirtyRect: dirtyRect.offsetBy(dx: -leftPadding, dy: -(bounds.height - height) / 2))
        }
    }
}

final class StatusItem: NSObject {
    var onOpen: ((NSStatusBarButton, Bool) -> Void)?
    var onPorts: (() -> Void)?
    var onProcesses: (() -> Void)?
    var onHistory: (() -> Void)?
    var onSettings: (() -> Void)?
    var onToggleRunner: (() -> Void)?
    var onSelectTheme: ((String) -> Void)?
    var onSelectPreset: ((MenuBarPreset) -> Void)?

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let drawing = StatusDrawingView()
    private var dsl = MenuDSL(Config.Menu())
    private var hideWhenIdle = false, idle = false, revealed = false
    private var runnerEnabled = false
    private var activeTheme = "system"
    private var values: [String: Double] = [:], trends: [String: [MetricPoint]] = [:]
    private var horizontalPadding: CGFloat = 0
    var button: NSStatusBarButton? { item.button }

    private struct Environment: Equatable {
        let appearance: NSAppearance.Name, scale: CGFloat
    }
    private var environment: Environment?
    private var wasHidden = false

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
        rebuildMenu()
        applySpacing(Config.Menu())
        refresh()
    }

    func rebuildMenu() {
        menu.removeAllItems()
        add(L("概览…"), #selector(openOverview))
        add(L("端口占用…"), #selector(openPorts))
        add(L("进程占用…"), #selector(openProcesses))
        add(L("历史曲线…"), #selector(openHistory))
        add(L("设置…"), #selector(openSettings), key: ",")
        menu.addItem(.separator())

        let runnerItem = menu.addItem(withTitle: L("动态图标"), action: #selector(toggleRunner), keyEquivalent: "")
        runnerItem.target = self
        runnerItem.state = runnerEnabled ? .on : .off

        let presetParent = NSMenuItem(title: L("菜单栏预设"), action: nil, keyEquivalent: "")
        let presetSub = NSMenu()
        for preset in MenuBarPreset.allCases {
            let entry = presetSub.addItem(withTitle: preset.title, action: #selector(selectPreset(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = preset.rawValue
        }
        presetParent.submenu = presetSub
        menu.addItem(presetParent)

        let themeParent = NSMenuItem(title: L("外观"), action: nil, keyEquivalent: "")
        let themeSub = NSMenu()
        for (tag, title) in [("system", L("跟随系统")), ("light", L("浅色")), ("dark", L("深色"))] {
            let entry = themeSub.addItem(withTitle: title, action: #selector(selectTheme(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = tag
            entry.state = activeTheme == tag ? .on : .off
        }
        themeParent.submenu = themeSub
        menu.addItem(themeParent)

        menu.addItem(.separator())
        add(L("打开配置文件…"), #selector(openConfigFile))
        menu.addItem(.separator())
        add(L("退出 Ticker"), #selector(quit), key: "q")
    }

    private func add(_ title: String, _ action: Selector, key: String = "") {
        menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
    }

    func configure(_ config: Config.Menu, theme: String = "system") {
        dsl = MenuDSL(config)
        hideWhenIdle = config.hideWhenIdle
        let menuChanged = runnerEnabled != config.runner.enabled || activeTheme != theme
        runnerEnabled = config.runner.enabled
        activeTheme = theme
        drawing.renderer = MenuBarRenderer(config)
        applySpacing(config)
        environment = nil
        if menuChanged { rebuildMenu() }
        refresh()
    }

    private func applySpacing(_ config: Config.Menu) {
        drawing.leftPadding = CGFloat(config.leftPadding)
        horizontalPadding = CGFloat(config.leftPadding + config.rightPadding)
    }

    func update(values: [String: Double], trends: [String: [MetricPoint]], idle: Bool) {
        self.values = values; self.trends = trends
        if !idle { revealed = false }
        self.idle = idle
        refresh()
    }

    func updateRunnerFrame(_ frame: Int) {
        guard !wasHidden, drawing.placeholder == nil, drawing.runnerFrame != frame else { return }
        drawing.runnerFrame = frame
        drawing.setNeedsDisplay(drawing.renderer.runnerBounds.offsetBy(dx: drawing.leftPadding,
            dy: (drawing.bounds.height - MenuBarRenderer.barHeight) / 2))
    }

    private func refresh() {
        guard let button = item.button else { return }
        let appearance = button.effectiveAppearance
        let scale = button.window?.backingScaleFactor ?? 2
        let env = Environment(appearance: appearance.name, scale: scale)
        let hidden = hideWhenIdle && idle && !revealed
        let changed = !hidden && dsl.updateSegments(&drawing.segments, values: values, trends: trends)
        let nextRunnerRGB = hidden ? nil : dsl.runnerRGB(values: values)
        let runnerColorChanged = drawing.runnerRGB != nextRunnerRGB
        let assetChanged = !hidden && drawing.renderer.refreshCustomAsset()
        guard assetChanged || changed || runnerColorChanged || environment != env || wasHidden != hidden else { return }
        environment = env
        drawing.scale = scale
        drawing.runnerRGB = nextRunnerRGB
        drawing.placeholder = hidden ? "·" : drawing.renderer.width * scale > 16384 ? "—" : nil
        let length = (drawing.placeholder == nil ? drawing.renderer.width : 12) + horizontalPadding
        if item.length != length { item.length = length }
        wasHidden = hidden
        drawing.needsDisplay = true
        button.setAccessibilityValue(hidden ? "Idle" : drawing.segments.map { $0.text }.joined(separator: " "))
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
    @objc private func openProcesses() { onProcesses?() }
    @objc private func openHistory() { onHistory?() }
    @objc private func openSettings() { onSettings?() }
    @objc private func toggleRunner() { onToggleRunner?() }
    @objc private func selectTheme(_ sender: NSMenuItem) {
        if let tag = sender.representedObject as? String { onSelectTheme?(tag) }
    }
    @objc private func selectPreset(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let preset = MenuBarPreset(rawValue: raw) {
            onSelectPreset?(preset)
        }
    }
    @objc private func openConfigFile() {
        guard let url = try? ConfigFile.ensureExists() else { return }
        if !NSWorkspace.shared.open(url) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
