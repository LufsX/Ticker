import SwiftUI

extension RunnerSettingsSection {
    // MARK: - Tab 1: States & Icons Pipeline

    @inline(never)
    var statesTab: AnyView {
        let rows = store.states
        let ids = resolvedRowIDs(for: rows.count)
        let pack = store.basePetPack

        return AnyView(AnyView(VStack(alignment: .leading, spacing: 9) {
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
                    CardBox(radius: 8, fill: Color.accentColor.opacity(0.08), stroke: Color.accentColor.opacity(0.28), hPad: 9, vPad: 9) {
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
                    }
                    .transition(.opacity)
                }

                if !rows.isEmpty {
                    let pairedRows = Array(zip(ids, rows.indices))
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(pairedRows, id: \.0) { id, idx in
                            stateCard(index: idx, id: id, row: rows[idx], total: rows.count)
                                .zIndex(ui.expandedStateID == id || ui.dropTargetID == id ? 2 : 0)
                                .transition(PanelMotion.card(reduced: reduced))
                                .draggable(id.uuidString) {
                                    settingsDragPill(rows[idx]["name"] as? String ?? "")
                                }
                                .dropDestination(for: String.self) { payloads, _ in
                                    ui.dropTargetID = nil
                                    guard let payload = payloads.first,
                                          let sourceID = UUID(uuidString: payload),
                                          let src = resolvedRowIDs(for: store.states.count).firstIndex(of: sourceID),
                                          let dst = resolvedRowIDs(for: store.states.count).firstIndex(of: id) else { return false }
                                    moveState(from: src, to: dst)
                                    return true
                                } isTargeted: { targeted in
                                    ui.dropTargetID = targeted ? id : (ui.dropTargetID == id ? nil : ui.dropTargetID)
                                }
                        }
                    }
                }

                if let importError = ui.importError {
                    Text(importError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                quickAddBar(pack: pack)
            }
        })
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
            if store.states.contains(where: { ($0["name"] as? String) == pinned }) { return pinned }
            let lbl = PetPack.stateLabel(pinned)
            return lbl == pinned ? pinned : "\(lbl) (\(pinned))"
        }()
        return StagedDisclosure(isExpanded: !pinned.isEmpty) {
            CardBox(
                radius: 8,
                fill: Color.accentColor.opacity(0.08),
                stroke: Color.accentColor.opacity(0.28),
                hPad: 9,
                vPad: 7
            ) {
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
            }
        }
    }

    @inline(never)
    private func quickAddBar(pack: PetPackManifest?) -> AnyView {
        AnyView(HStack(spacing: 5) {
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
        .padding(.top, 2))
    }

    private enum QuickStatePreset {
        case highCPU, highTemp, highGPU, idleSleep, manual
    }

    private func quickPresetChip(_ title: String, preset: QuickStatePreset) -> ActionButton {
        ActionButton(title: title, mini: true) { appendState(preset: preset) }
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
            ui.rowIDs = ids
            ui.defaultExpanded = false
            ui.expandedStateID = newID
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
            ui.rowIDs = ids
            store.writeStates(store.states + toAdd)
        }
    }

    func moveState(from src: Int, to dst: Int) {
        var copy = store.states
        var ids = resolvedRowIDs(for: copy.count)
        guard copy.indices.contains(src), copy.indices.contains(dst), src != dst else { return }
        let moved = copy.remove(at: src)
        let movedID = ids.remove(at: src)
        copy.insert(moved, at: dst)
        ids.insert(movedID, at: dst)
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            ui.rowIDs = ids
            store.writeStates(copy)
        }
    }

    func duplicateState(at index: Int) {
        var copy = store.states
        var ids = resolvedRowIDs(for: copy.count)
        guard copy.indices.contains(index) else { return }
        var dup = copy[index]
        dup["name"] = store.uniqueStateName(dup["name"] as? String ?? L("状态"))
        let newID = UUID()
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            copy.insert(dup, at: index + 1)
            ids.insert(newID, at: index + 1)
            ui.rowIDs = ids
            ui.expandedStateID = newID
            store.writeStates(copy)
        }
    }

    func removeState(at index: Int) {
        var copy = store.states
        var ids = resolvedRowIDs(for: copy.count)
        guard copy.indices.contains(index) else { return }
        let removedName = copy[index]["name"] as? String
        let removedID = ids[index]
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            copy.remove(at: index)
            ids.remove(at: index)
            if ui.expandedStateID == removedID { ui.expandedStateID = nil }
            if let removedName, draft.previewRunnerState == removedName { draft.previewRunnerState = nil }
            if let removedName, store.activeState == removedName { store.setActiveState("") }
            ui.rowIDs = ids
            store.writeStates(copy)
        }
    }
}
