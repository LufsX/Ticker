import AppKit
import SwiftUI

extension RunnerSettingsSection {
    // MARK: - State Card (Clean 2-Line Header + 3-Block Drawer)

    @inline(never)
    func stateCard(index i: Int, id rowID: UUID, row: RunnerDraftStore.Entry, total: Int) -> CardBox {
        let name = row["name"] as? String ?? ""
        let isEnabled = (row["enabled"] as? Bool) ?? true
        let expanded = ui.expandedStateID == rowID
        let isHovered = ui.hoveredStateID == rowID && !expanded
        let isPreviewing = !name.isEmpty && draft.previewRunnerState == name
        let effStyle = store.effectiveStyle(for: row)
        let effPath = store.effectiveCustomPath(for: row)
        let effAnim = store.effectiveAnimation(for: row)
        let dimmed = !store.activeState.isEmpty && store.activeState != name && !expanded

        return CardBox(
            radius: 9,
            fill: expanded
                ? Color(nsColor: .controlBackgroundColor).opacity(0.95)
                : Color(nsColor: .controlBackgroundColor).opacity(isHovered ? 0.76 : 0.58),
            stroke: ui.dropTargetID == rowID
                ? Color.accentColor
                : (expanded ? Color.accentColor.opacity(0.42) : Color.primary.opacity(isHovered ? 0.15 : 0.085)),
            lineWidth: ui.dropTargetID == rowID ? 1.5 : 0.75
        ) {
            AnyView(VStack(alignment: .leading, spacing: 0) {
                AnyView(HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .help(L("拖拽调整优先级"))

                    iconBadge(style: effStyle, path: effPath, animation: effAnim,
                              template: row["template"] as? Bool,
                              playing: (ui.previewAllAnimations && ui.tab == .states) || expanded || isPreviewing,
                              batchPreview: !expanded && !isPreviewing)

                    AnyView(Button {
                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                            ui.defaultExpanded = false
                            ui.expandedStateID = expanded ? nil : rowID
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text("#\(i + 1)")
                                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(name.isEmpty ? L("未命名状态") : name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(isEnabled ? .primary : .secondary)
                                    .lineLimit(1)
                                if store.activeState == name && !name.isEmpty {
                                    StatusPill(text: L("已固定"), color: .accentColor)
                                }
                            }
                            Text(stateSubtitle(for: row))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain))

                    AnyView(HStack(spacing: 5) {
                        Button {
                            withAnimation(PanelMotion.quick(reduced: reduced)) {
                                draft.previewRunnerState = isPreviewing ? nil : name
                            }
                        } label: {
                            Image(systemName: isPreviewing ? "eye.fill" : "eye")
                                .font(.system(size: 11))
                                .foregroundStyle(isPreviewing ? Color.purple : Color.secondary)
                                .frame(width: 22, height: 22)
                                .background(isPreviewing ? Color.purple.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 5.5))
                        }
                        .buttonStyle(.plain)
                        .help(L("在菜单栏预览中查看该状态"))

                        Toggle("", isOn: Binding(
                            get: { isEnabled },
                            set: { on in store.mutateState(at: i) { $0["enabled"] = on } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)

                        Button {
                            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                ui.defaultExpanded = false
                                ui.expandedStateID = expanded ? nil : rowID
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(expanded ? Color.accentColor : Color.secondary)
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                                .frame(width: 18, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    })
                })
                .padding(.horizontal, 9)
                .padding(.vertical, 7.5)
                .onHover { over in
                    guard scrollTracker?.isScrolling != true else {
                        if ui.hoveredStateID == rowID { ui.hoveredStateID = nil }
                        return
                    }
                    ui.hoveredStateID = over ? rowID : (ui.hoveredStateID == rowID ? nil : ui.hoveredStateID)
                }

                expandableCardDrawer(isExpanded: expanded) {
                    stateDrawer(index: i, row: row, total: total)
                }
            })
            .opacity(dimmed ? 0.65 : 1)
            .animation(PanelMotion.micro(reduced: reduced), value: isHovered)
            .animation(PanelMotion.micro(reduced: reduced), value: isPreviewing)
        }
    }

    private func stateSubtitle(for row: RunnerDraftStore.Entry) -> String {
        let cond = conditionSummary(for: row)
        let icon = iconSummary(
            style: store.effectiveStyle(for: row),
            path: store.effectiveCustomPath(for: row),
            animation: store.effectiveAnimation(for: row)
        )
        var parts = ["\(cond) → \(icon)"]
        if let sm = row["speedMetric"] as? String, !sm.isEmpty {
            parts.append("⚡ \(MetricFormat.label(sm).caption)")
        } else if let lo = (row["minSpeed"] as? NSNumber)?.doubleValue,
                  let hi = (row["maxSpeed"] as? NSNumber)?.doubleValue,
                  abs(lo - hi) < 0.01 {
            parts.append("\(cleanFps(lo)) fps")
        }
        return parts.joined(separator: " · ")
    }

    @inline(never)
    private func stateDrawer(index i: Int, row: RunnerDraftStore.Entry, total: Int) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 10) {
            editorGroup(title: L("1. 什么时候切换"), icon: "bolt.circle") {
                stateConditionBlock(index: i, row: row)
            }
            editorGroup(title: L("2. 换成什么图标"), icon: "face.smiling") {
                stateIconBlock(index: i, row: row)
            }
            editorGroup(title: L("3. 动画速度"), icon: "speedometer") {
                stateSpeedBlock(index: i, row: row)
            }

            HStack(spacing: 6) {
                ActionButton(title: L("上移"), icon: "chevron.up", mini: true) { moveState(from: i, to: i - 1) }
                    .disabled(i == 0)

                ActionButton(title: L("下移"), icon: "chevron.down", mini: true) { moveState(from: i, to: i + 1) }
                    .disabled(i + 1 == total)

                ActionButton(title: L("复制状态"), icon: "doc.on.doc", mini: true) { duplicateState(at: i) }

                Spacer(minLength: 4)

                ActionButton(title: L("删除"), icon: "trash", mini: true, destructive: true) { removeState(at: i) }
            }
        })
    }

    @inline(never)
    private func stateConditionBlock(index i: Int, row: RunnerDraftStore.Entry) -> AnyView {
        let trigger = RunnerDraftStore.trigger(of: row)
        let metric = row["metric"] as? String ?? "cpu.usage"

        return AnyView(VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(L("状态名")).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                TextField(L("任意状态名称，如 高负载 / 摸鱼"), text: Binding(
                    get: { row["name"] as? String ?? "" },
                    set: { store.renameState(at: i, to: $0) }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))
            }

            HStack(spacing: 6) {
                Text(L("触发")).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                ChoiceChipStrip(
                    choices: [("metric", L("指标")), ("idle", L("空闲")), ("alert", L("告警")), ("manual", L("手动"))],
                    selection: Binding(
                        get: { trigger },
                        set: { picked in
                            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                store.mutateState(at: i) { entry in
                                    entry["trigger"] = picked
                                    if picked == "metric" {
                                        if entry["metric"] == nil { entry["metric"] = "cpu.usage" }
                                        if entry["op"] == nil { entry["op"] = ">=" }
                                        if entry["value"] == nil { entry["value"] = 60.0 }
                                    }
                                }
                            }
                        }
                    ),
                    compact: true,
                    animate: true
                )
                Spacer(minLength: 0)
            }

            if trigger == "metric" {
                AnyView(VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 5) {
                        CategorizedMetricPicker(label: L("指标"), selection: Binding(
                            get: { metric },
                            set: { next in
                                withAnimation(PanelMotion.quick(reduced: reduced)) {
                                    store.mutateState(at: i) { entry in
                                        entry["metric"] = next
                                        if next == "mem.pressure" {
                                            entry["op"] = "=="
                                            entry["value"] = "critical"
                                        } else if next == "battery.state" {
                                            entry["op"] = "=="
                                            entry["value"] = "charging"
                                        } else if metric != next {
                                            let spec = ThresholdUnit.defaultRange(for: next)
                                            entry["op"] = spec.direction == .below ? "<=" : ">="
                                            entry["value"] = spec.low
                                        }
                                    }
                                }
                            }
                        ), includeCores: true)
                        .labelsHidden()
                        .frame(maxWidth: 165)

                        Picker(L("条件"), selection: Binding(
                            get: { row["op"] as? String ?? ">=" },
                            set: { op in store.mutateState(at: i) { $0["op"] = op } }
                        )) {
                            ForEach([">", ">=", "==", "!=", "<=", "<"], id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 62)

                        if metric == "mem.pressure" {
                            ChoiceChipStrip(
                                choices: [("normal", L("正常")), ("warning", L("警告")), ("critical", L("严重"))],
                                selection: Binding(
                                    get: { (row["value"] as? String)?.lowercased() ?? "critical" },
                                    set: { v in store.mutateState(at: i) { $0["value"] = v } }
                                ),
                                compact: true,
                                animate: true
                            )
                        } else if metric == "battery.state" {
                            ChoiceChipStrip(
                                choices: [("battery", L("电池")), ("charging", L("充电")), ("ac", L("电源"))],
                                selection: Binding(
                                    get: { (row["value"] as? String)?.lowercased() ?? "charging" },
                                    set: { v in store.mutateState(at: i) { $0["value"] = v } }
                                ),
                                compact: true,
                                animate: true
                            )
                        } else {
                            let unit = ThresholdUnit.forMetric(metric)
                            DoubleTextField(
                                placeholder: L("值"),
                                value: Binding(
                                    get: { ((row["value"] as? NSNumber)?.doubleValue ?? 60) / unit.scale },
                                    set: { next in store.mutateState(at: i) { $0["value"] = next * unit.scale } }
                                ),
                                width: 62
                            )
                            if !unit.label.isEmpty {
                                Text(unit.label).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 5) {
                        Text(L("持续")).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                        let dur = Binding<Double>(
                            get: { (row["for"] as? NSNumber)?.doubleValue ?? 0 },
                            set: { v in store.mutateState(at: i) { if v > 0 { $0["for"] = v } else { $0.removeValue(forKey: "for") } } }
                        )
                        DoubleTextField(placeholder: "0", value: dur, width: 48)
                        Stepper("", value: dur, in: 0...3600, step: 5).labelsHidden()
                        Text(L("秒（0 表示立即切换）")).font(.caption2).foregroundStyle(.tertiary)
                        Spacer(minLength: 0)
                    }
                })
                .transition(.opacity)
            } else {
                Text(trigger == "idle" ? L("60 秒无键鼠操作时自动进入此状态")
                     : trigger == "alert" ? L("任意告警规则触发期间自动进入此状态")
                     : L("在状态栏右键「图标状态」或命令行切换启用"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        })
    }

    @inline(never)
    private func stateIconBlock(index i: Int, row: RunnerDraftStore.Entry) -> AnyView {
        let explicitStyle = row["style"] as? String ?? ""
        let explicitPath = row["customPath"] as? String ?? ""
        let sourceMode: String = {
            if explicitStyle.isEmpty && explicitPath.isEmpty { return "inherit" }
            if explicitStyle == RunnerStyle.custom.rawValue || !explicitPath.isEmpty { return "asset" }
            return "builtin"
        }()
        let effPath = store.effectiveCustomPath(for: row)
        let effStyle = store.effectiveStyle(for: row)
        let effPack = effStyle == RunnerStyle.custom.rawValue ? MenuBarRunner.loadPetManifest(path: effPath) : nil
        let rawColor = row["color"] as? String
        let colorMode = rawColor == nil ? "inherit" : (rawColor?.lowercased() == "system" ? "system" : "custom")

        return AnyView(VStack(alignment: .leading, spacing: 8) {
            ChoiceChipStrip(
                choices: [("inherit", L("同主图标")), ("builtin", L("内置图标")), ("asset", L("其他素材/宠物包"))],
                selection: Binding(
                    get: { sourceMode },
                    set: { picked in
                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                            store.mutateState(at: i) { entry in
                                switch picked {
                                case "inherit":
                                    entry.removeValue(forKey: "style")
                                    entry.removeValue(forKey: "customPath")
                                case "builtin":
                                    let cur = entry["style"] as? String
                                    entry["style"] = (cur != nil && cur != RunnerStyle.custom.rawValue) ? cur! : RunnerStyle.cat.rawValue
                                    entry.removeValue(forKey: "customPath")
                                    entry.removeValue(forKey: "animation")
                                default:
                                    entry["style"] = RunnerStyle.custom.rawValue
                                    if (entry["customPath"] as? String)?.isEmpty != false {
                                        if let p = store.customPath ?? ui.library.first?.storedPath {
                                            entry["customPath"] = p
                                        }
                                    }
                                }
                            }
                        }
                    }
                ),
                compact: true,
                animate: true
            )

            if sourceMode == "builtin" {
                builtinStyleTiles(selected: effStyle) { picked in
                    store.mutateState(at: i) { entry in
                        entry["style"] = picked
                        entry.removeValue(forKey: "customPath")
                        entry.removeValue(forKey: "animation")
                    }
                }
                .transition(.opacity)
            } else if sourceMode == "asset" {
                visualAssetPicker(
                    selectedPath: explicitPath.isEmpty ? store.customPath : explicitPath,
                    onSelect: { item in
                        store.mutateState(at: i) { entry in
                            entry["style"] = RunnerStyle.custom.rawValue
                            entry["customPath"] = item.storedPath
                            entry.removeValue(forKey: "animation")
                            entry["template"] = item.isMonochrome
                        }
                    },
                    onImport: { openImportPanel(forStateIndex: i) }
                )
                .transition(.opacity)
            }

            if let pack = effPack {
                petActionSelector(
                    pack: pack,
                    selected: row["animation"] as? String ?? "",
                    onSelect: { anim in
                        store.mutateState(at: i) { entry in
                            if anim.isEmpty { entry.removeValue(forKey: "animation") }
                            else { entry["animation"] = anim }
                        }
                    }
                )
                .transition(.opacity)
            }

            AnyView(HStack(spacing: 6) {
                if effStyle == RunnerStyle.custom.rawValue {
                    let tmpl = (row["template"] as? Bool).map { $0 ? "true" : "false" } ?? "auto"
                    ChoiceChipStrip(
                        choices: [("auto", L("自动着色")), ("true", L("单色")), ("false", L("原色"))],
                        selection: Binding(
                            get: { tmpl },
                            set: { picked in
                                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                    store.mutateState(at: i) { entry in
                                        switch picked {
                                        case "true": entry["template"] = true
                                        case "false": entry["template"] = false
                                        default: entry.removeValue(forKey: "template")
                                        }
                                    }
                                }
                            }
                        ),
                        compact: true,
                        animate: true
                    )
                    .transition(.opacity)
                }
                if effStyle != RunnerStyle.custom.rawValue || (row["template"] as? Bool) != false {
                    ChoiceChipStrip(
                        choices: [("inherit", L("默认色")), ("system", L("系统")), ("custom", L("自选"))],
                        selection: Binding(
                            get: { colorMode },
                            set: { picked in
                                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                    store.mutateState(at: i) { entry in
                                        switch picked {
                                        case "inherit": entry.removeValue(forKey: "color")
                                        case "system": entry["color"] = "system"
                                        default: if colorMode != "custom" { entry["color"] = "#FF9F0A" }
                                        }
                                    }
                                }
                            }
                        ),
                        compact: true,
                        animate: true
                    )
                    .transition(.opacity)
                }
                Spacer(minLength: 0)
            })

            if colorMode == "custom" {
                ThresholdColorField(hex: rawColor ?? "", fallbackHex: "#FF9F0A") { picked in
                    store.mutateState(at: i) { $0["color"] = picked }
                }
                .transition(.opacity)
            }
        })
    }

    @inline(never)
    private func stateSpeedBlock(index i: Int, row: RunnerDraftStore.Entry) -> AnyView {
        let explicitMetric = row["speedMetric"] as? String
        let hasMetric = explicitMetric?.isEmpty == false
        let loSpeed = (row["minSpeed"] as? NSNumber)?.doubleValue
        let hiSpeed = (row["maxSpeed"] as? NSNumber)?.doubleValue
        let isFixed = !hasMetric && loSpeed != nil && hiSpeed != nil && abs(loSpeed! - hiSpeed!) < 0.01
        let speedMode: String = hasMetric ? "metric" : (isFixed ? "fixed" : (loSpeed != nil || hiSpeed != nil || row["pauseBelowMin"] != nil ? "metric" : "inherit"))

        return AnyView(VStack(alignment: .leading, spacing: 7) {
            ChoiceChipStrip(
                choices: [("inherit", L("跟随主速度")), ("metric", L("随指标变速")), ("fixed", L("固定速度"))],
                selection: Binding(
                    get: { speedMode },
                    set: { picked in
                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                            store.mutateState(at: i) { entry in
                                switch picked {
                                case "inherit":
                                    for k in ["speedMetric", "minValue", "maxValue", "minSpeed", "maxSpeed", "pauseBelowMin"] {
                                        entry.removeValue(forKey: k)
                                    }
                                case "fixed":
                                    entry.removeValue(forKey: "speedMetric")
                                    entry.removeValue(forKey: "minValue")
                                    entry.removeValue(forKey: "maxValue")
                                    let fps = (entry["minSpeed"] as? NSNumber)?.doubleValue ?? 2.0
                                    entry["minSpeed"] = fps
                                    entry["maxSpeed"] = fps
                                    entry["pauseBelowMin"] = false
                                default:
                                    if (entry["speedMetric"] as? String)?.isEmpty != false {
                                        let fallback = (entry["metric"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? store.metric
                                        entry["speedMetric"] = fallback
                                    }
                                    if let lo = (entry["minSpeed"] as? NSNumber)?.doubleValue,
                                       let hi = (entry["maxSpeed"] as? NSNumber)?.doubleValue, abs(lo - hi) < 0.01 {
                                        entry.removeValue(forKey: "minSpeed")
                                        entry.removeValue(forKey: "maxSpeed")
                                    }
                                }
                            }
                        }
                    }
                ),
                compact: true,
                animate: true
            )

            if speedMode == "fixed" {
                let fpsBinding = Binding<Double>(
                    get: { min(15, max(0.5, loSpeed ?? 2.0)) },
                    set: { v in
                        let r = (v * 2).rounded() / 2
                        store.mutateState(at: i) { entry in
                            entry["minSpeed"] = r
                            entry["maxSpeed"] = r
                            entry["pauseBelowMin"] = false
                        }
                    }
                )
                fixedFpsSliderRow(binding: fpsBinding)
                    .transition(.opacity)
            } else if speedMode == "metric" {
                let effMetric = hasMetric ? explicitMetric! : store.metric
                let scale = MenuBarRunner.metricScale(for: effMetric)

                AnyView(VStack(alignment: .leading, spacing: 7) {
                    metricSpeedFields(
                        selection: Binding(
                            get: { effMetric },
                            set: { next in
                                store.mutateState(at: i) { entry in
                                    entry["speedMetric"] = next
                                    entry.removeValue(forKey: "minValue")
                                    entry.removeValue(forKey: "maxValue")
                                }
                            }
                        ),
                        scale: scale
                    ) { key, uiScale in
                        dictNumBinding(index: i, key: key, uiScale: uiScale)
                    }
                    HStack(spacing: 6) {
                        Text(L("低于起步")).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                        let pauseTag = (row["pauseBelowMin"] as? Bool).map { $0 ? "true" : "false" } ?? "inherit"
                        ChoiceChipStrip(
                            choices: [("inherit", L("默认")), ("true", L("暂停")), ("false", L("继续播放"))],
                            selection: Binding(
                                get: { pauseTag },
                                set: { picked in
                                    store.mutateState(at: i) { entry in
                                        switch picked {
                                        case "true": entry["pauseBelowMin"] = true
                                        case "false": entry["pauseBelowMin"] = false
                                        default: entry.removeValue(forKey: "pauseBelowMin")
                                        }
                                    }
                                }
                            ),
                            compact: true,
                            animate: true
                        )
                        Spacer(minLength: 0)
                    }
                })
                .transition(.opacity)
            }
        })
    }

}
