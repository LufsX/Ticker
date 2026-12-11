import AppKit
import SwiftUI

extension RunnerSettingsSection {
    // MARK: - State Card (Clean 2-Line Header + 3-Block Drawer)

    @inline(never)
    func stateCard(index i: Int, id rowID: UUID, row: RunnerDraftStore.Entry, total: Int) -> CardBox {
        let name = row["name"] as? String ?? ""
        let isEnabled = (row["enabled"] as? Bool) ?? true
        let expanded = ui.expandedStateID == rowID
        let isPreviewing = !name.isEmpty && draft.previewRunnerState == name
        let dimmed = !store.activeState.isEmpty && store.activeState != name && !expanded

        return makeExpandableSettingsCard(
            expanded: expanded,
            hovered: ui.hoveredStateID == rowID && !expanded,
            dropTargeted: ui.dropTargetID == rowID,
            reduced: reduced,
            header: stateCardHeader(
                index: i, id: rowID, row: row, name: name,
                isEnabled: isEnabled, expanded: expanded, isPreviewing: isPreviewing, dimmed: dimmed
            ),
            drawer: { stateDrawer(index: i, row: row, total: total) }
        )
    }

    @inline(never)
    private func stateCardHeader(
        index i: Int,
        id rowID: UUID,
        row: RunnerDraftStore.Entry,
        name: String,
        isEnabled: Bool,
        expanded: Bool,
        isPreviewing: Bool,
        dimmed: Bool
    ) -> AnyView {
        @Bindable var ui = ui
        let effStyle = store.effectiveStyle(for: row)
        let effPath = store.effectiveCustomPath(for: row)
        let effAnim = store.effectiveAnimation(for: row)

        return AnyView(AnyView(erasedHStack(spacing: 8) {
            SettingsDragHandle(help: L("拖拽调整优先级"), size: 10)

            iconBadge(style: effStyle, path: effPath, animation: effAnim,
                      template: row["template"] as? Bool,
                      playing: (ui.previewAllAnimations && ui.tab == .states) || expanded || isPreviewing,
                      batchPreview: !expanded && !isPreviewing)

            stateCardTitleButton(index: i, id: rowID, row: row, name: name, isEnabled: isEnabled, expanded: expanded)
            stateCardControls(index: i, id: rowID, name: name, isEnabled: isEnabled, expanded: expanded, isPreviewing: isPreviewing)
        })
        .padding(horizontal: 9, vertical: 7.5)
        .opacity(dimmed ? 0.65 : 1)
        .animation(PanelMotion.micro(reduced: reduced), value: isPreviewing)
        .settingsScrollHover(rowID, hovered: $ui.hoveredStateID))
    }

