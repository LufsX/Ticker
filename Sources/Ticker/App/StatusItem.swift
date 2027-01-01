import AppKit
import SwiftUI

/// macOS 27's out-of-process MenuBarAgent invokes status item actions via FrontBoardServices
/// (`NSMenuBarNavigateAction`), where `NSApp.currentEvent` can be `nil` or lack modifier flags.
/// Combine the event's flags with AppKit & HID session flags so Option/Control/Command clicks stay reliable.
private func effectiveStatusModifiers(for event: NSEvent?) -> NSEvent.ModifierFlags {
    var flags = (event?.modifierFlags ?? []).union(NSEvent.modifierFlags)
    let cgFlags = CGEventSource.flagsState(.combinedSessionState)
    if cgFlags.contains(.maskAlternate) { flags.insert(.option) }
    if cgFlags.contains(.maskControl) { flags.insert(.control) }
    if cgFlags.contains(.maskCommand) { flags.insert(.command) }
    return flags
}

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

    var onWindowChange: (() -> Void)?
    private var runnerHost: RunnerSpriteLayerHost?

    func setRunnerEnabled(_ enabled: Bool) {
        if enabled && runnerHost == nil {
            let host = RunnerSpriteLayerHost()
            layer?.addSublayer(host.layer)
            runnerHost = host
        } else if !enabled {
            runnerHost?.layer.removeFromSuperlayer()
            runnerHost = nil
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    override func layout() {
        super.layout()
        runnerHost?.layout(in: self, renderer: renderer, leftPadding: leftPadding,
                          barHeight: MenuBarRenderer.barHeight, scale: scale, hidden: placeholder != nil)
    }

    func syncRunnerSprites(appearance: NSAppearance) {
        runnerHost?.sync(in: self, renderer: renderer, leftPadding: leftPadding,
                        scale: scale, appearance: appearance, rgb: runnerRGB, hidden: placeholder != nil)
    }

    func setRunnerFrame(_ frame: Int) {
        guard placeholder == nil else {
            runnerHost?.clear()
            return
        }
        runnerHost?.setFrame(frame)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let mods = effectiveStatusModifiers(for: event)
        if mods.contains(.command) {
            super.mouseDown(with: event)
        } else if mods.contains(.control) {
            onContextClick?()
        } else if mods.contains(.option) {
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
            renderer?.draw(segments, scale: scale, dirtyRect: damage, isDark: isDark)
        }
    }
}

private final class StatusBarSlot: NSObject {
    let id: String
    let item: NSStatusItem
    let drawing = StatusDrawingView()
    let menuAnchor = NSView(frame: .zero)
    var button: NSStatusBarButton? { item.button }
    private weak var owner: StatusItem?
    private var config: Config.Menu
    var hideWhenIdle: Bool { config.hideWhenIdle }
    var carriesRunner: Bool { config.runner.enabled }
    private var clickAction = MenuBarClickAction.metrics
    private var primaryMetric: String?
    private var dsl: MenuDSL
    private weak var observedWindow: NSWindow?
    private(set) var occluded = false
    var visibleButton: NSStatusBarButton? {
        guard !occluded, let button, button.window != nil else { return nil }
        return button
    }
    private var lastA11yValue = ""
    private var wasHidden = false
    private var lastClickAt: TimeInterval = 0
    private struct Environment: Equatable {
        let appearance: NSAppearance.Name, scale: CGFloat
    }
    private var environment: Environment?

    init(_ spec: MenuBarSlotSpec, owner: StatusItem) {
        id = spec.slotID
        config = spec.config
        dsl = MenuDSL(config)
        self.owner = owner
        let created = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if spec.slotID != MenuBarGrouping.main { created.autosaveName = "ticker.slot." + spec.slotID }
        item = created
        super.init()
        installRenderer()
        guard let button else { return }
        button.target = self
        button.action = #selector(handleClick)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        (button.cell as? NSButtonCell)?.highlightsBy = []
        (button.cell as? NSButtonCell)?.showsStateBy = []
        button.focusRingType = .none
        drawing.frame = button.bounds
        drawing.autoresizingMask = [.width, .height]
        drawing.onPrimaryClick = { [weak self] in
            guard let self, self.beginClick() else { return }
            self.openPanel()
        }
        drawing.onOptionClick = { [weak self] in
            guard let self, self.beginClick() else { return }
            self.scheduleToggleDashboard()
        }
        drawing.onContextClick = { [weak self] in
            guard let self, self.beginClick() else { return }
            self.showContextMenu()
        }
        drawing.onAppearanceChange = { [weak owner] in owner?.refresh() }
        drawing.onWindowChange = { [weak self] in self?.observeWindow() }
        menuAnchor.frame = button.bounds
        menuAnchor.autoresizingMask = [.width, .height]
        button.addSubview(menuAnchor)
        button.addSubview(drawing)
    }

    private func installRenderer() {
        drawing.renderer = MenuBarRenderer(config)
        drawing.setRunnerEnabled(config.runner.enabled)
        drawing.leftPadding = CGFloat(config.leftPadding)
        drawing.segments.removeAll(keepingCapacity: true)
        environment = nil
    }

    func configure(_ spec: MenuBarSlotSpec) {
        clickAction = spec.resolvedAction
        primaryMetric = spec.primaryMetric
        button?.setAccessibilityLabel(L("Ticker（%@）", spec.title))
        guard config != spec.config else { return }
        config = spec.config
        dsl = MenuDSL(config)
        installRenderer()
    }

    func remove() {
        owner = nil
        drawing.onWindowChange = nil
        drawing.onAppearanceChange = nil
        NotificationCenter.default.removeObserver(self)
        NSStatusBar.system.removeStatusItem(item)
    }

    private func observeWindow() {
        let window = drawing.window
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        observedWindow = window
        occluded = false
        owner?.updateOcclusion()
        guard let window else { return }
        center.addObserver(self, selector: #selector(windowChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        // AppKit attaches the status window before it orders it on screen.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.observedWindow === window else { return }
            self.windowChanged()
            self.owner?.refresh()
        }
    }

    @objc func windowChanged() {
        let wasOccluded = occluded
        occluded = observedWindow.map { !$0.occlusionState.contains(.visible) } ?? false
        if occluded { drawing.renderer?.trimTransientCaches() }
        owner?.updateOcclusion()
        if wasOccluded && !occluded { owner?.refresh() }
    }

    private func beginClick() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastClickAt >= 0.06 else { return false }
        lastClickAt = now
        return true
    }

    private func scheduleToggleDashboard() {
        owner?.reveal()
        // Defer past the mouseDown / NSMenuBarNavigateAction turn so switching
        // activationPolicy (.accessory -> .regular) and ordering Dashboard front cannot race.
        DispatchQueue.main.async { [weak self] in
            self?.owner?.onToggleDashboard?()
        }
    }

    private func showContextMenu() { owner?.showContextMenu(from: self) }
    private func openPanel() { owner?.openPanel(from: button, action: clickAction, metric: primaryMetric) }

    @objc private func handleClick() {
        let event = NSApp.currentEvent
        button?.highlight(false)
        let mods = effectiveStatusModifiers(for: event)
        guard !mods.contains(.command) else { return }
        guard beginClick() else { return }
        if event?.type == .rightMouseUp || event?.type == .rightMouseDown || mods.contains(.control) {
            showContextMenu()
        } else if mods.contains(.option) {
            scheduleToggleDashboard()
        } else {
            openPanel()
        }
    }

    func refresh(values: [String: Double], trends: [String: [MetricPoint]], hidden: Bool, resolvedRunner: ResolvedRunner?, revealing: Bool = false) {
        guard let button, let renderer = drawing.renderer else { return }
        if NSScreen.screens.count == 1 && occluded && !revealing { return }
        let appearance = button.effectiveAppearance
        let scale = button.window?.backingScaleFactor ?? 2
        let env = Environment(appearance: appearance.name, scale: scale)
        let stateChanged = !hidden && !revealing && renderer.setResolvedRunner(resolvedRunner)
        let changedMask: UInt64 = hidden ? 0 : dsl.updateSegmentsMask(&drawing.segments, values: values, trends: trends)
        let changed = changedMask != 0
        let activeRunner = hidden ? nil : renderer.activeResolvedRunner
        let nextRunnerRGB: UInt32? = activeRunner == nil ? nil : dsl.runnerRGB(
            values: values,
            overrideColor: activeRunner?.color,
            metric: activeRunner?.speedMetric
        )
        let runnerColorChanged = drawing.runnerRGB != nextRunnerRGB
        let needsCustomDecode = !hidden && !revealing && activeRunner?.style == RunnerStyle.custom.rawValue && renderer.activeRunnerAsset == nil
        let assetChanged = needsCustomDecode && renderer.refreshCustomAsset()
        if needsCustomDecode && !assetChanged {
            renderer.loadCustomAssetAsync { [weak self] in
                guard let self, let btn = self.button else { return }
                self.drawing.syncRunnerSprites(appearance: btn.effectiveAppearance)
                self.drawing.needsDisplay = true
            }
        }
        let envChanged = environment != env
        let geometryChanged = envChanged || wasHidden != hidden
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
        let length = (drawing.placeholder == nil ? renderer.width : 12) + CGFloat(config.leftPadding + config.rightPadding)
        if item.length != length { item.length = length }
        wasHidden = hidden
        if needsTextRedraw {
            if geometryChanged || drawing.placeholder != nil {
                drawing.needsDisplay = true
            } else {
                renderer.invalidateChangedSegments(changedMask, in: drawing, leftPadding: drawing.leftPadding)
            }
        }
        if (needsTextRedraw || stateChanged) && (envChanged || drawing.segments.isEmpty || NSWorkspace.shared.isVoiceOverEnabled) {
            let value: String
            if hidden { value = L("空闲") }
            else if let activeRunner, let index = config.items.firstIndex(where: \.isRunner) {
                var readings = drawing.segments.map(\.text)
                readings.insert(L("动态图标：%@", activeRunner.stateName ?? L("自动切换")), at: min(index, readings.count))
                value = readings.joined(separator: " ")
            } else if drawing.segments.isEmpty { value = L("暂无显示项目") }
            else { value = drawing.segments.map(\.text).joined(separator: " ") }
            if value != lastA11yValue {
                lastA11yValue = value
                button.setAccessibilityValue(value)
            }
        }
    }
}

