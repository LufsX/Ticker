import SwiftUI

/// Change individual fields so documents from newer versions retain their extra keys.
struct SettingsCollection: View {
    let key: String
    @Binding var value: Any
    @State private var newMetric = "cpu.usage"
    private typealias Entry = [String: Any]
    private static let cards = ["cpu", "gpu", "memory", "swap", "network", "thermal", "disk", "battery", "fan"]
    private static let metrics = (Array(ConfigFile.metrics) + (0..<ProcessInfo.processInfo.processorCount).map { "cpu.core.\($0)" }).sorted()
    private static let families = NSFontManager.shared.availableFontFamilies.sorted()

    private func read<T>(_ fallback: T) -> T {
        value as? T ?? fallback
    }
    private func write(_ value: Any) {
        self.value = value
    }
    private func entries<T>(_ fallback: [T], at i: Int, update: (inout T) -> Void) {
        var array = read(fallback)
        guard array.indices.contains(i) else { return }
        update(&array[i]); write(array)
    }
    private func field<T>(_ i: Int, _ name: String, _ fallback: T) -> Binding<T> {
        Binding(get: {
            let rows = read([Entry]()); return rows.indices.contains(i) ? rows[i][name] as? T ?? fallback : fallback
        }, set: { value in entries([Entry](), at: i) { $0[name] = value } })
    }
    private func actions<T>(_ i: Int, _ array: [T]) -> some View {
        HStack(spacing: 6) {
            Button { var a = array; a.swapAt(i, i-1); write(a) } label: { Image(systemName: "arrow.up") }.disabled(i == 0).help("上移")
            Button { var a = array; a.swapAt(i, i+1); write(a) } label: { Image(systemName: "arrow.down") }.disabled(i+1 == array.count).help("下移")
            Button { var a = array; a.remove(at: i); write(a) } label: { Image(systemName: "minus.circle") }.help("移除")
        }.buttonStyle(.borderless)
    }
    private func metricPicker(_ label: String, _ selection: Binding<String>) -> some View {
        Picker(label, selection: selection) {
            ForEach(Self.metrics.contains(selection.wrappedValue) ? Self.metrics : Self.metrics + [selection.wrappedValue], id: \.self) { Text(MetricFormat.label($0).name).tag($0) }
        }
    }
    private func metricSelection(_ i: Int, menu: Bool) -> Binding<String> {
        let metric = field(i, "metric", "cpu.usage")
        return Binding(get: { metric.wrappedValue }, set: { newKey in
            entries([Entry](), at: i) { row in
                if menu, let oldKey = row["metric"] as? String, let template = row["template"] as? String {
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
        })
    }
    private func optionalField<T: Equatable>(_ i: Int, _ name: String, inherit: T) -> Binding<T> {
        Binding(get: { field(i, name, inherit).wrappedValue }, set: { selection in
            entries([Entry](), at: i) { $0[name] = selection == inherit ? nil : selection }
        })
    }

    @ViewBuilder private func appearance(_ i: Int, _ row: Entry) -> some View {
        let key = row["metric"] as? String ?? ""
        let label = MetricFormat.label(key)
        let units = MetricFormat.unitChoices(for: key)
        let template = field(i, "template", MetricFormat.menuTemplate(for: key))
        DisclosureGroup("样式与格式") {
            Toggle("自定义底部标签", isOn: Binding(get: { row["label"] != nil }, set: { enabled in
                entries([Entry](), at: i) { $0["label"] = enabled ? label.caption : nil }
            })).accessibilityLabel("自定义底部标签")
            if row["label"] != nil {
                TextField("底部标签", text: field(i, "label", ""), prompt: Text("留空隐藏"))
            }
            let face = optionalField(i, "fontName", inherit: "")
            Picker("字体", selection: face) {
                Text("跟随默认字体").tag("")
                Text("系统常规").tag("System-Regular")
                Text("系统粗体").tag("System-Bold")
                ForEach(Self.families, id: \.self) { Text($0).tag($0) }
                if !["", "System-Regular", "System-Bold"].contains(face.wrappedValue), !Self.families.contains(face.wrappedValue) {
                    Text(face.wrappedValue).tag(face.wrappedValue)
                }
            }
            let pointSize = optionalField(i, "fontSize", inherit: 0.0)
            Picker("字号", selection: pointSize) {
                Text("跟随默认字号").tag(0.0)
                ForEach(6...16, id: \.self) { Text("\($0) pt").tag(Double($0)) }
                if pointSize.wrappedValue.rounded() != pointSize.wrappedValue {
                    Text("\(pointSize.wrappedValue.formatted()) pt").tag(pointSize.wrappedValue)
                }
            }.help("双行布局中，有底部标签的读数最高 12 pt，合并显示的网速最高 10 pt。")
            if let native = units.first {
                Picker("显示单位", selection: Binding(get: { row["unit"] as? String ?? native }, set: { selected in
                    entries([Entry](), at: i) { entry in
                        let old = entry["unit"] as? String ?? native
                        var format = template.wrappedValue
                        for token in ["{v}", "{min}", "{max}"] {
                            for space in ["", " "] {
                                format = format.replacingOccurrences(of: token + space + old, with: token + space + "{u}")
                            }
                        }
                        entry["template"] = format
                        entry["unit"] = selected == native ? nil : selected
                    }
                })) { ForEach(units, id: \.self) { Text($0).tag($0) } }
            }
            HStack {
                TextField("显示格式", text: Binding(get: {
                Config.Menu.Item(metric: key, template: template.wrappedValue).displayTemplate
                }, set: { template.wrappedValue = $0 }))
                if row["template"] != nil {
                    Button("恢复指标格式") { entries([Entry](), at: i) { $0.removeValue(forKey: "template") } }
                }
            }
            Text("{v} 数值　{u} 单位　{min} 最低　{max} 最高").font(.caption).foregroundStyle(.secondary)
            Toggle("迷你曲线", isOn: field(i, "sparkline", false))
            if row["sparkline"] as? Bool == true {
                TextField("曲线宽度", value: field(i, "sparkWidth", 24.0), format: .number)
            }
        }
    }
    private var itemRows: some View {
        let rows = read([Entry]()), menu = key == "menubar.items"
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(rows.indices, id: \.self) { i in
                HStack { metricPicker("指标", metricSelection(i, menu: menu)); actions(i, rows) }
                if menu {
                    appearance(i, rows[i])
                } else {
                    Picker("条件", selection: field(i, "op", ">")) { ForEach([">", ">=", "==", "!=", "<=", "<"], id: \.self) { Text($0) } }
                    TextField("触发值", text: Binding(get: { String(describing: rows[i]["value"] ?? "") }, set: { text in
                        entries([Entry](), at: i) { $0["value"] = Double(text).map { $0 as Any } ?? text }
                    }))
                    TextField("持续秒数", value: field(i, "for", 0.0), format: .number)
                }
                Divider()
            }
            Button(menu ? "添加显示项目" : "添加通知规则") {
                let entry: Entry = menu ? ["metric": "net.up"] : ["metric": "cpu.usage", "op": ">", "value": 90, "for": 30, "action": "notify"]
                write(rows + [entry])
            }
        }
    }
    private var cardRows: some View {
        let cards = read([String]())
        return VStack(alignment: .leading) {
            ForEach(cards.indices, id: \.self) { i in HStack { Text(cards[i]); Spacer(); actions(i, cards) } }
            Menu("添加卡片") { ForEach(Self.cards.filter { !cards.contains($0) }, id: \.self) { card in Button(card) { write(cards + [card]) } } }
        }
    }
    private var numberRows: some View {
        let numbers = read([Int]())
        return VStack(alignment: .leading) {
            ForEach(numbers.indices, id: \.self) { i in
                HStack {
                    TextField(key == "ports.excludePorts" ? "端口号" : "秒", value: Binding(get: { numbers[i] }, set: { value in entries([Int](), at: i) { $0 = value } }), format: .number.grouping(.never))
                    actions(i, numbers)
                }
            }
            Button(key == "ports.excludePorts" ? "添加排除端口" : "添加时间窗口") { write(numbers + [key == "ports.excludePorts" ? 3000 : 60]) }
        }
    }
    private func threshold(_ metric: String, update: (inout Entry) -> Void) {
        var rules = read([String: Entry]()); guard var rule = rules[metric] else { return }
        update(&rule); rules[metric] = rule; write(rules)
    }
    private var thresholdRows: some View {
        let rules = read([String: Entry]())
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(rules.keys.sorted(), id: \.self) { metric in
                HStack { Text(MetricFormat.label(metric).name); Spacer(); Button("移除") { var edited = rules; edited.removeValue(forKey: metric); write(edited) } }
                ForEach(["warn", "crit"], id: \.self) { name in
                    TextField(name == "warn" ? "警告阈值" : "严重阈值", value: Binding(get: { rules[metric]?[name] as? Double ?? 0 }, set: { value in threshold(metric) { $0[name] = value } }), format: .number)
                }
                ForEach(0..<3) { i in
                    TextField(["正常颜色", "警告颜色", "严重颜色"][i], text: Binding(get: {
                        let colors = rules[metric]?["colors"] as? [Any] ?? []; return colors.indices.contains(i) ? colors[i] as? String ?? "" : ""
                    }, set: { color in threshold(metric) {
                        var colors = $0["colors"] as? [Any] ?? []; while colors.count < 3 { colors.append(NSNull()) }
                        colors[i] = color.isEmpty ? NSNull() as Any : color; $0["colors"] = colors
                    } }), prompt: Text("#RRGGBB 或留空跟随系统"))
                }
                Divider()
            }
            HStack { metricPicker("指标", $newMetric); Button("添加阈值") {
                var edited = rules; edited[newMetric] = ["warn": 60, "crit": 85, "colors": [NSNull(), "#FF9F0A", "#FF453A"] as [Any]]; write(edited)
            }.disabled(rules[newMetric] != nil) }
        }
    }
    var body: some View {
        switch key {
        case "menubar.items", "alerts": itemRows
        case "menubar.thresholds": thresholdRows
        case "panel.cards", "panel.hiddenCards": cardRows
        default: numberRows
        }
    }
}
