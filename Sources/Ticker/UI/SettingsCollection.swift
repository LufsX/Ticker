import AppKit
import SwiftUI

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
        if rowIDs.count == count { return rowIDs }
        if rowIDs.count > count { return Array(rowIDs.prefix(count)) }
        return rowIDs + (0..<(count - rowIDs.count)).map { _ in UUID() }
    }

    private func syncIDs(for count: Int) {
        if rowIDs.count != count { rowIDs = resolvedIDs(for: count) }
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
                            HStack(spacing: 6) {
                                Image(systemName: "line.3.horizontal")
                                Text(MetricFormat.label(currentRows[i]["metric"] as? String ?? "").name)
                            }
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
                            StatusPill(text: graph.title, color: .purple)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 3) {
                    iconButton("chevron.up", help: L("上移"), disabled: i == 0) { moveItem(from: i, to: i - 1) }
                    iconButton("chevron.down", help: L("下移"), disabled: i + 1 == total) { moveItem(from: i, to: i + 1) }
                    iconButton("doc.on.doc", help: L("复制项目")) { duplicateItem(at: i) }
                    iconButton("trash", help: L("移除项目"), destructive: true) { removeItem(at: i) }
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
                        .background(Color.primary.opacity(0.025))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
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
                    HStack(spacing: 4) {
                        let choices: [(value: String?, title: String)] = [
                            (nil, L("跟随全局")),
                            ("single", L("单行")),
                            ("stacked", L("双行"))
                        ]
                        ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                            let active = (choice.value == nil && customLayout != "single" && customLayout != "stacked")
                                || (choice.value != nil && customLayout == choice.value)
                            FilterChipButton(title: choice.title, active: active, compact: true) {
                                withAnimation(PanelMotion.quick(reduced: reduced)) {
                                    mutate(at: i) { $0["layout"] = choice.value }
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }

                StagedDisclosure(isExpanded: itemIsStacked) {
                    FormRow(L("底部标签"), width: labelWidth) {
                        if row["label"] != nil {
                            TextField(L("留空隐藏"), text: Binding(
                                get: { row["label"] as? String ?? "" },
                                set: { text in mutate(at: i) { $0["label"] = text } }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5))
                        } else {
                            Text(MetricFormat.isNetworkRate(key) ? L("默认：合并网速") : L("默认：%@", labelMeta.caption))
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
                        Text("\(fontSize.formatted()) pt").tag(fontSize)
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
                    HStack(spacing: 4) {
                        ForEach(MenuBarGraph.allCases) { option in
                            FilterChipButton(title: option.title, active: graph == option, compact: true) {
                                withAnimation(PanelMotion.quick(reduced: reduced)) {
                                    mutate(at: i) { entry in
                                        entry["graph"] = option == .none ? nil : option.rawValue
                                        entry["sparkline"] = option == .sparkline
                                    }
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }

                StagedDisclosure(isExpanded: graph == .sparkline) {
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
                    .padding(.top, 6)
                }
            }
        }
    }

    private func iconButton(_ systemName: String, help: String, disabled: Bool = false, destructive: Bool = false, action: @escaping () -> Void) -> some View {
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

// MARK: - Thresholds & Visual Color Picker Editor

struct ThresholdsEditor: View {
    @Binding var value: Any
    @State private var newMetric = "temp.cpu"
    @Environment(\.accessibilityReduceMotion) private var reduced

    private typealias Entry = [String: Any]
    private var rules: [String: Entry] { value as? [String: Entry] ?? [:] }

    private func write(_ next: [String: Entry]) { value = next }

    private func updateRule(_ metric: String, _ body: (inout Entry) -> Void) {
        var copy = rules
        guard var rule = copy[metric] else { return }
        body(&rule)
        copy[metric] = rule
        write(copy)
    }

    var body: some View {
        let current = rules
        let sortedKeys = current.keys.sorted()

        VStack(alignment: .leading, spacing: 8) {
            if sortedKeys.isEmpty {
                Text(L("暂无阈值规则"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sortedKeys, id: \.self) { metric in
                    if let rule = current[metric] {
                        thresholdCard(metric: metric, rule: rule)
                    }
                }
            }

            HStack(spacing: 8) {
                CategorizedMetricPicker(label: L("指标"), selection: $newMetric, includeCores: false)
                    .labelsHidden()
                    .frame(maxWidth: 190)
                Button {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        var edited = current
                        let defaults: (Double, Double) = newMetric.hasPrefix("temp.") ? (70, 85) : (60, 85)
                        edited[newMetric] = [
                            "warn": defaults.0,
                            "crit": defaults.1,
                            "colors": [NSNull(), "#FF9F0A", "#FF453A"] as [Any]
                        ]
                        write(edited)
                    }
                } label: {
                    Label(L("添加阈值规则"), systemImage: "plus.circle.fill")
                }
                .buttonStyle(TickerButtonStyle(prominent: true))
                .disabled(current[newMetric] != nil)
            }
        }
    }

    private func thresholdCard(metric: String, rule: Entry) -> some View {
        let warn = rule["warn"] as? Double ?? 0
        let crit = rule["crit"] as? Double ?? 0
        let invalidOrder = warn > crit
        let unit = MetricFormat.parts(metric, 0).1

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle().fill(TickerMeta.metricColor(for: metric)).frame(width: 7, height: 7)
                Text(MetricFormat.label(metric).name)
                    .font(.system(size: 12, weight: .semibold))
                if !unit.isEmpty {
                    Text(L("原始单位：%@", unit))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button(role: .destructive) {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        var edited = rules
                        edited.removeValue(forKey: metric)
                        write(edited)
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.red.opacity(0.8))
                }
                .buttonStyle(.plain)
                .help(L("移除此阈值规则"))
            }

            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    Text(L("警告 ≥")).font(.system(size: 11.5)).foregroundStyle(.orange)
                    TextField("60", value: Binding(
                        get: { warn },
                        set: { v in updateRule(metric) { $0["warn"] = v } }
                    ), format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                    .monospacedDigit()
                }
                HStack(spacing: 5) {
                    Text(L("严重 ≥")).font(.system(size: 11.5)).foregroundStyle(.red)
                    TextField("85", value: Binding(
                        get: { crit },
                        set: { v in updateRule(metric) { $0["crit"] = v } }
                    ), format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                    .monospacedDigit()
                }
                Spacer()
            }

            if invalidOrder {
                Label(L("警告阈值须小于或等于严重阈值"), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            VStack(alignment: .leading, spacing: 6) {
                colorSlot(metric: metric, rule: rule, index: 0, title: L("正常"), defaultHex: "#34C759")
                colorSlot(metric: metric, rule: rule, index: 1, title: L("警告"), defaultHex: "#FF9F0A")
                colorSlot(metric: metric, rule: rule, index: 2, title: L("严重"), defaultHex: "#FF453A")
            }
        }
        .padding(9)
        .cardSurface(
            radius: 9,
            fill: Color(nsColor: .controlBackgroundColor).opacity(0.55),
            stroke: invalidOrder ? Color.red.opacity(0.45) : Color.primary.opacity(0.08)
        )
    }

    private func colorSlot(metric: String, rule: Entry, index: Int, title: String, defaultHex: String) -> some View {
        let colors = rule["colors"] as? [Any] ?? []
        let hex = colors.indices.contains(index) ? colors[index] as? String : nil

        func setHex(_ next: String?) {
            updateRule(metric) { entry in
                var list = entry["colors"] as? [Any] ?? []
                while list.count < 3 { list.append(NSNull()) }
                list[index] = next.map { $0 as Any } ?? NSNull()
                entry["colors"] = list
            }
        }

        return HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: L10n.resolved == .en ? 46 : 30, alignment: .leading)

            if let hex {
                ThresholdColorField(
                    hex: hex,
                    fallbackHex: defaultHex,
                    onChange: { setHex($0.isEmpty ? nil : $0) }
                )
                .frame(maxWidth: 145)
            } else {
                Text(L("跟随系统"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
            }

            Spacer(minLength: 4)

            Button(hex == nil ? L("自定义颜色") : L("恢复默认")) {
                setHex(hex == nil ? defaultHex : nil)
            }
            .font(.system(size: 10.5))
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
        }
    }
}

// MARK: - Unified Panel Cards Manager (Order + Visibility)

struct PanelCardsEditor: View {
    @Binding var cardsValue: Any
    @Binding var hiddenValue: Any
    @State private var dropTargetID: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var orderedCards: [String] {
        let configured = cardsValue as? [String] ?? Config.Panel().cards
        let allKnown = TickerMeta.cards.map(\.id)
        var seen = Set<String>()
        var result = configured.filter { seen.insert($0).inserted }
        for id in allKnown where seen.insert(id).inserted { result.append(id) }
        return result
    }

    private var hiddenSet: Set<String> {
        Set(hiddenValue as? [String] ?? [])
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

    private func moveCard(from source: Int, to destination: Int) {
        var list = orderedCards
        guard list.indices.contains(source), list.indices.contains(destination), source != destination else { return }
        let item = list.remove(at: source)
        list.insert(item, at: destination)
        // Preserve visibility of cards that were previously omitted from panel.cards by placing them in hiddenCards.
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

    var body: some View {
        let list = orderedCards
        VStack(alignment: .leading, spacing: 5) {
            ForEach(list, id: \.self) { id in
                let i = list.firstIndex(of: id) ?? 0
                let meta = TickerMeta.card(id)
                let visible = isVisible(id)
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)

                    SectionIconBadge(icon: meta.icon, tint: visible ? meta.tint : .secondary, size: 22)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(meta.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(visible ? .primary : .secondary)
                        if !meta.subtitle.isEmpty {
                            Text(meta.subtitle)
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 2) {
                        Button { moveCard(from: i, to: i - 1) } label: {
                            Image(systemName: "chevron.up").font(.system(size: 10)).frame(width: 20, height: 20)
                        }.buttonStyle(.plain).disabled(i == 0).foregroundStyle(i == 0 ? .quaternary : .secondary)
                        Button { moveCard(from: i, to: i + 1) } label: {
                            Image(systemName: "chevron.down").font(.system(size: 10)).frame(width: 20, height: 20)
                        }.buttonStyle(.plain).disabled(i + 1 == list.count).foregroundStyle(i + 1 == list.count ? .quaternary : .secondary)
                    }

                    Toggle("", isOn: Binding(get: { visible }, set: { setVisible(id, $0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .cardSurface(
                    radius: 8,
                    fill: Color(nsColor: .controlBackgroundColor).opacity(visible ? 0.65 : 0.30),
                    stroke: dropTargetID == id ? Color.accentColor : Color.primary.opacity(visible ? 0.08 : 0.04),
                    lineWidth: dropTargetID == id ? 1.5 : 0.75
                )
                .zIndex(dropTargetID == id ? 2 : 0)
                .draggable(id) {
                    Label(meta.title, systemImage: meta.icon)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                        .scaleEffect(0.82)
                }
                .dropDestination(for: String.self) { payloads, _ in
                    dropTargetID = nil
                    guard let sourceID = payloads.first,
                          let source = orderedCards.firstIndex(of: sourceID),
                          let dest = orderedCards.firstIndex(of: id) else { return false }
                    moveCard(from: source, to: dest)
                    return true
                } isTargeted: { targeted in
                    dropTargetID = targeted ? id : (dropTargetID == id ? nil : dropTargetID)
                }
            }
        }
    }
}

// MARK: - Curve Windows Chip Editor

struct HistoryCacheRow: View {
    let clear: () async throws -> Void
    @State private var sizeBytes: Int64?
    @State private var clearing = false
    @State private var failure: String?

    private var formattedSize: String? {
        guard let bytes = sizeBytes, bytes > 0 else { return nil }
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.0f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let formattedSize {
                HStack(spacing: 8) {
                    Text(L("本地缓存 %@", formattedSize))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    Button(L("清除缓存")) {
                        guard !clearing else { return }
                        clearing = true
                        failure = nil
                        Task { @MainActor in
                            defer { clearing = false }
                            do {
                                try await clear()
                                sizeBytes = nil
                            } catch {
                                failure = L("清除缓存失败：%@", error.localizedDescription)
                            }
                        }
                    }
                    .disabled(clearing)
                    .buttonStyle(TickerButtonStyle(destructive: true, mini: true))
                }
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task {
            let bytes = await Task.detached(priority: .utility) { MetricsStore.diskHistorySizeBytes() }.value
            if !Task.isCancelled { sizeBytes = bytes }
        }
    }
}

struct CurveWindowsEditor: View {
    @Binding var value: Any
    @State private var customInput = ""
    @Environment(\.accessibilityReduceMotion) private var reduced

    private static let presetSeconds: [Int] = [
        30, 60, 300, 900, 3600, 21600, 86400, 604800, 1209600, 2592000,
    ]

    private var windows: [Int] { value as? [Int] ?? [60, 300, 3600] }

    private func label(for sec: Int) -> String {
        L10n.duration(sec)
    }

    private func parseSeconds(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let multiplier: Int
        let numberPart: Substring
        if trimmed.hasSuffix("d") { multiplier = 86400; numberPart = trimmed.dropLast() }
        else if trimmed.hasSuffix("h") { multiplier = 3600; numberPart = trimmed.dropLast() }
        else if trimmed.hasSuffix("m") { multiplier = 60; numberPart = trimmed.dropLast() }
        else if trimmed.hasSuffix("s") { multiplier = 1; numberPart = trimmed.dropLast() }
        else { multiplier = 1; numberPart = trimmed[...] }
        guard let count = Int(numberPart), count > 0 else { return nil }
        let (total, overflow) = count.multipliedReportingOverflow(by: multiplier)
        guard !overflow, (1...HistoryWindows.maximum).contains(total) else { return nil }
        return total
    }

    private func add(_ sec: Int) {
        guard (1...HistoryWindows.maximum).contains(sec), !windows.contains(sec) else { return }
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            value = (windows + [sec]).sorted()
        }
    }

    private func remove(_ sec: Int) {
        guard windows.count > 1 else { return }
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            value = windows.filter { $0 != sec }
        }
    }

    var body: some View {
        let remainingPresets = Self.presetSeconds.filter { !windows.contains($0) }
        let parsedCustom = parseSeconds(customInput)
        VStack(alignment: .leading, spacing: 8) {
            FlowChipRow {
                ForEach(windows, id: \.self) { sec in
                    HStack(spacing: 4) {
                        Text(label(for: sec))
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                        if windows.count > 1 {
                            Button { remove(sec) } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.13), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 0.75))
                }
            }

            if !remainingPresets.isEmpty {
                FlowChipRow(spacing: 5) {
                    Text(L("快速添加")).font(.caption).foregroundStyle(.secondary).padding(.vertical, 2)
                    ForEach(remainingPresets, id: \.self) { sec in
                        Button("+ \(label(for: sec))") { add(sec) }
                            .buttonStyle(TickerButtonStyle(mini: true))
                    }
                }
            }

            HStack(spacing: 6) {
                TextField(L("自定义（如 12h、14d、30d）"), text: $customInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 195)
                    .onSubmit(commitCustom)
                Button(L("添加"), action: commitCustom)
                    .buttonStyle(TickerButtonStyle())
                    .disabled(parsedCustom.map { windows.contains($0) } ?? true)
            }
        }
    }

    private func commitCustom() {
        guard let sec = parseSeconds(customInput), !windows.contains(sec) else { return }
        add(sec)
        customInput = ""
    }
}

// MARK: - Excluded Ports Chip Editor

struct ExcludedPortsEditor: View {
    @Binding var value: Any
    @State private var input = ""
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var ports: [Int] { value as? [Int] ?? [] }

    private func addPort() {
        guard let port = Int(input.trimmingCharacters(in: .whitespaces)), (0...65535).contains(port) else { return }
        if !ports.contains(port) {
            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                value = (ports + [port]).sorted()
            }
        }
        input = ""
    }

    private func removePort(_ port: Int) {
        withAnimation(PanelMotion.snappy(reduced: reduced)) {
            value = ports.filter { $0 != port }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if ports.isEmpty {
                Text(L("暂无排除端口"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                FlowChipRow {
                    ForEach(ports, id: \.self) { port in
                        HStack(spacing: 4) {
                            Text(":\(port)")
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            Button { removePort(port) } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))
                    }
                }
            }

            HStack(spacing: 6) {
                TextField(L("输入端口号 (0–65535)"), text: $input)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 165)
                    .onSubmit(addPort)
                Button(L("添加排除"), action: addPort)
                    .buttonStyle(TickerButtonStyle())
                    .disabled(Int(input.trimmingCharacters(in: .whitespaces)).map { !(0...65535).contains($0) } ?? true)
            }
        }
    }
}

// MARK: - Alerts Rule Cards Editor

struct AlertsEditor: View {
    @Binding var value: Any
    @State private var rowIDs: [UUID] = []
    @Environment(\.accessibilityReduceMotion) private var reduced

    private typealias Entry = [String: Any]
    private var rules: [Entry] { value as? [Entry] ?? [] }

    private func resolvedIDs(for count: Int) -> [UUID] {
        if rowIDs.count == count { return rowIDs }
        if rowIDs.count > count { return Array(rowIDs.prefix(count)) }
        return rowIDs + (0..<(count - rowIDs.count)).map { _ in UUID() }
    }

    private func mutate(at i: Int, _ body: (inout Entry) -> Void) {
        var copy = rules
        guard copy.indices.contains(i) else { return }
        body(&copy[i])
        value = copy
    }

    private func remove(at i: Int) {
        var copy = rules
        var ids = resolvedIDs(for: copy.count)
        guard copy.indices.contains(i) else { return }
        withAnimation(PanelMotion.reorder(reduced: reduced)) {
            copy.remove(at: i)
            ids.remove(at: i)
            rowIDs = ids
            value = copy
        }
    }

    private func summary(for row: Entry) -> String {
        let metric = row["metric"] as? String ?? "cpu.usage"
        let op = row["op"] as? String ?? ">"
        let rawVal = row["value"]
        let valStr: String
        if metric == "mem.pressure", let text = rawVal as? String {
            switch text.lowercased() {
            case "normal": valStr = L("正常")
            case "warning": valStr = L("警告")
            case "critical": valStr = L("严重")
            default: valStr = text
            }
        } else {
            let unit = MetricFormat.parts(metric, 0).1
            valStr = "\(rawVal ?? "")\(unit.isEmpty ? "" : " " + unit)"
        }
        let duration = Int((row["for"] as? Double ?? 0).rounded())
        return L10n.alertSummary(metricName: MetricFormat.label(metric).name, op: op, value: valStr, durationSeconds: duration)
    }

    var body: some View {
        let list = rules
        let ids = resolvedIDs(for: list.count)
        VStack(alignment: .leading, spacing: 8) {
            if list.isEmpty {
                EmptyStateView(
                    icon: "bell.slash",
                    title: L("尚未设置告警规则"),
                    detail: L("当 CPU、温度或内存压力超过阈值时自动发出系统通知")
                )
            } else {
                ForEach(list.indices, id: \.self) { i in
                    let row = list[i]
                    let metric = row["metric"] as? String ?? "cpu.usage"
                    let isPressure = metric == "mem.pressure"

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "bell.badge.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                            Text(summary(for: row))
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(2)
                            Spacer()
                            Button(role: .destructive) { remove(at: i) } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.red.opacity(0.8))
                            }
                            .buttonStyle(.plain)
                            .help(L("删除规则"))
                        }

                        HStack(spacing: 6) {
                            CategorizedMetricPicker(label: L("指标"), selection: Binding(
                                get: { metric },
                                set: { next in
                                    mutate(at: i) { entry in
                                        entry["metric"] = next
                                        if next == "mem.pressure" {
                                            entry["op"] = "=="
                                            entry["value"] = "critical"
                                        } else if entry["value"] is String {
                                            entry["op"] = ">"
                                            entry["value"] = 85.0
                                        }
                                    }
                                }
                            ))
                            .labelsHidden()
                            .frame(maxWidth: 165)

                            Picker(L("条件"), selection: Binding(
                                get: { row["op"] as? String ?? ">" },
                                set: { op in mutate(at: i) { $0["op"] = op } }
                            )) {
                                ForEach([">", ">=", "==", "!=", "<=", "<"], id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            .frame(width: 62)

                            if isPressure {
                                Picker(L("等级"), selection: Binding(
                                    get: { (row["value"] as? String)?.lowercased() ?? "critical" },
                                    set: { level in mutate(at: i) { $0["value"] = level } }
                                )) {
                                    Text(L("正常")).tag("normal")
                                    Text(L("警告")).tag("warning")
                                    Text(L("严重")).tag("critical")
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                            } else {
                                TextField(L("触发值"), text: Binding(
                                    get: {
                                        if let num = row["value"] as? Double {
                                            return num.rounded() == num ? String(Int(num)) : String(num)
                                        }
                                        return String(describing: row["value"] ?? "")
                                    },
                                    set: { text in
                                        mutate(at: i) { $0["value"] = Double(text).map { $0 as Any } ?? text }
                                    }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 78)
                                .monospacedDigit()
                            }
                            Spacer(minLength: 0)
                        }

                        HStack(spacing: 6) {
                            Text(L("持续时间"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            let dur = row["for"] as? Double ?? 0
                            TextField("0", value: Binding(
                                get: { dur },
                                set: { next in mutate(at: i) { $0["for"] = max(0, next) } }
                            ), format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 58)
                            .monospacedDigit()
                            Stepper("", value: Binding(
                                get: { dur },
                                set: { next in mutate(at: i) { $0["for"] = max(0, next) } }
                            ), in: 0...3600, step: 5)
                            .labelsHidden()
                            Text(L("秒（0 表示立即触发）"))
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }

                        HStack(spacing: 10) {
                            HStack(spacing: 4) {
                                Text(L("冷却"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                let cooldown = row["cooldown"] as? Double ?? 0
                                TextField("0", value: Binding(
                                    get: { cooldown },
                                    set: { next in
                                        mutate(at: i) { entry in
                                            let v = min(86400, max(0, next))
                                            if v > 0 { entry["cooldown"] = v } else { entry.removeValue(forKey: "cooldown") }
                                        }
                                    }
                                ), format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 50)
                                .monospacedDigit()
                                Text(L("秒"))
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .help(L("持续满足条件时重复提醒的冷却秒数（0 表示仅提醒一次）"))

                            Toggle(L("恢复通知"), isOn: Binding(
                                get: { row["notifyRecovery"] as? Bool ?? false },
                                set: { on in mutate(at: i) { if on { $0["notifyRecovery"] = true } else { $0.removeValue(forKey: "notifyRecovery") } } }
                            ))
                            .toggleStyle(.checkbox)
                            .controlSize(.small)

                            Toggle(L("提示音"), isOn: Binding(
                                get: { row["sound"] as? Bool ?? false },
                                set: { on in mutate(at: i) { if on { $0["sound"] = true } else { $0.removeValue(forKey: "sound") } } }
                            ))
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(9)
                    .cardSurface(radius: 9, fill: Color(nsColor: .controlBackgroundColor).opacity(0.55), stroke: Color.primary.opacity(0.08))
                    .id(ids[i])
                }
            }

            Button {
                var ids = resolvedIDs(for: list.count)
                ids.append(UUID())
                withAnimation(PanelMotion.reorder(reduced: reduced)) {
                    rowIDs = ids
                    let entry: Entry = ["metric": "cpu.usage", "op": ">", "value": 90.0, "for": 30.0, "action": "notify"]
                    value = list + [entry]
                }
            } label: {
                Label(L("添加告警规则"), systemImage: "plus.circle.fill")
            }
            .buttonStyle(TickerButtonStyle(prominent: true))
        }
        .onAppear { if rowIDs.count != list.count { rowIDs = resolvedIDs(for: list.count) } }
        .onChange(of: list.count) { _, newCount in if rowIDs.count != newCount { rowIDs = resolvedIDs(for: newCount) } }
    }
}

// MARK: - On-Demand Font Family Picker (Avoids Eager 400-Font ATS Catalog Load)

struct FontFamilyPicker: View {
    @Binding var selection: String
    var allowInherit: Bool = false

    @State private var showBrowser = false
    @State private var search = ""
    @State private var allFamilies: [String] = []

    private static let curated = [
        "SF Mono", "Menlo", "Monaco", "Helvetica Neue", "Avenir Next", "PingFang SC", "DIN Alternate"
    ]

    private var presetValues: [String] {
        var list = ["System-Regular"] + Self.curated
        if allowInherit { list.insert("", at: 0) }
        return list
    }

    var body: some View {
        HStack(spacing: 4) {
            Picker(L("字体"), selection: $selection) {
                if allowInherit { Text(L("跟随默认字体")).tag("") }
                Text(L("系统字体")).tag("System-Regular")
                Divider()
                ForEach(Self.curated, id: \.self) { Text($0).tag($0) }
                if !presetValues.contains(selection), !selection.isEmpty {
                    Divider()
                    Text(selection == "System-Bold" ? L("系统字体（粗体）") : selection).tag(selection)
                }
            }
            .labelsHidden()

            Button {
                if allFamilies.isEmpty {
                    allFamilies = NSFontManager.shared.availableFontFamilies.sorted()
                }
                showBrowser.toggle()
            } label: {
                Image(systemName: "textformat")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help(L("浏览全部系统字体"))
            .popover(isPresented: $showBrowser, arrowEdge: .bottom) {
                FontBrowserPopover(
                    allFamilies: allFamilies,
                    selection: $selection,
                    search: $search,
                    onClose: { showBrowser = false }
                )
            }
        }
    }
}

// MARK: - On-Demand Swatch + ColorPicker Field

struct ThresholdColorField: View {
    let hex: String
    let fallbackHex: String
    let onChange: (String) -> Void

    @State private var showPalette = false
    private static let swatches = [
        "#34C759", "#30D158", "#0A84FF", "#64D2FF",
        "#FF9F0A", "#FFD60A", "#FF453A", "#BF5AF2",
        "#FFFFFF", "#8E8E93"
    ]

    var body: some View {
        let swatchColor = Color(hex: hex) ?? Color(hex: fallbackHex) ?? .accentColor
        HStack(spacing: 5) {
            Button {
                showPalette.toggle()
            } label: {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(swatchColor)
                    .frame(width: 22, height: 22)
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .help(L("选择颜色"))
            .popover(isPresented: $showPalette, arrowEdge: .bottom) {
                ColorPalettePopover(
                    hex: hex,
                    swatchColor: swatchColor,
                    swatches: Self.swatches,
                    onPick: { code in
                        onChange(code)
                        showPalette = false
                    },
                    onCustom: onChange
                )
            }

            TextField("#RRGGBB", text: Binding(
                get: { hex },
                set: onChange
            ))
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 10.5).monospaced())
            .accessibilityLabel(L("十六进制色值"))
        }
    }
}

private struct FontBrowserPopover: View {
    let allFamilies: [String]
    @Binding var selection: String
    @Binding var search: String
    let onClose: () -> Void

    @State private var revealed = false
    @State private var hovered: String?
    @Namespace private var hoverNS
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let matches = search.isEmpty ? allFamilies : allFamilies.filter { $0.localizedCaseInsensitiveContains(search) }
        VStack(alignment: .leading, spacing: 8) {
            TextField(L("搜索系统字体…"), text: $search)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(matches.enumerated()), id: \.element) { idx, family in
                        let isHovered = hovered == family
                        let isSelected = selection == family
                        Button {
                            selection = family
                            onClose()
                        } label: {
                            HStack {
                                Text(family).font(.system(size: 12))
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background {
                                if isHovered {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.primary.opacity(0.08))
                                        .matchedGeometryEffect(id: "font-hover-pill", in: hoverNS)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { over in
                            withAnimation(PanelMotion.quick(reduced: reduced)) {
                                if over { hovered = family } else if hovered == family { hovered = nil }
                            }
                        }
                        .opacity(revealed ? 1 : 0)
                        .animation(
                            reduced
                                ? PanelMotion.reduceMotionFade
                                : .easeOut(duration: 0.14).delay(Double(min(idx, 7)) * 0.02),
                            value: revealed
                        )
                    }
                }
            }
            .frame(width: 220, height: 220)
        }
        .padding(10)
        .scaleEffect(revealed || reduced ? 1 : 0.95, anchor: .top)
        .opacity(revealed ? 1 : 0)
        .focusEffectDisabled()
        .onAppear {
            withAnimation(PanelMotion.snappy(reduced: reduced)) { revealed = true }
        }
        .onDisappear { revealed = false; hovered = nil }
    }
}

private struct ColorPalettePopover: View {
    let hex: String
    let swatchColor: Color
    let swatches: [String]
    let onPick: (String) -> Void
    let onCustom: (String) -> Void

    @State private var revealed = false
    @State private var hoveredCode: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("常用告警色")).font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 6), count: 5), spacing: 6) {
                ForEach(Array(swatches.enumerated()), id: \.element) { idx, code in
                    let isSelected = hex.uppercased() == code
                    let isHovered = hoveredCode == code
                    Button {
                        onPick(code)
                    } label: {
                        Circle()
                            .fill(Color(hex: code) ?? .gray)
                            .frame(width: 20, height: 20)
                            .scaleEffect(isHovered && !reduced ? 1.12 : 1.0)
                            .overlay(Circle().strokeBorder(isSelected ? Color.primary : Color.primary.opacity(0.2), lineWidth: isSelected ? 2 : 0.75))
                    }
                    .buttonStyle(.plain)
                    .onHover { over in
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            hoveredCode = over ? code : (hoveredCode == code ? nil : hoveredCode)
                        }
                    }
                    .opacity(revealed ? 1 : 0)
                    .animation(
                        reduced
                            ? PanelMotion.reduceMotionFade
                            : .easeOut(duration: 0.13).delay(Double(idx) * 0.02),
                        value: revealed
                    )
                }
            }
            Divider()
            ColorPicker(L("更多颜色…"), selection: Binding(
                get: { swatchColor },
                set: { picked in if let out = picked.toHex() { onCustom(out) } }
            ), supportsOpacity: false)
            .font(.caption)
        }
        .padding(10)
        .frame(width: 164)
        .scaleEffect(revealed || reduced ? 1 : 0.94, anchor: .topLeading)
        .opacity(revealed ? 1 : 0)
        .focusEffectDisabled()
        .onAppear {
            withAnimation(PanelMotion.snappy(reduced: reduced)) { revealed = true }
        }
        .onDisappear { revealed = false; hoveredCode = nil }
    }
}

// MARK: - Simple Wrapping Flow Layout for Chips (macOS 14 Layout protocol)

struct FlowChipRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : x, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
