import SwiftUI

extension MenuBarClickAction {
    var title: String {
        switch self {
        case .metrics: return L("概览")
        case .auto: return L("智能匹配")
        case .history: return L("历史曲线")
        case .ports: return L("端口")
        case .processes: return L("进程")
        case .dashboard: return L("监控面板")
        case .settings: return L("设置")
        }
    }
}

extension MenuBarItemsEditor {
    private func groupFields(_ id: String) -> Entry {
        let options = draft.value(forKey: "menubar.groupOptions") as? [String: Entry]
        return options?[id] ?? [:]
    }

    private func updateGroup(_ id: String, _ edit: (inout Entry) -> Void) {
        let key = "menubar.groupOptions"
        var options = draft.rawValue(forKey: key) as? [String: Entry] ?? [:]
        var fields = options[id] ?? [:]
        edit(&fields)
        options[id] = fields.isEmpty ? nil : fields
        draft.setValue(options.isEmpty ? nil : options, forKey: key)
    }

    @inline(never)
    func groupInspector(_ group: MenuBarSlotSpec) -> AnyView {
        let id = group.slotID
        let width: CGFloat = L10n.resolved == .en ? 84 : 68
        let name = Binding<String>(get: { groupFields(id)["name"] as? String ?? "" }, set: { text in
            let value = String(text.prefix(Config.Menu.GroupOption.nameLimit))
            updateGroup(id) { $0["name"] = value.isEmpty ? nil : value }
        })
        let inherit = ("inherit", L("默认"))
        return AnyView(erasedVStack(alignment: .leading, spacing: 8) {
            FormRow(L("分组名称"), width: width) {
                TextField(group.automaticTitle, text: name).textFieldStyle(.roundedBorder)
                if !name.wrappedValue.isEmpty {
                    EditorIconButton(systemName: "xmark.circle.fill", help: L("清空")) { name.wrappedValue = "" }
                }
            }
            groupAction(group, width: width)
            SettingsDivider()
            if group.hasMetrics {
                groupChoice(id, "layout", L("排列方式"), width, [inherit, ("stacked", L("双行")), ("single", L("单行"))])
                groupChoice(id, "separator", L("分隔符"), width, [inherit, (" | ", L("│")), (" · ", L("·")), (" ", L("空格")), ("", L("无"))])
                groupSpacing(group, width: width)
            }
            groupChoice(id, "hideWhenIdle", L("空闲时隐藏"), width, [inherit, ("true", L("收起为圆点")), ("false", L("始终显示"))])
            if group.option != nil {
                erasedHStack {
                    Spacer()
                    ActionButton(title: L("恢复默认"), icon: "arrow.counterclockwise", mini: true) {
                        withAnimation(PanelMotion.quick(reduced: reduced)) { updateGroup(id) { $0.removeAll() } }
                    }
                }
            }
        })
    }