final class StatusItem: NSObject {
    var onOpen: ((NSStatusBarButton, Bool, MenuBarClickAction, String?) -> Void)?
    var onOpenDashboard: (() -> Void)?
    var onToggleDashboard: (() -> Void)?
    var onMuteAlerts: ((TimeInterval?) -> Void)?
    var onPorts: ((NSStatusBarButton) -> Void)?
    var onProcesses: ((NSStatusBarButton) -> Void)?
    var onHistory: ((NSStatusBarButton) -> Void)?
    var onSettings: ((NSStatusBarButton) -> Void)?
    var onToggleRunner: (() -> Void)?
    var onSelectRunnerState: ((String?) -> Void)?
    var onSelectTheme: ((String) -> Void)?
    var onSelectPreset: ((MenuBarPreset) -> Void)?
    var onSelectSavedPreset: ((String) -> Void)?
    var onOcclusionChange: ((Bool, Bool) -> Void)?
    var onWillRemoveButton: ((NSStatusBarButton, NSStatusBarButton?) -> Void)?
    var onReveal: (() -> Void)?

    private var slots: [StatusBarSlot] = []
    private weak var runnerSlot: StatusBarSlot?
    private weak var sourceButton: NSStatusBarButton?
    private let menu = NSMenu()
    private var awakeMenuItem: NSMenuItem?
    private var muteMenuItem: NSMenuItem?
    private var menuDirty = true
    private var packStates: [String] = []
    private var issue: String?
    private var idle = false, revealed = false
    private var currentMenuConfig = Config.Menu()
    private var runnerConfig: Config.Menu.Runner { currentMenuConfig.runner }
    private var runnerEnabled: Bool { runnerConfig.enabled }
    private var savedPresets: [Config.Menu.SavedPreset] { currentMenuConfig.presets ?? [] }
    private var resolvedRunner: ResolvedRunner?
    private var activeTheme = "system"
    private var values: [String: Double] = [:], trends: [String: [MetricPoint]] = [:]

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    var primaryButton: NSStatusBarButton? {
        // Slots are projected main-first. Allow a just-created window until AppKit confirms occlusion.
        slots.first { $0.visibleButton != nil }?.button
    }

