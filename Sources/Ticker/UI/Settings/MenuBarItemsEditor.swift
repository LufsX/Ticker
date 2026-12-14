import AppKit
import SwiftUI

// MARK: - Menu Bar Items Editor (Drag Reorder + Expandable Style Inspector)

struct MenuBarItemsEditor: View {
    @Binding var value: Any
    let isStacked: Bool

    @State private var rowIDs: [UUID] = []
    @State private var expandedID: UUID?
    @State private var hoveredID: UUID?
    @State private var dropTargetID: UUID?
    @Environment(\.accessibilityReduceMotion) var reduced

    typealias Entry = [String: Any]
    private static let candidateMetrics: [String] = [
        "cpu.usage", "mem.pct", "temp.cpu", "net.down", "net.up",
        "gpu.usage", "power.total", "battery.pct", "disk.free", "gpu.mem.inUse",
        "mem.pressurePct", "temp.gpu", "fan.rpm", "mem.used", "swap.used", "disk.io", "cpu.freq", "gpu.freq",
    ]
    private static var quickMetrics: [String] {
        candidateMetrics.prefix(10).filter { ConfigFile.isKnownMetric($0) }
    }

    var rows: [Entry] { value as? [Entry] ?? [] }

    private func resolvedIDs(for count: Int) -> [UUID] {
        syncStableUUIDs(rowIDs, count: count)
    }

