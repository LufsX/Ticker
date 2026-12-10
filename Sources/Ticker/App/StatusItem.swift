import AppKit

/// Draw inside a child view so updating readings never triggers menu bar relayout,
/// render animated runner frames on a dedicated CALayer so frame steps never redraw text,
/// and intercept pointer clicks directly so NSStatusBarButtonCell does not paint a
/// white/translucent selection bezel around the status item on click.
private final class StatusDrawingView: NSView {
    var leftPadding: CGFloat = 0
    var renderer: MenuBarRenderer?
    var segments: [MenuBarSegment] = []
    var runnerRGB: UInt32?
    var placeholder: String?
    var scale: CGFloat = 2
    var isDark = false
    var onPrimaryClick: (() -> Void)?
    var onOptionClick: (() -> Void)?
    var onContextClick: (() -> Void)?
    var onAppearanceChange: (() -> Void)?

    private let runnerHost = RunnerSpriteLayerHost()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(runnerHost.layer)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    override func layout() {
        super.layout()
        runnerHost.layout(in: self, renderer: renderer, leftPadding: leftPadding,
                          barHeight: MenuBarRenderer.barHeight, scale: scale, hidden: placeholder != nil)
    }

    func syncRunnerSprites(appearance: NSAppearance) {
        runnerHost.sync(in: self, renderer: renderer, leftPadding: leftPadding,
                        scale: scale, appearance: appearance, rgb: runnerRGB, hidden: placeholder != nil)
    }

    func setRunnerFrame(_ frame: Int) {
        guard placeholder == nil else {
            runnerHost.clear()
            return
        }
        runnerHost.setFrame(frame)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            onContextClick?()
        } else if event.modifierFlags.contains(.option) {
            onOptionClick?()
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
        let originY = (bounds.height - height) / 2
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: leftPadding, y: originY)
        if let placeholder {
            (placeholder as NSString).draw(at: .zero, withAttributes: [.foregroundColor: NSColor.labelColor])
        } else {
            var damage = dirtyRect
            damage.origin.x -= leftPadding
            damage.origin.y -= originY
            renderer?.draw(segments, scale: scale, runnerFrame: runnerHost.frameIndex, runnerRGB: runnerRGB,
                           dirtyRect: damage,
                           includeRunner: false, isDark: isDark)
        }
    }
}

final class StatusItem: NSObject {
    var onOpen: ((NSStatusBarButton, Bool) -> Void)?
    var onOpenDashboard: (() -> Void)?
    var onToggleDashboard: (() -> Void)?
    var onMuteAlerts: ((TimeInterval?) -> Void)?
    var onPorts: (() -> Void)?
    var onProcesses: (() -> Void)?
    var onHistory: (() -> Void)?
    var onSettings: (() -> Void)?
    var onToggleRunner: (() -> Void)?
    var onSelectRunnerState: ((String?) -> Void)?
    var onSelectTheme: ((String) -> Void)?
    var onSelectPreset: ((MenuBarPreset) -> Void)?
    var onSelectSavedPreset: ((String) -> Void)?
    var onOcclusionChange: ((Bool) -> Void)?

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var muteMenuItem: NSMenuItem?
    private let drawing = StatusDrawingView()
    private let menuAnchor = NSView(frame: .zero)
    private var dsl: MenuDSL?
    private var isConfigured = false
    private weak var observedWindow: NSWindow?
    private var occlusionObserver: NSObjectProtocol?
    private var hideWhenIdle = false, idle = false, revealed = false
    private var runnerEnabled = false
    private var runnerConfig = Config.Menu.Runner()
    private var savedPresets: [Config.Menu.SavedPreset] = []
    private var currentMenuConfig = Config.Menu()
    private var resolvedRunner: ResolvedRunner?
    private var activeTheme = "system"
    private var values: [String: Double] = [:], trends: [String: [MetricPoint]] = [:]
    private var horizontalPadding: CGFloat = 0
    var button: NSStatusBarButton? { item.button }

