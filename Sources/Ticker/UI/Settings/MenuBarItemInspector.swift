import SwiftUI

extension MenuBarItemsEditor {
    @inline(never)
    func itemInspector(_ i: Int, row: Entry) -> AnyView {
        let key = row["metric"] as? String ?? ""
        let labelWidth: CGFloat = L10n.resolved == .en ? 72 : 68
        return AnyView(VStack(alignment: .leading, spacing: 9) {
            inspectorMetricAndFormat(i, key: key, row: row, labelWidth: labelWidth)
            inspectorLayoutSection(i, key: key, row: row, labelWidth: labelWidth)
            inspectorFontSection(i, row: row, labelWidth: labelWidth)
            inspectorGraphSection(i, row: row, labelWidth: labelWidth)
        })
    }

    @inline(never)
    private func inspectorMetricAndFormat(_ i: Int, key: String, row: Entry, labelWidth: CGFloat) -> AnyView {
        let units = MetricFormat.unitChoices(for: key)
        let currentTemplate = Config.Menu.Item(metric: key, template: row["template"] as? String).displayTemplate

        return AnyView(VStack(alignment: .leading, spacing: 9) {
            FormRow(L("监控指标"), width: labelWidth) {
                CategorizedMetricPicker(label: L("监控指标"), selection: metricBinding(at: i))
                    .labelsHidden()
                Spacer()
                if let native = units.first {
                    Picker(L("单位"), selection: Binding(
                        get: { row["unit"] as? String ?? native },
                        set: { selected in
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
                    )) {
                        ForEach(units, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 96)
                }
            }

            AnyView(VStack(alignment: .leading, spacing: 5) {
                FormRow(L("显示格式"), width: labelWidth, spacing: 6) {
                    TextField(L("例如 {v}{u}"), text: Binding(
                        get: { currentTemplate },
                        set: { newText in mutate(at: i) { $0["template"] = newText } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5).monospaced())
                    if row["template"] != nil {
                        ActionButton(title: L("恢复默认")) {
                            mutate(at: i) { $0.removeValue(forKey: "template") }
                        }
                    }
                }
                HStack(spacing: 4) {
                    Text(L("插入占位符"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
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
        })
    }

    @inline(never)
    private func inspectorLayoutSection(_ i: Int, key: String, row: Entry, labelWidth: CGFloat) -> AnyView {
        let labelMeta = MetricFormat.label(key)
        let customLayout = (row["layout"] as? String)?.lowercased()
        let itemIsStacked = customLayout == "stacked" ? true : (customLayout == "single" ? false : isStacked)

        return AnyView(VStack(alignment: .leading, spacing: 0) {
            FormRow(L("布局样式"), width: labelWidth) {
                ChoiceChipStrip(
                    choices: [("", L("跟随全局")), ("single", L("单行")), ("stacked", L("双行"))],
                    selection: Binding(
                        get: { (customLayout == "single" || customLayout == "stacked") ? (customLayout ?? "") : "" },
                        set: { picked in mutate(at: i) { $0["layout"] = picked.isEmpty ? nil : picked } }
                    ),
                    compact: true,
                    animate: true
                )
                Spacer(minLength: 0)
            }

            StagedDisclosure(isExpanded: itemIsStacked) {
                let pairLead = networkPairLeadIndex(for: i, in: rows)
                let currentlyPaired = pairLead.map { isNetworkPaired(at: $0, in: rows) } ?? false
                VStack(alignment: .leading, spacing: 9) {
                    if let pairLead {
                        FormRow(L("网速排布"), width: labelWidth) {
                            ChoiceChipStrip(
                                choices: [("paired", L("合并两行")), ("split", L("拆成两列"))],
                                selection: Binding(
                                    get: { currentlyPaired ? "paired" : "split" },
                                    set: { picked in setNetworkPair(picked == "paired", at: pairLead) }
                                ),
                                compact: true,
                                animate: true
                            )
                            Spacer(minLength: 0)
                        }
                    }
                    FormRow(L("底部标签"), width: labelWidth) {
                        if row["label"] != nil {
                            TextField(L("留空隐藏"), text: Binding(
                                get: { row["label"] as? String ?? "" },
                                set: { text in mutate(at: i) { $0["label"] = text } }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5))
                        } else {
                            Text(currentlyPaired ? L("默认：合并网速") : L("默认：%@", labelMeta.caption))
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            Spacer(minLength: 4)
                        }
                        Toggle("", isOn: Binding(
                            get: { row["label"] != nil },
                            set: { enabled in
                                withAnimation(PanelMotion.quick(reduced: reduced)) {
                                    mutate(at: i) { $0["label"] = enabled ? labelMeta.caption : nil }
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .accessibilityLabel(L("自定义底部标签"))
                    }
                }
                .padding(.top, 9)
            }
        })
    }

    @inline(never)
    private func inspectorFontSection(_ i: Int, row: Entry, labelWidth: CGFloat) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 9) {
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
                let explicitWeight = (row["fontWeight"] as? String)?.lowercased() ?? ""
                let displayWeight = explicitWeight.isEmpty && (row["fontName"] as? String) == "System-Bold" ? MenuBarFontWeight.bold.rawValue : explicitWeight
                Picker(L("字重"), selection: Binding(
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
                .frame(width: 100)

                let fontSize = row["fontSize"] as? Double ?? 0.0
                Picker(L("字号"), selection: Binding(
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
                .help(L("双行布局中，带底部标签最高 12 pt，合并网速最高 10 pt"))
                Spacer(minLength: 0)
            }
        })
    }

    @inline(never)
    private func inspectorGraphSection(_ i: Int, row: Entry, labelWidth: CGFloat) -> AnyView {
        let graph = Self.resolvedGraph(for: row)
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            FormRow(L("微图表"), width: labelWidth) {
                ChoiceChipStrip(
                    choices: MenuBarGraph.allCases.map { ($0.rawValue, $0.title) },
                    selection: Binding(
                        get: { graph.rawValue },
                        set: { raw in
                            let option = MenuBarGraph(rawValue: raw) ?? .none
                            mutate(at: i) { entry in
                                entry["graph"] = option == .none ? nil : option.rawValue
                                entry["sparkline"] = option == .sparkline
                            }
                        }
                    ),
                    compact: true,
                    animate: true
                )
                Spacer(minLength: 0)
            }

            StagedDisclosure(isExpanded: graph != .none) {
                VStack(alignment: .leading, spacing: 7) {
                    FormRow(L("图表着色"), width: labelWidth) {
                        let isGradient = (row["gradient"] as? Bool) == true
                        ChoiceChipStrip(
                            choices: [("mono", L("单色")), ("gradient", L("渐变"))],
                            selection: Binding(
                                get: { isGradient ? "gradient" : "mono" },
                                set: { picked in
                                    mutate(at: i) { entry in
                                        if picked == "gradient" { entry["gradient"] = true }
                                        else { entry.removeValue(forKey: "gradient") }
                                    }
                                }
                            ),
                            compact: true,
                            animate: true
                        )
                        Spacer(minLength: 0)
                    }

                    if graph == .sparkline {
                        FormRow(L("曲线宽度"), width: labelWidth) {
                            let widthVal = row["sparkWidth"] as? Double ?? 24.0
                            SmoothSlider(value: Binding(
                                get: { min(64, max(8, widthVal)) },
                                set: { v in mutate(at: i) { $0["sparkWidth"] = v.rounded() } }
                            ), range: 8...64, step: 2)
                            Text("\(Int(widthVal.rounded())) pt")
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 36, alignment: .trailing)
                        }
                    }
                }
                .padding(.top, 7)
            }
        })
    }
}
