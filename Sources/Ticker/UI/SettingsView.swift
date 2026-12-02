import AppKit
import SwiftUI

private enum Input { case text, number, toggle, theme, collection, separator, layout }

private struct Field: Identifiable {
    let id: String, label: String, input: Input
    init(_ path: String, _ label: String, _ input: Input) {
        self.id = path
        self.label = label
        self.input = input
    }
}

private enum Page: String, CaseIterable {
    case general = "通用", sampling = "采样", menu = "菜单栏", panel = "面板", ports = "端口", alerts = "告警"
    var fields: [Field] {
        switch self {
        case .general: return [Field("theme", "外观", .theme), Field("hotkey", "全局快捷键（留空停用）", .text)]
        case .sampling: return [Field("sampling.active", "正常间隔（秒）", .number), Field("sampling.onBattery", "电池供电（秒）", .number), Field("sampling.panelOpen", "面板打开（秒）", .number), Field("sampling.idle", "空闲间隔（秒）", .number)]
        case .menu: return [Field("menubar.font.name", "默认字体", .text), Field("menubar.font.size", "默认字号（点）", .number), Field("menubar.layout", "排列方式", .layout), Field("menubar.separator", "分隔符", .separator),
                            Field("menubar.leftPadding", "左边距", .number), Field("menubar.rightPadding", "右边距", .number), Field("menubar.itemSpacing", "项目间距", .number),
                            Field("menubar.hideWhenIdle", "空闲时隐藏", .toggle), Field("menubar.items", "显示项目", .collection), Field("menubar.thresholds", "阈值与颜色", .collection)]
        case .panel: return [Field("panel.width", "面板宽度（点）", .number), Field("panel.cards", "卡片顺序", .collection), Field("panel.hiddenCards", "隐藏卡片", .collection), Field("panel.curveWindow", "曲线窗口（秒）", .collection)]
        case .ports: return [Field("ports.refresh", "刷新间隔（秒）", .number), Field("ports.showEstablished", "显示已建立的连接", .toggle), Field("ports.showListening", "显示监听端口", .toggle), Field("ports.confirmBeforeKill", "结束进程前确认", .toggle), Field("ports.gracefulFirst", "优先请求进程正常退出", .toggle), Field("ports.excludePorts", "排除端口", .collection)]
        case .alerts: return [Field("alerts", "告警规则", .collection)]
        }
    }
}

@MainActor
final class SettingsDraft: ObservableObject {
    private var baseline: Data?, document = [String: Any](), original = [String: Any]()
    @Published var values = [String: Any]()
    @Published var runtimeIssue: String?
    @Published var message = ""
    @Published var repair = false
    @Published var loaded = false
    var dirty: Bool { !(values as NSDictionary).isEqual(to: original) }

    func releaseSavedValues() {
        guard loaded, !dirty else { return }
        baseline = nil
        document = [:]
        original = [:]
        values = [:]
        loaded = false
    }

    func checkDisk() {
        do {
            let current = try ConfigFile.contents()
            guard !loaded || current != baseline else { return }
            if dirty {
                var detail = "磁盘配置已修改。当前编辑已保留，请复制所需内容后重新载入。"
                if let current {
                    do { _ = try ConfigFile.decode(current) }
                    catch { detail += " " + error.localizedDescription }
                }
                message = detail
            }
            else { load() }
        } catch { message = error.localizedDescription }
    }

    func load() {
        do {
            let disk = try ConfigFile.contents()
            let data = try disk ?? ConfigFile.defaults()
            var fields = [String: Any]()
            do {
                _ = try ConfigFile.decode(data)
                let object = try ConfigFile.document(data)
                for field in Page.allCases.flatMap(\.fields) {
                    let value = (object as NSDictionary).value(forKeyPath: field.id)
                    switch field.input {
                    case .collection: fields[field.id] = value
                    case .toggle: fields[field.id] = (value as? Bool) == true ? "true" : "false"
                    case .number: fields[field.id] = (value as? NSNumber)?.stringValue
                    case .theme, .text, .separator, .layout: fields[field.id] = value as? String
                    }
                }
                document = object
                repair = false
                message = ""
            } catch {
                fields = [:]
                repair = true
                message = "配置无法读取。可恢复默认设置，原文件会保留为备份。"
            }
            baseline = disk
            original = fields
            values = fields
            loaded = true
        } catch { message = error.localizedDescription }
    }

    func useStackedPreset() {
        let preset = Config.Menu()
        guard let encoded = try? JSONEncoder().encode(preset.items),
              let items = try? JSONSerialization.jsonObject(with: encoded) else { return }
        values["menubar.items"] = items
        values["menubar.font.name"] = preset.font.name
        values["menubar.font.size"] = String(preset.font.size)
        values["menubar.separator"] = preset.separator
        values["menubar.leftPadding"] = String(preset.leftPadding)
        values["menubar.rightPadding"] = String(preset.rightPadding)
        values["menubar.itemSpacing"] = String(preset.itemSpacing)
        values["menubar.layout"] = preset.layout
    }

