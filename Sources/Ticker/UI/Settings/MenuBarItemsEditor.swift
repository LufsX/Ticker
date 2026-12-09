import AppKit
import SwiftUI

func syncStableUUIDs(_ current: [UUID], count: Int) -> [UUID] {
    if current.count == count { return current }
    if current.count > count { return Array(current.prefix(count)) }
    return current + (0..<(count - current.count)).map { _ in UUID() }
}

struct EditorIconButton: View {
    let systemName: String
    let help: String
    var disabled = false
    var destructive = false
    let action: () -> Void

    @inline(never)
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.35) : (destructive ? Color.red.opacity(0.8) : Color.secondary))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }
}

struct SettingsDivider: View {
    var opacity: Double = 0.45

    @inline(never)
    var body: some View {
        Divider().opacity(opacity)
    }
}

struct SettingsSwitch: View {
    @Binding var isOn: Bool
    var mini: Bool = true
    var accessibilityLabel: String? = nil

    @inline(never)
    var body: AnyView {
        let toggle = Toggle("", isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(mini ? .mini : .small)
        if let accessibilityLabel {
            return AnyView(toggle.accessibilityLabel(accessibilityLabel))
        }
        return AnyView(toggle)
    }
}

struct SettingsChevron: View {
    let expanded: Bool
    var size: CGFloat = 10
    var color: Color? = nil
    var width: CGFloat? = nil
    var height: CGFloat? = nil

    @inline(never)
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(color ?? (expanded ? Color.accentColor : Color.secondary))
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .frame(width: width, height: height)
    }
}

struct SettingsDragHandle: View {
    let help: String
    var size: CGFloat = 10.5

    @inline(never)
    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: size))
            .foregroundStyle(.tertiary)
            .help(help)
    }
}

struct SettingsInspectorButton: View {
    let expanded: Bool
    let help: String
    let action: () -> Void

    @inline(never)
    var body: some View {
        Button(action: action) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(expanded ? Color.accentColor : Color.secondary)
                .frame(width: 22, height: 22)
                .background(expanded ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct SettingsFieldLabel: View {
    let title: String
    let width: CGFloat
    var size: CGFloat = 11
    var weight: Font.Weight = .regular

    @inline(never)
    var body: some View {
        Text(title)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(.secondary)
            .frame(width: width, alignment: .leading)
    }
}

struct SettingsNumberField: View {
    let placeholder: String
    @Binding var text: String
    var width: CGFloat = 48

    @inline(never)
    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.roundedBorder)
            .frame(width: width)
            .monospacedDigit()
    }
}

struct MetricOperatorPicker: View {
    @Binding var selection: String

