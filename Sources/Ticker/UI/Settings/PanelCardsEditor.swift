import SwiftUI

// MARK: - Unified Panel Cards Manager (Order + Visibility + Per-Metric Toggles)

struct PanelCardsEditor: View {
    @Binding var cardsValue: Any
    @Binding var hiddenValue: Any
    @Binding var hiddenMetricsValue: Any

    @State private var expandedID: String?
    @State private var dropTargetID: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var orderedCards: [String] {
        let configured = cardsValue as? [String] ?? Config.Panel().cards
        let allKnown = TickerMeta.cardIDs
        var seen = Set<String>()
        var result = configured.filter { seen.insert($0).inserted }
        for id in allKnown where seen.insert(id).inserted { result.append(id) }
        return result
    }

    private var hiddenSet: Set<String> {
        Set(hiddenValue as? [String] ?? [])
    }

    private var hiddenMetricsList: [String] {
        hiddenMetricsValue as? [String] ?? []
    }

    private var hiddenMetricsSet: Set<String> {
        Set(hiddenMetricsList)
    }

    private func isVisible(_ id: String) -> Bool {
        let configured = cardsValue as? [String] ?? Config.Panel().cards
        return configured.contains(id) && !hiddenSet.contains(id)
    }

    private func setVisible(_ id: String, _ visible: Bool) {
        var cards = cardsValue as? [String] ?? Config.Panel().cards
        var hidden = hiddenValue as? [String] ?? []
        if visible {
            if !cards.contains(id) { cards.append(id) }
            hidden.removeAll { $0 == id }
        } else {
            if !cards.contains(id) { cards.append(id) }
            if !hidden.contains(id) { hidden.append(id) }
        }
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            cardsValue = cards
            hiddenValue = hidden
        }
    }

    private func setMetricVisible(_ key: String, _ visible: Bool) {
        var list = hiddenMetricsList
        if visible {
            list.removeAll { $0 == key }
        } else if !list.contains(key) {
            list.append(key)
        }
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            hiddenMetricsValue = list
        }
    }

    private func showAllMetrics(in card: String) {
        let keys = Set(PanelCardCatalog.parameters(for: card).map(\.id))
        let next = hiddenMetricsList.filter { !keys.contains($0) }
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            hiddenMetricsValue = next
        }
    }

    private func moveCard(from source: Int, to destination: Int) {
        var list = orderedCards
        guard list.indices.contains(source), list.indices.contains(destination), source != destination else { return }
        let item = list.remove(at: source)
        list.insert(item, at: destination)
        let previouslyActive = Set((cardsValue as? [String] ?? Config.Panel().cards))
        var hidden = hiddenSet
        for id in list where !previouslyActive.contains(id) {
            hidden.insert(id)
        }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            cardsValue = list
            hiddenValue = list.filter { hidden.contains($0) }
        }
    }

    @inline(never)
    private func handleDrop(_ payloads: [String], onto id: String) -> Bool {
        dropTargetID = nil
        let current = orderedCards
        guard let sourceID = payloads.first,
              let source = current.firstIndex(of: sourceID),
              let dest = current.firstIndex(of: id) else { return false }
        moveCard(from: source, to: dest)
        return true
    }

    @inline(never)
    var body: AnyView {
        let list = orderedCards
        let hiddenMetrics = hiddenMetricsSet
        return AnyView(VStack(alignment: .leading, spacing: 5) {
            ForEach(list, id: \.self) { id in
                let i = list.firstIndex(of: id) ?? 0
                let meta = TickerMeta.card(id)
                let expanded = expandedID == id && !PanelCardCatalog.parameters(for: id).isEmpty
                panelCardRow(id: id, index: i, total: list.count, meta: meta, hiddenMetrics: hiddenMetrics)
                    .zIndex(expanded || dropTargetID == id ? 2 : 0)
                    .draggable(id) {
                        settingsDragPill(meta.title, icon: meta.icon)
                    }
                    .dropDestination(for: String.self) { payloads, _ in
                        handleDrop(payloads, onto: id)
                    } isTargeted: { targeted in
                        dropTargetID = targeted ? id : (dropTargetID == id ? nil : dropTargetID)
                    }
            }
        })
    }

    @inline(never)
    private func panelCardRow(id: String, index i: Int, total: Int, meta: CardMeta, hiddenMetrics: Set<String>) -> CardBox {
        let visible = isVisible(id)
        let params = PanelCardCatalog.parameters(for: id)
        let hiddenCount = params.filter { hiddenMetrics.contains($0.id) }.count
        let expanded = expandedID == id && !params.isEmpty

        return CardBox(
            erasedRadius: 8,
            fill: expanded
                ? Color(nsColor: .controlBackgroundColor).opacity(0.92)
                : Color(nsColor: .controlBackgroundColor).opacity(visible ? 0.65 : 0.30),
            stroke: dropTargetID == id
                ? Color.accentColor
                : (expanded ? Color.accentColor.opacity(0.4) : Color.primary.opacity(visible ? 0.08 : 0.04)),
            lineWidth: dropTargetID == id ? 1.5 : 0.75,
            content: AnyView(VStack(alignment: .leading, spacing: 0) {
                panelCardHeader(
                    id: id,
                    index: i,
                    total: total,
                    meta: meta,
                    visible: visible,
                    hasParams: !params.isEmpty,
                    hiddenCount: hiddenCount,
                    expanded: expanded
                )

                if !params.isEmpty {
                    expandableCardDrawer(isExpanded: expanded, radius: 8, padding: 9) {
                        parameterDrawer(
                            cardID: id,
                            params: params,
                            hiddenMetrics: hiddenMetrics,
                            hiddenCount: hiddenCount,
                            cardVisible: visible
                        )
                    }
                }
            })
        )
    }

    @inline(never)
    private func panelCardHeader(
        id: String,
        index i: Int,
        total: Int,
        meta: CardMeta,
        visible: Bool,
        hasParams: Bool,
        hiddenCount: Int,
        expanded: Bool
    ) -> AnyView {
        AnyView(HStack(spacing: 8) {
            SettingsDragHandle(help: L("拖拽调整顺序"))
            SectionIconBadge(icon: meta.icon, tint: visible ? meta.tint : .secondary, size: 22)
            panelCardTitleButton(id: id, meta: meta, visible: visible, hasParams: hasParams, hiddenCount: hiddenCount, expanded: expanded)
            panelCardActions(id: id, index: i, total: total, hasParams: hasParams, expanded: expanded)
            SettingsSwitch(isOn: Binding(get: { visible }, set: { setVisible(id, $0) }))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6))
    }

    @inline(never)
    private func panelCardTitleButton(
        id: String,
        meta: CardMeta,
        visible: Bool,
        hasParams: Bool,
        hiddenCount: Int,
        expanded: Bool
    ) -> AnyView {
        AnyView(Button {
            guard hasParams else { return }
            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                expandedID = expanded ? nil : id
            }
        } label: {
            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(meta.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(visible ? .primary : .secondary)
                    if hiddenCount > 0 {
                        StatusPill(text: L("已隐藏 %d 项", hiddenCount), color: .orange)
                    }
                }
                if !meta.subtitle.isEmpty {
                    Text(meta.subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain))
    }

    @inline(never)
    private func panelCardActions(id: String, index i: Int, total: Int, hasParams: Bool, expanded: Bool) -> AnyView {
        AnyView(HStack(spacing: 2) {
            EditorIconButton(systemName: "chevron.up", help: L("上移"), disabled: i == 0) { moveCard(from: i, to: i - 1) }
            EditorIconButton(systemName: "chevron.down", help: L("下移"), disabled: i + 1 == total) { moveCard(from: i, to: i + 1) }
            if hasParams {
                SettingsInspectorButton(
                    expanded: expanded,
                    help: expanded ? L("收起参数设置") : L("展开自定义显示参数")
                ) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        expandedID = expanded ? nil : id
                    }
                }
            }
        })
    }

    @inline(never)
    private func parameterDrawer(
        cardID: String,
        params: [PanelCardParam],
        hiddenMetrics: Set<String>,
        hiddenCount: Int,
        cardVisible: Bool
    ) -> AnyView {
        let shownCount = params.count - hiddenCount
        return AnyView(VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(L("显示参数"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                StatusPill(text: "\(shownCount)/\(params.count)", color: hiddenCount > 0 ? .orange : .secondary)
                Spacer(minLength: 4)
                if hiddenCount > 0 {
                    ActionButton(title: L("全部显示"), mini: true) {
                        showAllMetrics(in: cardID)
                    }
                }
            }

            let columns = [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)]
            LazyVGrid(columns: columns, alignment: .leading, spacing: 5) {
                ForEach(params) { param in
                    let shown = !hiddenMetrics.contains(param.id)
                    PanelParamToggleTile(title: param.title, shown: shown) {
                        setMetricVisible(param.id, !shown)
                    }
                }
            }
            .opacity(cardVisible ? 1 : 0.6)
        })
    }
}

private struct PanelParamToggleTile: View {
    let title: String
    let shown: Bool
    let action: () -> Void
    @State private var hovered = false

    @inline(never)
    var body: AnyView {
        AnyView(Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: shown ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11))
                    .foregroundStyle(shown ? Color.accentColor : Color.secondary.opacity(0.45))
                Text(title)
                    .font(.system(size: 11, weight: shown ? .medium : .regular))
                    .foregroundStyle(shown ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .cardSurface(
                radius: 6.5,
                fill: shown
                    ? Color.accentColor.opacity(hovered ? 0.14 : 0.08)
                    : Color.primary.opacity(hovered ? 0.055 : 0.025),
                stroke: shown
                    ? Color.accentColor.opacity(hovered ? 0.42 : 0.25)
                    : Color.primary.opacity(hovered ? 0.12 : 0.06),
                lineWidth: 0.6
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onEnvironmentScrollHover(id: "param:\(title)", isHovered: $hovered))
    }
}