    private func syncIDs(_ ids: [UUID]) {
        guard rowIDs.count != ids.count else { return }
        if rowIDs.isEmpty {
            rowIDs = ids
        } else {
            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                rowIDs = ids
            }
        }
    }

    private func write(_ next: [Entry]) {
        value = next
    }

    func mutate(at index: Int, _ body: (inout Entry) -> Void) {
        var copy = rows
        guard copy.indices.contains(index) else { return }
        body(&copy[index])
        write(copy)
    }

    private func moveItem(from source: Int, to destination: Int) {
        var copy = rows
        var ids = rowIDs
        guard StableRowList.move(&copy, ids: &ids, from: source, to: destination) else { return }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            rowIDs = ids
            write(copy)
        }
    }

    private func removeItem(at index: Int) {
        var copy = rows
        var ids = rowIDs
        guard let removed = StableRowList.remove(&copy, ids: &ids, at: index) else { return }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            if expandedID == removed.id { expandedID = nil }
            rowIDs = ids
            write(copy)
        }
    }

    private func duplicateItem(at index: Int) {
        var copy = rows
        var ids = rowIDs
        guard let newID = StableRowList.duplicate(&copy, ids: &ids, at: index) else { return }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            rowIDs = ids
            expandedID = newID
            write(copy)
        }
    }

    private func addMetric(_ key: String) {
        var copy = rows
        var ids = rowIDs
        let newID = StableRowList.append(&copy, ids: &ids, item: ["metric": key])
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            rowIDs = ids
            write(copy)
            expandedID = newID
        }
    }

    @inline(never)
    private func setMetric(at index: Int, to newKey: String) {
        mutate(at: index) { row in
            if let oldKey = row["metric"] as? String, let template = row["template"] as? String {
                let old = Config.Menu.Item(metric: oldKey, template: template)
                let standard = MetricFormat.menuTemplate(for: oldKey)
                let nativeUnit = MetricFormat.parts(oldKey, 0).1
                if old.displayTemplate == standard || template == "{v}" + nativeUnit ||
                    (MetricFormat.isNetworkRate(oldKey) && template == standard.replacingOccurrences(of: " {u}", with: "{u}")) {
                    row.removeValue(forKey: "template")
                }
            }
            if let unit = row["unit"] as? String, !MetricFormat.unitChoices(for: newKey).contains(unit) {
                row.removeValue(forKey: "unit")
            }
            if (row["metric"] as? String) != newKey {
                row.removeValue(forKey: "graphMin")
                row.removeValue(forKey: "graphMax")
            }
            row["metric"] = newKey
        }
    }

    func metricBinding(at index: Int) -> Binding<String> {
        Binding(
            get: { rows.indices.contains(index) ? rows[index]["metric"] as? String ?? "cpu.usage" : "cpu.usage" },
            set: { setMetric(at: index, to: $0) }
        )
    }

    @inline(never)
    var body: AnyView {
        let currentRows = rows
        let ids = resolvedIDs(for: currentRows.count)
        let existingMetrics = Set(currentRows.compactMap { $0["metric"] as? String })

        return AnyView(AnyView(erasedVStack(alignment: .leading, spacing: 6) {
            if currentRows.isEmpty {
                EmptyStateView(
                    icon: "menubar.rectangle",
                    title: L("暂无显示项目"),
                    detail: L("点击下方添加指标")
                )
            } else {
                ForEach(currentRows.indices, id: \.self) { i in
                    let rowID = ids[i]
                    let key = currentRows[i]["metric"] as? String ?? ""
                    let name = MetricFormat.label(key).name
                    itemCard(i, id: rowID, key: key, name: name, row: currentRows[i], total: currentRows.count)
                        .id(rowID)
                        .transition(PanelMotion.card(reduced: reduced))
                        .settingsReorderable(
                            id: rowID,
                            payload: rowID.uuidString,
                            dragTitle: name,
                            elevated: expandedID == rowID,
                            dropTarget: $dropTargetID,
                            allPayloads: { resolvedIDs(for: rows.count).map(\.uuidString) },
                            onMove: moveItem
                        )

                    if canPairNetwork(at: i, in: currentRows) {
                        networkPairConnector(at: i, rows: currentRows)
                    }
                }
            }

            addMetricBar(existingMetrics: existingMetrics)
        })
        .onAppear { syncIDs(ids) }
        .onChange(of: currentRows.count) { _, _ in syncIDs(ids) })
    }

    @inline(never)
    private func addMetricBar(existingMetrics: Set<String>) -> AnyView {
        let suggested = Array(Self.quickMetrics.filter { !existingMetrics.contains($0) }.prefix(4))
        return AnyView(erasedHStack(spacing: 6) {
            ActionButton(title: L("添加项目"), icon: "plus.circle.fill", prominent: true) {
                addMetric(nextAvailableMetric(preferred: Self.candidateMetrics, excluding: existingMetrics, fallback: "cpu.usage"))
            }

            if !suggested.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    erasedHStack(spacing: 4) {
                        ForEach(suggested, id: \.self) { key in
                            ActionButton(title: "+ \(MetricFormat.label(key).caption)", mini: true) {
                                addMetric(key)
                            }
                            .help(L("快速添加 %@", MetricFormat.label(key).name))
                        }
                    }
                }
            }
        }
        .padding(.top, 2))
    }

    func resolvedStacked(for row: Entry) -> Bool {
        let custom = (row["layout"] as? String)?.lowercased()
        if custom == "stacked" { return true }
        if custom == "single" { return false }
        return isStacked
    }

    private func canPairNetwork(at index: Int, in list: [Entry]) -> Bool {
        guard index >= 0, index + 1 < list.count else { return false }
        let a = list[index], b = list[index + 1]
        let ma = a["metric"] as? String ?? ""
        let mb = b["metric"] as? String ?? ""
        guard MetricFormat.isNetworkRate(ma), MetricFormat.isNetworkRate(mb), ma != mb else { return false }
        guard resolvedStacked(for: a), resolvedStacked(for: b) else { return false }
        return (a["label"] as? String ?? "").isEmpty && (b["label"] as? String ?? "").isEmpty
    }

    private func allowsNetworkPair(at index: Int, in list: [Entry]) -> Bool {
        guard canPairNetwork(at: index, in: list) else { return false }
        let aAllow = (list[index]["pairNetwork"] as? Bool) ?? true
        let bAllow = (list[index + 1]["pairNetwork"] as? Bool) ?? true
        return aAllow && bAllow
    }

    // Match the renderer's left-to-right pairing for repeated upload/download items.
    func isNetworkPaired(at index: Int, in list: [Entry]) -> Bool {
        guard allowsNetworkPair(at: index, in: list) else { return false }
        var first = index
        while first > 0 && allowsNetworkPair(at: first - 1, in: list) { first -= 1 }
        return (index - first).isMultiple(of: 2)
    }

    func networkPairLeadIndex(for index: Int, in list: [Entry]) -> Int? {
        if index > 0 && isNetworkPaired(at: index - 1, in: list) { return index - 1 }
        if canPairNetwork(at: index, in: list) { return index }
        if index > 0 && canPairNetwork(at: index - 1, in: list) { return index - 1 }
        return nil
    }

    func swapNetworkPair(at leadIndex: Int) {
        var copy = rows
        var ids = resolvedIDs(for: copy.count)
        guard copy.indices.contains(leadIndex), copy.indices.contains(leadIndex + 1) else { return }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            copy.swapAt(leadIndex, leadIndex + 1)
            ids.swapAt(leadIndex, leadIndex + 1)
            rowIDs = ids
            write(copy)
        }
    }

    func setNetworkPair(_ paired: Bool, at leadIndex: Int) {
        var copy = rows
        guard copy.indices.contains(leadIndex), copy.indices.contains(leadIndex + 1) else { return }
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            if paired {
                copy[leadIndex].removeValue(forKey: "pairNetwork")
                copy[leadIndex + 1].removeValue(forKey: "pairNetwork")
            } else {
                copy[leadIndex]["pairNetwork"] = false
                copy[leadIndex + 1]["pairNetwork"] = false
            }
            write(copy)
        }
    }

    @inline(never)
    private func networkPairConnector(at leadIndex: Int, rows list: [Entry]) -> AnyView {
        let paired = isNetworkPaired(at: leadIndex, in: list)
        let line = Rectangle()
            .fill(paired ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.08))
            .frame(height: 0.75)
        return AnyView(erasedHStack(spacing: 6) {
            line
            Button {
                setNetworkPair(!paired, at: leadIndex)
            } label: {
                erasedHStack(spacing: 4) {
                    Image(systemName: paired ? "link" : "arrow.left.and.right")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(paired ? L("上下行已合并 · 点击拆分") : L("上下行已拆分 · 点击合并"))
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(paired ? Color.accentColor : Color.secondary)
                .padding(horizontal: 8, vertical: 2.5)
                .background(
                    CapsuleSurface(
                        fill: paired ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.045),
                        stroke: paired ? Color.accentColor.opacity(0.32) : Color.primary.opacity(0.10),
                        lineWidth: 0.6
                    )
                )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
            .help(paired ? L("将上传与下载拆分为独立两列显示") : L("将相邻的上传与下载合并为上下两行"))
            line
        }
        .padding(horizontal: 12, vertical: -1))
    }

    static func resolvedGraph(for row: Entry) -> MenuBarGraph {
        if let raw = (row["graph"] as? String)?.lowercased(), let g = MenuBarGraph(rawValue: raw) { return g }
        return (row["sparkline"] as? Bool) == true ? .sparkline : .none
    }

    static func resolvedGraphColor(for row: Entry) -> MenuBarGraphColor {
        if let raw = (row["graphColor"] as? String)?.lowercased(), let c = MenuBarGraphColor(rawValue: raw) { return c }
        return (row["gradient"] as? Bool) == true ? .gradient : .mono
    }

    static func resolvedGraphScale(for row: Entry) -> MenuBarGraphScale {
        if let raw = (row["graphScale"] as? String)?.lowercased(), let s = MenuBarGraphScale(rawValue: raw) { return s }
        return .fixed
    }

    @inline(never)
    private func itemCard(_ i: Int, id rowID: UUID, key: String, name: String, row: Entry, total: Int) -> CardBox {
        let expanded = expandedID == rowID
        return makeExpandableSettingsCard(
            expanded: expanded,
            hovered: hoveredID == rowID && !expanded,
            dropTargeted: dropTargetID == rowID,
            reduced: reduced,
            header: itemCardHeader(i, id: rowID, key: key, name: name, row: row, expanded: expanded, total: total),
            drawer: { itemInspector(i, row: row) }
        )
    }

    @inline(never)
    private func itemCardPills(key: String, row: Entry) -> [(id: String, text: String, color: Color)] {
        let graph = Self.resolvedGraph(for: row)
        let template = Config.Menu.Item(metric: key, template: row["template"] as? String).displayTemplate
        let customLabel = row["label"] as? String
        let customLabelPos = ((row["labelPosition"] as? String)?.lowercased()).flatMap(MenuBarLabelPosition.init(rawValue:))
        let customUnit = row["unit"] as? String
        let customLayout = (row["layout"] as? String)?.lowercased()
        let customWeight = ((row["fontWeight"] as? String)?.lowercased()).flatMap(MenuBarFontWeight.init(rawValue:))

        var pills: [(id: String, text: String, color: Color)] = [("tpl", template, .secondary)]
        if let customLayout, customLayout == "single" || customLayout == "stacked" {
            pills.append(("lay", customLayout == "stacked" ? L("双行") : L("单行"), .orange))
        }
        if let customLabelPos {
            pills.append(("lpos", customLabelPos.title, .teal))
        }
        if let customUnit { pills.append(("unit", customUnit, .blue)) }
        if let customWeight { pills.append(("w", customWeight.title, .indigo)) }
        if let customLabel {
            pills.append(("lbl", customLabel.isEmpty ? L("无标签") : customLabel, .teal))
        }
        if graph != .none {
            let colorMode = Self.resolvedGraphColor(for: row)
            let scaleMode = Self.resolvedGraphScale(for: row)
            var parts = [graph.title]
            if colorMode == .level { parts.append(L("按量")) }
            else if colorMode == .gradient { parts.append(L("渐变")) }
            if graph.hasWidth && scaleMode == .dynamic { parts.append(L("动态")) }
            pills.append(("gr", parts.joined(separator: "·"), .purple))
        }
        return pills
    }

    @inline(never)
    private func itemCardHeader(_ i: Int, id rowID: UUID, key: String, name: String, row: Entry, expanded: Bool, total: Int) -> AnyView {
        let pills = itemCardPills(key: key, row: row)
        return AnyView(AnyView(erasedHStack(spacing: 7) {
            SettingsDragHandle(help: L("拖拽调整顺序"))
            Circle()
                .fill(TickerMeta.metricColor(for: key))
                .frame(width: 7, height: 7)
            itemCardTitleButton(id: rowID, name: name, pills: pills, expanded: expanded)
            itemCardActions(i, id: rowID, expanded: expanded, total: total)
        })
        .padding(horizontal: 9, vertical: 7)
        .settingsScrollHover(rowID, hovered: $hoveredID))
    }

    @inline(never)
    private func itemCardTitleButton(id rowID: UUID, name: String, pills: [(id: String, text: String, color: Color)], expanded: Bool) -> AnyView {
        AnyView(Button {
            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                expandedID = expanded ? nil : rowID
            }
        } label: {
            erasedHStack(spacing: 5) {
                settingsText(name, font: .system(size: 12, weight: .medium), style: .primary, lineLimit: 1)
                ForEach(pills, id: \.id) { pill in
                    StatusPill(text: pill.text, color: pill.color)
                        .transition(PanelMotion.badge(reduced: reduced))
                }
                Spacer(minLength: 4)
            }
            .animation(PanelMotion.micro(reduced: reduced), value: pills.map(\.id))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain))
    }

    @inline(never)
    private func itemCardActions(_ i: Int, id rowID: UUID, expanded: Bool, total: Int) -> AnyView {
        AnyView(erasedHStack(spacing: 3) {
            ReorderStepButtons(index: i, total: total, onMove: moveItem)
            EditorIconButton(systemName: "doc.on.doc", help: L("复制项目")) { duplicateItem(at: i) }
            EditorIconButton(systemName: "trash", help: L("移除项目"), destructive: true) { removeItem(at: i) }
            SettingsInspectorButton(
                expanded: expanded,
                help: expanded ? L("收起样式设置") : L("展开样式与格式")
            ) {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    expandedID = expanded ? nil : rowID
                }
            }
        })
    }
}