    @inline(never)
    var body: some View {
        Picker(L("条件"), selection: $selection) {
            ForEach([">", ">=", "==", "!=", "<=", "<"], id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden()
        .frame(width: 62)
    }
}

struct SettingsDurationControls: View {
    @Binding var value: Double
    let fieldWidth: CGFloat
    let hint: String
    var hintFont: Font = .caption2
    var spacing: CGFloat = 5

    @inline(never)
    var body: some View {
        HStack(spacing: spacing) {
            DoubleTextField(placeholder: "0", value: $value, width: fieldWidth)
            Stepper("", value: $value, in: 0...3600, step: 5).labelsHidden()
            Text(hint).font(hintFont).foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Menu Bar Items Editor (Drag Reorder + Expandable Style Inspector)

struct MenuBarItemsEditor: View {
    @Binding var value: Any
    let isStacked: Bool

    @State private var rowIDs: [UUID] = []
    @State private var expandedID: UUID?
    @State private var hoveredID: UUID?
    @State private var dropTargetID: UUID?
    @Environment(\.accessibilityReduceMotion) var reduced
    @Environment(\.scrollRowHoverTracker) private var scrollTracker

    typealias Entry = [String: Any]
    private static let candidateMetrics: [String] = [
        "cpu.usage", "mem.pct", "temp.cpu", "net.down", "net.up",
        "gpu.usage", "power.total", "battery.pct", "disk.free", "gpu.mem.inUse",
        "temp.gpu", "fan.rpm", "mem.used", "swap.used", "disk.io", "cpu.freq", "gpu.freq",
    ]
    private static var quickMetrics: [String] {
        candidateMetrics.prefix(10).filter { ConfigFile.isKnownMetric($0) }
    }

    private func nextUnusedMetric(excluding existing: Set<String>) -> String {
        if let hit = Self.candidateMetrics.first(where: { !existing.contains($0) && ConfigFile.isKnownMetric($0) }) {
            return hit
        }
        for group in TickerMeta.metricGroups(includeCores: false) {
            if let hit = group.keys.first(where: { !existing.contains($0) && ConfigFile.isKnownMetric($0) }) {
                return hit
            }
        }
        return "cpu.usage"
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
        var ids = resolvedIDs(for: copy.count)
        guard copy.indices.contains(source), copy.indices.contains(destination), source != destination else { return }
        let moved = copy.remove(at: source)
        let movedID = ids.remove(at: source)
        copy.insert(moved, at: destination)
        ids.insert(movedID, at: destination)
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            rowIDs = ids
            write(copy)
        }
    }

    private func removeItem(at index: Int) {
        var copy = rows
        var ids = resolvedIDs(for: copy.count)
        guard copy.indices.contains(index) else { return }
        let removedID = ids[index]
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            copy.remove(at: index)
            ids.remove(at: index)
            if expandedID == removedID { expandedID = nil }
            rowIDs = ids
            write(copy)
        }
    }

    private func duplicateItem(at index: Int) {
        var copy = rows
        var ids = resolvedIDs(for: copy.count)
        guard copy.indices.contains(index) else { return }
        let newID = UUID()
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            copy.insert(copy[index], at: index + 1)
            ids.insert(newID, at: index + 1)
            rowIDs = ids
            expandedID = newID
            write(copy)
        }
    }

    private func addMetric(_ key: String) {
        var ids = resolvedIDs(for: rows.count)
        let newID = UUID()
        ids.append(newID)
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            rowIDs = ids
            write(rows + [["metric": key]])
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

        return AnyView(AnyView(VStack(alignment: .leading, spacing: 6) {
            if currentRows.isEmpty {
                EmptyStateView(
                    icon: "menubar.rectangle",
                    title: L("暂无显示项目"),
                    detail: L("点击下方添加指标")
                )
            } else {
                ForEach(currentRows.indices, id: \.self) { i in
                    let rowID = ids[i]
                    itemCard(i, id: rowID, row: currentRows[i], total: currentRows.count)
                        .id(rowID)
                        .zIndex(expandedID == rowID || dropTargetID == rowID ? 2 : 0)
                        .transition(PanelMotion.card(reduced: reduced))
                        .draggable(rowID.uuidString) {
                            settingsDragPill(MetricFormat.label(currentRows[i]["metric"] as? String ?? "").name)
                        }
                        .dropDestination(for: String.self) { payloads, _ in
                            handleDrop(payloads, onto: rowID)
                        } isTargeted: { targeted in
                            dropTargetID = targeted ? rowID : (dropTargetID == rowID ? nil : dropTargetID)
                        }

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
    private func handleDrop(_ payloads: [String], onto rowID: UUID) -> Bool {
        dropTargetID = nil
        let currentIDs = resolvedIDs(for: rows.count)
        guard let payload = payloads.first,
              let sourceID = UUID(uuidString: payload),
              let source = currentIDs.firstIndex(of: sourceID),
              let dest = currentIDs.firstIndex(of: rowID) else { return false }
        moveItem(from: source, to: dest)
        return true
    }

    @inline(never)
    private func addMetricBar(existingMetrics: Set<String>) -> AnyView {
        let suggested = Array(Self.quickMetrics.filter { !existingMetrics.contains($0) }.prefix(4))
        return AnyView(HStack(spacing: 6) {
            ActionButton(title: L("添加项目"), icon: "plus.circle.fill", prominent: true) {
                addMetric(nextUnusedMetric(excluding: existingMetrics))
            }

            if !suggested.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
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

    func isNetworkPaired(at index: Int, in list: [Entry]) -> Bool {
        guard canPairNetwork(at: index, in: list) else { return false }
        let aAllow = (list[index]["pairNetwork"] as? Bool) ?? true
        let bAllow = (list[index + 1]["pairNetwork"] as? Bool) ?? true
        return aAllow && bAllow
    }

    func networkPairLeadIndex(for index: Int, in list: [Entry]) -> Int? {
        if canPairNetwork(at: index, in: list) { return index }
        if index > 0 && canPairNetwork(at: index - 1, in: list) { return index - 1 }
        return nil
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
        return AnyView(HStack(spacing: 6) {
            line
            Button {
                setNetworkPair(!paired, at: leadIndex)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: paired ? "link" : "arrow.left.and.right")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(paired ? L("上下行已合并 · 点击拆分") : L("上下行已拆分 · 点击合并"))
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(paired ? Color.accentColor : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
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
        .padding(.horizontal, 12)
        .padding(.vertical, -1))
    }

    static func resolvedGraph(for row: Entry) -> MenuBarGraph {
        if let raw = (row["graph"] as? String)?.lowercased(), let g = MenuBarGraph(rawValue: raw) { return g }
        return (row["sparkline"] as? Bool) == true ? .sparkline : .none
    }

    @inline(never)
    private func itemCard(_ i: Int, id rowID: UUID, row: Entry, total: Int) -> CardBox {
        let key = row["metric"] as? String ?? ""
        let expanded = expandedID == rowID
        let isHovered = hoveredID == rowID && !expanded

        return CardBox(
            erasedRadius: 9,
            fill: expanded
                ? Color(nsColor: .controlBackgroundColor).opacity(0.92)
                : Color(nsColor: .controlBackgroundColor).opacity(isHovered ? 0.76 : 0.6),
            stroke: dropTargetID == rowID
                ? Color.accentColor
                : (expanded ? Color.accentColor.opacity(0.4) : Color.primary.opacity(isHovered ? 0.15 : 0.085)),
            lineWidth: dropTargetID == rowID ? 1.5 : 0.75,
            content: AnyView(AnyView(VStack(alignment: .leading, spacing: 0) {
                itemCardHeader(i, id: rowID, key: key, row: row, expanded: expanded, total: total)
                expandableCardDrawer(isExpanded: expanded) {
                    itemInspector(i, row: row)
                }
            })
            .animation(PanelMotion.micro(reduced: reduced), value: isHovered))
        )
    }

    @inline(never)
    private func itemCardPills(key: String, row: Entry) -> [(id: String, text: String, color: Color)] {
        let graph = Self.resolvedGraph(for: row)
        let template = Config.Menu.Item(metric: key, template: row["template"] as? String).displayTemplate
        let customLabel = row["label"] as? String
        let customUnit = row["unit"] as? String
        let customLayout = (row["layout"] as? String)?.lowercased()
        let customWeight = ((row["fontWeight"] as? String)?.lowercased()).flatMap(MenuBarFontWeight.init(rawValue:))

        var pills: [(id: String, text: String, color: Color)] = [("tpl", template, .secondary)]
        if let customLayout, customLayout == "single" || customLayout == "stacked" {
            pills.append(("lay", customLayout == "stacked" ? L("双行") : L("单行"), .orange))
        }
        if let customUnit { pills.append(("unit", customUnit, .blue)) }
        if let customWeight { pills.append(("w", customWeight.title, .indigo)) }
        if let customLabel {
            pills.append(("lbl", customLabel.isEmpty ? L("无标签") : customLabel, .teal))
        }
        if graph != .none {
            let isGrad = (row["gradient"] as? Bool) == true
            pills.append(("gr", isGrad ? "\(graph.title)·\(L("渐变"))" : graph.title, .purple))
        }
        return pills
    }

    @inline(never)
    private func itemCardHeader(_ i: Int, id rowID: UUID, key: String, row: Entry, expanded: Bool, total: Int) -> AnyView {
        let pills = itemCardPills(key: key, row: row)
        return AnyView(AnyView(HStack(spacing: 7) {
            SettingsDragHandle(help: L("拖拽调整顺序"))
            Circle()
                .fill(TickerMeta.metricColor(for: key))
                .frame(width: 7, height: 7)
            itemCardTitleButton(id: rowID, name: MetricFormat.label(key).name, pills: pills, expanded: expanded)
            itemCardActions(i, id: rowID, expanded: expanded, total: total)
        })
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .onHover { over in
            guard scrollTracker?.isScrolling != true else {
                if hoveredID == rowID { hoveredID = nil }
                return
            }
            hoveredID = over ? rowID : (hoveredID == rowID ? nil : hoveredID)
        })
    }

    @inline(never)
    private func itemCardTitleButton(id rowID: UUID, name: String, pills: [(id: String, text: String, color: Color)], expanded: Bool) -> AnyView {
        AnyView(Button {
            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                expandedID = expanded ? nil : rowID
            }
        } label: {
            HStack(spacing: 5) {
                Text(name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                ForEach(pills, id: \.id) { pill in
                    StatusPill(text: pill.text, color: pill.color)
                }
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain))
    }

    @inline(never)
    private func itemCardActions(_ i: Int, id rowID: UUID, expanded: Bool, total: Int) -> AnyView {
        AnyView(HStack(spacing: 3) {
            EditorIconButton(systemName: "chevron.up", help: L("上移"), disabled: i == 0) { moveItem(from: i, to: i - 1) }
            EditorIconButton(systemName: "chevron.down", help: L("下移"), disabled: i + 1 == total) { moveItem(from: i, to: i + 1) }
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