    @inline(never)
    private func groupAction(_ group: MenuBarSlotSpec, width: CGFloat) -> AnyView {
        let selection = Binding(get: { group.clickAction }, set: { action in
            updateGroup(group.slotID) { $0["clickAction"] = action == .metrics ? nil : action.rawValue }
        })
        return AnyView(erasedVStack(alignment: .leading, spacing: 4) {
            FormRow(L("点击行为"), width: width) {
                Picker(L("点击行为"), selection: selection) {
                    ForEach(MenuBarClickAction.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: 140)
                Spacer(minLength: 0)
            }
            if group.clickAction == .auto || group.clickAction == .history {
                let detail = group.resolvedAction == .history ? group.primaryMetric : nil
                settingsText(detail.map { L("点击查看「%@」历史曲线", MetricFormat.label($0).name) }
                    ?? L("点击打开%@", group.resolvedAction.title), font: .system(size: 11), style: .secondary, lineLimit: 1)
                    .padding(.leading, width + 8)
            }
        })
    }

    @inline(never)
    private func groupSpacing(_ group: MenuBarSlotSpec, width: CGFloat) -> AnyView {
        let id = group.slotID
        let option = group.option
        let custom = option?.leftPadding != nil || option?.rightPadding != nil || option?.itemSpacing != nil
        let mode = Binding(get: { custom ? "custom" : "global" }, set: { value in
            let enable = value == "custom"
            guard enable != custom else { return }
            let global = draft.menuLayoutConfig()
            updateGroup(id) { fields in
                fields["leftPadding"] = enable ? global.leftPadding : nil
                fields["rightPadding"] = enable ? global.rightPadding : nil
                fields["itemSpacing"] = enable ? global.itemSpacing : nil
            }
        })
        func spacing(_ key: String, fallback: Int) -> Binding<Int> {
            Binding(get: { JSONValue.int(groupFields(id)[key]) ?? fallback }, set: { value in
                updateGroup(id) { $0[key] = value }
            })
        }
        return AnyView(erasedVStack(alignment: .leading, spacing: 0) {
            choiceFormRow(L("间距"), width: width, choices: [("global", L("默认")), ("custom", L("自定义"))], selection: mode)
            StagedDisclosure(isExpanded: custom) {
                let global = draft.menuLayoutConfig()
                erasedHStack(spacing: 12) {
                    menuSpacingSlider(L("左边距"), spacing("leftPadding", fallback: global.leftPadding))
                    menuSpacingSlider(L("右边距"), spacing("rightPadding", fallback: global.rightPadding))
                    menuSpacingSlider(L("项间距"), spacing("itemSpacing", fallback: global.itemSpacing))
                }.padding(.top, 7)
            }
        })
    }

    @inline(never)
    private func groupChoice(_ id: String, _ field: String, _ title: String, _ width: CGFloat, _ choices: [(String, String)]) -> AnyView {
        let raw = groupFields(id)[field]
        let text = raw as? String ?? JSONValue.bool(raw).map(String.init)
        // A custom separator may even be the literal string "inherit".
        let custom = text.flatMap { value in choices.dropFirst().contains { $0.0 == value } ? nil : value }
        let selection = Binding(get: { custom == nil ? (text ?? "inherit") : "custom" }, set: { value in
            updateGroup(id) { fields in
                if value == "inherit" { fields.removeValue(forKey: field) }
                else if field == "hideWhenIdle" { fields[field] = value == "true" }
                else { fields[field] = value }
            }
        })
        return AnyView(erasedVStack(alignment: .leading, spacing: 3) {
            choiceFormRow(title, width: width, choices: choices, selection: selection)
            if let custom {
                settingsText(L("自定义「%@」", custom), font: .system(size: 11), style: .secondary, lineLimit: 1)
                    .padding(.leading, width + 8)
            }
        })
    }

    @inline(never)
    func itemInspector(_ i: Int, row: Entry) -> AnyView {
        let key = row["metric"] as? String ?? ""
        let labelWidth: CGFloat = L10n.resolved == .en ? 72 : 68
        return AnyView(erasedVStack(alignment: .leading, spacing: 9) {
            inspectorMetricAndFormat(i, key: key, row: row, labelWidth: labelWidth)
            inspectorLayoutSection(i, key: key, row: row, labelWidth: labelWidth)
            inspectorFontSection(i, row: row, labelWidth: labelWidth)
            inspectorGraphSection(i, key: key, row: row, labelWidth: labelWidth)
        })
    }

    @inline(never)
    private func setUnit(at i: Int, key: String, native: String, selected: String) {
        mutate(at: i) { entry in
            let old = entry["unit"] as? String ?? native
            var format = entry["template"] as? String ?? MetricFormat.menuTemplate(for: key)
            for token in ["{v}", "{min}", "{max}"] {
                for space in ["", " "] {
                    format = format.replacingOccurrences(of: token + space + old, with: token + space + "{u}")
                }
            }
            entry["template"] = format
            entry["unit"] = selected == native ? nil : selected
        }
    }

    @inline(never)
    private func inspectorMetricAndFormat(_ i: Int, key: String, row: Entry, labelWidth: CGFloat) -> AnyView {
        let units = MetricFormat.unitChoices(for: key)

        return AnyView(erasedVStack(alignment: .leading, spacing: 9) {
            FormRow(L("监控指标"), width: labelWidth) {
                CategorizedMetricPicker(label: L("监控指标"), selection: metricBinding(at: i))
                    .labelsHidden()
                Spacer()
                if let native = units.first {
                    unitPicker(at: i, key: key, row: row, native: native, units: units)
                }
            }

            formatSection(at: i, key: key, row: row, labelWidth: labelWidth)
        })
    }

    @inline(never)
    private func unitPicker(at i: Int, key: String, row: Entry, native: String, units: [String]) -> AnyView {
        AnyView(Picker(L("单位"), selection: Binding(
            get: { row["unit"] as? String ?? native },
            set: { setUnit(at: i, key: key, native: native, selected: $0) }
        )) {
            ForEach(units, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .frame(width: 96))
    }

    @inline(never)
    private func formatSection(at i: Int, key: String, row: Entry, labelWidth: CGFloat) -> AnyView {
        let currentTemplate = Config.Menu.Item(metric: key, template: row["template"] as? String).displayTemplate
        return AnyView(erasedVStack(alignment: .leading, spacing: 5) {
            FormRow(L("显示格式"), width: labelWidth, spacing: 6) {
                TextField(L("例如 {v}{u}"), text: Binding(
                    get: { currentTemplate },
                    set: { newText in mutate(at: i) { $0["template"] = newText } }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5).monospaced())
                if row["template"] != nil {
                    ActionButton(title: L("恢复默认")) {
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            mutate(at: i) { $0.removeValue(forKey: "template") }
                        }
                    }
                    .transition(PanelMotion.badge(reduced: reduced))
                }
            }
            .animation(PanelMotion.quick(reduced: reduced), value: row["template"] != nil)
            erasedHStack(spacing: 4) {
                settingsText(L("插入占位符"), font: .system(size: 10.5), style: .tertiary)
                    .frame(width: labelWidth, alignment: .leading)
                ForEach([("{v}", L("值")), ("{u}", L("单位")), ("{min}", L("低")), ("{max}", L("高"))], id: \.0) { token, desc in
                    ActionButton(title: "\(token) \(desc)", mini: true) {
                        mutate(at: i) { entry in
                            let base = entry["template"] as? String ?? MetricFormat.menuTemplate(for: key)
                            entry["template"] = base + token
                        }
                    }
                }
            }
        })
    }

    @inline(never)
    private func choiceFormRow(_ title: String, width: CGFloat, choices: [(String, String)], selection: Binding<String>) -> AnyView {
        AnyView(FormRow(title, width: width) {
            ChoiceChipStrip(choices: choices, selection: selection, compact: true, animate: true)
            Spacer(minLength: 0)
        })
    }

    @inline(never)
    private func inspectorLayoutSection(_ i: Int, key: String, row: Entry, labelWidth: CGFloat) -> AnyView {
        let customLayout = (row["layout"] as? String)?.lowercased()
        let itemIsStacked = resolvedStacked(for: row)

        return AnyView(erasedVStack(alignment: .leading, spacing: 0) {
            choiceFormRow(L("布局样式"), width: labelWidth, choices: [("", L("跟随全局")), ("single", L("单行")), ("stacked", L("双行"))], selection: Binding(
                get: { (customLayout == "single" || customLayout == "stacked") ? (customLayout ?? "") : "" },
                set: { picked in mutate(at: i) { $0["layout"] = picked.isEmpty ? nil : picked } }
            ))

            StagedDisclosure(isExpanded: itemIsStacked) {
                stackedLayoutDetails(at: i, key: key, row: row, labelWidth: labelWidth)
            }
        })
    }

    @inline(never)
    private func stackedLayoutDetails(at i: Int, key: String, row: Entry, labelWidth: CGFloat) -> AnyView {
        let labelMeta = MetricFormat.label(key)
        let pair = networkPair(for: i)
        let currentlyPaired = pair?.paired == true
        let labelHidden = (row["label"] as? String)?.isEmpty == true
        let customLabelPos = (row["labelPosition"] as? String)?.lowercased()
        return AnyView(erasedVStack(alignment: .leading, spacing: 0) {
            if let pair {
                FormRow(L("网速排布"), width: labelWidth) {
                    ChoiceChipStrip(choices: [("paired", L("合并两行")), ("split", L("拆成两列"))], selection: Binding(
                        get: { currentlyPaired ? "paired" : "split" },
                        set: { setNetworkPair($0 == "paired", pair: pair) }
                    ), compact: true, animate: true)
                    if currentlyPaired {
                        ActionButton(title: L("上下互换"), icon: "arrow.up.arrow.down", mini: true) {
                            swapNetworkPair(pair)
                        }
                        .transition(PanelMotion.badge(reduced: reduced))
                    }
                    Spacer(minLength: 0)
                }
                .animation(PanelMotion.quick(reduced: reduced), value: currentlyPaired)
                .padding(.bottom, 9)
            }
            StagedDisclosure(isExpanded: !currentlyPaired) {
                choiceFormRow(L("标签位置"), width: labelWidth, choices: [("", L("跟随全局")), ("bottom", L("标签在下")), ("top", L("标签在上"))], selection: Binding(
                    get: { (customLabelPos == "bottom" || customLabelPos == "top") ? (customLabelPos ?? "") : "" },
                    set: { picked in mutate(at: i) { $0["labelPosition"] = picked.isEmpty ? nil : picked } }
                ))
                .padding(.bottom, 9)
            }
            FormRow(L("标签文案"), width: labelWidth) {
                if row["label"] != nil {
                    TextField(L("留空隐藏"), text: Binding(
                        get: { row["label"] as? String ?? "" },
                        set: { text in mutate(at: i) { $0["label"] = text } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5))
                    .transition(.opacity)
                } else {
                    settingsText(currentlyPaired ? L("默认：合并网速") : L("默认：%@", labelMeta.caption), font: .caption, style: .tertiary)
                        .transition(.opacity)
                    Spacer(minLength: 4)
                }
                SettingsSwitch(
                    isOn: Binding(
                        get: { row["label"] != nil },
                        set: { enabled in
                            withAnimation(PanelMotion.quick(reduced: reduced)) {
                                mutate(at: i) { $0["label"] = enabled ? labelMeta.caption : nil }
                            }
                        }
                    ),
                    accessibilityLabel: L("自定义标签文案")
                )
            }
            .animation(PanelMotion.quick(reduced: reduced), value: row["label"] != nil)
            StagedDisclosure(isExpanded: !currentlyPaired && !labelHidden) {
                labelFontControls(at: i, row: row, labelWidth: labelWidth)
                    .padding(.top, 9)
            }
        }
        .padding(.top, 9)
        .padding(.bottom, 3))
    }

    @inline(never)
    private func labelFontControls(at i: Int, row: Entry, labelWidth: CGFloat) -> AnyView {
        let rawLabelFont = row["labelFontName"] as? String ?? ""
        let rawLabelWeight = (row["labelFontWeight"] as? String)?.lowercased() ?? ""
        let labelSize = row["labelFontSize"] as? Double ?? 0.0
        return AnyView(erasedVStack(alignment: .leading, spacing: 9) {
            FormRow(L("标签字体"), width: labelWidth) {
                FontFamilyPicker(
                    selection: Binding(
                        get: { rawLabelFont == "System-Bold" ? "System-Regular" : rawLabelFont },
                        set: { picked in mutate(at: i) { $0["labelFontName"] = picked.isEmpty ? nil : picked } }
                    ),
                    allowInherit: true
                )
                Spacer(minLength: 0)
            }

            FormRow(L("标签样式"), width: labelWidth) {
                Picker(L("标签字重"), selection: Binding(
                    get: { rawLabelWeight },
                    set: { picked in mutate(at: i) { $0["labelFontWeight"] = picked.isEmpty ? nil : picked } }
                )) {
                    Text(L("跟随默认")).tag("")
                    Divider()
                    ForEach(MenuBarFontWeight.allCases) { w in
                        Text(w.title).tag(w.rawValue)
                    }
                }
                .labelsHidden()
                .frame(width: 100)

                Picker(L("标签字号"), selection: Binding(
                    get: { labelSize },
                    set: { picked in mutate(at: i) { $0["labelFontSize"] = picked == 0 ? nil : picked } }
                )) {
                    Text(L("跟随默认")).tag(0.0)
                    ForEach([5.0, 5.5, 6.0, 6.5, 7.0, 7.5, 8.0, 8.5, 9.0, 9.5, 10.0, 10.5, 11.0], id: \.self) { sz in
                        Text("\(cleanNumberString(sz)) pt").tag(sz)
                    }
                    if labelSize != 0 && ![5.0, 5.5, 6.0, 6.5, 7.0, 7.5, 8.0, 8.5, 9.0, 9.5, 10.0, 10.5, 11.0].contains(labelSize) {
                        Text("\(cleanNumberString(labelSize)) pt").tag(labelSize)
                    }
                }
                .labelsHidden()
                .frame(width: 96)
                Spacer(minLength: 0)
            }
        })
    }

    @inline(never)
    private func inspectorFontSection(_ i: Int, row: Entry, labelWidth: CGFloat) -> AnyView {
        AnyView(erasedVStack(alignment: .leading, spacing: 9) {
            FormRow(L("字体覆写"), width: labelWidth) {
                let rawFontName = row["fontName"] as? String ?? ""
                FontFamilyPicker(
                    selection: Binding(
                        get: { rawFontName == "System-Bold" ? "System-Regular" : rawFontName },
                        set: { picked in mutate(at: i) { $0["fontName"] = picked.isEmpty ? nil : picked } }
                    ),
                    allowInherit: true
                )
                Spacer(minLength: 0)
            }

            FormRow(L("字重字号"), width: labelWidth) {
                fontWeightPicker(at: i, row: row)
                fontSizePicker(at: i, row: row)
                Spacer(minLength: 0)
            }
        })
    }

    @inline(never)
    private func fontWeightPicker(at i: Int, row: Entry) -> AnyView {
        let explicitWeight = (row["fontWeight"] as? String)?.lowercased() ?? ""
        let displayWeight = explicitWeight.isEmpty && (row["fontName"] as? String) == "System-Bold" ? MenuBarFontWeight.bold.rawValue : explicitWeight
        return AnyView(Picker(L("字重"), selection: Binding(
            get: { displayWeight },
            set: { picked in
                mutate(at: i) { entry in
                    entry["fontWeight"] = picked.isEmpty ? nil : picked
                    if (entry["fontName"] as? String) == "System-Bold" {
                        entry["fontName"] = "System-Regular"
                    }
                }
            }
        )) {
            Text(L("跟随默认")).tag("")
            Divider()
            ForEach(MenuBarFontWeight.allCases) { w in
                Text(w.title).tag(w.rawValue)
            }
        }
        .labelsHidden()
        .frame(width: 100))
    }

    @inline(never)
    private func fontSizePicker(at i: Int, row: Entry) -> AnyView {
        let fontSize = row["fontSize"] as? Double ?? 0.0
        return AnyView(Picker(L("字号"), selection: Binding(
            get: { fontSize },
            set: { picked in mutate(at: i) { $0["fontSize"] = picked == 0 ? nil : picked } }
        )) {
            Text(L("跟随默认")).tag(0.0)
            ForEach(6...16, id: \.self) { Text("\($0) pt").tag(Double($0)) }
            if fontSize != 0 && fontSize.rounded() != fontSize {
                Text("\(cleanNumberString(fontSize)) pt").tag(fontSize)
            }
        }
        .labelsHidden()
        .frame(width: 96)
        .help(L("双行布局中，带底部标签最高 12 pt，合并网速最高 10 pt")))
    }

    @inline(never)
    private func inspectorGraphSection(_ i: Int, key: String, row: Entry, labelWidth: CGFloat) -> AnyView {
        let graph = Self.resolvedGraph(for: row)
        return AnyView(erasedVStack(alignment: .leading, spacing: 0) {
            choiceFormRow(L("微图表"), width: labelWidth, choices: MenuBarGraph.allCases.map { ($0.rawValue, $0.title) }, selection: Binding(
                get: { graph.rawValue },
                set: { raw in
                    let option = MenuBarGraph(rawValue: raw) ?? .none
                    mutate(at: i) { entry in
                        entry["graph"] = option == .none ? nil : option.rawValue
                        entry["sparkline"] = option == .sparkline
                        if option == .histogram && entry["graphColor"] == nil && entry["gradient"] == nil {
                            entry["graphColor"] = MenuBarGraphColor.level.rawValue
                        }
                    }
                }
            ))

            StagedDisclosure(isExpanded: graph != .none) {
                graphOptionsDisclosure(at: i, key: key, graph: graph, row: row, labelWidth: labelWidth)
            }
        })
    }

    @inline(never)
    private func graphOptionsDisclosure(at i: Int, key: String, graph: MenuBarGraph, row: Entry, labelWidth: CGFloat) -> AnyView {
        let colorMode = Self.resolvedGraphColor(for: row)
        let scaleMode = Self.resolvedGraphScale(for: row)
        let paired = networkPair(for: i)?.paired == true
        let hasCaption = resolvedStacked(for: row) && !paired && (row["label"] as? String)?.isEmpty != true
        let textEmpty = Config.Menu.Item(metric: key, template: row["template"] as? String).displayTemplate.isEmpty
        let customW = (row["sparkWidth"] as? NSNumber)?.doubleValue
        let customH = (row["graphHeight"] as? NSNumber)?.doubleValue
        let customGap = (row["graphSpacing"] as? NSNumber)?.doubleValue
        return AnyView(erasedVStack(alignment: .leading, spacing: 0) {
            choiceFormRow(L("图表着色"), width: labelWidth, choices: MenuBarGraphColor.allCases.map { ($0.rawValue, $0.title) }, selection: Binding(
                get: { colorMode.rawValue },
                set: { picked in
                    mutate(at: i) { entry in
                        entry["graphColor"] = picked
                        entry.removeValue(forKey: "gradient")
                    }
                }
            ))

            StagedDisclosure(isExpanded: graph.hasWidth) {
                let defaultW = graph == .histogram ? 28.0 : 24.0
                let widthVal = customW ?? defaultW
                FormRow(L("图表宽度"), width: labelWidth) {
                    SmoothSlider(value: Binding(
                        get: { min(64, max(8, widthVal)) },
                        set: { v in mutate(at: i) { $0["sparkWidth"] = v.rounded() } }
                    ), range: 8...64, step: 2)
                    Text("\(Int(widthVal.rounded())) pt")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                    if customW != nil {
                        ActionButton(title: L("自动"), mini: true) {
                            withAnimation(PanelMotion.quick(reduced: reduced)) {
                                mutate(at: i) { $0.removeValue(forKey: "sparkWidth") }
                            }
                        }
                        .transition(PanelMotion.badge(reduced: reduced))
                    }
                }
                .animation(PanelMotion.quick(reduced: reduced), value: customW != nil)
                .padding(.top, 7)
            }

            FormRow(L("图表高度"), width: labelWidth) {
                let graphSharesVertical = hasCaption && textEmpty
                let defaultH: Double = {
                    if paired { return 8 }
                    switch graph {
                    case .sparkline, .histogram: return graphSharesVertical ? 11 : 14
                    case .bar: return graphSharesVertical ? 11 : 14
                    case .ring: return graphSharesVertical ? 10 : 12
                    case .none: return 14
                    }
                }()
                let heightVal = customH ?? defaultH
                SmoothSlider(value: Binding(
                    get: { min(20, max(6, heightVal)) },
                    set: { v in mutate(at: i) { $0["graphHeight"] = v.rounded() } }
                ), range: 6...20, step: 1)
                Text("\(Int(heightVal.rounded())) pt")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
                if customH != nil {
                    ActionButton(title: L("自动"), mini: true) {
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            mutate(at: i) { $0.removeValue(forKey: "graphHeight") }
                        }
                    }
                    .transition(PanelMotion.badge(reduced: reduced))
                }
            }
            .animation(PanelMotion.quick(reduced: reduced), value: customH != nil)
            .padding(.top, 7)

            StagedDisclosure(isExpanded: !textEmpty) {
                let defaultGap: Double = hasCaption ? 2 : 0
                let gapVal = customGap ?? defaultGap
                FormRow(L("图表间距"), width: labelWidth) {
                    SmoothSlider(value: Binding(
                        get: { min(16, max(0, gapVal)) },
                        set: { v in mutate(at: i) { $0["graphSpacing"] = v.rounded() } }
                    ), range: 0...16, step: 1)
                    Text("\(Int(gapVal.rounded())) pt")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                    if customGap != nil {
                        ActionButton(title: L("自动"), mini: true) {
                            withAnimation(PanelMotion.quick(reduced: reduced)) {
                                mutate(at: i) { $0.removeValue(forKey: "graphSpacing") }
                            }
                        }
                        .transition(PanelMotion.badge(reduced: reduced))
                    }
                }
                .animation(PanelMotion.quick(reduced: reduced), value: customGap != nil)
                .padding(.top, 7)
            }

            StagedDisclosure(isExpanded: graph.hasWidth) {
                erasedVStack(alignment: .leading, spacing: 0) {
                    choiceFormRow(L("量程模式"), width: labelWidth, choices: MenuBarGraphScale.allCases.map { ($0.rawValue, $0.title) }, selection: Binding(
                        get: { scaleMode.rawValue },
                        set: { picked in
                            mutate(at: i) { entry in
                                entry["graphScale"] = picked == MenuBarGraphScale.fixed.rawValue ? nil : picked
                            }
                        }
                    ))

                    StagedDisclosure(isExpanded: scaleMode == .fixed) {
                        fixedBoundsRow(at: i, key: key, row: row, labelWidth: labelWidth)
                            .padding(.top, 7)
                    }
                }
                .padding(.top, 7)
            }
        }
        .padding(.top, 7)
        .padding(.bottom, 3))
    }

    @inline(never)
    private func fixedBoundsRow(at i: Int, key: String, row: Entry, labelWidth: CGFloat) -> AnyView {
        let unit = ThresholdUnit.forMetric(key)
        let def = MenuDSL.defaultFixedBounds(key: key, kind: MetricFormat.formatKind(for: key))
        let defLo = cleanNumberString(def.lo / unit.scale)
        let defHi = cleanNumberString(def.hi / unit.scale)
        let hasCustom = row["graphMin"] != nil || row["graphMax"] != nil
        func boundBinding(_ fieldKey: String) -> Binding<Double?> {
            Binding(
                get: {
                    guard let v = (row[fieldKey] as? NSNumber)?.doubleValue, v.isFinite else { return nil }
                    return (v / unit.scale * 100).rounded() / 100
                },
                set: { displayVal in
                    mutate(at: i) { entry in
                        if let displayVal, displayVal.isFinite {
                            entry[fieldKey] = displayVal * unit.scale
                        } else {
                            entry.removeValue(forKey: fieldKey)
                        }
                    }
                }
            )
        }
        return AnyView(FormRow(L("上下限"), width: labelWidth, spacing: 5) {
            OptionalDoubleTextField(placeholder: defLo, value: boundBinding("graphMin"), width: 54)
            settingsText("–", font: .system(size: 11), style: .secondary)
            OptionalDoubleTextField(placeholder: defHi, value: boundBinding("graphMax"), width: 54)
            if !unit.label.isEmpty {
                settingsText(unit.label, font: .system(size: 11), style: .secondary)
            }
            if hasCustom {
                ActionButton(title: L("恢复默认"), mini: true) {
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        mutate(at: i) { entry in
                            entry.removeValue(forKey: "graphMin")
                            entry.removeValue(forKey: "graphMax")
                        }
                    }
                }
                .transition(PanelMotion.badge(reduced: reduced))
            }
            Spacer(minLength: 0)
        }
        .animation(PanelMotion.quick(reduced: reduced), value: hasCustom))
    }
}
