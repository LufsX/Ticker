import SwiftUI

extension RunnerSettingsSection {
    // MARK: - Tab 1: States & Icons Pipeline

    @inline(never)
    var statesTab: AnyView {
        @Bindable var ui = ui
        let rows = store.states
        let ids = resolvedRowIDs(for: rows.count)
        let pack = store.basePetPack
        let missingRecommended = pack.map { pendingRecommendedRules(for: $0, existing: rows) } ?? []

        return AnyView(erasedVStack(alignment: .leading, spacing: 9) {
            pinnedStateBanner

            defaultFallbackCard

            erasedVStack(alignment: .leading, spacing: 6) {
                erasedHStack(spacing: 5) {
                    uiText(L("按条件自动切换"), size: 11.5, weight: .semibold, style: .secondary)
                    if !rows.isEmpty {
                        StatusPill(text: L("%d 条规则", rows.count), color: .secondary)
                    } else {
                        uiCaption(L("可选"), small: true, style: .tertiary)
                    }
                    Spacer(minLength: 4)
                    if !rows.isEmpty {
                        uiCaption(L("自上而下匹配，未命中则用主图标"), small: true, style: .tertiary, lineLimit: 1)
                    }
                }
                .erasedPadding(.top, 2)

                if rows.isEmpty, let pack {
                    if !missingRecommended.isEmpty {
                        let names = missingRecommended.prefix(4).compactMap { $0.string("name") }
                        let previewNames = names.dropFirst().reduce(names.first ?? "") { L("%@、%@", $0, $1) }
                        CardBox(radius: 8, fill: accentInk(0.08), stroke: accentInk(0.28), hPad: 9, vPad: 9) {
                            erasedHStack(spacing: 8) {
                                uiIcon("sparkles", size: 12, color: Color.accentColor)
                                erasedVStack(alignment: .leading, spacing: 1) {
                                    uiText(L("已加载宠物包「%@」", pack.displayName), size: 11.5, weight: .semibold)
                                    uiCaption(L("已按可用动画匹配 %d 条推荐规则：%@", missingRecommended.count, previewNames), small: true, lineLimit: 2)
                                }
                                Spacer(minLength: 4)
                                ActionButton(title: L("一键生成"), prominent: true, mini: true) {
                                    applyRecommended(missingRecommended)
                                }
                            }
                        }
                        .erasedTransition()
                    } else {
                        CardBox(radius: 8, fill: primaryInk(0.035), stroke: primaryInk(0.08), hPad: 9, vPad: 8) {
                            erasedHStack(spacing: 8) {
                                uiIcon("pawprint", size: 11.5, style: .secondary)
                                erasedVStack(alignment: .leading, spacing: 1) {
                                    uiText(L("已加载宠物包「%@」", pack.displayName), size: 11.5, weight: .semibold)
                                    uiCaption(L("当前宠物包没有可用于推荐规则的其他动画"), small: true)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .erasedTransition()
                    }
                }

                if !rows.isEmpty {
                    let pairedRows = (0..<min(ids.count, rows.count)).map { (ids[$0], $0) }
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(pairedRows, id: \.0) { id, idx in
                            stateCard(index: idx, id: id, row: rows[idx], total: rows.count)
                                .erasedTransition(.card, reduced: reduced)
                                .settingsReorderable(
                                    id: id,
                                    payload: id.uuidString,
                                    dragTitle: rows[idx]["name"] as? String ?? "",
                                    elevated: ui.expandedStateID == id,
                                    dropTarget: $ui.dropTargetID,
                                    allPayloads: { resolvedRowIDs(for: store.states.count).map(\.uuidString) },
                                    onMove: moveState
                                )
                        }
                    }
                }

                if let importError = ui.importError {
                    Text(importError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                quickAddBar(missingRecommended: missingRecommended)
            }
        }
        .onAppear {
            if ui.rowIDs.count != ids.count { ui.rowIDs = ids }
        }
        .onChange(of: rows.count) { _, _ in
            if ui.rowIDs.count != ids.count { ui.rowIDs = ids }
        })
    }

    @inline(never)
    private var pinnedStateBanner: StagedDisclosure {
        let pinned = store.activeState
        let displayTitle: String = {
            if store.states.contains(where: { $0.string("name") == pinned }) { return pinned }
            let lbl = PetPack.stateLabel(pinned)
            return lbl == pinned ? pinned : "\(lbl) (\(pinned))"
        }()
        return StagedDisclosure(isExpanded: !pinned.isEmpty) {
            CardBox(
                radius: 8,
                fill: accentInk(0.08),
                stroke: accentInk(0.28),
                hPad: 9,
                vPad: 7
            ) {
                erasedHStack(spacing: 8) {
                    uiIcon("pin.fill", size: 11, weight: .semibold, color: Color.accentColor)
                    erasedVStack(alignment: .leading, spacing: 1) {
                        uiText(L("当前已临时锁定为「%@」", displayTitle), size: 11.5, weight: .semibold, lineLimit: 1)
                        uiCaption(L("自动规则已暂停，随时可恢复或在状态栏右键切换"), small: true, lineLimit: 1)
                    }
                    Spacer(minLength: 4)
                    ActionButton(title: L("恢复自动"), mini: true) {
                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                            store.setActiveState("")
                        }
                    }
                }
            }
        }
    }

    @inline(never)
    private func quickAddBar(missingRecommended: [RunnerDraftStore.Entry]) -> AnyView {
        erasedHStack(spacing: 5) {
            ActionButton(title: L("添加状态"), icon: "plus.circle.fill", prominent: true) {
                appendState(preset: .highCPU)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                erasedHStack(spacing: 4) {
                    quickPresetChip(L("+ 高温"), preset: .highTemp)
                    quickPresetChip(L("+ GPU"), preset: .highGPU)
                    quickPresetChip(L("+ 空闲休眠"), preset: .idleSleep)
                    quickPresetChip(L("+ 手动状态"), preset: .manual)
                    if !store.states.isEmpty, !missingRecommended.isEmpty {
                        ActionButton(title: L("推荐状态"), icon: "sparkles", mini: true) {
                            applyRecommended(missingRecommended)
                        }
                        .erasedHelp(L("补充 %d 条推荐状态规则", missingRecommended.count))
                    }
                }
            }
        }
        .erasedPadding(.top, 2)
    }

    private enum QuickStatePreset {
        case highCPU, highTemp, highGPU, idleSleep, manual
    }

    private func quickPresetChip(_ title: String, preset: QuickStatePreset) -> AnyView {
        ActionButton(title: title, mini: true) { appendState(preset: preset) }
    }

    private func appendState(preset: QuickStatePreset) {
        let pack = store.basePetPack
        let baseAnim = store.defaultAnimation
        func packAnim(_ candidates: [String]) -> String? {
            guard let pack else { return nil }
            return PetPack.firstDistinctAction(from: candidates, in: pack, excluding: baseAnim)
        }
        var entry: RunnerDraftStore.Entry = ["enabled": true]
        switch preset {
        case .highCPU:
            entry["name"] = store.uniqueStateName(L("高负载"))
            entry["trigger"] = "metric"
            entry["metric"] = "cpu.usage"
            entry["op"] = ">="
            entry["value"] = 60.0
            if let a = packAnim(["working", "typing", "coding", "executing", "running", "juggling", "thinking"]) { entry["animation"] = a }
        case .highTemp:
            entry["name"] = store.uniqueStateName(L("高温异常"))
            entry["trigger"] = "metric"
            entry["metric"] = "temp.cpu"
            entry["op"] = ">="
            entry["value"] = 80.0
            entry["speedMetric"] = "temp.cpu"
            if let a = packAnim(["error", "failed", "warning", "notification", "alert"]) { entry["animation"] = a }
        case .highGPU:
            entry["name"] = store.uniqueStateName(L("GPU 负载"))
            entry["trigger"] = "metric"
            entry["metric"] = "gpu.usage"
            entry["op"] = ">="
            entry["value"] = 40.0
            entry["speedMetric"] = "gpu.usage"
            if let a = packAnim(["juggling", "working", "executing", "running"]) { entry["animation"] = a }
        case .idleSleep:
            entry["name"] = store.uniqueStateName(L("空闲休眠"))
            entry["trigger"] = "idle"
            entry["minSpeed"] = 1.0
            entry["maxSpeed"] = 1.0
            entry["pauseBelowMin"] = false
            if let a = packAnim(["sleeping", "sleep", "dsh-sleep", "dozing", "nap", "yawning"]) { entry["animation"] = a }
        case .manual:
            entry["name"] = store.uniqueStateName(L("专注模式"))
            entry["trigger"] = "manual"
            if let a = packAnim(["thinking", "focus", "reading", "attention", "happy"]) { entry["animation"] = a }
        }
        var copy = store.states
        var ids = resolvedRowIDs(for: copy.count)
        let newID = StableRowList.append(&copy, ids: &ids, item: entry)
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            ui.rowIDs = ids
            ui.defaultExpanded = false
            ui.expandedStateID = newID
            store.writeStates(copy)
        }
    }

    private func pendingRecommendedRules(
        for pack: PetPackManifest,
        existing rows: [RunnerDraftStore.Entry]
    ) -> [RunnerDraftStore.Entry] {
        var pending = ui.recommendedRules(for: pack, base: store.defaultAnimation)
        for row in rows {
            if pending.isEmpty { break }
            let name = row.string("name")
            let trigger = row.string("trigger") ?? "metric"
            let metric = row.string("metric")
            let animation = row.string("animation").flatMap {
                PetPack.resolveAnimationName(for: $0, in: pack)
            }
            let threshold = cpuThreshold(row)
            pending.removeAll { rule in
                if name == rule.string("name") { return true }
                if let animation, let action = rule.string("animation"),
                   PetPack.exactAnimationName(for: action, in: pack) == animation { return true }
                guard trigger == rule.string("trigger") else { return false }
                if trigger != "metric" { return true }
                guard metric == rule.string("metric") else { return false }
                // Different CPU thresholds represent independent load tiers.
                return metric != "cpu.usage" || threshold == rule["value"] as? Double
            }
        }
        return pending
    }

    private func cpuThreshold(_ row: RunnerDraftStore.Entry) -> Double? {
        guard row.string("metric") == "cpu.usage",
              (row.string("trigger") ?? "metric") == "metric",
              (row.string("op") ?? ">=") == ">=" else { return nil }
        return JSONValue.double(row["value"])
    }

    private func applyRecommended(_ toAdd: [RunnerDraftStore.Entry]) {
        guard !toAdd.isEmpty else { return }
        var rows = store.states
        var ids = resolvedRowIDs(for: rows.count)
        for rule in toAdd {
            // A lower CPU threshold would shadow this tier under first-match evaluation.
            var index = rows.count
            if let threshold = cpuThreshold(rule),
               let lower = rows.firstIndex(where: { (cpuThreshold($0) ?? .infinity) < threshold }) {
                index = lower
            }
            rows.insert(rule, at: index)
            ids.insert(UUID(), at: index)
        }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            ui.rowIDs = ids
            store.writeStates(rows)
        }
    }

    func moveState(from src: Int, to dst: Int) {
        var copy = store.states
        var ids = ui.rowIDs
        guard StableRowList.move(&copy, ids: &ids, from: src, to: dst) else { return }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            ui.rowIDs = ids
            store.writeStates(copy)
        }
    }

    func duplicateState(at index: Int) {
        var copy = store.states
        var ids = ui.rowIDs
        guard let newID = StableRowList.duplicate(&copy, ids: &ids, at: index, transform: { dup in
            dup["name"] = store.uniqueStateName(dup.string("name") ?? L("状态"))
        }) else { return }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            ui.rowIDs = ids
            ui.expandedStateID = newID
            store.writeStates(copy)
        }
    }

    func removeState(at index: Int) {
        var copy = store.states
        var ids = ui.rowIDs
        guard let removed = StableRowList.remove(&copy, ids: &ids, at: index) else { return }
        let removedName = removed.item.string("name")
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            if ui.expandedStateID == removed.id { ui.expandedStateID = nil }
            if let removedName, draft.previewRunnerState == removedName { draft.previewRunnerState = nil }
            if let removedName, store.activeState == removedName { store.setActiveState("") }
            ui.rowIDs = ids
            store.writeStates(copy)
        }
    }
}