    @inline(never)
    private func toggleStateExpanded(id rowID: UUID, expanded: Bool) {
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            ui.defaultExpanded = false
            ui.expandedStateID = expanded ? nil : rowID
        }
    }

    @inline(never)
    private func stateCardTitleButton(
        index i: Int,
        id rowID: UUID,
        row: RunnerDraftStore.Entry,
        name: String,
        isEnabled: Bool,
        expanded: Bool
    ) -> AnyView {
        AnyView(Button {
            toggleStateExpanded(id: rowID, expanded: expanded)
        } label: {
            erasedVStack(alignment: .leading, spacing: 2) {
                erasedHStack(spacing: 5) {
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
                settingsText(stateSubtitle(for: row), font: .system(size: 10.5), style: .secondary, lineLimit: 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain))
    }

    @inline(never)
    private func stateCardControls(
        index i: Int,
        id rowID: UUID,
        name: String,
        isEnabled: Bool,
        expanded: Bool,
        isPreviewing: Bool
    ) -> AnyView {
        AnyView(erasedHStack(spacing: 5) {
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

            SettingsSwitch(isOn: Binding(
                get: { isEnabled },
                set: { on in store.mutateState(at: i) { $0["enabled"] = on } }
            ))

            Button {
                toggleStateExpanded(id: rowID, expanded: expanded)
            } label: {
                SettingsChevron(expanded: expanded, size: 10, width: 18, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        })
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
            parts.append("\(cleanNumberString(lo, decimals: 1)) fps")
        }
        return parts.joined(separator: " · ")
    }

    @inline(never)
    private func stateDrawer(index i: Int, row: RunnerDraftStore.Entry, total: Int) -> AnyView {
        AnyView(erasedVStack(alignment: .leading, spacing: 10) {
            makeEditorGroup(title: L("1. 什么时候切换"), icon: "bolt.circle", body: stateConditionBlock(index: i, row: row))
            makeEditorGroup(title: L("2. 换成什么图标"), icon: "face.smiling", body: stateIconBlock(index: i, row: row))
            makeEditorGroup(title: L("3. 动画速度"), icon: "speedometer", body: stateSpeedBlock(index: i, row: row))
            stateActionBar(index: i, total: total)
        })
    }

    @inline(never)
    private func stateActionBar(index i: Int, total: Int) -> AnyView {
        AnyView(erasedHStack(spacing: 6) {
            ActionButton(title: L("上移"), icon: "chevron.up", mini: true) { moveState(from: i, to: i - 1) }
                .disabled(i == 0)
            ActionButton(title: L("下移"), icon: "chevron.down", mini: true) { moveState(from: i, to: i + 1) }
                .disabled(i + 1 == total)
            ActionButton(title: L("复制状态"), icon: "doc.on.doc", mini: true) { duplicateState(at: i) }
            Spacer(minLength: 4)
            ActionButton(title: L("删除"), icon: "trash", mini: true, destructive: true) { removeState(at: i) }
        })
    }

    @inline(never)
    private func setStateTrigger(at i: Int, to picked: String) {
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

    @inline(__always)
    private func stateFieldRow<Content: View>(_ title: String, spacing: CGFloat = 6, @ViewBuilder content: () -> Content) -> AnyView {
        makeStateFieldRow(title, spacing: spacing, content: AnyView(content()))
    }

    @inline(never)
    private func makeStateFieldRow(_ title: String, spacing: CGFloat, content: AnyView) -> AnyView {
        AnyView(erasedHStack(spacing: spacing) {
            SettingsFieldLabel(title: title, width: 48)
            content
        })
    }

    private func optionalBoolChoiceBinding(
        at i: Int,
        row: RunnerDraftStore.Entry,
        key: String,
        nilTag: String,
        animate: Bool = false
    ) -> Binding<String> {
        Binding(
            get: { (row[key] as? Bool).map { $0 ? "true" : "false" } ?? nilTag },
            set: { picked in
                let apply = {
                    store.mutateState(at: i) { entry in
                        entry[key] = picked == "true" ? true : (picked == "false" ? false : nil)
                    }
                }
                if animate { withAnimation(PanelMotion.snappy(reduced: reduced), apply) } else { apply() }
            }
        )
    }

    @inline(never)
    private func setStateMetric(at i: Int, from metric: String, to next: String) {
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            store.mutateState(at: i) { entry in
                entry["metric"] = next
                if DiscreteMetricSpec.spec(for: next) != nil || metric != next {
                    let cond = DiscreteMetricSpec.defaultCondition(for: next, forRunner: true)
                    entry["op"] = cond.op
                    entry["value"] = cond.value
                }
            }
        }
    }

    @inline(never)
    private func stateConditionBlock(index i: Int, row: RunnerDraftStore.Entry) -> AnyView {
        let trigger = RunnerDraftStore.trigger(of: row)
        let metric = row["metric"] as? String ?? "cpu.usage"

        return AnyView(erasedVStack(alignment: .leading, spacing: 7) {
            stateFieldRow(L("状态名")) {
                TextField(L("任意状态名称，如 高负载 / 摸鱼"), text: Binding(
                    get: { row["name"] as? String ?? "" },
                    set: { store.renameState(at: i, to: $0) }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))
            }

            stateFieldRow(L("触发")) {
                ChoiceChipStrip(
                    choices: [("metric", L("指标")), ("idle", L("空闲")), ("alert", L("告警")), ("manual", L("手动"))],
                    selection: Binding(get: { trigger }, set: { setStateTrigger(at: i, to: $0) }),
                    compact: true,
                    animate: true
                )
                Spacer(minLength: 0)
            }

            if trigger == "metric" {
                metricConditionBlock(index: i, metric: metric, row: row)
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
    private func discreteStateChips(index i: Int, row: RunnerDraftStore.Entry, spec: DiscreteMetricSpec) -> ChoiceChipStrip {
        ChoiceChipStrip(
            choices: spec.shortChoices,
            selection: Binding(
                get: { (row["value"] as? String)?.lowercased() ?? spec.runnerDefault },
                set: { v in store.mutateState(at: i) { $0["value"] = v } }
            ),
            compact: true,
            animate: true
        )
    }

    @inline(never)
    private func metricConditionBlock(index i: Int, metric: String, row: RunnerDraftStore.Entry) -> AnyView {
        let discreteSpec = DiscreteMetricSpec.spec(for: metric)
        return AnyView(erasedVStack(alignment: .leading, spacing: 7) {
            metricConditionPrimaryRow(index: i, metric: metric, row: row, discreteSpec: discreteSpec)

            if let discreteSpec, !discreteSpec.segmented {
                stateFieldRow(L("状态"), spacing: 5) {
                    discreteStateChips(index: i, row: row, spec: discreteSpec)
                    Spacer(minLength: 0)
                }
            }

            stateFieldRow(L("持续"), spacing: 5) {
                SettingsDurationControls(
                    value: Binding(
                        get: { (row["for"] as? NSNumber)?.doubleValue ?? 0 },
                        set: { v in store.mutateState(at: i) { if v > 0 { $0["for"] = v } else { $0.removeValue(forKey: "for") } } }
                    ),
                    fieldWidth: 48,
                    hint: L("秒（0 表示立即切换）"),
                    hintFont: .caption2,
                    spacing: 5
                )
                Spacer(minLength: 0)
            }
        })
    }

    @inline(never)
    private func metricConditionPrimaryRow(index i: Int, metric: String, row: RunnerDraftStore.Entry, discreteSpec: DiscreteMetricSpec?) -> AnyView {
        AnyView(erasedHStack(spacing: 5) {
            CategorizedMetricPicker(label: L("指标"), selection: Binding(
                get: { metric },
                set: { setStateMetric(at: i, from: metric, to: $0) }
            ), includeCores: true)
            .labelsHidden()
            .frame(maxWidth: 165)

            MetricOperatorPicker(selection: Binding(
                get: { row["op"] as? String ?? ">=" },
                set: { op in store.mutateState(at: i) { $0["op"] = op } }
            ))

            if let discreteSpec {
                if discreteSpec.segmented {
                    discreteStateChips(index: i, row: row, spec: discreteSpec)
                }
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
                    settingsText(unit.label, font: .caption, style: .secondary)
                }
            }
            Spacer(minLength: 0)
        })
    }

    @inline(never)
    private func setStateSourceMode(at i: Int, to picked: String) {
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

    @inline(never)
    private func setStateColorMode(at i: Int, currentMode: String, to picked: String) {
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            RunnerColorMode.apply(picked: picked, currentMode: currentMode, defaultTag: "inherit", fallbackHex: "#FF9F0A") { next in
                store.mutateState(at: i) { $0["color"] = next }
            }
        }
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
        let colorMode = RunnerColorMode.mode(for: rawColor, defaultTag: "inherit")

        return AnyView(erasedVStack(alignment: .leading, spacing: 8) {
            ChoiceChipStrip(
                choices: [("inherit", L("同主图标")), ("builtin", L("内置图标")), ("asset", L("其他素材/宠物包"))],
                selection: Binding(get: { sourceMode }, set: { setStateSourceMode(at: i, to: $0) }),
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

            stateTintAndColorRow(index: i, row: row, effStyle: effStyle, colorMode: colorMode)

            if colorMode == "custom" {
                ThresholdColorField(hex: rawColor ?? "", fallbackHex: "#FF9F0A") { picked in
                    store.mutateState(at: i) { $0["color"] = picked }
                }
                .transition(.opacity)
            }
        })
    }

    @inline(never)
    private func stateTintAndColorRow(index i: Int, row: RunnerDraftStore.Entry, effStyle: String, colorMode: String) -> AnyView {
        AnyView(erasedHStack(spacing: 6) {
            if effStyle == RunnerStyle.custom.rawValue {
                ChoiceChipStrip(
                    choices: [("auto", L("自动着色")), ("true", L("单色")), ("false", L("原色"))],
                    selection: optionalBoolChoiceBinding(at: i, row: row, key: "template", nilTag: "auto", animate: true),
                    compact: true,
                    animate: true
                )
                .transition(.opacity)
            }
            if effStyle != RunnerStyle.custom.rawValue || (row["template"] as? Bool) != false {
                ChoiceChipStrip(
                    choices: [("inherit", L("默认色")), ("system", L("系统")), ("custom", L("自选"))],
                    selection: Binding(get: { colorMode }, set: { setStateColorMode(at: i, currentMode: colorMode, to: $0) }),
                    compact: true,
                    animate: true
                )
                .transition(.opacity)
            }
            Spacer(minLength: 0)
        })
    }

    @inline(never)
    private func setStateSpeedMode(at i: Int, to picked: String) {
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

    @inline(never)
    private func stateSpeedBlock(index i: Int, row: RunnerDraftStore.Entry) -> AnyView {
        let explicitMetric = row["speedMetric"] as? String
        let hasMetric = explicitMetric?.isEmpty == false
        let loSpeed = (row["minSpeed"] as? NSNumber)?.doubleValue
        let hiSpeed = (row["maxSpeed"] as? NSNumber)?.doubleValue
        let isFixed = !hasMetric && loSpeed != nil && hiSpeed != nil && abs(loSpeed! - hiSpeed!) < 0.01
        let speedMode: String = hasMetric ? "metric" : (isFixed ? "fixed" : (loSpeed != nil || hiSpeed != nil || row["pauseBelowMin"] != nil ? "metric" : "inherit"))

        return AnyView(erasedVStack(alignment: .leading, spacing: 7) {
            ChoiceChipStrip(
                choices: [("inherit", L("跟随主速度")), ("metric", L("随指标变速")), ("fixed", L("固定速度"))],
                selection: Binding(get: { speedMode }, set: { setStateSpeedMode(at: i, to: $0) }),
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
                stateMetricSpeedBlock(index: i, row: row, effMetric: effMetric)
                    .transition(.opacity)
            }
        })
    }

    @inline(never)
    private func stateMetricSpeedBlock(index i: Int, row: RunnerDraftStore.Entry, effMetric: String) -> AnyView {
        let scale = MenuBarRunner.metricScale(for: effMetric)
        return AnyView(erasedVStack(alignment: .leading, spacing: 7) {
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
                scaledNumberBinding(
                    uiScale: uiScale,
                    get: {
                        guard store.states.indices.contains(i),
                              let n = (store.states[i][key] as? NSNumber)?.doubleValue, n.isFinite else { return nil }
                        return n
                    },
                    set: { raw in store.mutateState(at: i) { $0[key] = raw } }
                )
            }
            stateFieldRow(L("低于起步")) {
                ChoiceChipStrip(
                    choices: [("inherit", L("默认")), ("true", L("暂停")), ("false", L("继续播放"))],
                    selection: optionalBoolChoiceBinding(at: i, row: row, key: "pauseBelowMin", nilTag: "inherit"),
                    compact: true,
                    animate: true
                )
                Spacer(minLength: 0)
            }
        })
    }

}
