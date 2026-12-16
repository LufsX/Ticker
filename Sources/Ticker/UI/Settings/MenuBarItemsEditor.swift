import AppKit
import SwiftUI

// MARK: - Menu Bar Items Editor (Drag Reorder + Expandable Style Inspector)

struct MenuBarItemsEditor: View {
    let draft: SettingsDraft
    let slots: [MenuBarSlotSpec]
    let samples: PreviewSampleModel

    @State private var rowIDs: [UUID] = []
    @State private var expandedID: UUID?
    @State private var dropTargetID: UUID?
    @State private var dropGroup: String?
    @State private var expandedGroup: String?
    @State private var pendingGroupID: String?
    @Environment(\.accessibilityReduceMotion) var reduced

    typealias Entry = [String: Any]

    var rows: [Entry] { draft.value(forKey: "menubar.items") as? [Entry] ?? [] }

    private func resolvedIDs(for count: Int) -> [UUID] {
        // First enable can insert the icon ahead of an expanded metric.
        if count == rowIDs.count + 1, let index = rows.firstIndex(where: { $0["metric"] as? String == Config.Menu.Item.runnerMetric }) {
            var ids = rowIDs
            ids.insert(UUID(), at: index)
            return ids
        }
        return syncStableUUIDs(rowIDs, count: count)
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
        draft.setValue(next, forKey: "menubar.items")
        if let id = pendingGroupID, next.contains(where: { $0["group"] as? String == id }) {
            pendingGroupID = nil
            samples.selectedSlotID = id
        }
        if let id = expandedGroup,
           !next.contains(where: { ($0["group"] as? String ?? MenuBarGrouping.main) == id }) {
            expandedGroup = nil
        }
    }

    func mutate(at index: Int, _ body: (inout Entry) -> Void) {
        var copy = rows
        guard copy.indices.contains(index) else { return }
        body(&copy[index])
        write(copy)
    }

    /// A nil target appends, including the first drop into an empty group.
    static func move(_ rows: inout [Entry], ids: inout [UUID], from source: Int,
                     into id: String, indices: [Int], before target: Int?) -> Bool {
        guard rows.count == ids.count, rows.indices.contains(source),
              id == MenuBarGrouping.main || MenuBarGrouping.extraID(id) != nil,
              indices.allSatisfy(rows.indices.contains), target != source else { return false }
        let insertion = target.flatMap { indices.firstIndex(of: $0) } ?? indices.count
        guard target == nil || insertion < indices.count else { return false }
        if let localSource = indices.firstIndex(of: source) {
            // Keep interleaved rows from other groups at their original positions.
            let destination = insertion > localSource ? insertion - 1 : insertion
            var items = indices.map { rows[$0] }
            var localIDs = indices.map { ids[$0] }
            guard StableRowList.move(&items, ids: &localIDs, from: localSource, to: destination) else { return false }
            for (offset, index) in indices.enumerated() {
                rows[index] = items[offset]
                ids[index] = localIDs[offset]
            }
        } else {
            rows[source]["group"] = MenuBarGrouping.extraID(id)
            let offset = target ?? indices.last.map { $0 + 1 } ?? rows.count
            StableRowList.move(&rows, ids: &ids, from: source, to: offset > source ? offset - 1 : offset)
        }
        return true
    }