    func save() -> Bool {
        do {
            var object = document
            func assign(_ value: Any, to path: ArraySlice<Substring>, in dict: inout [String: Any]) {
                guard let first = path.first else { return }
                let key = String(first)
                if path.count == 1 { dict[key] = value; return }
                var child = dict[key] as? [String: Any] ?? [:]
                assign(value, to: path.dropFirst(), in: &child)
                dict[key] = child
            }
            let data: Data
            if repair { data = try ConfigFile.defaults() }
            else {
                for field in Page.allCases.flatMap(\.fields) {
                    guard let entry = values[field.id] as? NSObject, !entry.isEqual(original[field.id]) else { continue }
                    let text = entry as? String ?? ""
                    let value: Any
                    switch field.input {
                    case .text, .theme, .separator, .layout: value = text
                    case .toggle: value = text == "true"
                    case .number:
                        guard let number = Double(text), number.isFinite else { throw ConfigFile.Problem(message: field.label + "需要有效数字。") }
                        value = number
                    case .collection: value = entry
                    }
                    assign(value, to: field.id.split(separator: ".")[...], in: &object)
                }
                data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            }
            try ConfigFile.save(data, replacing: baseline)
            baseline = data
            original = values
            load()
            if message.isEmpty { message = "已保存" }
            return true
        } catch let error as ConfigFile.Displaced {
            // Our write landed. Refresh the baseline and tell the parent to reload.
            load()
            message = [error.localizedDescription, message].filter { !$0.isEmpty }.joined(separator: " ")
            return true
        } catch { message = error.localizedDescription; return false }
    }
}

struct SettingsView: View {
    @ObservedObject var draft: SettingsDraft
    let onSaved: () -> Void
    @State private var page = Page.general
    @State private var confirmReload = false

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { draft.values[key] as? String ?? "" }, set: { draft.values[key] = $0 })
    }

    @ViewBuilder private func control(_ field: Field) -> some View {
        let value = binding(field.id)
        switch field.input {
        case .toggle:
            Toggle(field.label, isOn: Binding(get: { value.wrappedValue == "true" }, set: { value.wrappedValue = $0 ? "true" : "false" }))
        case .theme:
            Picker(field.label, selection: value) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("深色").tag("dark")
            }.pickerStyle(.segmented)
        case .number where field.id.hasPrefix("sampling."):
            LabeledContent(field.label) {
                TextField("0.25–60", text: value).labelsHidden().frame(width: 64)
                Stepper(field.label, value: Binding(get: { Double(value.wrappedValue) ?? 1 }, set: { value.wrappedValue = String($0) }), in: 0.25...60, step: 0.25)
                    .labelsHidden()
            }
        case .number where ["menubar.leftPadding", "menubar.rightPadding", "menubar.itemSpacing"].contains(field.id):
            LabeledContent(field.label) {
                Text(value.wrappedValue + " pt").monospacedDigit()
                Stepper(field.label, value: Binding(get: { Int(value.wrappedValue) ?? 1 },
                                                   set: { value.wrappedValue = String($0) }), in: 0...24).labelsHidden()
            }
        case .number, .text: TextField(field.label, text: value)
        case .layout:
            Picker(field.label, selection: value) {
                Text("双行标签").tag("stacked"); Text("单行").tag("single")
            }
        case .separator:
            Picker(field.label, selection: value) {
                Text("竖线 │").tag(" | "); Text("圆点 ·").tag(" · "); Text("空格").tag(" "); Text("无").tag("")
                if ![" | ", " · ", " ", ""].contains(value.wrappedValue) { Text(value.wrappedValue).tag(value.wrappedValue) }
            }
        case .collection:
            Section(field.label) { SettingsCollection(key: field.id, value: Binding(get: { draft.values[field.id] ?? [] }, set: { draft.values[field.id] = $0 })) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !draft.repair {
                Picker("设置类别", selection: $page) {
                    ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).padding()
            }
            Form {
                if !draft.repair {
                    if page == .menu { Button("使用 CPU、内存、温度与上下行双行预设") { draft.useStackedPreset() } }
                    ForEach(page.fields) { field in control(field) }
                }
            }.formStyle(.grouped).disabled(!draft.loaded)
            Divider()
            HStack {
                Text([draft.runtimeIssue, draft.message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).font(.callout).textSelection(.enabled)
                Spacer()
                Button("重新载入") { if draft.dirty { confirmReload = true } else { draft.load() } }
                Button(draft.repair ? "恢复默认设置" : "保存") { if draft.save() { onSaved() } }.keyboardShortcut("s").disabled(!draft.dirty && !draft.repair)
            }.padding()
        }
        .alert("放弃当前编辑并重新载入？", isPresented: $confirmReload) {
            Button("取消", role: .cancel) {}
            Button("放弃编辑", role: .destructive) { draft.load() }
        }
    }
}
