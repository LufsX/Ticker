import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum SettingsCategory: String, CaseIterable, Identifiable {
    case menu
    case panel
    case general
    case sampling
    case ports
    case alerts

    var id: Self { self }

    var title: String {
        switch self {
        case .menu: return L("菜单栏")
        case .panel: return L("面板")
        case .general: return L("通用")
        case .sampling: return L("采样")
        case .ports: return L("活动")
        case .alerts: return L("告警")
        }
    }

    var order: Int {
        switch self {
        case .menu: return 0
        case .panel: return 1
        case .general: return 2
        case .sampling: return 3
        case .ports: return 4
        case .alerts: return 5
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .menu: return "menubar.rectangle"
        case .panel: return "rectangle.grid.1x2"
        case .sampling: return "timer"
        case .ports: return "waveform.path.ecg"
        case .alerts: return "bell.badge"
        }
    }
}


// MARK: - Main Settings View

struct SettingsView: View {
    @ObservedObject var draft: SettingsDraft
    let previewSamples: PreviewSampleModel
    let onRecordingHotkey: (Bool) -> Void
    let onPreviewTheme: (String) -> Void
    let onClearHistoryCache: () async throws -> Void
    let onSaved: () -> Void

    @State private var category: SettingsCategory = .menu
    @State private var categoryDirection: Int = 1
    @State private var hoveredCategory: SettingsCategory?
    @State private var confirmReload = false
    @State private var confirmImport = false
    @State private var previewHeight: CGFloat = 104
    @Namespace private var categoryNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var colorScheme

    private func stringBinding(_ key: String, default fallback: String = "") -> Binding<String> {
        Binding(
            get: { draft.values[key] as? String ?? fallback },
            set: { draft.values[key] = $0 }
        )
    }