    private struct Environment: Equatable {
        let appearance: NSAppearance.Name, scale: CGFloat
    }
    private var environment: Environment?
    private var wasHidden = false
    private var lastA11yValue = ""
    private var menuDirty = true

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
            drawing.onPrimaryClick = { [weak self] in
                if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
                    self?.onToggleDashboard?()
                } else {
                    self?.openPanel()
                }
            }
            drawing.onOptionClick = { [weak self] in self?.onToggleDashboard?() }
            drawing.onContextClick = { [weak self] in self?.showContextMenu() }
            drawing.onAppearanceChange = { [weak self] in self?.refresh() }
            menuAnchor.frame = button.bounds
            menuAnchor.autoresizingMask = [.width, .height]
            button.addSubview(menuAnchor)
            button.addSubview(drawing)
        }
    }

    deinit {
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
        }
    }

    private func ensureOcclusionObserver() {
        guard let window = item.button?.window, observedWindow !== window else { return }
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
        }
        observedWindow = window
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            guard let self, let window else { return }
            let occluded = NSScreen.screens.count <= 1 && !window.occlusionState.contains(.visible)
            if occluded { self.drawing.renderer?.trimTransientCaches() }
            self.onOcclusionChange?(occluded)
        }
    }

    func rebuildMenu() {
        menuDirty = true
    }

    private func ensureMenuBuilt() {
        guard menuDirty else { return }
        menuDirty = false
        menu.removeAllItems()
        add(L("打开监控面板…"), #selector(openDashboard))
        menu.addItem(.separator())
        add(L("概览…"), #selector(openOverview))
        add(L("端口占用…"), #selector(openPorts))
        add(L("进程占用…"), #selector(openProcesses))
        add(L("历史曲线…"), #selector(openHistory))
        add(L("设置…"), #selector(openSettings), key: ",")
        menu.addItem(.separator())

        let runnerItem = menu.addItem(withTitle: L("动态图标"), action: #selector(toggleRunner), keyEquivalent: "")
        runnerItem.target = self
        runnerItem.state = runnerEnabled ? .on : .off

        if runnerEnabled {
            let userStates = runnerConfig.states ?? []
            let packManifest = runnerConfig.style == RunnerStyle.custom.rawValue
                ? MenuBarRunner.loadPetManifest(path: runnerConfig.customPath)
                : nil
            let packStates = packManifest.map(PetPack.orderedStates(in:)) ?? []
            if !userStates.isEmpty || !packStates.isEmpty {
                let stateParent = NSMenuItem(title: L("图标状态"), action: nil, keyEquivalent: "")
                let stateSub = NSMenu()
                let pinned = runnerConfig.activeState?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let autoEntry = stateSub.addItem(withTitle: L("自动切换"), action: #selector(selectRunnerState(_:)), keyEquivalent: "")
                autoEntry.target = self
                autoEntry.representedObject = ""
                autoEntry.state = pinned.isEmpty ? .on : .off

                var manualRules: [Config.Menu.Runner.StateRule] = []
                var autoRules: [Config.Menu.Runner.StateRule] = []
                var listed = Set<String>()
                for rule in userStates where listed.insert(rule.name).inserted {
                    if rule.resolvedTrigger == "manual" { manualRules.append(rule) }
                    else { autoRules.append(rule) }
                }
                if !manualRules.isEmpty {
                    stateSub.addItem(.separator())
                    stateSub.addItem(.sectionHeader(title: L("手动状态")))
                    for rule in manualRules {
                        let entry = stateSub.addItem(withTitle: rule.name, action: #selector(selectRunnerState(_:)), keyEquivalent: "")
                        entry.target = self
                        entry.representedObject = rule.name
                        entry.state = pinned == rule.name ? .on : .off
                    }
                }
                if !autoRules.isEmpty {
                    stateSub.addItem(.separator())
                    stateSub.addItem(.sectionHeader(title: L("固定为已有状态")))
                    for rule in autoRules {
                        let entry = stateSub.addItem(withTitle: rule.name, action: #selector(selectRunnerState(_:)), keyEquivalent: "")
                        entry.target = self
                        entry.representedObject = rule.name
                        entry.state = pinned == rule.name ? .on : .off
                    }
                }
                let extraPackStates = packStates.filter { !listed.contains($0) }
                if !extraPackStates.isEmpty {
                    stateSub.addItem(.separator())
                    stateSub.addItem(.sectionHeader(title: L("宠物包动作")))
                    for state in extraPackStates {
                        let label = PetPack.stateLabel(state)
                        let title = label == state ? state : "\(label) (\(state))"
                        let entry = stateSub.addItem(withTitle: title, action: #selector(selectRunnerState(_:)), keyEquivalent: "")
                        entry.target = self
                        entry.representedObject = state
                        entry.state = pinned == state ? .on : .off
                    }
                }
                stateParent.submenu = stateSub
                menu.addItem(stateParent)
            }
        }

        let presetParent = NSMenuItem(title: L("菜单栏预设"), action: nil, keyEquivalent: "")
        let presetSub = NSMenu()
        if !savedPresets.isEmpty {
            for saved in savedPresets {
                let entry = presetSub.addItem(withTitle: saved.name, action: #selector(selectSavedPreset(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = saved.name
                entry.state = matchesSavedPreset(saved) ? .on : .off
            }
            presetSub.addItem(.separator())
        }
        for preset in MenuBarPreset.allCases {
            let entry = presetSub.addItem(withTitle: preset.title, action: #selector(selectPreset(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = preset.rawValue
            entry.state = matchesBuiltinPreset(preset) ? .on : .off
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

        let muteParent = NSMenuItem(title: L("静音告警"), action: nil, keyEquivalent: "")
        menu.addItem(muteParent)
        muteMenuItem = muteParent
        updateMuteMenuItem()

        menu.addItem(.separator())
        add(L("打开配置文件…"), #selector(openConfigFile))
        menu.addItem(.separator())
        add(L("退出 Ticker"), #selector(quit), key: "q")
    }

    private func add(_ title: String, _ action: Selector, key: String = "") {
        menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
    }

    private func matchesSavedPreset(_ preset: Config.Menu.SavedPreset) -> Bool {
        guard currentMenuConfig.layout == preset.layout,
              currentMenuConfig.font == preset.font,
              currentMenuConfig.separator == preset.separator,
              currentMenuConfig.leftPadding == preset.leftPadding,
              currentMenuConfig.rightPadding == preset.rightPadding,
              currentMenuConfig.itemSpacing == preset.itemSpacing,
              currentMenuConfig.items == preset.items else { return false }
        if let h = preset.hideWhenIdle, currentMenuConfig.hideWhenIdle != h { return false }
        if let r = preset.runner, currentMenuConfig.runner != r { return false }
        return true
    }

    private func matchesBuiltinPreset(_ preset: MenuBarPreset) -> Bool {
        preset.matches(currentMenuConfig)
    }

    private func updateMuteMenuItem() {
        guard let muteParent = muteMenuItem else { return }
        let (isMuted, remaining) = MainActor.assumeIsolated {
            (AlertCenter.shared.isMuted, AlertCenter.shared.remainingMuteSeconds)
        }
        let sub = NSMenu()
        if isMuted {
            let label = L("取消静音（剩余 %@）", L10n.duration(max(1, remaining)))
            let entry = sub.addItem(withTitle: label, action: #selector(selectMuteAlerts(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = nil
            muteParent.state = .on
        } else {
            let m30 = sub.addItem(withTitle: L("静音 30 分钟"), action: #selector(selectMuteAlerts(_:)), keyEquivalent: "")
            m30.target = self
            m30.representedObject = NSNumber(value: 1800.0)
            let m60 = sub.addItem(withTitle: L("静音 1 小时"), action: #selector(selectMuteAlerts(_:)), keyEquivalent: "")
            m60.target = self
            m60.representedObject = NSNumber(value: 3600.0)
            muteParent.state = .off
        }
        muteParent.submenu = sub
    }

    static func isDarkTheme(_ theme: String) -> Bool {
        switch theme {
        case "dark": return true
        case "light": return false
        default:
            return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        }
    }

    static func resolvedThemeAppearance(for theme: String) -> NSAppearance? {
        NSAppearance(named: isDarkTheme(theme) ? .darkAqua : .aqua)
    }

    func configure(_ config: Config.Menu, theme: String = "system") {
        let themeChanged = activeTheme != theme
        if isConfigured && currentMenuConfig == config {
            if themeChanged {
                activeTheme = theme
                menuAnchor.appearance = Self.resolvedThemeAppearance(for: theme)
                rebuildMenu()
            }
            return
        }
        isConfigured = true
        dsl = MenuDSL(config)
        hideWhenIdle = config.hideWhenIdle
        let nextPresets = config.presets ?? []
        let menuChanged = runnerEnabled != config.runner.enabled
            || runnerConfig.activeState != config.runner.activeState
            || runnerConfig.states != config.runner.states
            || runnerConfig.customPath != config.runner.customPath
            || runnerConfig.style != config.runner.style
            || savedPresets != nextPresets
            || currentMenuConfig != config
            || themeChanged
        runnerEnabled = config.runner.enabled
        runnerConfig = config.runner
        savedPresets = nextPresets
        currentMenuConfig = config
        resolvedRunner = config.runner.enabled
            ? RunnerStateEvaluator.resolvePinned(config: config.runner, stateName: config.runner.activeState)
            : nil
        activeTheme = theme
        menuAnchor.appearance = Self.resolvedThemeAppearance(for: theme)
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

    func update(values: [String: Double], trends: [String: [MetricPoint]], idle: Bool, resolvedRunner: ResolvedRunner? = nil) {
        self.values = values; self.trends = trends
        if !idle { revealed = false }
        self.idle = idle
        if let resolvedRunner { self.resolvedRunner = resolvedRunner }
        refresh()
    }

    func updateRunnerFrame(_ frame: Int) {
        guard !wasHidden, drawing.placeholder == nil else { return }
        drawing.setRunnerFrame(frame)
    }

    private func refresh() {
        guard let button = item.button, let renderer = drawing.renderer, dsl != nil else { return }
        ensureOcclusionObserver()
        let appearance = button.effectiveAppearance
        let scale = button.window?.backingScaleFactor ?? 2
        let env = Environment(appearance: appearance.name, scale: scale)
        let hidden = hideWhenIdle && idle && !revealed
        let oldWidth = renderer.width
        let stateChanged = !hidden && renderer.setResolvedRunner(resolvedRunner)
        let changedMask: UInt64 = hidden ? 0 : dsl!.updateSegmentsMask(&drawing.segments, values: values, trends: trends)
        let changed = changedMask != 0
        let activeRunner = hidden ? nil : renderer.activeResolvedRunner
        let nextRunnerRGB: UInt32? = activeRunner == nil ? nil : dsl!.runnerRGB(
            values: values,
            overrideColor: activeRunner?.color,
            metric: activeRunner?.speedMetric
        )
        let runnerColorChanged = drawing.runnerRGB != nextRunnerRGB
        let assetChanged = !hidden && activeRunner?.style == RunnerStyle.custom.rawValue
            && renderer.activeRunnerAsset == nil && renderer.refreshCustomAsset()
        let widthChanged = oldWidth != renderer.width
        let envChanged = environment != env
        let geometryChanged = widthChanged || envChanged || wasHidden != hidden
        let spriteChanged = stateChanged || assetChanged || runnerColorChanged || geometryChanged
        guard spriteChanged || changed else { return }
        let needsTextRedraw = changed || geometryChanged
        if envChanged {
            environment = env
            drawing.scale = scale
            drawing.isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        drawing.runnerRGB = nextRunnerRGB
        drawing.placeholder = hidden ? "·" : renderer.width * scale > 16384 ? "—" : nil
        if spriteChanged { drawing.syncRunnerSprites(appearance: appearance) }
        let length = (drawing.placeholder == nil ? renderer.width : 12) + horizontalPadding
        if item.length != length { item.length = length }
        wasHidden = hidden
        if needsTextRedraw {
            if geometryChanged || drawing.placeholder != nil {
                drawing.needsDisplay = true
            } else {
                renderer.invalidateChangedSegments(changedMask, in: drawing, leftPadding: drawing.leftPadding)
            }
            if NSWorkspace.shared.isVoiceOverEnabled {
                let a11y: String
                if hidden {
                    a11y = "Idle"
                } else {
                    var joined = ""
                    for (idx, seg) in drawing.segments.enumerated() {
                        if idx > 0 { joined += " " }
                        joined += seg.text
                    }
                    a11y = joined
                }
                if a11y != lastA11yValue {
                    lastA11yValue = a11y
                    button.setAccessibilityValue(a11y)
                }
            } else if !lastA11yValue.isEmpty {
                lastA11yValue = ""
            }
        }
    }

    /// Both the primary click and global hotkey reveal the metrics before anchoring the popover.
    public func openPanel(byKeyboard: Bool = false) {
        if hideWhenIdle && idle && !revealed { revealed = true; refresh() }
        if let button = item.button { onOpen?(button, byKeyboard) }
    }

    func setIssue(_ issue: String?) { item.button?.toolTip = issue }

    private func showContextMenu() {
        if let button = item.button {
            ensureMenuBuilt()
            updateMuteMenuItem()
            button.highlight(false)
            menuAnchor.frame = button.bounds
            menuAnchor.appearance = Self.resolvedThemeAppearance(for: activeTheme)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: menuAnchor.bounds.height + 4), in: menuAnchor)
        }
    }

    @objc private func handleClick() {
        let event = NSApp.currentEvent
        item.button?.highlight(false)
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showContextMenu()
        } else if event?.modifierFlags.contains(.option) == true {
            onToggleDashboard?()
        } else { openPanel() }
    }

    @objc private func openDashboard() { onOpenDashboard?() }
    @objc private func openOverview() { openPanel() }
    @objc private func openPorts() { onPorts?() }
    @objc private func openProcesses() { onProcesses?() }
    @objc private func openHistory() { onHistory?() }
    @objc private func openSettings() { onSettings?() }
    @objc private func toggleRunner() { onToggleRunner?() }
    @objc private func selectRunnerState(_ sender: NSMenuItem) {
        let name = (sender.representedObject as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        onSelectRunnerState?(name.isEmpty ? nil : name)
    }
    @objc private func selectTheme(_ sender: NSMenuItem) {
        if let tag = sender.representedObject as? String { onSelectTheme?(tag) }
    }
    @objc private func selectPreset(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let preset = MenuBarPreset(rawValue: raw) {
            onSelectPreset?(preset)
        }
    }
    @objc private func selectSavedPreset(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String, !name.isEmpty {
            onSelectSavedPreset?(name)
        }
    }
    @objc private func selectMuteAlerts(_ sender: NSMenuItem) {
        let duration = (sender.representedObject as? NSNumber)?.doubleValue
        onMuteAlerts?(duration)
    }
    @objc private func openConfigFile() {
        guard let url = try? ConfigFile.ensureExists() else { return }
        if !NSWorkspace.shared.open(url) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