    private func moveItem(from source: Int, into id: String, before target: Int? = nil) {
        var copy = rows
        var ids = resolvedIDs(for: copy.count)
        let indices = slots.first { $0.slotID == id }?.indices ?? []
        guard Self.move(&copy, ids: &ids, from: source, into: id, indices: indices, before: target) else { return }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            rowIDs = ids
            write(copy)
            samples.selectedSlotID = id
        }
    }

    private func merge(_ group: MenuBarSlotSpec) {
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            var copy = rows
            for index in copy.indices where copy[index]["group"] as? String == group.slotID {
                copy[index].removeValue(forKey: "group")
            }
            write(copy)
            samples.selectedSlotID = MenuBarGrouping.main
            if expandedGroup == group.slotID { expandedGroup = nil }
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

    private func addMetric(_ key: String, to id: String = MenuBarGrouping.main) {
        var copy = rows
        var ids = resolvedIDs(for: copy.count)
        var item: Entry = ["metric": key]
        item["group"] = MenuBarGrouping.extraID(id)
        _ = StableRowList.append(&copy, ids: &ids, item: item)
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            rowIDs = ids
            write(copy)
            samples.selectedSlotID = id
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

    private var nextGroupID: String? {
        // Disabled icons retain their group and options, including its reserved ID.
        pendingGroupID ?? MenuBarGrouping.nextGroupID(in: draft.menuItems)
    }

    private var hasRows: Bool { slots.contains { !$0.indices.isEmpty } }

    private var compactMain: Bool {
        slots.count == 1 && slots.first?.slotID == MenuBarGrouping.main && slots.first?.hasMetrics == true
            && pendingGroupID == nil && expandedGroup != MenuBarGrouping.main
    }

    @inline(never)
    var body: AnyView {
        let currentRows = rows
        let ids = resolvedIDs(for: currentRows.count)
        return AnyView(erasedVStack(alignment: .leading, spacing: 8) {
            if slots.count > 1 {
                erasedHStack(spacing: 5) {
                    settingsSymbol("command", font: .system(size: 10, weight: .medium), style: .secondary)
                    settingsText(L("列表内可跨组拖拽，菜单栏中按住 ⌘ 拖动分组可调整位置"), font: .system(size: 11), style: .secondary, lineLimit: 1)
                        .minimumScaleFactor(0.88)
                }
            }
            if !hasRows {
                EmptyStateView(icon: "menubar.rectangle", title: L("暂无显示项目"), detail: L("点击下方「添加项目」浏览并选择指标"))
            }
            ForEach(slots.filter { !$0.indices.isEmpty }, id: \.slotID) { group in
                groupCard(group, entries: currentRows, ids: ids)
            }
            if let pendingGroupID {
                pendingCard(pendingGroupID).transition(PanelMotion.card(reduced: reduced))
            }
            addMetricBar()
        }
        .onAppear { syncIDs(ids) }
        .onChange(of: currentRows.count) { _, _ in syncIDs(ids) }
        .onChange(of: slots.map(\.slotID)) { _, ids in
            if let expandedGroup, !ids.contains(expandedGroup) { self.expandedGroup = nil }
            if let pendingGroupID, ids.contains(pendingGroupID) { self.pendingGroupID = nil }
        })
    }

    private func toggleGroup(_ id: String) {
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            expandedGroup = expandedGroup == id ? nil : id
            samples.selectedSlotID = expandedGroup
        }
    }

    @inline(never)
    private func groupCard(_ group: MenuBarSlotSpec, entries: [Entry], ids: [UUID]) -> AnyView {
        let id = group.slotID
        let compact = compactMain
        let targeted = dropGroup == id || group.indices.contains { ids.indices.contains($0) && ids[$0] == dropTargetID }
        let card = AnyView(erasedVStack(alignment: .leading, spacing: 5) {
            if !compact {
                erasedVStack(alignment: .leading, spacing: 0) {
                    groupHeader(group)
                    StagedDisclosure(isExpanded: expandedGroup == id) {
                        groupInspector(group).padding(horizontal: 5, vertical: 6)
                    }
                }
            }
            groupRows(group, entries: entries, ids: ids)
        }
        .padding(compact ? 3 : 6)
        .modifier(GroupHighlight(samples: samples, id: id, compact: compact, targeted: targeted)))
        return dropArea(card, id: id)
    }

    @inline(never)
    private func groupHeader(_ group: MenuBarSlotSpec) -> AnyView {
        let id = group.slotID
        return AnyView(erasedHStack(spacing: 4) {
            Button { toggleGroup(id) } label: {
                erasedHStack(spacing: 5) {
                    settingsSymbol(group.isRunnerOnly ? "figure.run" : "square.stack.3d.up", font: .system(size: 11, weight: .medium), tint: .accentColor)
                    settingsText(group.title, font: .system(size: 12, weight: .semibold), style: .primary, lineLimit: 1)
                    if group.hasMetrics {
                        StatusPill(text: L("%d 项", group.metricCount))
                    }
                    GroupWidthLabel(samples: samples, id: id, runnerOnly: group.isRunnerOnly)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(group.title)
            if group.clickAction != .metrics {
                settingsSymbol("cursorarrow.click", font: .system(size: 10), tint: .accentColor).help(group.clickAction.title)
            }
            if group.option?.hasLayout == true || group.option?.hideWhenIdle != nil {
                settingsSymbol("paintbrush", font: .system(size: 10), style: .secondary).help(L("自定义样式"))
            }
            groupAddButton(groupID: id, title: group.title)
            SettingsInspectorButton(expanded: expandedGroup == id, help: L("分组设置")) { toggleGroup(id) }
                .accessibilityLabel(L("分组设置"))
            if id != MenuBarGrouping.main {
                EditorIconButton(systemName: "arrow.triangle.merge", help: L("合并回主分组")) { merge(group) }
                    .accessibilityLabel(L("合并回主分组"))
            }
        }.padding(.horizontal, 3))
    }

    @inline(never)
    private func pendingCard(_ id: String) -> AnyView {
        let targeted = dropGroup == id
        let card = AnyView(erasedVStack(alignment: .leading, spacing: 6) {
            erasedHStack(spacing: 5) {
                settingsSymbol("square.stack.3d.up", font: .system(size: 11), tint: .accentColor)
                settingsText(L("新分组"), font: .system(size: 12, weight: .semibold), style: .primary)
                Spacer()
                groupAddButton(groupID: id, title: L("新分组"))
                EditorIconButton(systemName: "xmark", help: L("取消")) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { pendingGroupID = nil }
                }
            }
            erasedHStack(spacing: 8) {
                settingsText(L("拖入现有项目，或直接选择指标加入此分组"), font: .system(size: 11), style: .secondary)
                Spacer(minLength: 4)
                NativeMetricMenuButton(openMenu: { view in
                    showMetricMenu(from: view, primary: MetricMenuTarget(id: id, title: L("新分组"), isNew: true))
                }) { open in
                    ActionButton(title: L("选择指标"), icon: "plus", mini: true, action: open)
                }
            }
            .padding(.bottom, 2)
        }
        .padding(horizontal: 9, vertical: 7)
        .cardSurface(radius: 10, fill: Color.accentColor.opacity(targeted ? 0.12 : 0.035), stroke: .clear)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(targeted ? 1 : 0.45), style: StrokeStyle(lineWidth: targeted ? 1.5 : 1, dash: [5, 3])))
        .animation(PanelMotion.micro(reduced: reduced), value: targeted)
        .contentShape(Rectangle()))
        return dropArea(card, id: id)
    }

    @inline(never)
    private func dropArea(_ card: AnyView, id: String) -> AnyView {
        AnyView(card.dropDestination(for: String.self) { payloads, _ in
            dropGroup = nil
            guard let first = payloads.first, let uuid = UUID(uuidString: first),
                  let source = rowIDs.firstIndex(of: uuid) else { return false }
            moveItem(from: source, into: id)
            return true
        } isTargeted: { targeted in
            if targeted { dropGroup = id }
            else if dropGroup == id { dropGroup = nil }
        })
    }

    @inline(never)
    private func makeIconMenu(_ icon: String, help: String, items: AnyView) -> AnyView {
        AnyView(Menu { items } label: {
            settingsSymbol(icon, font: .system(size: 11, weight: .medium), style: .secondary)
                .frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize().help(help).accessibilityLabel(help))
    }

    private func iconMenu(_ icon: String, help: String, @ErasedViewBuilder content: () -> AnyView) -> AnyView {
        makeIconMenu(icon, help: help, items: content())
    }

    @inline(never)
    private func groupAddButton(groupID: String, title: String) -> AnyView {
        AnyView(NativeMetricMenuButton(openMenu: { view in
            showMetricMenu(from: view, primary: MetricMenuTarget(id: groupID, title: title, isNew: false))
        }) { open in
            EditorIconButton(systemName: "plus", help: L("添加指标到此分组"), action: open)
                .accessibilityLabel(L("添加指标到此分组"))
        })
    }

    @inline(never)
    private func moveMenu(_ index: Int, group: MenuBarSlotSpec) -> AnyView {
        let main = MenuBarGrouping.main
        let extras = slots.filter { $0.slotID != main }
        let mainTitle = slots.first { $0.slotID == main }?.title ?? L("主分组")
        let selection = Binding(get: { group.slotID }, set: { id in
            if id != group.slotID { moveItem(from: index, into: id) }
        })
        return iconMenu("square.grid.2x2", help: L("分组")) {
            Picker(L("分组"), selection: selection) {
                Text(mainTitle).tag(main)
                ForEach(extras, id: \.slotID) { Text($0.title).tag($0.slotID) }
            }.pickerStyle(.inline).labelsHidden()
            if let nextGroupID {
                Divider()
                Button(L("移至新分组")) { moveItem(from: index, into: nextGroupID) }
            }
        }
    }

    @inline(never)
    private func groupRows(_ group: MenuBarSlotSpec, entries: [Entry], ids: [UUID]) -> AnyView {
        let pairs = group.networkPairs
        // Inserting the runner can shift every metric's index.
        let rows = group.indices.compactMap { index -> (index: Int, id: UUID)? in
            guard entries.indices.contains(index) else { return nil }
            return (index, ids[index])
        }
        return AnyView(ForEach(rows, id: \.id) { row in
            let i = row.index
            let rowID = row.id
            erasedGroup {
                let key = entries[i]["metric"] as? String ?? ""
                let name = key == Config.Menu.Item.runnerMetric ? L("动态图标") : MetricFormat.label(key).name
                itemCard(i, id: rowID, key: key, name: name, row: entries[i], group: group)
                    .transition(PanelMotion.card(reduced: reduced))
                    .settingsReorderable(
                        id: rowID,
                        payload: rowID.uuidString,
                        dragTitle: name,
                        elevated: expandedID == rowID,
                        dropTarget: $dropTargetID,
                        allPayloads: { ids.map(\.uuidString) },
                        onMove: { moveItem(from: $0, into: group.slotID, before: $1) }
                    )
                if let pair = pairs.first(where: { $0.lead == i }) {
                    networkPairConnector(pair)
                }
            }
        })
    }

    private func showMetricMenu(from view: NSView?, primary: MetricMenuTarget, others: [MetricMenuTarget] = [],
                                showHeader: Bool = true) {
        NativeMetricMenuPresenter.popUp(
            from: view, primary: primary, others: others, showPrimaryHeader: showHeader,
            rows: rows, onSelect: addMetric
        )
    }

    private func bottomMenuTargets() -> (primary: MetricMenuTarget, others: [MetricMenuTarget]) {
        var existing = slots
            .filter { !$0.indices.isEmpty }
            .map { MetricMenuTarget(id: $0.slotID, title: $0.title, isNew: false) }
        if existing.isEmpty {
            existing.append(MetricMenuTarget(id: MenuBarGrouping.main, title: L("主分组"), isNew: false))
        }
        if let pending = pendingGroupID, !existing.contains(where: { $0.id == pending }) {
            let primary = MetricMenuTarget(id: pending, title: L("新分组"), isNew: true)
            return (primary, existing)
        }
        // Default to the last group in the list; expose earlier groups + optional new group under "other groups".
        let primary = existing.removeLast()
        var others = existing
        if hasRows, let nextID = nextGroupID,
           nextID != primary.id, !others.contains(where: { $0.id == nextID }) {
            others.append(MetricMenuTarget(id: nextID, title: L("新分组"), isNew: true))
        }
        return (primary, others)
    }

    @inline(never)
    private func addMetricBar() -> AnyView {
        return AnyView(erasedHStack(spacing: 6) {
            NativeMetricMenuButton(openMenu: { view in
                let targets = bottomMenuTargets()
                showMetricMenu(from: view, primary: targets.primary, others: targets.others,
                               showHeader: slots.count > 1 || pendingGroupID != nil)
            }) { open in
                ActionButton(title: L("添加项目"), icon: "plus.circle.fill", prominent: true, action: open)
            }
            if hasRows, pendingGroupID == nil, let nextGroupID {
                ActionButton(title: L("新建分组"), icon: "rectangle.stack.badge.plus") {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { pendingGroupID = nextGroupID }
                }
            }
            Spacer(minLength: 0)
            if compactMain {
                SettingsInspectorButton(expanded: false, help: L("分组设置")) {
                    toggleGroup(MenuBarGrouping.main)
                }
                .accessibilityLabel(L("分组设置"))
            }
        }
        .padding(.top, 2))
    }

    func resolvedStacked(for row: Entry) -> Bool {
        let custom = (row["layout"] as? String)?.lowercased()
        if custom == "stacked" { return true }
        if custom == "single" { return false }
        let id = row["group"] as? String ?? MenuBarGrouping.main
        return slots.first { $0.slotID == id }?.config.layout == "stacked"
    }

    func networkPair(for index: Int) -> MenuBarSlotSpec.NetworkPair? {
        guard let group = slots.first(where: { $0.indices.contains(index) }) else { return nil }
        let pairs = group.networkPairs
        return pairs.first { $0.paired && $0.tail == index }
            ?? pairs.first { $0.lead == index } ?? pairs.first { $0.tail == index }
    }

    func swapNetworkPair(_ pair: MenuBarSlotSpec.NetworkPair) {
        var copy = rows
        var ids = resolvedIDs(for: copy.count)
        guard copy.indices.contains(pair.lead), copy.indices.contains(pair.tail) else { return }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            copy.swapAt(pair.lead, pair.tail)
            ids.swapAt(pair.lead, pair.tail)
            rowIDs = ids
            write(copy)
        }
    }

    func setNetworkPair(_ paired: Bool, pair: MenuBarSlotSpec.NetworkPair) {
        var copy = rows
        guard copy.indices.contains(pair.lead), copy.indices.contains(pair.tail) else { return }
        if paired {
            // When selecting the middle link of an alternating run, prevent its left neighbor winning.
            if let group = slots.first(where: { $0.indices.contains(pair.lead) }),
               let previous = group.networkPairs.first(where: { $0.tail == pair.lead }),
               !group.networkPairs.contains(where: { $0.paired && $0.tail == previous.lead }) {
                copy[previous.lead]["pairNetwork"] = false
            }
            copy[pair.lead].removeValue(forKey: "pairNetwork")
            copy[pair.tail].removeValue(forKey: "pairNetwork")
        } else {
            copy[pair.lead]["pairNetwork"] = false
            copy[pair.tail]["pairNetwork"] = false
        }
        withAnimation(PanelMotion.snappy(reduced: reduced)) { write(copy) }
    }

    @inline(never)
    private func networkPairConnector(_ pair: MenuBarSlotSpec.NetworkPair) -> AnyView {
        let paired = pair.paired
        let line = Rectangle()
            .fill(paired ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.08))
            .frame(height: 0.75)
        return AnyView(erasedHStack(spacing: 6) {
            line
            Button {
                setNetworkPair(!paired, pair: pair)
            } label: {
                erasedHStack(spacing: 4) {
                    Image(systemName: paired ? "link" : "arrow.left.and.right")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(paired ? L("上下行已合并，点击拆分") : L("上下行已拆分，点击合并"))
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
    private func itemCard(_ i: Int, id rowID: UUID, key: String, name: String, row: Entry, group: MenuBarSlotSpec) -> ItemCard {
        let runner = key == Config.Menu.Item.runnerMetric
        let expanded = !runner && expandedID == rowID
        return ItemCard(
            expanded: expanded,
            dropTargeted: dropTargetID == rowID,
            header: { itemCardHeader(i, id: rowID, key: key, name: name, row: row, expanded: expanded, group: group) },
            drawer: runner ? nil : { itemInspector(i, row: row) }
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
            pills.append(("gr", parts.joined(separator: " "), .purple))
        }
        return pills
    }

    @inline(never)
    private func itemCardHeader(_ i: Int, id rowID: UUID, key: String, name: String, row: Entry, expanded: Bool, group: MenuBarSlotSpec) -> AnyView {
        let runner = key == Config.Menu.Item.runnerMetric
        return AnyView(erasedHStack(spacing: 7) {
            SettingsDragHandle(help: L("拖拽调整顺序"))
            if runner {
                RunnerItemLabel(draft: draft, name: name)
                Spacer(minLength: 4)
            } else {
                Circle()
                    .fill(TickerMeta.metricColor(for: key))
                    .frame(width: 7, height: 7)
                itemCardTitleButton(id: rowID, name: name, pills: itemCardPills(key: key, row: row), expanded: expanded)
            }
            itemCardActions(i, id: rowID, expanded: expanded, group: group, runner: runner)
                .fixedSize()
        }
        .padding(horizontal: 9, vertical: 7))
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
                    .layoutPriority(1)
                ViewThatFits(in: .horizontal) {
                    erasedHStack(spacing: 5) {
                        ForEach(pills, id: \.id) { pill in
                            StatusPill(text: pill.text, color: pill.color)
                                .transition(PanelMotion.badge(reduced: reduced))
                        }
                    }
                    if let first = pills.first { StatusPill(text: first.text, color: first.color) }
                    Color.clear.frame(width: 0, height: 0)
                }
                Spacer(minLength: 4)
            }
            .animation(PanelMotion.micro(reduced: reduced), value: pills.map(\.id))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(pills.isEmpty ? name : L("%@（%@）", name, pills.map(\.text).joined(separator: " "))))
    }

    @inline(never)
    private func itemCardActions(_ i: Int, id rowID: UUID, expanded: Bool, group: MenuBarSlotSpec, runner: Bool) -> AnyView {
        erasedHStack(spacing: 3) {
            ReorderStepButtons(index: group.indices.firstIndex(of: i) ?? 0, total: group.indices.count) { source, destination in
                let before = destination > source ? destination + 1 : destination
                let target = group.indices.indices.contains(before) ? group.indices[before] : nil
                moveItem(from: i, into: group.slotID, before: target)
            }
            moveMenu(i, group: group)
            if runner {
                EditorIconButton(systemName: "eye.slash", help: L("关闭动态图标")) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { RunnerDraftStore(draft: draft).setEnabled(false) }
                }
                .accessibilityLabel(L("关闭动态图标"))
            } else {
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
            }
        }
    }
}