    private func boolBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { (draft.values[key] as? String) == "true" },
            set: { draft.values[key] = $0 ? "true" : "false" }
        )
    }

    private func doubleBinding(_ key: String, default fallback: Double) -> Binding<Double> {
        Binding(
            get: {
                guard let value = Double(draft.values[key] as? String ?? ""), value.isFinite else { return fallback }
                return value
            },
            set: {
                let scaled = $0 * 100
                let rounded = scaled.isFinite ? scaled.rounded() / 100 : $0
                draft.values[key] = Int(exactly: rounded).map { String($0) } ?? String(rounded)
            }
        )
    }

    private func intBinding(_ key: String, default fallback: Int) -> Binding<Int> {
        Binding(
            get: { Int(Double(draft.values[key] as? String ?? "") ?? Double(fallback)) },
            set: { draft.values[key] = String($0) }
        )
    }

    private func anyBinding(_ key: String, fallback: Any) -> Binding<Any> {
        Binding(
            get: { draft.values[key] ?? fallback },
            set: { draft.values[key] = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            mainStage
            Divider().opacity(0.6)
            footerBar
        }
        .alert(L("放弃未保存的更改并重新载入？"), isPresented: $confirmReload) {
            Button(L("取消"), role: .cancel) {}
            Button(L("放弃并重载"), role: .destructive) {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    draft.load()
                    if let theme = draft.values["theme"] as? String { onPreviewTheme(theme) }
                }
            }
        } message: {
            Text(L("当前编辑中的改动将被丢弃，并恢复为磁盘上的配置。"))
        }
    }

    private var mainStage: AnyView {
        if draft.repair {
            return AnyView(repairView)
        }
        let slide: AnyTransition = reduced
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(x: CGFloat(categoryDirection) * 10)),
                removal: .opacity
            )
        let showPreview = category == .menu
        return AnyView(VStack(spacing: 0) {
            categoryBar
                .zIndex(2)
            Divider().opacity(0.5)
                .zIndex(2)
            ZStack(alignment: .top) {
                // Keep ScrollView at constant full height so NSScrollView NEVER reflows/resizes during tab switches.
                ZStack(alignment: .topLeading) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if category == .menu {
                                Color.clear.frame(height: max(0, previewHeight - 10))
                            }
                            categoryContent
                        }
                        .padding(12)
                        .animation(PanelMotion.snappy(reduced: reduced), value: draft.loadRevision)
                    }
                    .id(category)
                    .transition(slide)
                }
                .animation(PanelMotion.quick(reduced: reduced), value: category)
                .disabled(!draft.loaded)

                // Floating preview header animates with pure GPU transform + opacity (zero ScrollView layout thrash)
                // and keeps MenuBarPreviewCache warm while immediately pausing playback when inactive.
                VStack(spacing: 0) {
                    MenuBarPreviewCard(
                        config: draft.previewMenuConfig(),
                        samples: previewSamples,
                        previewRunnerState: $draft.previewRunnerState,
                        isActive: showPreview
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    Divider().opacity(0.45)
                }
                .background(
                    Color(nsColor: .windowBackgroundColor)
                        .opacity(colorScheme == .light ? 0.88 : 0.78)
                )
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: PreviewHeightKey.self, value: geo.size.height)
                    }
                )
                .opacity(showPreview ? 1 : 0)
                .scaleEffect(showPreview || reduced ? 1 : 0.98, anchor: .top)
                .offset(y: showPreview || reduced ? 0 : -16)
                .allowsHitTesting(showPreview)
                .accessibilityHidden(!showPreview)
                .animation(PanelMotion.snappy(reduced: reduced), value: showPreview)
            }
            .clipped()
            .onPreferenceChange(PreviewHeightKey.self) { next in
                if next > 20, abs(next - previewHeight) > 0.5 {
                    previewHeight = next
                }
            }
            .onChange(of: showPreview) { _, visible in
                if !visible { MenuBarRunner.trimCache() }
            }
        })
    }

    private var categoryBar: some View {
        HStack(spacing: 3) {
            ForEach(SettingsCategory.allCases) { item in
                let selected = category == item
                let isHovered = hoveredCategory == item && !selected
                Button {
                    let all = SettingsCategory.allCases
                    let oldIdx = all.firstIndex(of: category) ?? 0
                    let newIdx = all.firstIndex(of: item) ?? 0
                    categoryDirection = newIdx >= oldIdx ? 1 : -1
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        category = item
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: item.icon)
                            .font(.system(size: 10, weight: selected ? .semibold : .regular))
                        Text(item.title)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(selected ? Color.accentColor : (isHovered ? Color.primary : Color.secondary))
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 5.5)
                    .background {
                        if selected {
                            CapsuleSurface(fill: Color.accentColor.opacity(0.14), stroke: Color.accentColor.opacity(0.35))
                                .matchedGeometryEffect(id: "settings-cat-pill", in: categoryNamespace)
                        } else if isHovered {
                            Capsule(style: .continuous).fill(Color.primary.opacity(0.055))
                        }
                    }
                    .animation(PanelMotion.quick(reduced: reduced), value: isHovered)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { over in hoveredCategory = over ? item : (hoveredCategory == item ? nil : hoveredCategory) }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var categoryContent: AnyView {
        switch category {
        case .general: return AnyView(generalSection)
        case .menu: return AnyView(menuSection)
        case .panel: return AnyView(panelSection)
        case .sampling: return AnyView(samplingSection)
        case .ports: return AnyView(portsSection)
        case .alerts: return AnyView(alertsSection)
        }
    }

    // MARK: General Tab

    @inline(never)
    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: L("外观"), icon: "circle.lefthalf.filled") {
                HStack(spacing: 8) {
                    themeOption("system", title: L("跟随系统"), icon: "macwindow.on.rectangle")
                    themeOption("light", title: L("浅色"), icon: "sun.max.fill")
                    themeOption("dark", title: L("深色"), icon: "moon.stars.fill")
                }
            }

            sectionCard(title: L("语言"), icon: "globe", subtitle: L("界面显示语言，保存后立即生效")) {
                ChoiceChipStrip(
                    choices: AppLanguage.allCases.map { ($0.rawValue, $0.nativeTitle) },
                    selection: stringBinding("language", default: "system")
                )
            }

            SurfaceCard(padding: 11, cornerRadius: 10) {
                LoginItemSetting()
            }

            sectionCard(title: L("全局快捷键"), icon: "command") {
                HotkeyRecorderControl(spec: stringBinding("hotkey"), onRecordingChanged: onRecordingHotkey)
            }

            sectionCard(title: L("配置文件"), icon: "doc.text", subtitle: ConfigFile.url.path) {
                HStack(spacing: 5) {
                    ActionButton(title: L("打开 JSON"), icon: "square.and.pencil") {
                        withConfigFileURL { url in
                            if !NSWorkspace.shared.open(url) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                    }

                    ActionButton(title: L("在访达中显示"), icon: "folder") {
                        withConfigFileURL { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
                    }

                    Spacer(minLength: 4)

                    ActionButton(title: L("导出…"), icon: "square.and.arrow.up", action: exportConfigFile)
                    ActionButton(title: L("导入…"), icon: "square.and.arrow.down") {
                        if draft.dirty { confirmImport = true } else { importConfigFile() }
                    }
                    .alert(L("放弃未保存的更改并导入配置？"), isPresented: $confirmImport) {
                        Button(L("取消"), role: .cancel) {}
                        Button(L("导入…"), role: .destructive, action: importConfigFile)
                    }
                }
            }

            sectionCard(title: L("关于 Ticker"), icon: "info.circle") {
                AboutAndUpdatesView(
                    autoCheck: boolBinding("updates.autoCheck"),
                    autoInstall: boolBinding("updates.autoInstall"),
                    channel: stringBinding("updates.channel", default: "stable"),
                    mirror: stringBinding("updates.mirror", default: "direct")
                )
            }
        }
    }

    private func withConfigFileURL(_ body: (URL) -> Void) {
        do {
            let url = try ConfigFile.ensureExists()
            draft.checkDisk()
            body(url)
        } catch {
            draft.message = error.localizedDescription
        }
    }

    private func exportConfigFile() {
        let panel = NSSavePanel()
        panel.title = L("导出配置")
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "ticker-config.json"
        panel.canCreateDirectories = true
        presentModalPanel(panel) {
            guard let url = panel.url else { return }
            do {
                let data = try ConfigFile.contents() ?? ConfigFile.defaults()
                try data.write(to: url, options: .atomic)
                draft.message = L("配置已导出至 %@", url.lastPathComponent)
            } catch {
                draft.message = error.localizedDescription
            }
        }
    }

    private func importConfigFile() {
        let panel = NSOpenPanel()
        panel.title = L("导入配置")
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        presentModalPanel(panel) {
            guard let url = panel.url else { return }
            do {
                let data = try Data(contentsOf: url)
                let current = try ConfigFile.contents()
                var message = L("已导入配置并生效")
                do { try ConfigFile.save(data, replacing: current) }
                catch let displaced as ConfigFile.Displaced { message = displaced.localizedDescription }
                withAnimation(PanelMotion.snappy(reduced: reduced)) { draft.load() }
                onSaved()
                draft.message = message
            } catch {
                draft.message = L("导入失败：%@", error.localizedDescription)
            }
        }
    }

    @inline(never)
    private func themeOption(_ tag: String, title: String, icon: String) -> some View {
        let current = draft.values["theme"] as? String ?? "system"
        let active = current == tag
        return Button {
            withAnimation(PanelMotion.quick(reduced: reduced)) {
                draft.values["theme"] = tag
            }
            onPreviewTheme(tag)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundStyle(active ? Color.accentColor : .secondary)
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .cardSurface(
                radius: 8,
                fill: active ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04),
                stroke: active ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                lineWidth: active ? 1.25 : 0.75
            )
            .animation(PanelMotion.quick(reduced: reduced), value: active)
        }
        .buttonStyle(.plain)
    }

    // MARK: Menu Bar Tab

    @inline(never)
    @ViewBuilder
    private var menuSection: some View {
        let menuConfig = draft.previewMenuConfig()
        let labelWidth: CGFloat = L10n.resolved == .en ? 72 : 64

        sectionCard(title: L("预设"), icon: "sparkles", subtitle: L("套用常用布局，或把当前菜单栏与动态图标存为预设")) {
                VStack(alignment: .leading, spacing: 9) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            Text(L("内置布局"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(L("仅调整排版与指标"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                            ForEach(MenuBarPreset.allCases) { preset in
                                PresetTileButton(title: preset.title, icon: preset.icon) {
                                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                        draft.applyMenuPreset(preset)
                                    }
                                }
                            }
                        }
                    }

                    Divider().opacity(0.45)

                    SavedMenuPresetsSection(draft: draft)
                }
            }

        sectionCard(title: L("动态图标"), icon: "figure.run", subtitle: L("按系统状态自动切换图标、动作与速度，支持 GIF 与动画宠物包")) {
            RunnerSettingsSection(draft: draft, labelWidth: labelWidth, previewSamples: previewSamples)
        }

            sectionCard(title: L("排版"), icon: "textformat.size") {
                VStack(alignment: .leading, spacing: 9) {
                    FormRow(L("排列方式"), width: labelWidth, primary: true) {
                        ChoiceChipStrip(
                            choices: [("stacked", L("双行标签")), ("single", L("单行紧凑"))],
                            selection: stringBinding("menubar.layout", default: "stacked")
                        )
                        Spacer()
                    }

                    FormRow(L("分隔符"), width: labelWidth, primary: true) {
                        let sep = stringBinding("menubar.separator", default: " | ")
                        HStack(spacing: 5) {
                            ChoiceChipStrip(
                                choices: [(" | ", L("竖线 │")), (" · ", L("圆点 ·")), (" ", L("空格")), ("", L("无"))],
                                selection: sep
                            )
                            if ![" | ", " · ", " ", ""].contains(sep.wrappedValue) {
                                StatusPill(text: L("自定义「%@」", sep.wrappedValue), color: .accentColor)
                            }
                        }
                        Spacer()
                    }

                    FormRow(L("默认字体"), width: labelWidth, primary: true) {
                        FontFamilyPicker(selection: Binding(
                            get: {
                                let name = draft.values["menubar.font.name"] as? String ?? "System-Regular"
                                return name == "System-Bold" ? "System-Regular" : name
                            },
                            set: { draft.values["menubar.font.name"] = $0 }
                        ))
                        Spacer(minLength: 0)
                    }

                    FormRow(L("默认字重"), width: labelWidth, primary: true) {
                        FontWeightSelector(currentWeight: menuConfig.font.resolvedWeight) { weight in
                            var next = draft.values
                            next["menubar.font.weight"] = weight.rawValue
                            if next["menubar.font.name"] as? String == "System-Bold" {
                                next["menubar.font.name"] = "System-Regular"
                            }
                            draft.values = next
                        }
                    }

                    FormRow(L("默认字号"), width: labelWidth, primary: true) {
                        let sizeBinding = doubleBinding("menubar.font.size", default: 11)
                        SmoothSlider(value: sizeBinding, range: 6...16, step: 0.5)
                        Text("\(cleanNumberString(sizeBinding.wrappedValue)) pt")
                            .font(.system(size: 11.5).monospacedDigit())
                            .frame(width: 40, alignment: .trailing)
                    }

                    Divider().opacity(0.45)

                    HStack(spacing: 12) {
                        spacingSlider(L("左边距"), key: "menubar.leftPadding")
                        spacingSlider(L("右边距"), key: "menubar.rightPadding")
                        spacingSlider(L("项间距"), key: "menubar.itemSpacing")
                    }

                    Divider().opacity(0.45)

                    SwitchRow(title: L("空闲时隐藏"), detail: L("60 秒无操作后收起为圆点"), isOn: boolBinding("menubar.hideWhenIdle"))
                }
            }

            sectionCard(title: L("显示项目"), icon: "list.bullet.rectangle", subtitle: L("拖拽排序，点右侧按钮自定义样式")) {
                MenuBarItemsEditor(
                    value: anyBinding("menubar.items", fallback: []),
                    isStacked: (draft.values["menubar.layout"] as? String ?? "stacked") == "stacked"
                )
            }

        sectionCard(title: L("阈值配色"), icon: "paintpalette", subtitle: L("按原始单位比较")) {
            ThresholdsEditor(value: anyBinding("menubar.thresholds", fallback: [:]))
        }
    }

    @inline(never)
    private func spacingSlider(_ title: String, key: String) -> some View {
        let val = intBinding(key, default: 1)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Text("\(val.wrappedValue) pt").font(.system(size: 11, weight: .medium).monospacedDigit())
            }
            SmoothSlider(value: Binding(
                get: { Double(val.wrappedValue) },
                set: { val.wrappedValue = Int($0.rounded()) }
            ), range: 0...24, step: 1)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Panel Tab

    @inline(never)
    @ViewBuilder
    private var panelSection: some View {
        sectionCard(title: L("自动关闭"), icon: "macwindow.badge.plus") {
            let idleSec = doubleBinding("panel.autoCloseIdleSeconds", default: 60)
            let idleEnabled = idleSec.wrappedValue > 0
            VStack(alignment: .leading, spacing: 10) {
                toggleRow(L("点击外部关闭"), detail: L("关闭后弹窗不会因点击外部收起"), key: "panel.closeOnClickOutside")

                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 0) {
                    switchRow(L("闲置自动关闭"), detail: L("无操作超时自动收起"), isOn: Binding(
                        get: { idleEnabled },
                        set: { enabled in
                            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                idleSec.wrappedValue = enabled ? (idleSec.wrappedValue > 0 ? idleSec.wrappedValue : 60) : 0
                            }
                        }
                    ))

                    StagedDisclosure(isExpanded: idleEnabled) {
                        VStack(alignment: .leading, spacing: 8) {
                            ChoiceChipStrip(
                                choices: [15, 30, 60, 180, 300].map { (String($0), L10n.duration($0)) },
                                selection: Binding(
                                    get: { String(Int(idleSec.wrappedValue.rounded())) },
                                    set: { if let v = Double($0) { idleSec.wrappedValue = v } }
                                )
                            )
                            HStack(spacing: 6) {
                                Text(L("自定义")).font(.caption).foregroundStyle(.secondary)
                                TextField("60", text: stringBinding("panel.autoCloseIdleSeconds", default: "60"))
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 62)
                                    .monospacedDigit()
                                Stepper("", value: idleSec, in: 5...3600, step: 15)
                                    .labelsHidden()
                                Text(L("秒")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 10)
                    }
                }
            }
            .animation(PanelMotion.snappy(reduced: reduced), value: idleEnabled)
        }

        sectionCard(title: L("面板尺寸"), icon: "arrow.up.left.and.arrow.down.right") {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    let widthVal = doubleBinding("panel.width", default: 420)
                    HStack(spacing: 8) {
                        Text(L("宽度"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .leading)
                        SmoothSlider(value: Binding(
                            get: { min(560, max(420, widthVal.wrappedValue)) },
                            set: { widthVal.wrappedValue = $0 }
                        ), range: 420...560, step: 10)
                        Text("\(Int(max(420, widthVal.wrappedValue).rounded())) pt")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .frame(width: 48, alignment: .trailing)
                    }
                    ChoiceChipStrip(
                        choices: [("420", L("标准 420")), ("480", L("舒适 480")), ("540", L("宽屏 540"))],
                        selection: Binding(
                            get: { String(Int(max(420, widthVal.wrappedValue).rounded())) },
                            set: { if let v = Double($0) { widthVal.wrappedValue = v } }
                        ),
                        compact: true
                    )
                }

                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 6) {
                    let heightVal = doubleBinding("panel.height", default: 540)
                    HStack(spacing: 8) {
                        Text(L("高度"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .leading)
                        SmoothSlider(value: Binding(
                            get: { min(800, max(380, heightVal.wrappedValue)) },
                            set: { heightVal.wrappedValue = $0 }
                        ), range: 380...800, step: 20)
                        Text("\(Int(max(360, heightVal.wrappedValue).rounded())) pt")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .frame(width: 48, alignment: .trailing)
                    }
                    ChoiceChipStrip(
                        choices: [("440", L("紧凑 440")), ("540", L("标准 540")), ("660", L("加高 660")), ("760", L("超高 760"))],
                        selection: Binding(
                            get: { String(Int(max(360, heightVal.wrappedValue).rounded())) },
                            set: { if let v = Double($0) { heightVal.wrappedValue = v } }
                        ),
                        compact: true
                    )
                }
            }
        }

        sectionCard(title: L("概览卡片"), icon: "rectangle.grid.1x2", subtitle: L("拖拽排序，点击卡片可展开单独控制每个参数显隐")) {
            PanelCardsEditor(
                cardsValue: anyBinding("panel.cards", fallback: Config.Panel().cards),
                hiddenValue: anyBinding("panel.hiddenCards", fallback: [String]()),
                hiddenMetricsValue: anyBinding("panel.hiddenMetrics", fallback: [String]())
            )
        }

        sectionCard(title: L("历史记录"), icon: "clock.arrow.circlepath") {
            VStack(alignment: .leading, spacing: 10) {
                CurveWindowsEditor(value: anyBinding("panel.curveWindow", fallback: [60, 300, 3600]))
                Divider().opacity(0.45)
                switchRow(L("重启后保留历史"), detail: L("本地定期缓存，最长 %d 天", HistoryWindows.maximum / 86400), isOn: boolBinding("panel.persistHistory"))
                HistoryCacheRow(clear: onClearHistoryCache)
            }
        }
    }

    // MARK: Sampling Tab

    @inline(never)
    private var samplingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: L("采样预设"), icon: "leaf", subtitle: L("一键套用采集与刷新频率")) {
                HStack(spacing: 6) {
                    ForEach(SamplingPreset.allCases) { preset in
                        PresetTileButton(
                            title: preset.title,
                            subtitle: preset.summary,
                            icon: preset.icon,
                            active: draft.matchesSamplingPreset(preset)
                        ) {
                            withAnimation(PanelMotion.quick(reduced: reduced)) {
                                draft.applySamplingPreset(preset)
                            }
                        }
                    }
                }
            }

            sectionCard(title: L("硬件与状态栏"), icon: "timer", subtitle: L("0.25–60 秒，间隔越长越省电")) {
                VStack(alignment: .leading, spacing: 9) {
                    samplingRow(L("接电活跃"), detail: L("接通电源且正在使用"), key: "sampling.active", fallback: 1)
                    Divider().opacity(0.45)
                    samplingRow(L("电池供电"), detail: L("未接电源时自动降频"), key: "sampling.onBattery", fallback: 2)
                    Divider().opacity(0.45)
                    samplingRow(L("面板展开"), detail: L("弹窗可见时"), key: "sampling.panelOpen", fallback: 1)
                    Divider().opacity(0.45)
                    samplingRow(L("空闲降频"), detail: L("60 秒无操作后"), key: "sampling.idle", fallback: 5)
                }
            }

            sectionCard(title: L("锁屏与息屏记录"), icon: "lock.shield", subtitle: L("锁屏或息屏时按空闲频率继续记录历史与告警（系统休眠时始终暂停）")) {
                VStack(alignment: .leading, spacing: 9) {
                    toggleRow(
                        L("接电时继续记录"),
                        detail: L("接通电源时锁屏或息屏仍采集数据，适合长时间任务监控"),
                        key: "sampling.recordWhileLockedOnAC"
                    )
                    Divider().opacity(0.45)
                    toggleRow(
                        L("电池供电时继续记录"),
                        detail: L("未接电源时锁屏或息屏仍采集数据，可能略微增加待机耗电"),
                        key: "sampling.recordWhileLockedOnBattery"
                    )
                }
            }

            sectionCard(title: L("活动页按需刷新"), icon: "waveform.path.ecg", subtitle: L("仅当前子页可见时扫描，收起即停")) {
                VStack(alignment: .leading, spacing: 9) {
                    samplingRow(
                        L("进程列表"),
                        detail: L("频繁刷新可能更消耗 CPU"),
                        key: "sampling.processes",
                        fallback: Config.Sampling.defaultProcessInterval
                    )
                    Divider().opacity(0.45)
                    samplingRow(
                        L("端口列表"),
                        detail: L("监听与连接扫描频率"),
                        key: "ports.refresh",
                        fallback: Config.Ports().refresh,
                        intervals: Config.Ports.minimumRefreshInterval...Double.greatestFiniteMagnitude
                    )
                }
            }
        }
    }

    @inline(never)
    private func samplingRow(
        _ title: String, detail: String, key: String, fallback: Double,
        intervals: ClosedRange<Double> = Config.Sampling.intervals
    ) -> some View {
        let fallbackText = Int(exactly: fallback).map { String($0) } ?? String(fallback)
        let text = stringBinding(key, default: fallbackText)
        let num = doubleBinding(key, default: fallback)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            TextField(title, text: text, prompt: Text(fallbackText))
                .textFieldStyle(.roundedBorder)
                .frame(width: 58)
                .monospacedDigit()
                .accessibilityLabel(title)
            Stepper(title, value: num, in: intervals, step: 0.25)
                .labelsHidden()
            Text(L("秒")).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Activity Tab

    @inline(never)
    private func activityOptions(_ title: String, selection: Binding<String>, choices: [(id: String, label: String)]) -> some View {
        HStack {
            Text(title).font(.system(size: 12))
            Spacer()
            ChoiceChipStrip(choices: choices.map { ($0.id, $0.label) }, selection: selection)
        }
    }

    @inline(never)
    private var portsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: L("活动默认项"), icon: "waveform.path.ecg", subtitle: L("打开活动页时的默认视图，页内仍可随时切换")) {
                VStack(alignment: .leading, spacing: 9) {
                    activityOptions(L("默认子页"), selection: stringBinding("ports.defaultSubPage", default: "ports"),
                                    choices: ActivitySubPage.allCases.map { ($0.rawValue, $0.title) })
                    Divider().opacity(0.45)
                    activityOptions(L("进程排序"), selection: stringBinding("ports.processSort", default: "cpu"),
                                    choices: ProcessSort.allCases.map { ($0.rawValue, $0.title) })
                    toggleRow(L("默认合并同名进程"), detail: L("同名多实例合并为一行"), key: "ports.groupProcesses")
                    VStack(alignment: .leading, spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L("进程显示数量")).font(.system(size: 12, weight: .medium))
                            Text(L("列表中最多显示的进程数，选不限制可查看全部")).font(.caption).foregroundStyle(.secondary)
                        }
                        let limit = intBinding("ports.processLimit", default: 40)
                        let presets: [(String, String)] = [("20", "20"), ("40", "40"), ("80", "80"), ("150", "150"), ("0", L("不限制"))]
                        HStack(spacing: 4) {
                            ChoiceChipStrip(
                                choices: presets,
                                selection: Binding(
                                    get: { String(limit.wrappedValue) },
                                    set: { if let v = Int($0) { limit.wrappedValue = v } }
                                ),
                                compact: true,
                                animate: true
                            )
                            if !presets.contains(where: { $0.0 == String(limit.wrappedValue) }) {
                                StatusPill(text: "\(limit.wrappedValue)", color: .accentColor)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }

            sectionCard(title: L("端口默认筛选"), icon: "line.3.horizontal.decrease.circle", subtitle: L("打开端口页时的默认筛选，页内仍可随时切换")) {
                VStack(alignment: .leading, spacing: 9) {
                    toggleRow(L("监听与绑定"), key: "ports.showListening")
                    toggleRow(L("已建立连接"), key: "ports.showEstablished")
                    toggleRow(L("仅开发服务"), detail: L("保留开发服务与自定义端口，过滤系统及临时回环端口"), key: "ports.devOnly")
                    Divider().opacity(0.45)
                    activityOptions(L("协议类型"), selection: stringBinding("ports.transport", default: "all"),
                                    choices: [("all", L("全部")), ("tcp", L("仅 TCP")), ("udp", L("仅 UDP"))])
                }
            }

            sectionCard(title: L("结束进程安全"), icon: "shield.lefthalf.filled", subtitle: L("端口与进程页共用；刷新频率在「采样」中设置")) {
                VStack(alignment: .leading, spacing: 9) {
                    toggleRow(L("结束前确认"), key: "ports.confirmBeforeKill")
                    toggleRow(L("优先优雅退出"), detail: L("先发 SIGTERM 等待 3 秒"), key: "ports.gracefulFirst")
                }
            }

            sectionCard(title: L("排除端口"), icon: "eye.slash", subtitle: L("始终隐藏的本地端口号")) {
                ExcludedPortsEditor(value: anyBinding("ports.excludePorts", fallback: [22]))
            }
        }
    }

    private func toggleRow(_ title: String, detail: String? = nil, key: String) -> SwitchRow {
        SwitchRow(title: title, detail: detail, isOn: boolBinding(key))
    }

    private func switchRow(_ title: String, detail: String? = nil, isOn: Binding<Bool>) -> SwitchRow {
        SwitchRow(title: title, detail: detail, isOn: isOn)
    }

    // MARK: Alerts Tab

    @inline(never)
    private var alertsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: L("告警规则"), icon: "bell.badge", subtitle: L("越过阈值并持续达标时发送通知，支持冷却与恢复提醒")) {
                AlertsEditor(value: anyBinding("alerts", fallback: []))
            }

            sectionCard(title: L("通知测试"), icon: "paperplane.fill", subtitle: L("验证系统通知权限与横幅展示")) {
                TestNotificationControl()
            }
        }
    }

    // MARK: Repair & Footer

    private var repairView: some View {
        EmptyStateView(
            icon: "wrench.and.screwdriver",
            title: L("配置文件格式异常"),
            detail: draft.message.isEmpty ? L("配置文件无法解析。可一键恢复默认设置，原文件会自动保留为 .bak 备份。") : draft.message
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @inline(never)
    private var footerBar: some View {
        let errorText = [draft.runtimeIssue, draft.message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let statusKey = "\(draft.dirty):\(draft.savedBanner):\(draft.repair):\(errorText)"
        return HStack(spacing: 8) {
            statusIndicator(errorText: errorText)
            Spacer(minLength: 6)
            Button(L("还原")) {
                if draft.dirty {
                    confirmReload = true
                } else {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { draft.load() }
                }
            }
            .buttonStyle(TickerButtonStyle())
            .disabled(!draft.loaded)

            Button {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    if draft.save() { onSaved() }
                }
            } label: {
                Text(draft.repair ? L("恢复默认") : L("保存"))
            }
            .buttonStyle(TickerButtonStyle(prominent: true))
            .keyboardShortcut("s")
            .disabled(!draft.dirty && !draft.repair)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
        .animation(PanelMotion.snappy(reduced: reduced), value: statusKey)
    }

    @ViewBuilder
    private func statusIndicator(errorText: String) -> some View {
        let state: (icon: String?, text: String, color: Color)? = {
            if !errorText.isEmpty { return ("exclamationmark.triangle.fill", errorText, .orange) }
            if draft.dirty { return (nil, L("未保存（⌘S）"), .secondary) }
            if draft.savedBanner { return ("checkmark.circle.fill", L("已保存"), .green) }
            return nil
        }()
        if let state {
            HStack(spacing: 5) {
                if let icon = state.icon {
                    Image(systemName: icon)
                        .font(.system(size: 11))
                        .foregroundStyle(state.color)
                } else {
                    Circle().fill(Color.orange).frame(width: 6, height: 6)
                }
                Text(state.text)
                    .font(.caption)
                    .foregroundStyle(!errorText.isEmpty ? .primary : state.color)
                    .lineLimit(2)
            }
            .transition(reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.92, anchor: .leading)))
        }
    }

    private func sectionCard<Content: View>(
        title: String,
        icon: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> SurfaceCard {
        makeSettingsSectionCard(title: title, icon: icon, subtitle: subtitle, bodyContent: AnyView(content()))
    }
}

private struct PreviewHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 104
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 20 { value = next }
    }
}

@inline(never)
private func makeSettingsSectionCard(title: String, icon: String, subtitle: String?, bodyContent: AnyView) -> SurfaceCard {
    SurfaceCard(padding: 11, cornerRadius: 10) {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 7) {
                SectionIconBadge(icon: icon, tint: .accentColor)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
            }
            bodyContent
        }
    }
}
