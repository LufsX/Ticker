import SwiftUI

extension RunnerSettingsSection {
    // MARK: - Tab 1: States & Icons Pipeline

    var statesTab: some View {
        let rows = store.states
        let ids = resolvedRowIDs(for: rows.count)
        let pack = store.basePetPack

        return VStack(alignment: .leading, spacing: 9) {
            pinnedStateBanner

            defaultFallbackCard

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(L("按条件自动切换"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if !rows.isEmpty {
                        StatusPill(text: L("%d 条规则", rows.count), color: .secondary)
                    } else {
                        Text(L("可选"))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 4)
                    if !rows.isEmpty {
                        Text(L("自上而下匹配，未命中则用主图标"))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .padding(.top, 2)

                if rows.isEmpty, let pack {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L("已加载宠物包「%@」", pack.displayName))
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(L("可一键生成高负载、高温、休眠等推荐规则"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        ActionButton(title: L("一键生成"), prominent: true, mini: true) {
                            generateRecommended(for: pack)
                        }
                    }
                    .padding(9)
                    .cardSurface(radius: 8, fill: Color.accentColor.opacity(0.08), stroke: Color.accentColor.opacity(0.28))
                }

                if !rows.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(rows.indices, id: \.self) { idx in
                            let id = ids[idx]
                            stateCard(index: idx, id: id, row: rows[idx], total: rows.count)
                                .id(id)
                                .zIndex(expandedStateID == id || dropTargetID == id ? 2 : 0)
                                .draggable(id.uuidString) {
                                    Label(rows[idx]["name"] as? String ?? "", systemImage: "line.3.horizontal")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                                        .scaleEffect(0.84)
                                }
                                .dropDestination(for: String.self) { payloads, _ in
                                    dropTargetID = nil
                                    guard let payload = payloads.first,
                                          let sourceID = UUID(uuidString: payload),
                                          let src = resolvedRowIDs(for: store.states.count).firstIndex(of: sourceID),
                                          let dst = resolvedRowIDs(for: store.states.count).firstIndex(of: id) else { return false }
                                    moveState(from: src, to: dst)
                                    return true
                                } isTargeted: { targeted in
                                    dropTargetID = targeted ? id : (dropTargetID == id ? nil : dropTargetID)
                                }
                        }
                    }
                }

                if let importError {
                    Text(importError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                quickAddBar
            }
        }
    }

    @ViewBuilder
    private var pinnedStateBanner: some View {
        let pinned = store.activeState
        let displayTitle: String = {
            if store.states.contains(where: { ($0["name"] as? String) == pinned }) { return pinned }
            let lbl = PetPack.stateLabel(pinned)
            return lbl == pinned ? pinned : "\(lbl) (\(pinned))"
        }()
        StagedDisclosure(isExpanded: !pinned.isEmpty) {
            HStack(spacing: 8) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("当前已临时锁定为「%@」", displayTitle))
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                    Text(L("自动规则已暂停，随时可恢复或在状态栏右键切换"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                ActionButton(title: L("恢复自动"), mini: true) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        store.setActiveState("")
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .cardSurface(
                radius: 8,
                fill: Color.accentColor.opacity(0.08),
                stroke: Color.accentColor.opacity(0.28)
            )
        }
    }

    private var quickAddBar: some View {
        let pack = store.basePetPack
        return HStack(spacing: 5) {
            Button {
                appendState(preset: .highCPU)
            } label: {
                Label(L("添加状态"), systemImage: "plus.circle.fill")
            }
            .buttonStyle(TickerButtonStyle(prominent: true))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    quickPresetChip(L("+ 高温"), preset: .highTemp)
                    quickPresetChip(L("+ GPU"), preset: .highGPU)
                    quickPresetChip(L("+ 空闲休眠"), preset: .idleSleep)
                    quickPresetChip(L("+ 手动状态"), preset: .manual)
                    if let pack, !store.states.isEmpty {
                        Button {
                            generateRecommended(for: pack)
                        } label: {
                            Label(L("推荐状态"), systemImage: "sparkles")
                        }
                        .buttonStyle(TickerButtonStyle(mini: true))
                        .help(L("补充当前宠物包的推荐状态规则"))
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    private enum QuickStatePreset {
        case highCPU, highTemp, highGPU, idleSleep, manual
    }

    private func quickPresetChip(_ title: String, preset: QuickStatePreset) -> some View {
        Button(title) { appendState(preset: preset) }
            .buttonStyle(TickerButtonStyle(mini: true))
    }

    private func appendState(preset: QuickStatePreset) {
        let pack = store.basePetPack
        func packAnim(_ candidates: [String]) -> String? {
            guard let pack else { return nil }
            return candidates.first { pack.states[$0]?.isEmpty == false || pack.animations[$0] != nil }
        }
        var entry: RunnerDraftStore.Entry = ["enabled": true]
        switch preset {
        case .highCPU:
            entry["name"] = store.uniqueStateName(L("高负载"))
            entry["trigger"] = "metric"
            entry["metric"] = "cpu.usage"
            entry["op"] = ">="
            entry["value"] = 60.0
            if let a = packAnim(["working", "juggling", "thinking"]) { entry["animation"] = a }
        case .highTemp:
            entry["name"] = store.uniqueStateName(L("高温异常"))
            entry["trigger"] = "metric"
            entry["metric"] = "temp.cpu"
            entry["op"] = ">="
            entry["value"] = 80.0
            entry["speedMetric"] = "temp.cpu"
            if let a = packAnim(["error", "notification"]) { entry["animation"] = a }
        case .highGPU:
            entry["name"] = store.uniqueStateName(L("GPU 负载"))
            entry["trigger"] = "metric"
            entry["metric"] = "gpu.usage"
            entry["op"] = ">="
            entry["value"] = 40.0
            entry["speedMetric"] = "gpu.usage"
            if let a = packAnim(["juggling", "working"]) { entry["animation"] = a }
        case .idleSleep:
            entry["name"] = store.uniqueStateName(L("空闲休眠"))
            entry["trigger"] = "idle"
            entry["minSpeed"] = 1.0
            entry["maxSpeed"] = 1.0
            entry["pauseBelowMin"] = false
            if let a = packAnim(["sleeping"]) { entry["animation"] = a }
        case .manual:
            entry["name"] = store.uniqueStateName(L("专注模式"))
            entry["trigger"] = "manual"
            if let a = packAnim(["thinking", "attention"]) { entry["animation"] = a }
        }
        var ids = resolvedRowIDs(for: store.states.count)
        let newID = UUID()
        ids.append(newID)
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            rowIDs = ids
            defaultExpanded = false
            expandedStateID = newID
            store.writeStates(store.states + [entry])
        }
    }

    private func generateRecommended(for pack: PetPackManifest) {
        let generated = PetPack.recommendedStateRules(for: pack)
        let existing = Set(store.states.compactMap { $0["name"] as? String })
        let toAdd = generated.filter { ($0["name"] as? String).map { !existing.contains($0) } ?? false }
        guard !toAdd.isEmpty else { return }
        var ids = resolvedRowIDs(for: store.states.count)
        ids.append(contentsOf: (0..<toAdd.count).map { _ in UUID() })
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            rowIDs = ids
            store.writeStates(store.states + toAdd)
        }
    }

    private func moveState(from src: Int, to dst: Int) {
        var copy = store.states
        var ids = resolvedRowIDs(for: copy.count)
        guard copy.indices.contains(src), copy.indices.contains(dst), src != dst else { return }
        let moved = copy.remove(at: src)
        let movedID = ids.remove(at: src)
        copy.insert(moved, at: dst)
        ids.insert(movedID, at: dst)
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            rowIDs = ids
            store.writeStates(copy)
        }
    }

    private func duplicateState(at index: Int) {
        var copy = store.states
        var ids = resolvedRowIDs(for: copy.count)
        guard copy.indices.contains(index) else { return }
        var dup = copy[index]
        dup["name"] = store.uniqueStateName(dup["name"] as? String ?? L("状态"))
        let newID = UUID()
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            copy.insert(dup, at: index + 1)
            ids.insert(newID, at: index + 1)
            rowIDs = ids
            expandedStateID = newID
            store.writeStates(copy)
        }
    }

    private func removeState(at index: Int) {
        var copy = store.states
        var ids = resolvedRowIDs(for: copy.count)
        guard copy.indices.contains(index) else { return }
        let removedName = copy[index]["name"] as? String
        let removedID = ids[index]
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            copy.remove(at: index)
            ids.remove(at: index)
            if expandedStateID == removedID { expandedStateID = nil }
            if let removedName, draft.previewRunnerState == removedName { draft.previewRunnerState = nil }
            if let removedName, store.activeState == removedName { store.setActiveState("") }
            rowIDs = ids
            store.writeStates(copy)
        }
    }

    // MARK: - State Card (Clean 2-Line Header + 3-Block Drawer)

    private func stateCard(index i: Int, id rowID: UUID, row: RunnerDraftStore.Entry, total: Int) -> some View {
        let name = row["name"] as? String ?? ""
        let isEnabled = (row["enabled"] as? Bool) ?? true
        let expanded = expandedStateID == rowID
        let isPreviewing = !name.isEmpty && draft.previewRunnerState == name
        let effStyle = store.effectiveStyle(for: row)
        let effPath = store.effectiveCustomPath(for: row)
        let effAnim = store.effectiveAnimation(for: row)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .help(L("拖拽调整优先级"))

                iconBadge(style: effStyle, path: effPath, animation: effAnim,
                          template: row["template"] as? Bool, playing: true)

                Button {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        defaultExpanded = false
                        expandedStateID = expanded ? nil : rowID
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
                .buttonStyle(.plain)

                HStack(spacing: 5) {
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
                            defaultExpanded = false
                            expandedStateID = expanded ? nil : rowID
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
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7.5)

            StagedDisclosure(isExpanded: expanded) {
                VStack(alignment: .leading, spacing: 0) {
                    Divider().opacity(0.45).padding(.horizontal, 9)
                    stateDrawer(index: i, row: row, total: total)
                        .padding(10)
                        .background(
                            UnevenRoundedRectangle(
                                topLeadingRadius: 0, bottomLeadingRadius: 9,
                                bottomTrailingRadius: 9, topTrailingRadius: 0,
                                style: .continuous
                            )
                            .fill(Color.primary.opacity(0.025))
                        )
                }
            }
        }
        .cardSurface(
            radius: 9,
            fill: expanded ? Color(nsColor: .controlBackgroundColor).opacity(0.95) : Color(nsColor: .controlBackgroundColor).opacity(0.58),
            stroke: dropTargetID == rowID ? Color.accentColor : (expanded ? Color.accentColor.opacity(0.42) : Color.primary.opacity(0.085)),
            lineWidth: dropTargetID == rowID ? 1.5 : 0.75
        )
        .opacity(!store.activeState.isEmpty && store.activeState != name && !expanded ? 0.65 : 1)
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

    private func stateDrawer(index i: Int, row: RunnerDraftStore.Entry, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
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
                Button { moveState(from: i, to: i - 1) } label: {
                    Label(L("上移"), systemImage: "chevron.up")
                }
                .buttonStyle(TickerButtonStyle(mini: true))
                .disabled(i == 0)

                Button { moveState(from: i, to: i + 1) } label: {
                    Label(L("下移"), systemImage: "chevron.down")
                }
                .buttonStyle(TickerButtonStyle(mini: true))
                .disabled(i + 1 == total)

                Button { duplicateState(at: i) } label: {
                    Label(L("复制"), systemImage: "doc.on.doc")
                }
                .buttonStyle(TickerButtonStyle(mini: true))

                Spacer(minLength: 4)

                Button { removeState(at: i) } label: {
                    Label(L("删除"), systemImage: "trash")
                }
                .buttonStyle(TickerButtonStyle(destructive: true, mini: true))
            }
        }
    }