private struct RunnerItemLabel: View {
    let draft: SettingsDraft
    let name: String

    var body: some View {
        let style = RunnerStyle(rawValue: RunnerDraftStore(draft: draft).style) ?? .cat
        settingsSymbol(style.symbol, font: .system(size: 12), tint: .accentColor)
        settingsText(name, font: .system(size: 12, weight: .medium), style: .primary, lineLimit: 1)
        StatusPill(text: style.title, color: .accentColor)
    }
}

private struct ItemCard: View {
    let expanded: Bool
    let dropTargeted: Bool
    let header: () -> AnyView
    let drawer: (() -> AnyView)?
    @State private var hovered = false
    @State private var loaded = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        if loaded || drawer == nil || expanded || dropTargeted || voiceOver {
            makeExpandableSettingsCard(
                expanded: expanded, hovered: hovered && !expanded, dropTargeted: dropTargeted, reduced: reduced,
                header: header().settingsScrollHover(isHovered: $hovered), drawer: drawer
            )
            .onAppear { loaded = true }
        } else {
            // Reserve the inspector button and vertical padding. Once loaded,
            // keep the header so scrolling back doesn't rebuild its controls.
            Color.clear.frame(height: 22 + 2 * 7)
                .onGeometryChange(for: Bool.self) { geometry in
                    guard let viewport = geometry.bounds(of: .scrollView) else { return true }
                    return viewport.insetBy(dx: 0, dy: -160).intersects(CGRect(origin: .zero, size: geometry.size))
                } action: { nearby in
                    if nearby { loaded = true }
                }
        }
    }
}

