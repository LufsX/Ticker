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

// MARK: - Menu Bar Items Editor (Drag Reorder + Expandable Style Inspector)

struct MenuBarItemsEditor: View {
    @Binding var value: Any
    let isStacked: Bool

    @State private var rowIDs: [UUID] = []
    @State private var expandedID: UUID?
    @State private var dropTargetID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private typealias Entry = [String: Any]
    private static let quickMetrics = ["cpu.usage", "gpu.usage", "mem.pct", "temp.cpu", "power.total", "net.up", "net.down", "battery.pct", "disk.free"]

    private var rows: [Entry] { value as? [Entry] ?? [] }

    private func resolvedIDs(for count: Int) -> [UUID] {
        syncStableUUIDs(rowIDs, count: count)
    }

    private func syncIDs(for count: Int) {
        guard rowIDs.count != count else { return }
        let next = resolvedIDs(for: count)
        if rowIDs.isEmpty {
            rowIDs = next
        } else {
            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                rowIDs = next
            }
        }
    }

    private func write(_ next: [Entry]) {
        value = next
    }

    private func mutate(at index: Int, _ body: (inout Entry) -> Void) {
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

    private func metricBinding(at index: Int) -> Binding<String> {
        Binding(
            get: { rows.indices.contains(index) ? rows[index]["metric"] as? String ?? "cpu.usage" : "cpu.usage" },
            set: { newKey in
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
        )
    }

    var body: some View {
        let currentRows = rows
        let ids = resolvedIDs(for: currentRows.count)
        let existingMetrics = Set(currentRows.compactMap { $0["metric"] as? String })
        let suggested = Self.quickMetrics.filter { !existingMetrics.contains($0) }.prefix(4)

        VStack(alignment: .leading, spacing: 6) {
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
                        .transition(.opacity.combined(with: reduced ? .identity : .scale(scale: 0.96)))
                        .draggable(rowID.uuidString) {
                            Label(MetricFormat.label(currentRows[i]["metric"] as? String ?? "").name, systemImage: "line.3.horizontal")
                                .font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                                .scaleEffect(0.82)
                        }
                        .dropDestination(for: String.self) { payloads, _ in
                            dropTargetID = nil
                            guard let payload = payloads.first,
                                  let sourceID = UUID(uuidString: payload),
                                  let source = resolvedIDs(for: rows.count).firstIndex(of: sourceID),
                                  let dest = resolvedIDs(for: rows.count).firstIndex(of: rowID) else { return false }
                            moveItem(from: source, to: dest)
                            return true
                        } isTargeted: { targeted in
                            dropTargetID = targeted ? rowID : (dropTargetID == rowID ? nil : dropTargetID)
                        }

                    if canPairNetwork(at: i, in: currentRows) {
                        networkPairConnector(at: i, rows: currentRows)
                    }
                }
            }

            HStack(spacing: 6) {
                Button {
                    addMetric("cpu.usage")
                } label: {
                    Label(L("添加项目"), systemImage: "plus.circle.fill")
                }
                .buttonStyle(TickerButtonStyle(prominent: true))

                if !suggested.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(Array(suggested), id: \.self) { key in
                                Button("+ \(MetricFormat.label(key).caption)") {
                                    addMetric(key)
                                }
                                .buttonStyle(TickerButtonStyle(mini: true))
                                .help(L("快速添加 %@", MetricFormat.label(key).name))
                            }
                        }
                    }
                }
            }
            .padding(.top, 2)
        }
        .onAppear { syncIDs(for: currentRows.count) }
        .onChange(of: currentRows.count) { _, newCount in syncIDs(for: newCount) }
    }

    private func resolvedStacked(for row: Entry) -> Bool {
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

    private func isNetworkPaired(at index: Int, in list: [Entry]) -> Bool {
        guard canPairNetwork(at: index, in: list) else { return false }
        let aAllow = (list[index]["pairNetwork"] as? Bool) ?? true
        let bAllow = (list[index + 1]["pairNetwork"] as? Bool) ?? true
        return aAllow && bAllow
    }

    private func networkPairLeadIndex(for index: Int, in list: [Entry]) -> Int? {
        if canPairNetwork(at: index, in: list) { return index }
        if index > 0 && canPairNetwork(at: index - 1, in: list) { return index - 1 }
        return nil
    }

    private func setNetworkPair(_ paired: Bool, at leadIndex: Int) {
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

    private func networkPairConnector(at leadIndex: Int, rows list: [Entry]) -> some View {
        let paired = isNetworkPaired(at: leadIndex, in: list)
        return HStack(spacing: 6) {
            Rectangle()
                .fill(paired ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.08))
                .frame(height: 0.75)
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
            Rectangle()
                .fill(paired ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.08))
                .frame(height: 0.75)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, -1)
    }

    private static func resolvedGraph(for row: Entry) -> MenuBarGraph {
        if let raw = (row["graph"] as? String)?.lowercased(), let g = MenuBarGraph(rawValue: raw) { return g }
        return (row["sparkline"] as? Bool) == true ? .sparkline : .none
    }

    private func itemCard(_ i: Int, id rowID: UUID, row: Entry, total: Int) -> some View {
        let key = row["metric"] as? String ?? ""
        let info = MetricFormat.label(key)
        let expanded = expandedID == rowID
        let graph = Self.resolvedGraph(for: row)
        let template = Config.Menu.Item(metric: key, template: row["template"] as? String).displayTemplate
        let customLabel = row["label"] as? String
        let customUnit = row["unit"] as? String
        let customLayout = (row["layout"] as? String)?.lowercased()
        let customWeight = ((row["fontWeight"] as? String)?.lowercased()).flatMap(MenuBarFontWeight.init(rawValue:))

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .help(L("拖拽调整顺序"))

                Circle()
                    .fill(TickerMeta.metricColor(for: key))
                    .frame(width: 7, height: 7)

                Button {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        expandedID = expanded ? nil : rowID
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(info.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        StatusPill(text: template, color: .secondary)
                        if let customLayout, customLayout == "single" || customLayout == "stacked" {
                            StatusPill(text: customLayout == "stacked" ? L("双行") : L("单行"), color: .orange)
                        }
                        if let customUnit { StatusPill(text: customUnit, color: .blue) }
                        if let customWeight { StatusPill(text: customWeight.title, color: .indigo) }
                        if let customLabel {
                            StatusPill(text: customLabel.isEmpty ? L("无标签") : customLabel, color: .teal)
                        }
                        if graph != .none {
                            let isGrad = (row["gradient"] as? Bool) == true
                            StatusPill(text: isGrad ? "\(graph.title)·\(L("渐变"))" : graph.title, color: .purple)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 3) {
                    EditorIconButton(systemName: "chevron.up", help: L("上移"), disabled: i == 0) { moveItem(from: i, to: i - 1) }
                    EditorIconButton(systemName: "chevron.down", help: L("下移"), disabled: i + 1 == total) { moveItem(from: i, to: i + 1) }
                    EditorIconButton(systemName: "doc.on.doc", help: L("复制项目")) { duplicateItem(at: i) }
                    EditorIconButton(systemName: "trash", help: L("移除项目"), destructive: true) { removeItem(at: i) }
                    Button {
                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                            expandedID = expanded ? nil : rowID
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(expanded ? Color.accentColor : Color.secondary)
                            .frame(width: 22, height: 22)
                            .background(expanded ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .help(expanded ? L("收起样式设置") : L("展开样式与格式"))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)

            StagedDisclosure(isExpanded: expanded) {
                VStack(alignment: .leading, spacing: 0) {
                    Divider().opacity(0.5).padding(.horizontal, 9)
                    itemInspector(i, row: row)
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
            fill: expanded ? Color(nsColor: .controlBackgroundColor).opacity(0.92) : Color(nsColor: .controlBackgroundColor).opacity(0.6),
            stroke: dropTargetID == rowID ? Color.accentColor : (expanded ? Color.accentColor.opacity(0.4) : Color.primary.opacity(0.085)),
            lineWidth: dropTargetID == rowID ? 1.5 : 0.75
        )
    }

    @ViewBuilder
    private func itemInspector(_ i: Int, row: Entry) -> some View {
        let key = row["metric"] as? String ?? ""
        let labelMeta = MetricFormat.label(key)
        let units = MetricFormat.unitChoices(for: key)
        let currentTemplate = Config.Menu.Item(metric: key, template: row["template"] as? String).displayTemplate

        let labelWidth: CGFloat = L10n.resolved == .en ? 72 : 68
        VStack(alignment: .leading, spacing: 9) {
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

            VStack(alignment: .leading, spacing: 5) {
                FormRow(L("显示格式"), width: labelWidth, spacing: 6) {
                    TextField(L("例如 {v}{u}"), text: Binding(
                        get: { currentTemplate },
                        set: { newText in mutate(at: i) { $0["template"] = newText } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5).monospaced())
                    if row["template"] != nil {
                        Button(L("恢复默认")) {
                            mutate(at: i) { $0.removeValue(forKey: "template") }
                        }
                        .buttonStyle(TickerButtonStyle())
                    }
                }
                HStack(spacing: 4) {
                    Text(L("插入占位符"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .frame(width: labelWidth, alignment: .leading)
                    ForEach([("{v}", L("值")), ("{u}", L("单位")), ("{min}", L("低")), ("{max}", L("高"))], id: \.0) { token, desc in
                        Button {
                            mutate(at: i) { entry in
                                let base = entry["template"] as? String ?? MetricFormat.menuTemplate(for: key)
                                entry["template"] = base + token
                            }
                        } label: {
                            Text("\(token) \(desc)")
                        }
                        .buttonStyle(TickerButtonStyle(mini: true))
                    }
                }
            }

            let customLayout = (row["layout"] as? String)?.lowercased()
            let itemIsStacked = customLayout == "stacked" ? true : (customLayout == "single" ? false : isStacked)

            VStack(alignment: .leading, spacing: 0) {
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
            }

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

            VStack(alignment: .leading, spacing: 0) {
                let graph = Self.resolvedGraph(for: row)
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
            }
        }
    }
}