    @ViewBuilder
    private func stateConditionBlock(index i: Int, row: RunnerDraftStore.Entry) -> some View {
        let trigger = RunnerDraftStore.trigger(of: row)
        let metric = row["metric"] as? String ?? "cpu.usage"

        VStack(alignment: .leading, spacing: 7) {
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
                            store.mutateState(at: i) { entry in
                                entry["trigger"] = picked
                                if picked == "metric" {
                                    if entry["metric"] == nil { entry["metric"] = "cpu.usage" }
                                    if entry["op"] == nil { entry["op"] = ">=" }
                                    if entry["value"] == nil { entry["value"] = 60.0 }
                                }
                            }
                        }
                    ),
                    compact: true
                )
                Spacer(minLength: 0)
            }

            if trigger == "metric" {
                HStack(spacing: 5) {
                    CategorizedMetricPicker(label: L("指标"), selection: Binding(
                        get: { metric },
                        set: { next in
                            store.mutateState(at: i) { entry in
                                entry["metric"] = next
                                if next == "mem.pressure" {
                                    entry["op"] = "=="
                                    entry["value"] = "critical"
                                } else if next == "battery.state" {
                                    entry["op"] = "=="
                                    entry["value"] = "charging"
                                } else if entry["value"] is String {
                                    entry["op"] = ">="
                                    entry["value"] = 60.0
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
                        TextField(L("值"), text: Binding(
                            get: {
                                if let num = (row["value"] as? NSNumber)?.doubleValue {
                                    return num.rounded() == num ? String(Int(num)) : String(num)
                                }
                                return String(describing: row["value"] ?? "")
                            },
                            set: { text in
                                store.mutateState(at: i) { $0["value"] = Double(text).map { $0 as Any } ?? text }
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 62)
                        .monospacedDigit()
                        let unit = MetricFormat.parts(metric, 0).1
                        if !unit.isEmpty {
                            Text(unit).font(.caption).foregroundStyle(.secondary)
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
            } else {
                Text(trigger == "idle" ? L("60 秒无键鼠操作时自动进入此状态")
                     : trigger == "alert" ? L("任意告警规则触发期间自动进入此状态")
                     : L("在状态栏右键「图标状态」或命令行切换启用"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func stateIconBlock(index i: Int, row: RunnerDraftStore.Entry) -> some View {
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

        VStack(alignment: .leading, spacing: 8) {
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
                                        if let p = store.customPath ?? library.first?.storedPath {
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
            }

            HStack(spacing: 6) {
                if effStyle == RunnerStyle.custom.rawValue {
                    let tmpl = (row["template"] as? Bool).map { $0 ? "true" : "false" } ?? "auto"
                    ChoiceChipStrip(
                        choices: [("auto", L("自动着色")), ("true", L("单色")), ("false", L("原色"))],
                        selection: Binding(
                            get: { tmpl },
                            set: { picked in
                                store.mutateState(at: i) { entry in
                                    switch picked {
                                    case "true": entry["template"] = true
                                    case "false": entry["template"] = false
                                    default: entry.removeValue(forKey: "template")
                                    }
                                }
                            }
                        ),
                        compact: true
                    )
                }
                if effStyle != RunnerStyle.custom.rawValue || (row["template"] as? Bool) != false {
                    ChoiceChipStrip(
                        choices: [("inherit", L("默认色")), ("system", L("系统")), ("custom", L("自选"))],
                        selection: Binding(
                            get: { colorMode },
                            set: { picked in
                                store.mutateState(at: i) { entry in
                                    switch picked {
                                    case "inherit": entry.removeValue(forKey: "color")
                                    case "system": entry["color"] = "system"
                                    default: if colorMode != "custom" { entry["color"] = "#FF9F0A" }
                                    }
                                }
                            }
                        ),
                        compact: true
                    )
                }
                Spacer(minLength: 0)
            }

            if colorMode == "custom" {
                ThresholdColorField(hex: rawColor ?? "", fallbackHex: "#FF9F0A") { picked in
                    store.mutateState(at: i) { $0["color"] = picked }
                }
            }
        }
    }

    @ViewBuilder
    private func stateSpeedBlock(index i: Int, row: RunnerDraftStore.Entry) -> some View {
        let explicitMetric = row["speedMetric"] as? String
        let hasMetric = explicitMetric?.isEmpty == false
        let loSpeed = (row["minSpeed"] as? NSNumber)?.doubleValue
        let hiSpeed = (row["maxSpeed"] as? NSNumber)?.doubleValue
        let isFixed = !hasMetric && loSpeed != nil && hiSpeed != nil && abs(loSpeed! - hiSpeed!) < 0.01
        let speedMode: String = hasMetric ? "metric" : (isFixed ? "fixed" : (loSpeed != nil || hiSpeed != nil || row["pauseBelowMin"] != nil ? "metric" : "inherit"))

        VStack(alignment: .leading, spacing: 7) {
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
                HStack(spacing: 8) {
                    SmoothSlider(value: fpsBinding, range: 0.5...15, step: 0.5)
                    Text("\(cleanFps(fpsBinding.wrappedValue)) fps")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .frame(width: 48, alignment: .trailing)
                }
            } else if speedMode == "metric" {
                let effMetric = hasMetric ? explicitMetric! : store.metric
                let scale = MenuBarRunner.metricScale(for: effMetric)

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
                        compact: true
                    )
                    Spacer(minLength: 0)
                }
            }
        }
    }

}