    func containsStatusButton(at screenPoint: NSPoint) -> Bool {
        slots.contains { slot in
            guard let button = slot.button, let window = button.window else { return false }
            return window.convertToScreen(button.convert(button.bounds, to: nil)).contains(screenPoint)
        }
    }

    @objc private func screensChanged() {
        for slot in slots { slot.windowChanged() }
        updateOcclusion()
        refresh()
    }

    fileprivate func updateOcclusion() {
        let single = NSScreen.screens.count == 1
        let allHidden = single && !slots.isEmpty && slots.allSatisfy { $0.occluded && $0.button?.window != nil }
        onOcclusionChange?(allHidden, single && runnerSlot?.occluded == true && runnerSlot?.button?.window != nil)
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
            if !userStates.isEmpty || !packStates.isEmpty {
                let stateParent = NSMenuItem(title: L("图标状态"), action: nil, keyEquivalent: "")
                let stateSub = NSMenu()
                let pinned = runnerConfig.activeState?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                addChoice(to: stateSub, title: L("自动切换"), action: #selector(selectRunnerState(_:)), value: "", checked: pinned.isEmpty)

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
                        addChoice(to: stateSub, title: rule.name, action: #selector(selectRunnerState(_:)), value: rule.name, checked: pinned == rule.name)
                    }
                }
                if !autoRules.isEmpty {
                    stateSub.addItem(.separator())
                    stateSub.addItem(.sectionHeader(title: L("自动状态")))
                    for rule in autoRules {
                        addChoice(to: stateSub, title: rule.name, action: #selector(selectRunnerState(_:)), value: rule.name, checked: pinned == rule.name)
                    }
                }
                let extraPackStates = packStates.filter { !listed.contains($0) }
                if !extraPackStates.isEmpty {
                    stateSub.addItem(.separator())
                    stateSub.addItem(.sectionHeader(title: L("宠物包动作")))
                    for state in extraPackStates {
                        let label = PetPack.stateLabel(state)
                        let title = label == state ? state : "\(label) (\(state))"
                        addChoice(to: stateSub, title: title, action: #selector(selectRunnerState(_:)), value: state, checked: pinned == state)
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
                addChoice(to: presetSub, title: saved.name, action: #selector(selectSavedPreset(_:)), value: saved.name, checked: matchesSavedPreset(saved))
            }
            presetSub.addItem(.separator())
        }
        for preset in MenuBarPreset.allCases {
            addChoice(to: presetSub, title: preset.title, action: #selector(selectPreset(_:)), value: preset.rawValue, checked: matchesBuiltinPreset(preset))
        }
        presetParent.submenu = presetSub
        menu.addItem(presetParent)

        let themeParent = NSMenuItem(title: L("外观"), action: nil, keyEquivalent: "")
        let themeSub = NSMenu()
        for (tag, title) in [("system", L("跟随系统")), ("light", L("浅色")), ("dark", L("深色"))] {
            addChoice(to: themeSub, title: title, action: #selector(selectTheme(_:)), value: tag, checked: activeTheme == tag)
        }
        themeParent.submenu = themeSub
        menu.addItem(themeParent)

        let awakeParent = NSMenuItem(title: L("保持唤醒"), action: nil, keyEquivalent: "")
        menu.addItem(awakeParent)
        awakeMenuItem = awakeParent

        let muteParent = NSMenuItem(title: L("静音告警"), action: nil, keyEquivalent: "")
        menu.addItem(muteParent)
        muteMenuItem = muteParent

        menu.addItem(.separator())
        add(L("打开配置文件…"), #selector(openConfigFile))
        menu.addItem(.separator())
        add(L("退出 Ticker"), #selector(quit), key: "q")
    }

    private func add(_ title: String, _ action: Selector, key: String = "") {
        menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
    }

    private func addChoice(to submenu: NSMenu, title: String, action: Selector, value: Any?, checked: Bool = false) {
        let entry = submenu.addItem(withTitle: title, action: action, keyEquivalent: "")
        entry.target = self
        entry.representedObject = value
        entry.state = checked ? .on : .off
    }

    private func matchesSavedPreset(_ preset: Config.Menu.SavedPreset) -> Bool {
        let inheritsRunner = preset.runner == nil && !preset.items.contains(where: \.isRunner)
        let items = inheritsRunner ? currentMenuConfig.items.filter { !$0.isRunner } : currentMenuConfig.items
        guard currentMenuConfig.layout == preset.layout,
              (currentMenuConfig.labelPosition?.lowercased() ?? "bottom") == (preset.labelPosition?.lowercased() ?? "bottom"),
              currentMenuConfig.labelFont == preset.labelFont,
              currentMenuConfig.font == preset.font,
              currentMenuConfig.separator == preset.separator,
              currentMenuConfig.leftPadding == preset.leftPadding,
              currentMenuConfig.rightPadding == preset.rightPadding,
              currentMenuConfig.itemSpacing == preset.itemSpacing,
              (currentMenuConfig.groupOptions ?? [:]) == (preset.groupOptions ?? [:]),
              items == MenuBarGrouping.normalized(preset.items, runner: preset.runner, options: preset.groupOptions) else { return false }
        if let h = preset.hideWhenIdle, currentMenuConfig.hideWhenIdle != h { return false }
        if let r = preset.runner, currentMenuConfig.runner != r { return false }
        return true
    }

    private func matchesBuiltinPreset(_ preset: MenuBarPreset) -> Bool {
        preset.matches(currentMenuConfig)
    }

    private func updateAwakeMenuItem() {
        guard let awakeParent = awakeMenuItem else { return }
        let state = MainActor.assumeIsolated {
            let ctrl = AwakeController.shared
            return (
                active: ctrl.isActive,
                display: ctrl.keepDisplayOn,
                minBattery: ctrl.minBatteryPercent,
                summary: ctrl.statusSummary(compact: true)
            )
        }
        awakeParent.title = state.active ? L("保持唤醒（%@）", state.summary) : L("保持唤醒")
        awakeParent.state = state.active ? .on : .off
        let sub = NSMenu()
        if state.active {
            addChoice(to: sub, title: L("停止保持唤醒"), action: #selector(selectStopAwake), value: nil)
            sub.addItem(.separator())
        }
        for choice in AwakeMenuOptions.durationChoices {
            addChoice(to: sub, title: choice.title, action: #selector(selectStartAwake(_:)), value: NSNumber(value: choice.seconds ?? 0))
        }
        sub.addItem(.separator())
        addChoice(to: sub, title: L("同时保持亮屏"), action: #selector(toggleAwakeDisplay), value: nil, checked: state.display)
        if HardwareCapabilities.hasBattery {
            let battParent = NSMenuItem(title: L("低电量自动停止"), action: nil, keyEquivalent: "")
            let battSub = NSMenu()
            addChoice(to: battSub, title: L("不限制"), action: #selector(selectAwakeMinBattery(_:)), value: NSNumber(value: 0), checked: state.minBattery == nil)
            for pct in AwakeMenuOptions.minBatteryPercents {
                addChoice(to: battSub, title: L("电量 ≤ %d%%", pct), action: #selector(selectAwakeMinBattery(_:)), value: NSNumber(value: pct), checked: state.minBattery == pct)
            }
            battParent.submenu = battSub
            sub.addItem(battParent)
        }
        awakeParent.submenu = sub
    }

    private func updateMuteMenuItem() {
        guard let muteParent = muteMenuItem else { return }
        let (isMuted, remaining) = MainActor.assumeIsolated {
            (AlertCenter.shared.isMuted, AlertCenter.shared.remainingMuteSeconds)
        }
        let sub = NSMenu()
        if isMuted {
            let label = L("取消静音（剩余 %@）", L10n.duration(max(1, remaining)))
            addChoice(to: sub, title: label, action: #selector(selectMuteAlerts(_:)), value: nil)
            muteParent.state = .on
        } else {
            addChoice(to: sub, title: L("静音 30 分钟"), action: #selector(selectMuteAlerts(_:)), value: NSNumber(value: 1800.0))
            addChoice(to: sub, title: L("静音 1 小时"), action: #selector(selectMuteAlerts(_:)), value: NSNumber(value: 3600.0))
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

    static func resolvedTheme(_ theme: String) -> (appearance: NSAppearance?, colorScheme: ColorScheme) {
        let dark = isDarkTheme(theme)
        return (NSAppearance(named: dark ? .darkAqua : .aqua), dark ? .dark : .light)
    }

    func configure(_ config: Config.Menu, theme: String = "system") {
        activeTheme = theme
        if slots.isEmpty || runnerConfig != config.runner {
            resolvedRunner = config.runner.enabled
                ? RunnerStateEvaluator.resolvePinned(config: config.runner, stateName: config.runner.activeState)
                : nil
        }
        currentMenuConfig = config
        let specs = MenuBarGrouping.slots(for: config)
        let nextIDs = specs.map(\.slotID)
        var retired = slots.filter { !nextIDs.contains($0.id) }
        slots.removeAll { !nextIDs.contains($0.id) }
        var next: [StatusBarSlot] = []
        for spec in specs.reversed() {
            let slot: StatusBarSlot
            if let existing = slots.first(where: { $0.id == spec.slotID }) {
                slot = existing
            } else {
                // A reload may replace all custom IDs. Keep at most four AppKit items even mid-diff.
                if slots.count + retired.count == MenuBarGrouping.maxExtraGroups + 1, let old = retired.popLast() {
                    remove(old, replacement: primaryButton ?? retired.first { $0.visibleButton != nil }?.button)
                }
                slot = StatusBarSlot(spec, owner: self)
                slots.append(slot)
            }
            slot.configure(spec)
            slot.button?.toolTip = issue
            next.append(slot)
        }
        slots = next.reversed()
        runnerSlot = slots.first { $0.carriesRunner }
        // The renderer has just warmed the manifest cache. Keep menu construction disk-free.
        if runnerEnabled, runnerConfig.style == RunnerStyle.custom.rawValue {
            packStates = MenuBarRunner.loadPetManifest(path: runnerConfig.customPath).map(PetPack.orderedStates(in:)) ?? []
        } else {
            packStates = []
        }
        rebuildMenu()
        refresh()
        for slot in retired { remove(slot, replacement: primaryButton) }
        updateOcclusion()
    }

    private func remove(_ slot: StatusBarSlot, replacement: NSStatusBarButton?) {
        if let button = slot.button {
            if sourceButton === button { menu.cancelTracking() }
            onWillRemoveButton?(button, replacement)
        }
        slot.remove()
    }

    func update(values: [String: Double], trends: [String: [MetricPoint]], idle: Bool, resolvedRunner: ResolvedRunner? = nil) {
        self.values = values
        self.trends = trends
        if !idle { revealed = false }
        self.idle = idle
        if let resolvedRunner { self.resolvedRunner = resolvedRunner }
        refresh()
    }

    func updateRunnerFrame(_ frame: Int) {
        runnerSlot?.drawing.setRunnerFrame(frame)
    }

    fileprivate func refresh() {
        let hidden = idle && !revealed
        for slot in slots {
            slot.refresh(values: values, trends: trends, hidden: hidden && slot.hideWhenIdle,
                         resolvedRunner: slot === runnerSlot ? resolvedRunner : nil)
        }
    }

    func reveal() {
        guard idle && !revealed && slots.contains(where: \.hideWhenIdle) else { return }
        revealed = true
        // Restore the last decoded sprite immediately. The sampler delivers the
        // current state on its next tick, including any change while hidden.
        for slot in slots where slot.hideWhenIdle {
            slot.refresh(values: values, trends: trends, hidden: false, resolvedRunner: nil, revealing: true)
        }
        onReveal?()
    }

    func openPanel(from source: NSStatusBarButton? = nil, byKeyboard: Bool = false,
                   action: MenuBarClickAction = .metrics, metric: String? = nil) {
        reveal()
        if let button = source ?? primaryButton { onOpen?(button, byKeyboard, action, metric) }
        else { onOpenDashboard?() }
    }

    func setIssue(_ issue: String?) {
        self.issue = issue
        for slot in slots { slot.button?.toolTip = issue }
    }

    fileprivate func showContextMenu(from slot: StatusBarSlot) {
        guard let button = slot.button else { return }
        reveal()
        ensureMenuBuilt()
        updateAwakeMenuItem()
        updateMuteMenuItem()
        button.highlight(false)
        sourceButton = button
        defer { sourceButton = nil }
        let anchor = slot.menuAnchor
        anchor.frame = button.bounds
        anchor.appearance = Self.resolvedThemeAppearance(for: activeTheme)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }

    @objc private func openDashboard() { onOpenDashboard?() }
    @objc private func openOverview() { openPanel(from: sourceButton) }
    @objc private func openPorts() { if let sourceButton { onPorts?(sourceButton) } }
    @objc private func openProcesses() { if let sourceButton { onProcesses?(sourceButton) } }
    @objc private func openHistory() { if let sourceButton { onHistory?(sourceButton) } }
    @objc private func openSettings() { if let sourceButton { onSettings?(sourceButton) } }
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
    @objc private func selectStopAwake() {
        MainActor.assumeIsolated { AwakeController.shared.deactivate() }
    }
    @objc private func selectStartAwake(_ sender: NSMenuItem) {
        let secs = (sender.representedObject as? NSNumber)?.doubleValue ?? 0
        MainActor.assumeIsolated {
            let res = AwakeController.shared.activateWithResult(duration: secs > 0 ? secs : nil)
            if !res.ok, let err = res.error {
                AlertNotifications.post(AlertEvent(title: L("保持唤醒"), body: err, sound: false, action: "idle"))
            }
        }
    }
    @objc private func toggleAwakeDisplay() {
        MainActor.assumeIsolated {
            let ctrl = AwakeController.shared
            ctrl.setKeepDisplayOn(!ctrl.keepDisplayOn)
        }
    }
    @objc private func selectAwakeMinBattery(_ sender: NSMenuItem) {
        let pct = (sender.representedObject as? NSNumber)?.intValue ?? 0
        MainActor.assumeIsolated {
            AwakeController.shared.setMinBatteryPercent(pct > 0 ? pct : nil)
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
