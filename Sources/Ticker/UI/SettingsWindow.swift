import AppKit
import SwiftUI

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    var onSaved: (() -> Void)?
    private let draft = SettingsDraft()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let view = SettingsView(draft: draft) { [weak self] in self?.onSaved?() }
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Ticker 设置"
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            window.setContentSize(NSSize(width: 600, height: 540))
            window.delegate = self
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        configurationChanged()
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidDeminiaturize(_ notification: Notification) { configurationChanged() }

    func setRuntimeIssue(_ issue: String?) {
        guard let window, window.isVisible, !window.isMiniaturized else { return }
        draft.runtimeIssue = issue
    }
    func configurationChanged() {
        guard let window, window.isVisible, !window.isMiniaturized else { return }
        draft.checkDisk()
    }
}

private enum Input { case text, number, toggle, theme, json }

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
        case .general: return [Field("theme", "外观", .theme), Field("hotkey", "全局快捷键（留空停用）", .text), Field("version", "配置版本", .number)]
        case .sampling: return [Field("sampling.active", "正常间隔（秒）", .number), Field("sampling.onBattery", "电池供电（秒）", .number), Field("sampling.panelOpen", "面板打开（秒）", .number), Field("sampling.idle", "空闲间隔（秒）", .number)]
        case .menu: return [Field("menubar.font.name", "字体名称", .text), Field("menubar.font.size", "字号（点）", .number), Field("menubar.separator", "分隔符", .text), Field("menubar.compact", "紧凑排列", .toggle), Field("menubar.hideWhenIdle", "空闲时隐藏", .toggle), Field("menubar.items", "显示项目与模板", .json), Field("menubar.thresholds", "阈值与颜色", .json)]
        case .panel: return [Field("panel.width", "面板宽度（点）", .number), Field("panel.cards", "卡片顺序", .json), Field("panel.hiddenCards", "隐藏卡片", .json), Field("panel.curveWindow", "曲线窗口（秒）", .json)]
        case .ports: return [Field("ports.refresh", "刷新间隔（秒）", .number), Field("ports.showEstablished", "显示已建立的连接", .toggle), Field("ports.showListening", "显示监听端口", .toggle), Field("ports.confirmBeforeKill", "结束进程前确认", .toggle), Field("ports.gracefulFirst", "优先请求进程正常退出", .toggle), Field("ports.excludePorts", "排除端口", .json)]
        case .alerts: return [Field("alerts", "告警规则", .json)]
        }
    }
}

@MainActor
private final class SettingsDraft: ObservableObject {
    private var baseline: Data?, document = [String: Any](), original = [String: String]()
    @Published var values = [String: String]()
    @Published var runtimeIssue: String?
    @Published var message = ""
    @Published var repair = false
    @Published var loaded = false
    var dirty: Bool { values != original }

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
            var fields = [String: String]()
            do {
                _ = try ConfigFile.decode(data)
                let object = try ConfigFile.document(data)
                for field in Page.allCases.flatMap(\.fields) {
                    let value = (object as NSDictionary).value(forKeyPath: field.id)
                    switch field.input {
                    case .json:
                        let bytes = try JSONSerialization.data(withJSONObject: value as Any, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                        fields[field.id] = String(decoding: bytes, as: UTF8.self)
                    case .toggle: fields[field.id] = (value as? Bool) == true ? "true" : "false"
                    case .number: fields[field.id] = (value as? NSNumber)?.stringValue
                    case .theme, .text: fields[field.id] = value as? String
                    }
                }
                document = object
                repair = false
                message = ""
            } catch {
                fields = ["source": String(decoding: data, as: UTF8.self)]
                repair = true
                message = "请修复配置 JSON。" + error.localizedDescription
            }
            baseline = disk
            original = fields
            values = fields
            loaded = true
        } catch { message = error.localizedDescription }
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
            if repair { data = Data((values["source"] ?? "").utf8) }
            else {
                for field in Page.allCases.flatMap(\.fields) where original[field.id] != values[field.id] {
                    let text = values[field.id] ?? ""
                    let value: Any
                    switch field.input {
                    case .text, .theme: value = text
                    case .toggle: value = text == "true"
                    case .number:
                        guard let number = Double(text), number.isFinite else { throw ConfigFile.Problem(message: field.label + "需要有效数字。") }
                        value = number
                    case .json:
                        do { value = try JSONSerialization.jsonObject(with: Data(text.utf8)) }
                        catch { throw ConfigFile.Problem(message: field.label + " — " + error.localizedDescription) }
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

private struct SettingsView: View {
    @ObservedObject var draft: SettingsDraft
    let onSaved: () -> Void
    @State private var page = Page.general
    @State private var confirmReload = false

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { draft.values[key] ?? "" }, set: { draft.values[key] = $0 })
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
        case .number, .text: TextField(field.label, text: value)
        case .json:
            VStack(alignment: .leading, spacing: 6) {
                Text(field.label + "（JSON）")
                TextEditor(text: value).font(.system(.body, design: .monospaced))
                    .frame(height: draft.repair ? 320 : 125).border(.separator)
                    .accessibilityLabel(field.label)
            }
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
                ForEach(draft.repair ? [Field("source", "配置文件", .json)] : page.fields) { field in control(field) }
            }.formStyle(.grouped).disabled(!draft.loaded)
            Divider()
            HStack {
                Text([draft.runtimeIssue, draft.message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).font(.callout).textSelection(.enabled)
                Spacer()
                Button("重新载入") { if draft.dirty { confirmReload = true } else { draft.load() } }
                Button("保存") { if draft.save() { onSaved() } }.keyboardShortcut("s").disabled(!draft.dirty)
            }.padding()
        }
        .frame(minWidth: 500, minHeight: 390)
        .alert("放弃当前编辑并重新载入？", isPresented: $confirmReload) {
            Button("取消", role: .cancel) {}
            Button("放弃编辑", role: .destructive) { draft.load() }
        }
    }
}