private struct GroupHighlight: ViewModifier {
    let samples: PreviewSampleModel
    let id: String
    let compact: Bool
    let targeted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> AnyView {
        let highlight = targeted || samples.highlights(id)
        let hover = Binding(get: { samples.hoveredSlotID == id }, set: { samples.hoverSlot(id, over: $0) })
        return AnyView(content
            .background(RoundedCardSurface(
                radius: 10, fill: compact ? .clear : Color.primary.opacity(0.035),
                stroke: highlight ? Color.accentColor.opacity(targeted ? 1 : 0.68) : Color.primary.opacity(compact ? 0 : 0.10),
                lineWidth: targeted ? 1.5 : 1
            ).animation(PanelMotion.micro(reduced: reduced), value: highlight))
            .padding(compact ? -3 : 0)
            .contentShape(Rectangle())
            .onEnvironmentScrollHover(id: id, isHovered: hover))
    }
}

private struct GroupWidthLabel: View {
    let samples: PreviewSampleModel
    let id: String
    let runnerOnly: Bool

    var body: some View {
        if let width = samples.slotWidths[id] {
            let estimate = L("约 %d pt", Int(width.rounded()))
            if runnerOnly {
                StatusPill(text: estimate)
            } else {
                settingsText(estimate, font: .system(size: 10.5, weight: .medium).monospacedDigit(), style: .secondary, lineLimit: 1)
            }
        }
    }
}
