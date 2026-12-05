import SwiftUI

extension RunnerSettingsSection {
    // MARK: - Primary Runner Card (Icon + Playback Speed)

    var defaultFallbackCard: some View {
        let iconDesc = iconSummary(style: store.style, path: store.customPath, animation: store.defaultAnimation.isEmpty ? nil : store.defaultAnimation)
        let speedDesc = store.isBaseFixedSpeed
            ? L("固定 %@ fps", cleanFps(store.baseFixedFps))
            : L("随 %@ 变速", MetricFormat.label(store.metric).caption)
        let subtitle = "\(iconDesc) · \(speedDesc)"

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    expandedStateID = nil
                    defaultExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    iconBadge(
                        style: store.style,
                        path: store.customPath,
                        animation: store.defaultAnimation.isEmpty ? nil : store.defaultAnimation,
                        template: store.templateOverride,
                        playing: true
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(L("主图标"))
                                .font(.system(size: 12, weight: .semibold))
                            StatusPill(text: L("平时"), color: .accentColor)
                        }
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(defaultExpanded ? Color.accentColor : Color.secondary)
                        .rotationEffect(.degrees(defaultExpanded ? 90 : 0))
                        .frame(width: 18, height: 22)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { defaultHovered = $0 }

            expandableCardDrawer(isExpanded: defaultExpanded) {
                defaultDrawer
            }
        }
        .cardSurface(
            radius: 9,
            fill: defaultExpanded
                ? Color(nsColor: .controlBackgroundColor).opacity(0.95)
                : Color.accentColor.opacity(defaultHovered ? 0.085 : 0.045),
            stroke: defaultExpanded
                ? Color.accentColor.opacity(0.48)
                : Color.accentColor.opacity(defaultHovered ? 0.36 : 0.22),
            lineWidth: 0.9
        )
        .animation(PanelMotion.micro(reduced: reduced), value: defaultHovered)
    }

    @inline(never)
    private var defaultDrawer: some View {
        let isCustom = store.style == RunnerStyle.custom.rawValue
        let pack = store.basePetPack
        let scale = MenuBarRunner.metricScale(for: store.metric)
        let isFixedSpeed = store.isBaseFixedSpeed
        let currentAsset = store.customPath.flatMap { p in library.first(where: { $0.storedPath == p }) }
        let monochromeFallback = currentAsset?.isMonochrome
            ?? MenuBarRunner.cachedCustom(path: store.customPath, animation: store.defaultAnimation, thumbnailOnly: true)?.isMonochrome

        return VStack(alignment: .leading, spacing: 10) {
            editorGroup(title: L("图标与素材"), icon: "face.smiling") {
                VStack(alignment: .leading, spacing: 8) {
                    ChoiceChipStrip(
                        choices: [("builtin", L("内置图标")), ("asset", L("素材 / 宠物包"))],
                        selection: Binding(
                            get: { isCustom ? "asset" : "builtin" },
                            set: { picked in
                                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                    if picked == "builtin" {
                                        if store.style == RunnerStyle.custom.rawValue { store.setBaseStyle(RunnerStyle.cat.rawValue) }
                                    } else {
                                        store.setBaseStyle(RunnerStyle.custom.rawValue)
                                        if store.customPath == nil, let first = library.first {
                                            store.setBaseAsset(first.storedPath, template: first.isMonochrome)
                                        }
                                    }
                                }
                            }
                        ),
                        compact: true,
                        animate: true
                    )

                    if !isCustom {
                        builtinStyleTiles(selected: store.style) { store.setBaseStyle($0) }
                            .transition(.opacity)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            visualAssetPicker(
                                selectedPath: store.customPath,
                                onSelect: { store.setBaseAsset($0.storedPath, template: $0.isMonochrome) },
                                onImport: { openImportPanel(forStateIndex: nil) }
                            )
                            if let pack {
                                petActionSelector(
                                    pack: pack,
                                    selected: store.defaultAnimation,
                                    onSelect: { store.setBaseAnimation($0) }
                                )
                                .transition(.opacity)
                            }
                            if pack == nil || store.templateOverride != nil || monochromeFallback == true,
                               let mono = monochromeFallback {
                                SwitchRow(
                                    title: L("自适应单色模板"),
                                    detail: L("单色剪影随深浅色与告警色自动着色"),
                                    isOn: Binding(
                                        get: { store.templateOverride ?? mono },
                                        set: { store.setBaseTemplate($0) }
                                    ),
                                    mini: true
                                )
                                .transition(.opacity)
                            }
                        }
                        .transition(.opacity)
                    }
                }
            }

            editorGroup(title: L("播放速度"), icon: "speedometer") {
                VStack(alignment: .leading, spacing: 8) {
                    ChoiceChipStrip(
                        choices: [("metric", L("随指标变速")), ("fixed", L("固定速度"))],
                        selection: Binding(
                            get: { isFixedSpeed ? "fixed" : "metric" },
                            set: { mode in
                                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                    if mode == "fixed" {
                                        store.setBaseFixedSpeed(store.baseFixedFps)
                                    } else {
                                        store.setBaseVariableSpeed()
                                    }
                                }
                            }
                        ),
                        compact: true,
                        animate: true
                    )

                    if isFixedSpeed {
                        let fpsBinding = Binding<Double>(
                            get: { store.baseFixedFps },
                            set: { store.setBaseFixedSpeed($0) }
                        )
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                SmoothSlider(value: fpsBinding, range: 0.5...15, step: 0.5)
                                Text("\(cleanFps(fpsBinding.wrappedValue)) fps")
                                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                                    .frame(width: 48, alignment: .trailing)
                            }
                            Text(L("恒定速度循环播放，不随系统负载变化"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .transition(.opacity)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            metricSpeedFields(
                                selection: Binding(get: { store.metric }, set: { store.setBaseMetric($0) }), scale: scale
                            ) { key, uiScale in
                                baseNumBinding("menubar.runner.\(key)", uiScale: uiScale)
                            }
                            SwitchRow(
                                title: L("低于起步时暂停"),
                                detail: L("低于起步阈值时静止待命，减少空闲唤醒"),
                                isOn: Binding(get: { store.pauseBelowMin }, set: { store.setBasePauseBelowMin($0) }),
                                mini: true
                            )
                        }
                        .transition(.opacity)
                    }
                }
            }
        }
    }


    // MARK: - Shared Visual Building Blocks

    func editorGroup<Content: View>(title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        makeEditorGroup(title: title, icon: icon, body: AnyView(content()))
    }

    @inline(never)
    private func makeEditorGroup(title: String, icon: String, body: AnyView) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            body
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(radius: 7.5, fill: Color(nsColor: .controlBackgroundColor).opacity(0.64), stroke: Color.primary.opacity(0.08))
    }

    @inline(never)
    func builtinStyleTiles(selected: String, onSelect: @escaping (String) -> Void) -> some View {
        let items = RunnerStyle.allCases.filter { $0 != .custom }
        let matchedIndex = items.firstIndex(where: { $0.rawValue == selected })
        let selectedIndex = matchedIndex ?? lastBuiltinIndex
        let spacing: CGFloat = 5

        return ZStack(alignment: .leading) {
            GeometryReader { geo in
                let slotWidth = max(1, (geo.size.width - spacing * CGFloat(items.count - 1)) / CGFloat(items.count))
                RoundedCardSurface(
                    radius: 8,
                    fill: Color.accentColor.opacity(0.13),
                    stroke: Color.accentColor.opacity(0.55),
                    lineWidth: 1.25
                )
                .frame(width: slotWidth, height: geo.size.height)
                .offset(x: CGFloat(selectedIndex) * (slotWidth + spacing))
                .animation(PanelMotion.tactile(reduced: reduced), value: selectedIndex)
            }

            HStack(spacing: spacing) {
                ForEach(items) { item in
                    let active = selected == item.rawValue
                    let isHovered = hoveredBuiltin == item.rawValue && !active
                    Button {
                        withAnimation(PanelMotion.snappy(reduced: reduced)) { onSelect(item.rawValue) }
                    } label: {
                        VStack(spacing: 3) {
                            if previewAllAnimations {
                                RunnerAssetThumb(builtinStyle: item, frameUpdates: previewSamples.runnerFrame)
                                    .frame(width: 20, height: 15)
                            } else {
                                Image(systemName: item.symbol)
                                    .font(.system(size: 13))
                                    .foregroundStyle(active ? Color.accentColor : (isHovered ? Color.primary : Color.secondary))
                            }
                            Text(item.title)
                                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? .primary : (isHovered ? Color.primary.opacity(0.85) : .secondary))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .cardSurface(
                            radius: 8,
                            fill: active ? .clear : (isHovered ? Color.primary.opacity(0.075) : Color.primary.opacity(0.04)),
                            stroke: active ? .clear : (isHovered ? Color.primary.opacity(0.18) : Color.primary.opacity(0.08)),
                            lineWidth: 0.75
                        )
                        .animation(PanelMotion.quick(reduced: reduced), value: active)
                        .animation(PanelMotion.quick(reduced: reduced), value: isHovered)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { over in
                        hoveredBuiltin = over ? item.rawValue : (hoveredBuiltin == item.rawValue ? nil : hoveredBuiltin)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            if let idx = matchedIndex { lastBuiltinIndex = idx }
        }
        .onChange(of: selected) { _, next in
            if let idx = items.firstIndex(where: { $0.rawValue == next }) {
                lastBuiltinIndex = idx
            }
        }
    }

    @inline(never)
    func visualAssetPicker(
        selectedPath: String?,
        onSelect: @escaping (MenuBarRunner.LibraryEntry) -> Void,
        onImport: @escaping () -> Void
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 6) {
                ForEach(library) { item in
                    let active = selectedPath == item.storedPath
                    let isHovered = hoveredAssetPath == item.storedPath && !active
                    Button {
                        withAnimation(PanelMotion.snappy(reduced: reduced)) { onSelect(item) }
                    } label: {
                        HStack(spacing: 5) {
                            if previewAllAnimations && tab == .states {
                                AsyncRunnerIconBadge(
                                    style: RunnerStyle.custom.rawValue,
                                    path: item.storedPath,
                                    animation: nil,
                                    template: item.isMonochrome,
                                    playing: true,
                                    frameUpdates: previewSamples.runnerFrame,
                                    fallbackImage: item.thumb,
                                    badgeWidth: 20,
                                    badgeHeight: 18,
                                    showBackground: false,
                                    batchPreview: true
                                )
                            } else {
                                RunnerAssetThumb(image: item.thumb, template: item.isMonochrome)
                                    .frame(width: 20, height: 18)
                            }
                            VStack(alignment: .leading, spacing: 0.5) {
                                Text(item.displayName)
                                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active || isHovered ? .primary : .secondary)
                                    .lineLimit(1)
                                if item.isPetPack {
                                    Text(L("宠物包"))
                                        .font(.system(size: 9))
                                        .foregroundStyle(active ? Color.purple : .secondary)
                                }
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .cardSurface(
                            radius: 7,
                            fill: active ? Color.accentColor.opacity(0.14) : (isHovered ? Color.primary.opacity(0.08) : Color.primary.opacity(0.045)),
                            stroke: active ? Color.accentColor.opacity(0.55) : (isHovered ? Color.primary.opacity(0.20) : Color.primary.opacity(0.08)),
                            lineWidth: active ? 1.1 : 0.6
                        )
                        .animation(PanelMotion.quick(reduced: reduced), value: active)
                        .animation(PanelMotion.quick(reduced: reduced), value: isHovered)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { over in
                        hoveredAssetPath = over ? item.storedPath : (hoveredAssetPath == item.storedPath ? nil : hoveredAssetPath)
                    }
                }

                Button(action: onImport) {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L("导入…"))
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .cardSurface(
                        radius: 7,
                        fill: Color.accentColor.opacity(0.08),
                        stroke: Color.accentColor.opacity(0.32),
                        lineWidth: 0.8
                    )
                }
                .buttonStyle(.plain)
            }
            .frame(minHeight: 34)
        }
    }

    @inline(never)
    func petActionSelector(pack: PetPackManifest, selected: String, onSelect: @escaping (String) -> Void) -> some View {
        let states = PetPack.orderedStates(in: pack)
        let extraAnims = PetPack.orderedAnimations(in: pack).filter { !states.contains($0) }
        let quickStates = Array(states.prefix(7))
        let overflowStates = Array(states.dropFirst(7))

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(L("宠物动作"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                if !selected.isEmpty {
                    StatusPill(text: selected, color: .purple)
                        .transition(PanelMotion.badge(reduced: reduced))
                }
                Spacer(minLength: 0)
                if !overflowStates.isEmpty || !extraAnims.isEmpty {
                    PetActionPopUpPicker(
                        packID: pack.id,
                        states: states,
                        extraAnims: extraAnims,
                        selection: selected
                    ) { picked in
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            onSelect(picked)
                        }
                    }
                    .equatable()
                    .frame(maxWidth: 145)
                }
            }

            FlowChipRow(spacing: 4) {
                ForEach(quickStates, id: \.self) { st in
                    let isSelected = (selected.isEmpty && st == "idle") || selected == st
                    let title = PetPack.stateLabel(st)
                    FilterChipButton(title: title, active: isSelected, compact: true) {
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            onSelect(st == "idle" ? "" : st)
                        }
                    }
                }
            }
        }
    }

    @inline(never)
    func iconBadge(style: String, path: String?, animation: String?, template: Bool?, playing: Bool = false,
                   batchPreview: Bool = false) -> some View {
        AsyncRunnerIconBadge(
            style: style,
            path: path,
            animation: animation,
            template: template,
            playing: playing,
            frameUpdates: previewSamples.runnerFrame,
            batchPreview: batchPreview
        )
    }

    @inline(never)
    @ViewBuilder
    func metricSpeedFields(
        selection: Binding<String>, scale: RunnerMetricScale,
        numberBinding: (String, Double) -> Binding<String>
    ) -> some View {
        HStack(spacing: 6) {
            Text(L("指标")).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
            CategorizedMetricPicker(label: L("绑定指标"), selection: selection, includeCores: true)
                .labelsHidden()
            Spacer(minLength: 0)
        }
        dualNumberRow(
            title: L("阈值"), lowLabel: L("起步"), highLabel: L("满速"),
            lowText: numberBinding("minValue", scale.uiScale),
            highText: numberBinding("maxValue", scale.uiScale),
            lowPlaceholder: formatScaled(scale.defaultMin, uiScale: scale.uiScale),
            highPlaceholder: formatScaled(scale.defaultMax, uiScale: scale.uiScale),
            unit: scale.uiUnit
        )
        dualNumberRow(
            title: L("速度"), lowLabel: L("最慢"), highLabel: L("最快"),
            lowText: numberBinding("minSpeed", 1),
            highText: numberBinding("maxSpeed", 1),
            lowPlaceholder: cleanFps(MenuBarRunner.defaultMinSpeed),
            highPlaceholder: cleanFps(MenuBarRunner.defaultMaxSpeed),
            unit: "fps"
        )
    }

    @inline(never)
    private func dualNumberRow(
        title: String, lowLabel: String, highLabel: String,
        lowText: Binding<String>, highText: Binding<String>,
        lowPlaceholder: String, highPlaceholder: String, unit: String
    ) -> some View {
        HStack(spacing: 5) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
            Text(lowLabel).font(.system(size: 10.5)).foregroundStyle(.tertiary)
            TextField(lowPlaceholder, text: lowText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 48)
                .monospacedDigit()
            Text("–").foregroundStyle(.tertiary)
            Text(highLabel).font(.system(size: 10.5)).foregroundStyle(.tertiary)
            TextField(highPlaceholder, text: highText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 48)
                .monospacedDigit()
            if !unit.isEmpty {
                Text(unit).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

}

/// Lazy AppKit `NSPopUpButton` for pet pack actions so opening the drawer builds 1 item
/// instead of eagerly constructing dozens of SwiftUI `Picker` tags.
private struct PetActionPopUpPicker: NSViewRepresentable, Equatable {
    let packID: String
    let states: [String]
    let extraAnims: [String]
    let selection: String
    let onSelect: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.packID == rhs.packID
            && lhs.selection == rhs.selection
            && lhs.states == rhs.states
            && lhs.extraAnims == rhs.extraAnims
    }

    final class PopUp: NSPopUpButton, NSMenuDelegate {
        var packID = ""
        var states: [String] = []
        var extraAnims: [String] = []
        var currentSelection = ""
        var renderedLang: AppLanguage.Resolved?
        var populated = false
        var onSelect: ((String) -> Void)?

        private static func displayTitle(for key: String) -> String {
            if key.isEmpty { return L("默认 (idle)") }
            let lbl = PetPack.stateLabel(key)
            return lbl == key ? key : "\(lbl) (\(key))"
        }

        func configure(packID: String, states: [String], extraAnims: [String], selection: String) {
            setAccessibilityLabel(L("更多动作"))
            let lang = L10n.resolved
            let changed = self.packID != packID || self.states != states || self.extraAnims != extraAnims || self.renderedLang != lang
            self.packID = packID
            self.states = states
            self.extraAnims = extraAnims
            self.renderedLang = lang
            self.currentSelection = selection
            if changed { populated = false }

            if populated, let menu, let existing = menu.items.first(where: { ($0.representedObject as? String) == selection }) {
                if selectedItem !== existing { select(existing) }
                return
            }
            populated = false
            guard let menu else { return }
            let title = Self.displayTitle(for: selection)
            if menu.numberOfItems == 1, let only = menu.item(at: 0) {
                if only.title != title { only.title = title }
                only.representedObject = selection
                select(only)
            } else {
                menu.removeAllItems()
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.representedObject = selection
                menu.addItem(item)
                select(item)
            }
            invalidateIntrinsicContentSize()
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            if !populated {
                menu.removeAllItems()
                let def = NSMenuItem(title: L("默认 (idle)"), action: nil, keyEquivalent: "")
                def.representedObject = ""
                menu.addItem(def)
                let nonIdle = states.filter { $0 != "idle" }
                if !nonIdle.isEmpty {
                    menu.addItem(.separator())
                    for st in nonIdle {
                        let item = NSMenuItem(title: Self.displayTitle(for: st), action: nil, keyEquivalent: "")
                        item.representedObject = st
                        menu.addItem(item)
                    }
                }
                if !extraAnims.isEmpty {
                    menu.addItem(.separator())
                    for anim in extraAnims {
                        let item = NSMenuItem(title: Self.displayTitle(for: anim), action: nil, keyEquivalent: "")
                        item.representedObject = anim
                        menu.addItem(item)
                    }
                }
                populated = true
            }
            for item in menu.items {
                if let key = item.representedObject as? String {
                    item.state = (key == currentSelection) ? .on : .off
                }
            }
            if let match = menu.items.first(where: { ($0.representedObject as? String) == currentSelection }) {
                select(match)
            }
        }

        @objc func handlePick() {
            guard let key = selectedItem?.representedObject as? String, key != currentSelection else { return }
            currentSelection = key
            invalidateIntrinsicContentSize()
            onSelect?(key)
        }
    }

    func makeNSView(context: Context) -> PopUp {
        let button = PopUp(frame: .zero, pullsDown: false)
        button.controlSize = .regular
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .regular))
        (button.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let menu = NSMenu()
        menu.delegate = button
        button.menu = menu
        button.target = button
        button.action = #selector(PopUp.handlePick)
        return button
    }

    func updateNSView(_ button: PopUp, context: Context) {
        button.onSelect = onSelect
        button.configure(packID: packID, states: states, extraAnims: extraAnims, selection: selection)
    }

    static func dismantleNSView(_ button: PopUp, coordinator: ()) {
        button.onSelect = nil
        button.target = nil
        button.menu?.delegate = nil
        button.menu?.removeAllItems()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PopUp, context: Context) -> CGSize {
        let intrinsic = nsView.intrinsicContentSize
        let natural = min(145, max(78, intrinsic.width))
        let width = proposal.width.map { $0.isFinite ? min(natural, max(64, $0)) : natural } ?? natural
        return CGSize(width: width, height: intrinsic.height)
    }
}
