import Combine
import AppKit
import Carbon
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

private enum SettingsCategory: String, CaseIterable, Identifiable {
    case menu
    case panel
    case general
    case sampling
    case ports
    case alerts

    var id: Self { self }

    var title: String {
        switch self {
        case .menu: return L("菜单栏")
        case .panel: return L("面板")
        case .general: return L("通用")
        case .sampling: return L("采样")
        case .ports: return L("活动")
        case .alerts: return L("告警")
        }
    }

    var order: Int {
        switch self {
        case .menu: return 0
        case .panel: return 1
        case .general: return 2
        case .sampling: return 3
        case .ports: return 4
        case .alerts: return 5
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .menu: return "menubar.rectangle"
        case .panel: return "rectangle.grid.1x2"
        case .sampling: return "timer"
        case .ports: return "waveform.path.ecg"
        case .alerts: return "bell.badge"
        }
    }
}

private enum FieldKind { case text, number, toggle, collection, optionalNumber, optionalText, optionalToggle }

private struct ManagedField {
    let id: String
    let label: String
    let kind: FieldKind
}

enum MenuBarPreset: String, CaseIterable, Identifiable {
    case stackedClassic
    case minimalSingle
    case developerFull
    case sparklineCompact

    var id: Self { self }

    var title: String {
        switch self {
        case .stackedClassic: return L("双行经典")
        case .minimalSingle: return L("极简单行")
        case .developerFull: return L("开发全览")
        case .sparklineCompact: return L("迷你曲线")
        }
    }

    var icon: String {
        switch self {
        case .stackedClassic: return "rectangle.split.1x2"
        case .minimalSingle: return "minus"
        case .developerFull: return "cpu"
        case .sparklineCompact: return "waveform.path.ecg"
        }
    }

    func makeMenu() -> Config.Menu {
        var menu = Config.Menu()
        switch self {
        case .stackedClassic:
            break
        case .minimalSingle:
            menu.layout = "single"
            menu.font = Config.Menu.Font(name: "System-Regular", size: 11)
            menu.separator = " · "
            menu.leftPadding = 2
            menu.rightPadding = 2
            menu.itemSpacing = 3
            menu.items = [
                Config.Menu.Item(metric: "cpu.usage", template: "CPU {v}%"),
                Config.Menu.Item(metric: "mem.pct", template: "MEM {v}%"),
                Config.Menu.Item(metric: "net.down", template: "↓ {v} {u}"),
            ]
        case .developerFull:
            menu.layout = "stacked"
            menu.font = Config.Menu.Font(name: "System-Regular", size: 11)
            menu.separator = " | "
            menu.leftPadding = 1
            menu.rightPadding = 1
            menu.itemSpacing = 2
            menu.items = [
                Config.Menu.Item(metric: "cpu.usage"),
                Config.Menu.Item(metric: "gpu.usage"),
                Config.Menu.Item(metric: "mem.pct"),
                Config.Menu.Item(metric: "temp.cpu"),
                Config.Menu.Item(metric: "power.total"),
                Config.Menu.Item(metric: "net.up"),
                Config.Menu.Item(metric: "net.down"),
            ]
        case .sparklineCompact:
            menu.layout = "single"
            menu.font = Config.Menu.Font(name: "System-Regular", size: 11)
            menu.separator = " | "
            menu.leftPadding = 2
            menu.rightPadding = 2
            menu.itemSpacing = 3
            menu.items = [
                Config.Menu.Item(metric: "cpu.usage", template: "CPU {v}%", sparkline: true, sparkWidth: 26),
                Config.Menu.Item(metric: "mem.pct", template: "MEM {v}%", sparkline: true, sparkWidth: 22),
                Config.Menu.Item(metric: "net.down", template: "↓ {v} {u}", sparkline: true, sparkWidth: 24),
            ]
        }
        return menu
    }
}

enum SamplingPreset: String, CaseIterable, Identifiable {
    case balanced
    case powerSaver
    case responsive

    var id: Self { self }

    var title: String {
        switch self {
        case .balanced: return L("均衡默认")
        case .powerSaver: return L("极致省电")
        case .responsive: return L("高频监控")
        }
    }

    var icon: String {
        switch self {
        case .balanced: return "dial.medium"
        case .powerSaver: return "battery.100percent"
        case .responsive: return "bolt.fill"
        }
    }

    var summary: String {
        switch self {
        case .balanced: return L("1s · 进程 3s")
        case .powerSaver: return L("2s · 进程 5s")
        case .responsive: return L("0.5s · 进程 1s")
        }
    }

    var intervals: (active: String, onBattery: String, panelOpen: String, idle: String, processes: String, ports: String) {
        switch self {
        case .balanced: return ("1", "2", "1", "5", "3", "2")
        case .powerSaver: return ("2", "4", "1.5", "10", "5", "4")
        case .responsive: return ("0.5", "1", "0.5", "3", "1", "1")
        }
    }
}

@MainActor
final class SettingsDraft: ObservableObject {
    private static let allFields: [ManagedField] = [
        ManagedField(id: "theme", label: "外观", kind: .text),
        ManagedField(id: "language", label: "语言", kind: .text),
        ManagedField(id: "hotkey", label: "全局快捷键", kind: .text),
        ManagedField(id: "sampling.active", label: "接电活跃", kind: .number),
        ManagedField(id: "sampling.onBattery", label: "电池供电", kind: .number),
        ManagedField(id: "sampling.panelOpen", label: "面板展开", kind: .number),
        ManagedField(id: "sampling.idle", label: "空闲降频", kind: .number),
        ManagedField(id: "sampling.processes", label: "进程列表", kind: .number),
        ManagedField(id: "menubar.font.name", label: "默认字体", kind: .text),
        ManagedField(id: "menubar.font.weight", label: "默认字重", kind: .text),
        ManagedField(id: "menubar.font.size", label: "默认字号", kind: .number),
        ManagedField(id: "menubar.layout", label: "排列方式", kind: .text),
        ManagedField(id: "menubar.separator", label: "分隔符", kind: .text),
        ManagedField(id: "menubar.leftPadding", label: "左边距", kind: .number),
        ManagedField(id: "menubar.rightPadding", label: "右边距", kind: .number),
        ManagedField(id: "menubar.itemSpacing", label: "项目间距", kind: .number),
        ManagedField(id: "menubar.hideWhenIdle", label: "空闲时隐藏", kind: .toggle),
        ManagedField(id: "menubar.runner.enabled", label: "启用动态图标", kind: .toggle),
        ManagedField(id: "menubar.runner.style", label: "动画样式", kind: .text),
        ManagedField(id: "menubar.runner.metric", label: "驱动指标", kind: .text),
        ManagedField(id: "menubar.runner.position", label: "显示位置", kind: .text),
        ManagedField(id: "menubar.runner.minValue", label: "起步阈值", kind: .optionalNumber),
        ManagedField(id: "menubar.runner.maxValue", label: "满速阈值", kind: .optionalNumber),
        ManagedField(id: "menubar.runner.pauseBelowMin", label: "低于起步时暂停", kind: .optionalToggle),
        ManagedField(id: "menubar.runner.customPath", label: "自定义动画", kind: .optionalText),
        ManagedField(id: "menubar.runner.template", label: "自适应单色模板", kind: .optionalToggle),
        ManagedField(id: "menubar.runner.color", label: "图标颜色", kind: .text),
        ManagedField(id: "menubar.items", label: "显示项目", kind: .collection),
        ManagedField(id: "menubar.thresholds", label: "阈值与颜色", kind: .collection),
        ManagedField(id: "panel.width", label: "面板宽度", kind: .number),
        ManagedField(id: "panel.closeOnClickOutside", label: "点击弹窗外自动关闭", kind: .toggle),
        ManagedField(id: "panel.autoCloseIdleSeconds", label: "闲置自动关闭时间", kind: .number),
        ManagedField(id: "panel.cards", label: "卡片顺序", kind: .collection),
        ManagedField(id: "panel.hiddenCards", label: "隐藏卡片", kind: .collection),
        ManagedField(id: "panel.curveWindow", label: "曲线窗口", kind: .collection),
        ManagedField(id: "panel.persistHistory", label: "重启后保留历史", kind: .toggle),
        ManagedField(id: "ports.defaultSubPage", label: "默认子页", kind: .text),
        ManagedField(id: "ports.processSort", label: "进程排序", kind: .text),
        ManagedField(id: "ports.groupProcesses", label: "默认合并同名进程", kind: .toggle),
        ManagedField(id: "ports.processLimit", label: "进程显示数量", kind: .number),
        ManagedField(id: "ports.refresh", label: "端口列表", kind: .number),
        ManagedField(id: "ports.showEstablished", label: "已建立连接", kind: .toggle),
        ManagedField(id: "ports.showListening", label: "监听与绑定", kind: .toggle),
        ManagedField(id: "ports.devOnly", label: "仅开发服务", kind: .toggle),
        ManagedField(id: "ports.transport", label: "协议类型", kind: .text),
        ManagedField(id: "ports.confirmBeforeKill", label: "结束前确认", kind: .toggle),
        ManagedField(id: "ports.gracefulFirst", label: "优先优雅退出", kind: .toggle),
        ManagedField(id: "ports.excludePorts", label: "排除端口", kind: .collection),
        ManagedField(id: "alerts", label: "告警规则", kind: .collection),
    ]

    private var baseline: Data?
    private var document = [String: Any]()
    private var original = [String: Any]()

    // Only this draft's unpublished import is disposable. Saved assets may be referenced by backups.
    private var pendingRunner: String?

    func useImportedRunner(_ name: String, template: Bool) {
        selectRunnerAsset(name, template: template)
        pendingRunner = name
    }

    func selectRunnerAsset(_ name: String, template: Bool) {
        var next = values
        next["menubar.runner.enabled"] = "true"
        next["menubar.runner.style"] = RunnerStyle.custom.rawValue
        next["menubar.runner.customPath"] = name
        next["menubar.runner.template"] = template ? "true" : "false"
        values = next
    }

    @Published var values = [String: Any]() {
        didSet {
            if let pendingRunner, pendingRunner != values["menubar.runner.customPath"] as? String {
                try? FileManager.default.removeItem(at: MenuBarRunner.runnersDirectory.appendingPathComponent(pendingRunner))
                self.pendingRunner = nil
            }
            let nextDirty = !(values as NSDictionary).isEqual(to: original)
            if dirty != nextDirty { dirty = nextDirty }
            if savedBanner && nextDirty { savedBanner = false }
        }
    }
    @Published private(set) var dirty = false
    @Published var runtimeIssue: String?
    @Published var message = ""
    @Published var savedBanner = false
    @Published var repair = false
    @Published var loaded = false

    func releaseSavedValues() {
        guard loaded, !dirty else { return }
        baseline = nil
        document = [:]
        original = [:]
        values = [:]
        dirty = false
        savedBanner = false
        loaded = false
    }

    func checkDisk() {
        do {
            let current = try ConfigFile.contents()
            guard !loaded || current != baseline else { return }
            if dirty {
                var detail = L("磁盘配置已在外部修改，当前编辑已保留。可复制内容后点击重新载入。")
                if let current {
                    do { _ = try ConfigFile.decode(current) }
                    catch { detail += " " + error.localizedDescription }
                }
                message = detail
            } else {
                load()
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func load() {
        do {
            let disk = try ConfigFile.contents()
            let data = try disk ?? ConfigFile.defaults()
            var fields = [String: Any]()
            do {
                _ = try ConfigFile.decode(data)
                let object = try ConfigFile.document(data)
                for field in Self.allFields {
                    let value = (object as NSDictionary).value(forKeyPath: field.id)
                    switch field.kind {
                    case .collection: fields[field.id] = value
                    case .toggle: fields[field.id] = (value as? Bool) == true ? "true" : "false"
                    case .optionalToggle:
                        if let b = value as? Bool { fields[field.id] = b ? "true" : "false" }
                    case .number, .optionalNumber: fields[field.id] = (value as? NSNumber)?.stringValue
                    case .text, .optionalText: fields[field.id] = value as? String
                    }
                }
                document = object
                repair = false
                message = ""
            } catch {
                fields = [:]
                repair = true
                message = L("配置文件无法解析。可一键恢复默认设置，原文件会自动保留为 .bak 备份。")
            }
            baseline = disk
            original = fields
            values = fields
            savedBanner = false
            loaded = true
        } catch {
            message = error.localizedDescription
        }
    }

    func applyMenuPreset(_ preset: MenuBarPreset) {
        let menu = preset.makeMenu()
        guard let encoded = try? JSONEncoder().encode(menu.items),
              let items = try? JSONSerialization.jsonObject(with: encoded) else { return }
        var next = values
        next["menubar.items"] = items
        next["menubar.font.name"] = menu.font.name
        next["menubar.font.weight"] = menu.font.resolvedWeight.rawValue
        next["menubar.font.size"] = String(menu.font.size)
        next["menubar.separator"] = menu.separator
        next["menubar.leftPadding"] = String(menu.leftPadding)
        next["menubar.rightPadding"] = String(menu.rightPadding)
        next["menubar.itemSpacing"] = String(menu.itemSpacing)
        next["menubar.layout"] = menu.layout
        values = next
    }

    func applySamplingPreset(_ preset: SamplingPreset) {
        let p = preset.intervals
        var next = values
        next["sampling.active"] = p.active
        next["sampling.onBattery"] = p.onBattery
        next["sampling.panelOpen"] = p.panelOpen
        next["sampling.idle"] = p.idle
        next["sampling.processes"] = p.processes
        next["ports.refresh"] = p.ports
        values = next
    }

    func matchesSamplingPreset(_ preset: SamplingPreset) -> Bool {
        let p = preset.intervals
        let pairs = [
            ("sampling.active", p.active),
            ("sampling.onBattery", p.onBattery),
            ("sampling.panelOpen", p.panelOpen),
            ("sampling.idle", p.idle),
            ("sampling.processes", p.processes),
            ("ports.refresh", p.ports),
        ]
        return pairs.allSatisfy { key, target in
            guard let cur = Double(values[key] as? String ?? ""), let exp = Double(target) else { return false }
            return abs(cur - exp) < 0.001
        }
    }

    /// Builds a resilient `Config.Menu` from in-progress edits for real-time preview.
    func previewMenuConfig() -> Config.Menu {
        var menu = Config.Menu()
        let layout = values["menubar.layout"] as? String ?? "stacked"
        menu.layout = ["stacked", "single"].contains(layout) ? layout : "stacked"
        let fontName = values["menubar.font.name"] as? String ?? "System-Regular"
        menu.font.name = fontName.isEmpty ? "System-Regular" : fontName
        if let rawWeight = (values["menubar.font.weight"] as? String)?.lowercased(),
           MenuBarFontWeight(rawValue: rawWeight) != nil {
            menu.font.weight = rawWeight
        }
        if let rawSize = Double(values["menubar.font.size"] as? String ?? ""), rawSize.isFinite {
            menu.font.size = min(16, max(6, rawSize))
        }
        menu.separator = values["menubar.separator"] as? String ?? " | "
        menu.leftPadding = min(24, max(0, Int(Double(values["menubar.leftPadding"] as? String ?? "1") ?? 1)))
        menu.rightPadding = min(24, max(0, Int(Double(values["menubar.rightPadding"] as? String ?? "1") ?? 1)))
        menu.itemSpacing = min(24, max(0, Int(Double(values["menubar.itemSpacing"] as? String ?? "1") ?? 1)))
        menu.hideWhenIdle = (values["menubar.hideWhenIdle"] as? String) == "true"
        menu.runner.enabled = (values["menubar.runner.enabled"] as? String) == "true"
        if let style = values["menubar.runner.style"] as? String, RunnerStyle(rawValue: style) != nil {
            menu.runner.style = style
        }
        if let metric = values["menubar.runner.metric"] as? String, ConfigFile.isKnownMetric(metric) {
            menu.runner.metric = metric
        }
        if let pos = values["menubar.runner.position"] as? String, RunnerPosition(rawValue: pos) != nil {
            menu.runner.position = pos
        }
        if let minStr = values["menubar.runner.minValue"] as? String, let v = Double(minStr), v.isFinite {
            menu.runner.minValue = v
        }
        if let maxStr = values["menubar.runner.maxValue"] as? String, let v = Double(maxStr), v.isFinite {
            menu.runner.maxValue = v
        }
        if let pauseStr = values["menubar.runner.pauseBelowMin"] as? String {
            menu.runner.pauseBelowMin = (pauseStr == "true")
        }
        if let pathStr = values["menubar.runner.customPath"] as? String, !pathStr.isEmpty {
            menu.runner.customPath = pathStr
        }
        if let tmplStr = values["menubar.runner.template"] as? String {
            menu.runner.template = (tmplStr == "true")
        }
        if let colorStr = (values["menubar.runner.color"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !colorStr.isEmpty {
            menu.runner.color = colorStr
        }

        if let rawItems = values["menubar.items"] as? [[String: Any]] {
            menu.items = rawItems.compactMap { entry in
                guard let metric = entry["metric"] as? String else { return nil }
                return Config.Menu.Item(
                    metric: metric,
                    template: entry["template"] as? String,
                    sparkline: entry["sparkline"] as? Bool,
                    sparkWidth: (entry["sparkWidth"] as? NSNumber)?.doubleValue,
                    graph: entry["graph"] as? String,
                    layout: entry["layout"] as? String,
                    label: entry["label"] as? String,
                    fontName: entry["fontName"] as? String,
                    fontSize: (entry["fontSize"] as? NSNumber)?.doubleValue,
                    fontWeight: entry["fontWeight"] as? String,
                    unit: entry["unit"] as? String
                )
            }
        }

        if let rawRules = values["menubar.thresholds"] as? [String: [String: Any]] {
            var parsed: [String: Config.Menu.Threshold] = [:]
            for (metric, entry) in rawRules {
                let warn = (entry["warn"] as? NSNumber)?.doubleValue ?? 60
                let crit = max(warn, (entry["crit"] as? NSNumber)?.doubleValue ?? 85)
                let rawColors = entry["colors"] as? [Any] ?? []
                let colors: [String?] = (0..<3).map { idx in
                    guard rawColors.indices.contains(idx), let hex = rawColors[idx] as? String,
                          hex.count == 7, hex.first == "#", hex.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
                    return hex
                }
                parsed[metric] = Config.Menu.Threshold(warn: warn, crit: crit, colors: colors)
            }
            menu.thresholds = parsed
        }
        return menu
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
            func remove(at path: ArraySlice<Substring>, in dict: inout [String: Any]) {
                guard let first = path.first else { return }
                let key = String(first)
                if path.count == 1 { dict.removeValue(forKey: key); return }
                guard var child = dict[key] as? [String: Any] else { return }
                remove(at: path.dropFirst(), in: &child)
                dict[key] = child
            }
            let data: Data
            if repair {
                data = try ConfigFile.defaults()
            } else {
                for field in Self.allFields {
                    let cur = values[field.id] as? NSObject
                    let orig = original[field.id] as? NSObject
                    if cur == nil && orig == nil { continue }
                    if let cur, cur.isEqual(orig) { continue }
                    let path = field.id.split(separator: ".")[...]
                    guard let entry = cur else {
                        remove(at: path, in: &object)
                        continue
                    }
                    let text = entry as? String ?? ""
                    let value: Any
                    switch field.kind {
                    case .text: value = text
                    case .optionalText:
                        if text.isEmpty { remove(at: path, in: &object); continue }
                        value = text
                    case .toggle, .optionalToggle: value = text == "true"
                    case .number:
                        guard let number = Double(text), number.isFinite else {
                            throw ConfigFile.Problem(message: L("%@需要有效数字。", L(field.label)))
                        }
                        value = number
                    case .optionalNumber:
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty { remove(at: path, in: &object); continue }
                        guard let number = Double(trimmed), number.isFinite else {
                            throw ConfigFile.Problem(message: L("%@需要有效数字。", L(field.label)))
                        }
                        value = number
                    case .collection: value = entry
                    }
                    assign(value, to: path, in: &object)
                }
                data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            }
            try ConfigFile.save(data, replacing: baseline, migratingLegacyValues: false)
            pendingRunner = nil
            baseline = data
            original = values
            load()
            savedBanner = true
            return true
        } catch let error as ConfigFile.Displaced {
            pendingRunner = nil
            load()
            message = [error.localizedDescription, message].filter { !$0.isEmpty }.joined(separator: " ")
            savedBanner = true
            return true
        } catch {
            savedBanner = false
            message = error.localizedDescription
            return false
        }
    }
}

// MARK: - Main Settings View

struct SettingsView: View {
    @ObservedObject var draft: SettingsDraft
    let previewSamples: PreviewSampleModel
    let onRecordingHotkey: (Bool) -> Void
    let onClearHistoryCache: () async throws -> Void
    let onSaved: () -> Void

    @State private var category: SettingsCategory = .menu
    @State private var categoryDirection: Int = 1
    @State private var hoveredCategory: SettingsCategory?
    @State private var confirmReload = false
    @State private var confirmImport = false
    @Namespace private var categoryNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func stringBinding(_ key: String, default fallback: String = "") -> Binding<String> {
        Binding(
            get: { draft.values[key] as? String ?? fallback },
            set: { draft.values[key] = $0 }
        )
    }

    private func boolBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { (draft.values[key] as? String) == "true" },
            set: { draft.values[key] = $0 ? "true" : "false" }
        )
    }

    private func doubleBinding(_ key: String, default fallback: Double) -> Binding<Double> {
        Binding(
            get: {
                guard let value = Double(draft.values[key] as? String ?? ""), value.isFinite else { return fallback }
                return value
            },
            set: {
                let scaled = $0 * 100
                let rounded = scaled.isFinite ? scaled.rounded() / 100 : $0
                draft.values[key] = Int(exactly: rounded).map { String($0) } ?? String(rounded)
            }
        )
    }

    private func intBinding(_ key: String, default fallback: Int) -> Binding<Int> {
        Binding(
            get: { Int(Double(draft.values[key] as? String ?? "") ?? Double(fallback)) },
            set: { draft.values[key] = String($0) }
        )
    }

    private func anyBinding(_ key: String, fallback: Any) -> Binding<Any> {
        Binding(
            get: { draft.values[key] ?? fallback },
            set: { draft.values[key] = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            mainStage
            Divider().opacity(0.6)
            footerBar
        }
        .alert(L("放弃未保存的更改并重新载入？"), isPresented: $confirmReload) {
            Button(L("取消"), role: .cancel) {}
            Button(L("放弃并重载"), role: .destructive) { draft.load() }
        } message: {
            Text(L("当前编辑中的改动将被丢弃，并恢复为磁盘上的配置。"))
        }
    }

    private var mainStage: AnyView {
        if draft.repair {
            return AnyView(repairView)
        }
        let slide: AnyTransition = reduced
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(x: CGFloat(categoryDirection) * 12)),
                removal: .opacity
            )
        return AnyView(VStack(spacing: 0) {
            categoryBar
            Divider().opacity(0.5)
            ZStack(alignment: .topLeading) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        categoryContent
                    }
                    .padding(12)
                }
                .id(category)
                .transition(slide)
            }
            .animation(PanelMotion.snappy(reduced: reduced), value: category)
            .disabled(!draft.loaded)
        })
    }

    private var categoryBar: some View {
        HStack(spacing: 3) {
            ForEach(SettingsCategory.allCases) { item in
                let selected = category == item
                let isHovered = hoveredCategory == item && !selected
                Button {
                    let all = SettingsCategory.allCases
                    let oldIdx = all.firstIndex(of: category) ?? 0
                    let newIdx = all.firstIndex(of: item) ?? 0
                    categoryDirection = newIdx >= oldIdx ? 1 : -1
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        category = item
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: item.icon)
                            .font(.system(size: 10, weight: selected ? .semibold : .regular))
                        Text(item.title)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(selected ? Color.accentColor : (isHovered ? Color.primary : Color.secondary))
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 5.5)
                    .background {
                        if selected {
                            Capsule(style: .continuous)
                                .fill(Color.accentColor.opacity(0.14))
                                .overlay(Capsule(style: .continuous).strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 0.75))
                                .matchedGeometryEffect(id: "settings-cat-pill", in: categoryNamespace)
                        } else if isHovered {
                            Capsule(style: .continuous)
                                .fill(Color.primary.opacity(0.055))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { over in hoveredCategory = over ? item : (hoveredCategory == item ? nil : hoveredCategory) }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var categoryContent: AnyView {
        switch category {
        case .general: return AnyView(generalSection)
        case .menu: return AnyView(menuSection)
        case .panel: return AnyView(panelSection)
        case .sampling: return AnyView(samplingSection)
        case .ports: return AnyView(portsSection)
        case .alerts: return AnyView(alertsSection)
        }
    }

    // MARK: General Tab

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: L("外观"), icon: "circle.lefthalf.filled") {
                HStack(spacing: 8) {
                    themeOption("system", title: L("跟随系统"), icon: "macwindow.on.rectangle")
                    themeOption("light", title: L("浅色"), icon: "sun.max.fill")
                    themeOption("dark", title: L("深色"), icon: "moon.stars.fill")
                }
            }

            sectionCard(title: L("语言"), icon: "globe", subtitle: L("界面显示语言，保存后立即生效")) {
                let lang = stringBinding("language", default: "system")
                HStack(spacing: 5) {
                    ForEach(AppLanguage.allCases) { item in
                        FilterChipButton(title: item.nativeTitle, active: lang.wrappedValue == item.rawValue) {
                            lang.wrappedValue = item.rawValue
                        }
                    }
                }
            }

            SurfaceCard(padding: 11, cornerRadius: 10) {
                LoginItemSetting()
            }

            sectionCard(title: L("全局快捷键"), icon: "command") {
                HotkeyRecorderControl(spec: stringBinding("hotkey"), onRecordingChanged: onRecordingHotkey)
            }

            sectionCard(title: L("配置文件"), icon: "doc.text", subtitle: ConfigFile.url.path) {
                HStack(spacing: 5) {
                    ActionButton(title: L("打开 JSON"), icon: "square.and.pencil") {
                        do {
                            let url = try ConfigFile.ensureExists()
                            draft.checkDisk()
                            if !NSWorkspace.shared.open(url) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        } catch {
                            draft.message = error.localizedDescription
                        }
                    }

                    ActionButton(title: L("在访达中显示"), icon: "folder") {
                        do {
                            let url = try ConfigFile.ensureExists()
                            draft.checkDisk()
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        } catch {
                            draft.message = error.localizedDescription
                        }
                    }

                    Spacer(minLength: 4)

                    ActionButton(title: L("导出…"), icon: "square.and.arrow.up", action: exportConfigFile)
                    ActionButton(title: L("导入…"), icon: "square.and.arrow.down") {
                        if draft.dirty { confirmImport = true } else { importConfigFile() }
                    }
                    .alert(L("放弃未保存的更改并导入配置？"), isPresented: $confirmImport) {
                        Button(L("取消"), role: .cancel) {}
                        Button(L("导入…"), role: .destructive, action: importConfigFile)
                    }
                }
            }
        }
    }

    private func exportConfigFile() {
        let panel = NSSavePanel()
        panel.title = L("导出配置")
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "ticker-config.json"
        panel.canCreateDirectories = true
        let saveTo: (URL) -> Void = { url in
            do {
                let data = try ConfigFile.contents() ?? ConfigFile.defaults()
                try data.write(to: url, options: .atomic)
                draft.message = L("配置已导出至 %@", url.lastPathComponent)
            } catch {
                draft.message = error.localizedDescription
            }
        }
        if let win = NSApp.keyWindow {
            panel.beginSheetModal(for: win) { if $0 == .OK, let url = panel.url { saveTo(url) } }
        } else if panel.runModal() == .OK, let url = panel.url {
            saveTo(url)
        }
    }

    private func importConfigFile() {
        let panel = NSOpenPanel()
        panel.title = L("导入配置")
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let loadFrom: (URL) -> Void = { url in
            do {
                let data = try Data(contentsOf: url)
                let current = try ConfigFile.contents()
                var message = L("已导入配置并生效")
                do { try ConfigFile.save(data, replacing: current) }
                catch let displaced as ConfigFile.Displaced { message = displaced.localizedDescription }
                draft.load()
                onSaved()
                draft.message = message
            } catch {
                draft.message = L("导入失败：%@", error.localizedDescription)
            }
        }
        if let win = NSApp.keyWindow {
            panel.beginSheetModal(for: win) { if $0 == .OK, let url = panel.url { loadFrom(url) } }
        } else if panel.runModal() == .OK, let url = panel.url {
            loadFrom(url)
        }
    }

    private func themeOption(_ tag: String, title: String, icon: String) -> some View {
        let current = draft.values["theme"] as? String ?? "system"
        let active = current == tag
        return Button {
            withAnimation(PanelMotion.quick(reduced: reduced)) {
                draft.values["theme"] = tag
            }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundStyle(active ? Color.accentColor : .secondary)
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .cardSurface(
                radius: 8,
                fill: active ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04),
                stroke: active ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                lineWidth: active ? 1.25 : 0.75
            )
            .animation(PanelMotion.quick(reduced: reduced), value: active)
        }
        .buttonStyle(.plain)
    }

    // MARK: Menu Bar Tab

    @ViewBuilder
    private var menuSection: some View {
        let menuConfig = draft.previewMenuConfig()
        let labelWidth: CGFloat = L10n.resolved == .en ? 72 : 64
        MenuBarPreviewCard(config: menuConfig, samples: previewSamples)

        sectionCard(title: L("动态图标"), icon: "figure.run", subtitle: L("动画速度随指标变化，支持 GIF 与 RunCat 动画包")) {
            RunnerSettingsSection(draft: draft, labelWidth: labelWidth)
        }

        sectionCard(title: L("预设"), icon: "sparkles") {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(MenuBarPreset.allCases) { preset in
                        PresetTileButton(title: preset.title, icon: preset.icon) {
                            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                draft.applyMenuPreset(preset)
                            }
                        }
                    }
                }
            }

            sectionCard(title: L("排版"), icon: "textformat.size") {
                VStack(alignment: .leading, spacing: 9) {
                    FormRow(L("排列方式"), width: labelWidth, primary: true) {
                        let layout = stringBinding("menubar.layout", default: "stacked")
                        HStack(spacing: 5) {
                            FilterChipButton(title: L("双行标签"), active: layout.wrappedValue == "stacked") {
                                layout.wrappedValue = "stacked"
                            }
                            FilterChipButton(title: L("单行紧凑"), active: layout.wrappedValue == "single") {
                                layout.wrappedValue = "single"
                            }
                        }
                        Spacer()
                    }

                    FormRow(L("分隔符"), width: labelWidth, primary: true) {
                        let sep = stringBinding("menubar.separator", default: " | ")
                        HStack(spacing: 5) {
                            ForEach([(" | ", L("竖线 │")), (" · ", L("圆点 ·")), (" ", L("空格")), ("", L("无"))], id: \.0) { val, title in
                                FilterChipButton(title: title, active: sep.wrappedValue == val) {
                                    sep.wrappedValue = val
                                }
                            }
                            if ![" | ", " · ", " ", ""].contains(sep.wrappedValue) {
                                StatusPill(text: L("自定义「%@」", sep.wrappedValue), color: .accentColor)
                            }
                        }
                        Spacer()
                    }

                    FormRow(L("默认字体"), width: labelWidth, primary: true) {
                        FontFamilyPicker(selection: Binding(
                            get: {
                                let name = draft.values["menubar.font.name"] as? String ?? "System-Regular"
                                return name == "System-Bold" ? "System-Regular" : name
                            },
                            set: { draft.values["menubar.font.name"] = $0 }
                        ))
                        Spacer(minLength: 0)
                    }

                    FormRow(L("默认字重"), width: labelWidth, primary: true) {
                        FontWeightSelector(currentWeight: menuConfig.font.resolvedWeight) { weight in
                            var next = draft.values
                            next["menubar.font.weight"] = weight.rawValue
                            if next["menubar.font.name"] as? String == "System-Bold" {
                                next["menubar.font.name"] = "System-Regular"
                            }
                            draft.values = next
                        }
                    }

                    FormRow(L("默认字号"), width: labelWidth, primary: true) {
                        let sizeBinding = doubleBinding("menubar.font.size", default: 11)
                        SmoothSlider(value: sizeBinding, range: 6...16, step: 0.5)
                        Text("\(sizeBinding.wrappedValue.formatted()) pt")
                            .font(.system(size: 11.5).monospacedDigit())
                            .frame(width: 40, alignment: .trailing)
                    }

                    Divider().opacity(0.45)

                    HStack(spacing: 12) {
                        spacingSlider(L("左边距"), key: "menubar.leftPadding")
                        spacingSlider(L("右边距"), key: "menubar.rightPadding")
                        spacingSlider(L("项间距"), key: "menubar.itemSpacing")
                    }

                    Divider().opacity(0.45)

                    SwitchRow(title: L("空闲时隐藏"), detail: L("60 秒无操作后收起为圆点"), isOn: boolBinding("menubar.hideWhenIdle"))
                }
            }

            sectionCard(title: L("显示项目"), icon: "list.bullet.rectangle", subtitle: L("拖拽排序，点右侧按钮自定义样式")) {
                MenuBarItemsEditor(
                    value: anyBinding("menubar.items", fallback: []),
                    isStacked: (draft.values["menubar.layout"] as? String ?? "stacked") == "stacked"
                )
            }

        sectionCard(title: L("阈值配色"), icon: "paintpalette", subtitle: L("按原始单位比较")) {
            ThresholdsEditor(value: anyBinding("menubar.thresholds", fallback: [:]))
        }
    }

    private func spacingSlider(_ title: String, key: String) -> some View {
        let val = intBinding(key, default: 1)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Text("\(val.wrappedValue) pt").font(.system(size: 11, weight: .medium).monospacedDigit())
            }
            SmoothSlider(value: Binding(
                get: { Double(val.wrappedValue) },
                set: { val.wrappedValue = Int($0.rounded()) }
            ), range: 0...24, step: 1)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Panel Tab

    @ViewBuilder
    private var panelSection: some View {
        sectionCard(title: L("自动关闭"), icon: "macwindow.badge.plus") {
            let idleSec = doubleBinding("panel.autoCloseIdleSeconds", default: 60)
            let idleEnabled = idleSec.wrappedValue > 0
            VStack(alignment: .leading, spacing: 10) {
                toggleRow(L("点击外部关闭"), detail: L("关闭后弹窗不会因点击外部收起"), key: "panel.closeOnClickOutside")

                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 0) {
                    switchRow(L("闲置自动关闭"), detail: L("无操作超时自动收起"), isOn: Binding(
                        get: { idleEnabled },
                        set: { enabled in
                            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                idleSec.wrappedValue = enabled ? (idleSec.wrappedValue > 0 ? idleSec.wrappedValue : 60) : 0
                            }
                        }
                    ))

                    StagedDisclosure(isExpanded: idleEnabled) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 5) {
                                ForEach([15, 30, 60, 180, 300], id: \.self) { sec in
                                    FilterChipButton(title: L10n.duration(sec), active: abs(idleSec.wrappedValue - Double(sec)) < 0.5) {
                                        idleSec.wrappedValue = Double(sec)
                                    }
                                }
                            }
                            HStack(spacing: 6) {
                                Text(L("自定义")).font(.caption).foregroundStyle(.secondary)
                                TextField("60", text: stringBinding("panel.autoCloseIdleSeconds", default: "60"))
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 62)
                                    .monospacedDigit()
                                Stepper("", value: idleSec, in: 5...3600, step: 15)
                                    .labelsHidden()
                                Text(L("秒")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 10)
                    }
                }
            }
            .animation(PanelMotion.snappy(reduced: reduced), value: idleEnabled)
        }

        sectionCard(title: L("面板宽度"), icon: "arrow.left.and.right") {
                VStack(alignment: .leading, spacing: 8) {
                    let widthVal = doubleBinding("panel.width", default: 420)
                    HStack(spacing: 10) {
                        SmoothSlider(value: Binding(
                            get: { min(560, max(420, widthVal.wrappedValue)) },
                            set: { widthVal.wrappedValue = $0 }
                        ), range: 420...560, step: 10)
                        Text("\(Int(max(420, widthVal.wrappedValue).rounded())) pt")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .frame(width: 48, alignment: .trailing)
                    }
                    HStack(spacing: 6) {
                        ForEach([(420.0, L("标准 420")), (480.0, L("舒适 480")), (540.0, L("宽屏 540"))], id: \.0) { w, title in
                            FilterChipButton(title: title, active: abs(max(420, widthVal.wrappedValue) - w) < 1) {
                                widthVal.wrappedValue = w
                            }
                        }
                    }
                }
            }

            sectionCard(title: L("概览卡片"), icon: "rectangle.grid.1x2", subtitle: L("拖拽排序，开关控制显隐")) {
                PanelCardsEditor(
                    cardsValue: anyBinding("panel.cards", fallback: Config.Panel().cards),
                    hiddenValue: anyBinding("panel.hiddenCards", fallback: [String]())
                )
            }

        sectionCard(title: L("历史记录"), icon: "clock.arrow.circlepath") {
            VStack(alignment: .leading, spacing: 10) {
                CurveWindowsEditor(value: anyBinding("panel.curveWindow", fallback: [60, 300, 3600]))
                Divider().opacity(0.45)
                switchRow(L("重启后保留历史"), detail: L("本地定期缓存，最长 %d 天", HistoryWindows.maximum / 86400), isOn: boolBinding("panel.persistHistory"))
                HistoryCacheRow(clear: onClearHistoryCache)
            }
        }
    }

    // MARK: Sampling Tab

    private var samplingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: L("采样预设"), icon: "leaf", subtitle: L("一键套用采集与刷新频率")) {
                HStack(spacing: 6) {
                    ForEach(SamplingPreset.allCases) { preset in
                        PresetTileButton(
                            title: preset.title,
                            subtitle: preset.summary,
                            icon: preset.icon,
                            active: draft.matchesSamplingPreset(preset)
                        ) {
                            withAnimation(PanelMotion.quick(reduced: reduced)) {
                                draft.applySamplingPreset(preset)
                            }
                        }
                    }
                }
            }

            sectionCard(title: L("硬件与状态栏"), icon: "timer", subtitle: L("0.25–60 秒，间隔越长越省电")) {
                VStack(alignment: .leading, spacing: 9) {
                    samplingRow(L("接电活跃"), detail: L("接通电源且正在使用"), key: "sampling.active", fallback: 1)
                    Divider().opacity(0.45)
                    samplingRow(L("电池供电"), detail: L("未接电源时自动降频"), key: "sampling.onBattery", fallback: 2)
                    Divider().opacity(0.45)
                    samplingRow(L("面板展开"), detail: L("弹窗可见时"), key: "sampling.panelOpen", fallback: 1)
                    Divider().opacity(0.45)
                    samplingRow(L("空闲降频"), detail: L("60 秒无操作后"), key: "sampling.idle", fallback: 5)
                }
            }

            sectionCard(title: L("活动页按需刷新"), icon: "waveform.path.ecg", subtitle: L("仅当前子页可见时扫描，收起即停")) {
                VStack(alignment: .leading, spacing: 9) {
                    samplingRow(
                        L("进程列表"),
                        detail: L("频繁刷新可能更消耗 CPU"),
                        key: "sampling.processes",
                        fallback: Config.Sampling.defaultProcessInterval
                    )
                    Divider().opacity(0.45)
                    samplingRow(
                        L("端口列表"),
                        detail: L("监听与连接扫描频率"),
                        key: "ports.refresh",
                        fallback: Config.Ports().refresh,
                        intervals: Config.Ports.minimumRefreshInterval...Double.greatestFiniteMagnitude
                    )
                }
            }
        }
    }

    private func samplingRow(
        _ title: String, detail: String, key: String, fallback: Double,
        intervals: ClosedRange<Double> = Config.Sampling.intervals
    ) -> some View {
        let fallbackText = Int(exactly: fallback).map { String($0) } ?? String(fallback)
        let text = stringBinding(key, default: fallbackText)
        let num = doubleBinding(key, default: fallback)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            TextField(title, text: text, prompt: Text(fallbackText))
                .textFieldStyle(.roundedBorder)
                .frame(width: 58)
                .monospacedDigit()
                .accessibilityLabel(title)
            Stepper(title, value: num, in: intervals, step: 0.25)
                .labelsHidden()
            Text(L("秒")).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Activity Tab

    private func activityOptions(_ title: String, selection: Binding<String>, choices: [(id: String, label: String)]) -> some View {
        HStack {
            Text(title).font(.system(size: 12))
            Spacer()
            ForEach(choices, id: \.id) { choice in
                FilterChipButton(title: choice.label, active: choice.id == selection.wrappedValue) {
                    selection.wrappedValue = choice.id
                }
            }
        }
    }

    private var portsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: L("活动默认项"), icon: "waveform.path.ecg", subtitle: L("打开活动页时的默认视图，页内仍可随时切换")) {
                VStack(alignment: .leading, spacing: 9) {
                    activityOptions(L("默认子页"), selection: stringBinding("ports.defaultSubPage", default: "ports"),
                                    choices: ActivitySubPage.allCases.map { ($0.rawValue, $0.title) })
                    Divider().opacity(0.45)
                    activityOptions(L("进程排序"), selection: stringBinding("ports.processSort", default: "cpu"),
                                    choices: ProcessSort.allCases.map { ($0.rawValue, $0.title) })
                    toggleRow(L("默认合并同名进程"), detail: L("同名多实例合并为一行"), key: "ports.groupProcesses")
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L("进程显示数量")).font(.system(size: 12, weight: .medium))
                            Text(L("列表中最多显示的进程数")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        let limit = intBinding("ports.processLimit", default: 40)
                        Text("\(limit.wrappedValue)")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .frame(minWidth: 32, alignment: .trailing)
                        Stepper("", value: limit, in: 10...200, step: 10)
                            .labelsHidden()
                    }
                }
            }

            sectionCard(title: L("端口默认筛选"), icon: "line.3.horizontal.decrease.circle", subtitle: L("打开端口页时的默认筛选，页内仍可随时切换")) {
                VStack(alignment: .leading, spacing: 9) {
                    toggleRow(L("监听与绑定"), key: "ports.showListening")
                    toggleRow(L("已建立连接"), key: "ports.showEstablished")
                    toggleRow(L("仅开发服务"), detail: L("保留开发服务与自定义端口，过滤系统及临时回环端口"), key: "ports.devOnly")
                    Divider().opacity(0.45)
                    HStack {
                        Text(L("协议类型")).font(.system(size: 12))
                        Spacer()
                        let proto = stringBinding("ports.transport", default: "all")
                        HStack(spacing: 5) {
                            ForEach([("all", L("全部")), ("tcp", L("仅 TCP")), ("udp", L("仅 UDP"))], id: \.0) { val, title in
                                FilterChipButton(title: title, active: proto.wrappedValue == val) {
                                    proto.wrappedValue = val
                                }
                            }
                        }
                    }
                }
            }

            sectionCard(title: L("结束进程安全"), icon: "shield.lefthalf.filled", subtitle: L("端口与进程页共用；刷新频率在「采样」中设置")) {
                VStack(alignment: .leading, spacing: 9) {
                    toggleRow(L("结束前确认"), key: "ports.confirmBeforeKill")
                    toggleRow(L("优先优雅退出"), detail: L("先发 SIGTERM 等待 3 秒"), key: "ports.gracefulFirst")
                }
            }

            sectionCard(title: L("排除端口"), icon: "eye.slash", subtitle: L("始终隐藏的本地端口号")) {
                ExcludedPortsEditor(value: anyBinding("ports.excludePorts", fallback: [22]))
            }
        }
    }

    private func toggleRow(_ title: String, detail: String? = nil, key: String) -> SwitchRow {
        SwitchRow(title: title, detail: detail, isOn: boolBinding(key))
    }

    private func switchRow(_ title: String, detail: String? = nil, isOn: Binding<Bool>) -> SwitchRow {
        SwitchRow(title: title, detail: detail, isOn: isOn)
    }

    // MARK: Alerts Tab

    private var alertsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: L("告警规则"), icon: "bell.badge", subtitle: L("越过阈值并持续达标时发送通知，支持冷却与恢复提醒")) {
                AlertsEditor(value: anyBinding("alerts", fallback: []))
            }

            sectionCard(title: L("通知测试"), icon: "paperplane.fill", subtitle: L("验证系统通知权限与横幅展示")) {
                TestNotificationControl()
            }
        }
    }

    // MARK: Repair & Footer

    private var repairView: some View {
        EmptyStateView(
            icon: "wrench.and.screwdriver",
            title: L("配置文件格式异常"),
            detail: draft.message.isEmpty ? L("无法解析当前 config.json，点击右下角恢复默认设置（原文件将自动备份为 .bak）。") : draft.message
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerBar: some View {
        let errorText = [draft.runtimeIssue, draft.message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let statusKey = "\(draft.dirty):\(draft.savedBanner):\(draft.repair):\(errorText)"
        return HStack(spacing: 8) {
            statusIndicator(errorText: errorText)
            Spacer(minLength: 6)
            Button(L("还原")) {
                if draft.dirty { confirmReload = true } else { draft.load() }
            }
            .buttonStyle(TickerButtonStyle())
            .disabled(!draft.loaded)

            Button {
                if draft.save() { onSaved() }
            } label: {
                Text(draft.repair ? L("恢复默认") : L("保存"))
            }
            .buttonStyle(TickerButtonStyle(prominent: true))
            .keyboardShortcut("s")
            .disabled(!draft.dirty && !draft.repair)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
        .animation(PanelMotion.snappy(reduced: reduced), value: statusKey)
    }

    @ViewBuilder
    private func statusIndicator(errorText: String) -> some View {
        let transition: AnyTransition = reduced
            ? .opacity
            : .opacity.combined(with: .scale(scale: 0.92, anchor: .leading))
        if !errorText.isEmpty {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            .transition(transition)
        } else if draft.dirty {
            HStack(spacing: 5) {
                Circle().fill(Color.orange).frame(width: 6, height: 6)
                Text(L("未保存（⌘S）"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .transition(transition)
        } else if draft.savedBanner {
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
                Text(L("已保存"))
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            .transition(transition)
        }
    }

    @inline(__always)
    private func sectionCard<Content: View>(
        title: String,
        icon: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> SettingsCard {
        SettingsCard(title: title, icon: icon, subtitle: subtitle, body: AnyView(content()))
    }
}

private struct SettingsCard: View {
    let title: String
    let icon: String
    let subtitle: String?
    let bodyContent: AnyView

    init(title: String, icon: String, subtitle: String?, body: AnyView) {
        self.title = title
        self.icon = icon
        self.subtitle = subtitle
        self.bodyContent = body
    }

    var body: some View {
        SurfaceCard(padding: 11, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: 9) {
                SettingsSectionHeader(title: title, icon: icon, subtitle: subtitle)
                bodyContent
            }
        }
    }
}

private struct SettingsSectionHeader: View {
    let title: String
    let icon: String
    let subtitle: String?

    var body: some View {
        HStack(alignment: .center, spacing: 7) {
            SectionIconBadge(icon: icon, tint: .accentColor)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
        }
    }
}

private struct FontWeightSelector: View {
    let currentWeight: MenuBarFontWeight
    let select: (MenuBarFontWeight) -> Void
    @Namespace private var weightNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MenuBarFontWeight.allCases) { weight in
                let active = currentWeight == weight
                Button {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { select(weight) }
                } label: {
                    Text(weight.title)
                        .font(.system(size: 10.5, weight: weight.swiftUIWeight))
                        .foregroundStyle(active ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background {
                            if active {
                                SegmentSurface(radius: 5.5, selected: true)
                                    .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "menubar-weight-pill", in: weightNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(SegmentSurface(radius: 7.5))
    }
}

private struct PresetTileButton: View {
    let title: String
    var subtitle: String? = nil
    let icon: String
    var active: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2.5) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                        .foregroundStyle(active || hovered ? Color.accentColor : Color.secondary)
                    Text(title)
                        .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Color.accentColor : Color.primary)
                        .lineLimit(1)
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(active ? Color.accentColor.opacity(0.85) : .secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, subtitle == nil ? 6.5 : 6)
            .cardSurface(
                radius: 7.5,
                fill: active
                    ? Color.accentColor.opacity(hovered ? 0.17 : 0.13)
                    : (hovered ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.045)),
                stroke: active
                    ? Color.accentColor.opacity(0.48)
                    : (hovered ? Color.accentColor.opacity(0.32) : Color.primary.opacity(0.08))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct LoginItemSetting: View {
    @State private var status: SMAppService.Status = .notRegistered
    @State private var error: String?

    private var isRegistered: Bool {
        status == .enabled || status == .requiresApproval
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                SectionIconBadge(icon: "power", tint: .accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("登录时启动")).font(.system(size: 12.5, weight: .semibold))
                    Text(L("开机自动运行，切换即生效"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(get: { isRegistered }, set: setRegistered))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel(L("登录时启动"))
            }

            if status == .requiresApproval {
                HStack(spacing: 8) {
                    Text(L("需在系统设置中允许"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("打开登录项"), action: SMAppService.openSystemSettingsLoginItems)
                        .buttonStyle(TickerButtonStyle(mini: true))
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
        }
        .onAppear(perform: refreshStatus)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStatus()
        }
    }

    private func refreshStatus() {
        let current = SMAppService.mainApp.status
        if status != current { error = nil }
        status = current
    }

    private func setRegistered(_ enabled: Bool) {
        refreshStatus()
        guard enabled != isRegistered else { return }
        let service = SMAppService.mainApp
        error = nil
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
        } catch {
            self.error = L("无法更改登录项。%@", error.localizedDescription)
        }
        status = service.status
    }
}

// MARK: - Animated Runner Settings (RunCat + Custom GIF/ZIP Import + Thresholds)

private struct RunnerSettingsSection: View {
    @ObservedObject var draft: SettingsDraft
    let labelWidth: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduced

    private var enabled: Bool { (draft.values["menubar.runner.enabled"] as? String) == "true" }
    private var style: String { draft.values["menubar.runner.style"] as? String ?? "cat" }
    private var metric: String { draft.values["menubar.runner.metric"] as? String ?? "cpu.usage" }
    private var position: String { draft.values["menubar.runner.position"] as? String ?? "leading" }
    private var pauseBelowMin: Bool { (draft.values["menubar.runner.pauseBelowMin"] as? String) == "true" }
    private var rawColor: String? { draft.values["menubar.runner.color"] as? String }
    private var colorMode: String {
        guard let rawColor else { return "threshold" }
        if rawColor.lowercased() == "system" { return "system" }
        return "custom"
    }
    private var supportsTint: Bool {
        style != RunnerStyle.custom.rawValue || (draft.values["menubar.runner.template"] as? String) != "false"
    }

    var body: some View {
        let isCustomStyle = style == RunnerStyle.custom.rawValue
        let isCustomColor = colorMode == "custom"
        VStack(alignment: .leading, spacing: 0) {
            SwitchRow(
                title: L("启用动态图标"),
                detail: L("空闲或锁屏时自动降频暂停"),
                isOn: Binding(
                    get: { enabled },
                    set: { on in
                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                            draft.values["menubar.runner.enabled"] = on ? "true" : "false"
                        }
                    }
                )
            )

            StagedDisclosure(isExpanded: enabled) {
                VStack(alignment: .leading, spacing: 9) {
                    Divider().opacity(0.45)

                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .top, spacing: 8) {
                            Text(L("动画样式"))
                                .font(.system(size: 12))
                                .frame(width: labelWidth, alignment: .leading)
                                .padding(.top, 4)
                            FlowChipRow(spacing: 5) {
                                ForEach(RunnerStyle.allCases) { item in
                                    FilterChipButton(title: item.title, icon: item.symbol, active: style == item.rawValue) {
                                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                            draft.values["menubar.runner.style"] = item.rawValue
                                        }
                                    }
                                }
                            }
                        }

                        StagedDisclosure(isExpanded: isCustomStyle) {
                            CustomRunnerEditor(draft: draft)
                                .padding(.top, 9)
                        }
                    }

                    FormRow(L("绑定指标"), width: labelWidth, primary: true) {
                        CategorizedMetricPicker(
                            label: L("绑定指标"),
                            selection: Binding(
                                get: { metric },
                                set: { nextMetric in
                                    var next = draft.values
                                    next["menubar.runner.metric"] = nextMetric
                                    next.removeValue(forKey: "menubar.runner.minValue")
                                    next.removeValue(forKey: "menubar.runner.maxValue")
                                    draft.values = next
                                }
                            ),
                            includeCores: true
                        )
                        .labelsHidden()
                        Spacer(minLength: 0)
                    }

                    RunnerSpeedThresholds(draft: draft, metric: metric, labelWidth: labelWidth)

                    SwitchRow(
                        title: L("低于起步时暂停"),
                        detail: L("低于起步阈值时静止待命，减少空闲唤醒"),
                        isOn: Binding(
                            get: { pauseBelowMin },
                            set: { on in draft.values["menubar.runner.pauseBelowMin"] = on ? "true" : "false" }
                        ),
                        mini: true
                    )

                    if supportsTint {
                        VStack(alignment: .leading, spacing: 0) {
                            FormRow(L("图标颜色"), width: labelWidth, primary: true) {
                                HStack(spacing: 5) {
                                    FilterChipButton(title: L("跟随阈值"), active: colorMode == "threshold", compact: true) {
                                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                            draft.values.removeValue(forKey: "menubar.runner.color")
                                        }
                                    }
                                    FilterChipButton(title: L("跟随系统"), active: colorMode == "system", compact: true) {
                                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                            draft.values["menubar.runner.color"] = "system"
                                        }
                                    }
                                    FilterChipButton(title: L("自定义"), active: isCustomColor, compact: true) {
                                        withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                            if !isCustomColor {
                                                draft.values["menubar.runner.color"] = "#0A84FF"
                                            }
                                        }
                                    }
                                }
                                Spacer(minLength: 0)
                            }

                            StagedDisclosure(isExpanded: isCustomColor) {
                                FormRow("", width: labelWidth) {
                                    ThresholdColorField(hex: rawColor ?? "", fallbackHex: "#0A84FF") { picked in
                                        draft.values["menubar.runner.color"] = picked
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.top, 6)
                            }
                        }
                    }

                    FormRow(L("显示位置"), width: labelWidth, primary: true) {
                        HStack(spacing: 5) {
                            ForEach(RunnerPosition.allCases) { pos in
                                FilterChipButton(title: pos.title, active: position == pos.rawValue) {
                                    draft.values["menubar.runner.position"] = pos.rawValue
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(.top, 9)
            }
        }
        .animation(PanelMotion.snappy(reduced: reduced), value: enabled)
        .animation(PanelMotion.snappy(reduced: reduced), value: isCustomStyle)
        .animation(PanelMotion.snappy(reduced: reduced), value: isCustomColor)
    }
}

private struct RunnerSpeedThresholds: View {
    @ObservedObject var draft: SettingsDraft
    let metric: String
    let labelWidth: CGFloat

    private func formattedScaled(_ raw: Double, scale: RunnerMetricScale) -> String {
        let v = raw / scale.uiScale
        let rounded = (v * 100).rounded() / 100
        if let integer = Int(exactly: rounded) { return String(integer) }
        return String(rounded.isFinite ? rounded : v)
    }

    private func thresholdBinding(_ key: String, fallback: Double, scale: RunnerMetricScale) -> Binding<String> {
        Binding(
            get: {
                if let str = draft.values[key] as? String, let raw = Double(str), raw.isFinite {
                    return formattedScaled(raw, scale: scale)
                }
                return formattedScaled(fallback, scale: scale)
            },
            set: { text in
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                var next = draft.values
                if trimmed.isEmpty {
                    next.removeValue(forKey: key)
                } else if let displayVal = Double(trimmed), displayVal.isFinite {
                    let rawVal = displayVal * scale.uiScale
                    next[key] = Int(exactly: rawVal).map(String.init) ?? String(rawVal)
                } else {
                    next[key] = trimmed
                }
                draft.values = next
            }
        )
    }

    private var hasCustomThresholds: Bool {
        draft.values["menubar.runner.minValue"] != nil || draft.values["menubar.runner.maxValue"] != nil
    }

    var body: some View {
        let scale = MenuBarRunner.metricScale(for: metric)
        FormRow(L("速度阈值"), width: labelWidth, primary: true) {
            HStack(spacing: 5) {
                Text(L("起步")).font(.system(size: 11)).foregroundStyle(.secondary)
                TextField(formattedScaled(scale.defaultMin, scale: scale),
                          text: thresholdBinding("menubar.runner.minValue", fallback: scale.defaultMin, scale: scale))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 56)
                    .monospacedDigit()
                Text("–").foregroundStyle(.tertiary)
                Text(L("满速")).font(.system(size: 11)).foregroundStyle(.secondary)
                TextField(formattedScaled(scale.defaultMax, scale: scale),
                          text: thresholdBinding("menubar.runner.maxValue", fallback: scale.defaultMax, scale: scale))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 56)
                    .monospacedDigit()
                if !scale.uiUnit.isEmpty {
                    Text(scale.uiUnit).font(.caption).foregroundStyle(.secondary)
                }
                if hasCustomThresholds {
                    Button(L("默认")) {
                        var next = draft.values
                        next.removeValue(forKey: "menubar.runner.minValue")
                        next.removeValue(forKey: "menubar.runner.maxValue")
                        draft.values = next
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct TestNotificationControl: View {
    @State private var sending = false
    @State private var feedback: (ok: Bool, text: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    guard !sending else { return }
                    sending = true
                    Task {
                        let res = await AlertNotifications.sendTestNotification()
                        sending = false
                        feedback = (res.ok, res.message)
                    }
                } label: {
                    Label(sending ? L("发送中…") : L("发送测试通知"), systemImage: "paperplane")
                }
                .buttonStyle(TickerButtonStyle())
                .disabled(sending)

                if let feedback {
                    Text(feedback.text)
                        .font(.caption)
                        .foregroundStyle(feedback.ok ? .green : .orange)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct CustomRunnerEditor: View {
    @ObservedObject var draft: SettingsDraft
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var importID: UUID?
    @State private var importError: String?
    @State private var dropTargeted = false
    @State private var library: [MenuBarRunner.LibraryEntry] = []
    @State private var libraryRevision = 0

    private var customPath: String? {
        let raw = draft.values["menubar.runner.customPath"] as? String
        return (raw?.isEmpty == false) ? raw : nil
    }

    var body: some View {
        let loadedCustom = MenuBarRunner.loadCustom(path: customPath)
        let effectiveTemplate: Bool = {
            if let str = draft.values["menubar.runner.template"] as? String { return str == "true" }
            return loadedCustom?.isMonochrome ?? false
        }()

        VStack(alignment: .leading, spacing: 8) {
            runnerHeader(loadedCustom: loadedCustom, effectiveTemplate: effectiveTemplate)
            if !library.isEmpty {
                libraryStrip
            }
            HStack(spacing: 6) {
                Button {
                    if let url = URL(string: "https://runcat-dev.github.io/RunnerGallery/") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label(L("浏览 RunnerGallery 动画库"), systemImage: "arrow.up.right.square")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.link)
                Spacer(minLength: 0)
                Text(L("支持拖放文件到此区域"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if let importError {
                Text(importError)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(dropTargeted ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    dropTargeted ? Color.accentColor : Color.primary.opacity(0.07),
                    style: dropTargeted ? StrokeStyle(lineWidth: 1.5, dash: [4, 3]) : StrokeStyle(lineWidth: 0.5)
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            handleDrop(providers)
        }
        .disabled(importID != nil)
        .task(id: LibraryRequest(path: customPath, revision: libraryRevision)) {
            let work = Task.detached(priority: .utility) { MenuBarRunner.listLibrary() }
            let entries = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            if !Task.isCancelled { library = entries }
        }
        .onDisappear { importID = nil }
    }

    private func runnerHeader(loadedCustom: MenuBarRunner.CustomAsset?, effectiveTemplate: Bool) -> AnyView {
        guard let asset = loadedCustom else {
            return AnyView(HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("导入自定义动画"))
                        .font(.system(size: 11.5, weight: .medium))
                    Text(L("拖入或选择 GIF、APNG、WebP、图片文件夹或 RunCat (.zip)"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                ActionButton(title: L("导入…"), prominent: true, action: openImportPanel)
            })
        }
        return AnyView(VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RunnerAssetThumb(image: asset.frames[0], template: effectiveTemplate)
                    .frame(width: max(24, min(40, asset.width)), height: 22)
                    .padding(.horizontal, 4)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(asset.displayName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                        StatusPill(text: L("%d 帧", asset.frames.count), color: .accentColor)
                    }
                    if let author = asset.author, !author.isEmpty {
                        Text(author)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                ActionButton(title: L("更换…"), mini: true, action: openImportPanel)
                Button {
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        var next = draft.values
                        next.removeValue(forKey: "menubar.runner.customPath")
                        next.removeValue(forKey: "menubar.runner.template")
                        draft.values = next
                        importError = nil
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red.opacity(0.8))
                }
                .buttonStyle(.plain)
                .help(L("移除自定义动画"))
            }

            Divider().opacity(0.4)

            SwitchRow(
                title: L("自适应单色模板"),
                detail: L("单色剪影随深浅色与告警色自动着色"),
                isOn: Binding(
                    get: { effectiveTemplate },
                    set: { on in draft.values["menubar.runner.template"] = on ? "true" : "false" }
                ),
                mini: true
            )
        })
    }

    private var libraryStrip: some View {
        VStack(alignment: .leading, spacing: 5) {
            Divider().opacity(0.35)
            Text(L("已导入素材"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(library) { item in
                        let active = customPath == item.storedPath
                        HStack(spacing: 5) {
                            Button {
                                withAnimation(PanelMotion.quick(reduced: reduced)) {
                                    draft.selectRunnerAsset(item.storedPath, template: item.isMonochrome)
                                    importError = nil
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    RunnerAssetThumb(image: item.thumb, template: item.isMonochrome)
                                        .frame(width: 18, height: 16)
                                    Text(item.displayName)
                                        .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)

                            if !active {
                                Button {
                                    do {
                                        try MenuBarRunner.deleteFromLibrary(item.storedPath)
                                        libraryRevision &+= 1
                                        importError = nil
                                    } catch {
                                        importError = error.localizedDescription
                                    }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                                .help(L("从素材库删除"))
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .cardSurface(
                            radius: 6,
                            fill: active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05),
                            stroke: active ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                            lineWidth: active ? 1 : 0.5
                        )
                    }
                }
            }
        }
    }

    private struct LibraryRequest: Equatable {
        let path: String?
        let revision: Int
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard importID == nil, !matching.isEmpty else { return false }
        let id = UUID()
        importID = id
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in matching {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                let resolved: URL?
                if let data = item as? Data {
                    resolved = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    resolved = url
                } else {
                    resolved = nil
                }
                if let resolved {
                    lock.lock(); urls.append(resolved); lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            guard importID == id else { return }
            if urls.isEmpty {
                importID = nil
                importError = L("未选择可导入的动画或图片文件。")
            } else {
                startImport(urls, id: id)
            }
        }
        return true
    }

    private func startImport(_ urls: [URL], id: UUID = UUID()) {
        importID = id
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try MenuBarRunner.importSources(urls) }
            DispatchQueue.main.async {
                guard importID == id else {
                    if case let .success(imported) = result {
                        let unused = MenuBarRunner.runnersDirectory.appendingPathComponent(imported.storedPath)
                        try? FileManager.default.removeItem(at: unused)
                    }
                    return
                }
                importID = nil
                switch result {
                case .success(let imported):
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        draft.useImportedRunner(imported.storedPath, template: imported.asset.isMonochrome)
                        importError = nil
                    }
                case .failure(let error):
                    importError = error.localizedDescription
                }
            }
        }
    }

    private func openImportPanel() {
        let panel = NSOpenPanel()
        panel.title = L("导入自定义动画")
        panel.message = L("支持 GIF、APNG、WebP、多张 PNG 帧、帧文件夹或 RunCat 动画包 (.zip)")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        var types: [UTType] = [.gif, .png, .webP, .jpeg, .tiff, .heic, .zip, .folder]
        if let apng = UTType(filenameExtension: "apng") { types.append(apng) }
        panel.allowedContentTypes = types

        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            startImport(panel.urls)
        }

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            handleResponse(panel.runModal())
        }
    }
}

private struct RunnerAssetThumb: NSViewRepresentable {
    let image: CGImage
    let template: Bool

    final class ThumbView: NSView {
        var image: CGImage?
        var template = false

        override func draw(_ dirtyRect: NSRect) {
            guard let image, let ctx = NSGraphicsContext.current?.cgContext else { return }
            let iw = CGFloat(image.width), ih = CGFloat(image.height)
            guard iw > 0, ih > 0 else { return }
            let scale = min((bounds.width - 2) / iw, (bounds.height - 2) / ih)
            let w = iw * scale, h = ih * scale
            let rect = CGRect(x: (bounds.width - w) * 0.5, y: (bounds.height - h) * 0.5, width: w, height: h)
            ctx.saveGState()
            defer { ctx.restoreGState() }
            if template {
                ctx.clip(to: rect, mask: image)
                NSColor.labelColor.setFill()
                ctx.fill(rect)
            } else {
                ctx.interpolationQuality = .high
                ctx.draw(image, in: rect)
            }
        }
    }

    func makeNSView(context: Context) -> ThumbView { ThumbView() }
    func updateNSView(_ view: ThumbView, context: Context) {
        view.image = image
        view.template = template
        view.needsDisplay = true
    }
}

// MARK: - Live Menu Bar Preview (Powered by Real MenuDSL + MenuBarRenderer)

private enum PreviewAlertLevel: Equatable {
    case none, warn, crit
}

@MainActor
private final class MenuBarPreviewCache: ObservableObject {
    private var lastConfig: Config.Menu?
    private var dsl = MenuDSL(Config.Menu())
    private var buffer: [MenuBarSegment] = []
    private var renderer = MenuBarRenderer(Config.Menu())
    func segments(
        config: Config.Menu,
        values: [String: Double],
        trends: [String: [MetricPoint]],
        alertLevel: PreviewAlertLevel
    ) -> (renderer: MenuBarRenderer, segments: [MenuBarSegment], runnerRGB: UInt32?) {
        if lastConfig != config || renderer.refreshCustomAsset() {
            lastConfig = config
            dsl = MenuDSL(config)
            renderer = MenuBarRenderer(config)
        }
        var mergedValues = values
        for item in config.items where mergedValues[item.metric] == nil {
            mergedValues[item.metric] = TickerMeta.previewSamples[item.metric]
        }
        if config.runner.enabled && mergedValues[config.runner.metric] == nil {
            mergedValues[config.runner.metric] = TickerMeta.previewSamples[config.runner.metric]
        }
        switch alertLevel {
        case .none: break
        case .warn:
            for (metric, rule) in config.thresholds {
                mergedValues[metric] = rule.crit > rule.warn
                    ? rule.warn + (rule.crit - rule.warn) * 0.5
                    : rule.warn
            }
        case .crit:
            for (metric, rule) in config.thresholds {
                mergedValues[metric] = rule.crit + max(1, (rule.crit - rule.warn) * 0.25)
            }
        }
        var activeTrends = trends
        for item in config.items where item.resolvedGraph == .sparkline {
            if (activeTrends[item.metric]?.count ?? 0) < 2 {
                let base = mergedValues[item.metric] ?? 40
                let pattern: [Double] = [0.65, 0.78, 0.72, 0.90, 0.84, 1.05, 0.96, 1.0]
                activeTrends[item.metric] = pattern.enumerated().map { idx, factor in
                    MetricPoint(timestamp: Double(idx), value: max(0, base * factor), segment: 0)
                }
            }
        }
        dsl.updateSegments(&buffer, values: mergedValues, trends: activeTrends)
        return (renderer, buffer, dsl.runnerRGB(values: mergedValues))
    }
}

private struct MenuBarPreviewDrawing: NSViewRepresentable {
    let renderer: MenuBarRenderer
    let segments: [MenuBarSegment]
    let runnerFrame: CurrentValueSubject<Int, Never>
    let runnerRGB: UInt32?
    let dark: Bool

    final class DrawingView: NSView {
        var renderer: MenuBarRenderer?
        var segments: [MenuBarSegment] = []
        var runnerFrame = 0
        var subscription: AnyCancellable?
        var runnerRGB: UInt32?

        override func draw(_ dirtyRect: NSRect) {
            renderer?.draw(segments, scale: window?.backingScaleFactor ?? 2, runnerFrame: runnerFrame, runnerRGB: runnerRGB, dirtyRect: dirtyRect)
        }
    }

    func makeNSView(context: Context) -> DrawingView {
        let view = DrawingView()
        view.subscription = runnerFrame.sink { [weak view] frame in
            guard let view, view.runnerFrame != frame else { return }
            view.runnerFrame = frame
            if let bounds = view.renderer?.runnerBounds, !bounds.isEmpty { view.setNeedsDisplay(bounds) }
        }
        return view
    }

    func updateNSView(_ view: DrawingView, context: Context) {
        let appearance: NSAppearance.Name = dark ? .darkAqua : .aqua
        if view.appearance?.name != appearance {
            view.appearance = NSAppearance(named: appearance)
            view.needsDisplay = true
        }
        if view.renderer !== renderer || view.segments != segments || view.runnerRGB != runnerRGB {
            view.renderer = renderer
            view.segments = segments
            view.runnerRGB = runnerRGB
            view.needsDisplay = true
        }
    }
}

private struct MenuBarPreviewCard: View {
    let config: Config.Menu
    @ObservedObject var samples: PreviewSampleModel

    @StateObject private var cache = MenuBarPreviewCache()
    @State private var darkBackdrop = (NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    @State private var alertLevel: PreviewAlertLevel = .none
    @Namespace private var backdropNamespace
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let preview = cache.segments(
            config: config,
            values: samples.frame.values,
            trends: samples.frame.trends,
            alertLevel: alertLevel
        )
        let width = preview.renderer.width
        let totalWidth = width + CGFloat(config.leftPadding + config.rightPadding)
        SurfaceCard(padding: 10, cornerRadius: 10, highlighted: true) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    SectionIconBadge(icon: "eye.fill", tint: .accentColor)
                    Text(L("菜单栏预览"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    StatusPill(text: "\(Int(totalWidth.rounded())) pt", color: .secondary)
                    Spacer(minLength: 4)
                    if !config.thresholds.isEmpty {
                        alertChip(title: L("警告"), icon: "exclamationmark.triangle.fill", tint: .orange, level: .warn, help: L("预览警告色"))
                        alertChip(title: L("严重"), icon: "flame.fill", tint: .red, level: .crit, help: L("预览严重色"))
                    }
                    HStack(spacing: 2) {
                        ForEach([(true, "moon.fill", L("深色背景")), (false, "sun.max.fill", L("浅色背景"))], id: \.0) { isDark, icon, helpText in
                            let active = darkBackdrop == isDark
                            Button {
                                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                    darkBackdrop = isDark
                                }
                            } label: {
                                Image(systemName: icon)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(active ? .primary : .secondary)
                                    .frame(width: 22, height: 20)
                                    .background {
                                        if active {
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .fill(Color(nsColor: .controlBackgroundColor))
                                                .shadow(color: .black.opacity(0.08), radius: 1, y: 0.5)
                                                .matchedGeometryEffect(id: "preview-backdrop-pill", in: backdropNamespace)
                                        }
                                    }
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(helpText)
                        }
                    }
                    .padding(2)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        Spacer(minLength: 10)
                        if width * displayScale <= 16384 {
                            MenuBarPreviewDrawing(
                                renderer: preview.renderer,
                                segments: preview.segments,
                                runnerFrame: samples.runnerFrame,
                                runnerRGB: preview.runnerRGB,
                                dark: darkBackdrop
                            )
                                .frame(width: width, height: MenuBarRenderer.barHeight)
                                .padding(.leading, CGFloat(config.leftPadding))
                                .padding(.trailing, CGFloat(config.rightPadding))
                                .frame(height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(darkBackdrop ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
                                )
                        }
                        HStack(spacing: 8) {
                            Image(systemName: "wifi")
                            Image(systemName: "battery.75percent")
                            Text("12:30").monospacedDigit()
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(darkBackdrop ? Color.white.opacity(0.85) : Color.black.opacity(0.82))
                        .padding(.trailing, 10)
                    }
                    .frame(minWidth: 374, minHeight: 28, alignment: .trailing)
                }
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(LinearGradient(colors: [Color(red: 0.89, green: 0.91, blue: 0.95), Color(red: 0.94, green: 0.95, blue: 0.97)], startPoint: .leading, endPoint: .trailing))
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(LinearGradient(colors: [Color(red: 0.13, green: 0.15, blue: 0.20), Color(red: 0.17, green: 0.19, blue: 0.24)], startPoint: .leading, endPoint: .trailing))
                            .opacity(darkBackdrop ? 1 : 0)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                )
                .animation(PanelMotion.snappy(reduced: reduced), value: darkBackdrop)
            }
        }
    }

    private func alertChip(title: String, icon: String, tint: Color, level: PreviewAlertLevel, help: String) -> some View {
        let active = alertLevel == level
        return Button {
            withAnimation(PanelMotion.quick(reduced: reduced)) {
                alertLevel = active ? .none : level
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(active ? tint : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)
            .background(
                Capsule(style: .continuous)
                    .fill(active ? tint.opacity(0.16) : Color.primary.opacity(0.045))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(active ? tint.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .animation(PanelMotion.quick(reduced: reduced), value: active)
        .help(help)
    }
}

// MARK: - Interactive Hotkey Recorder

private struct HotkeyRecorderControl: View {
    @Binding var spec: String
    let onRecordingChanged: (Bool) -> Void
    @State private var recording = false
    @State private var monitor: Any?
    @State private var hint: String?

    private var tokens: [String] {
        guard !spec.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return spec.lowercased().split(separator: "+").map { part in
            switch part.trimmingCharacters(in: .whitespaces) {
            case "ctrl", "control": return "⌃"
            case "opt", "option", "alt": return "⌥"
            case "shift": return "⇧"
            case "cmd", "command": return "⌘"
            case "space": return "Space"
            case "return": return "↩"
            case "tab": return "⇥"
            case "escape": return "⎋"
            case "left": return "←"
            case "right": return "→"
            case "up": return "↑"
            case "down": return "↓"
            default: return part.uppercased()
            }
        }
    }

    private var isValid: Bool {
        spec.isEmpty || HotKeys.parse(spec) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    if recording { stopRecording() } else { startRecording() }
                } label: {
                    HStack(spacing: 5) {
                        if recording {
                            Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                            Text(L("按下组合键（Esc 取消）"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                        } else if tokens.isEmpty {
                            Text(L("点击录制快捷键"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(tokens.enumerated()), id: \.offset) { _, badge in
                                Text(badge)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .cardSurface(radius: 5, fill: Color.primary.opacity(0.08), stroke: Color.primary.opacity(0.14), lineWidth: 0.5)
                            }
                        }
                        Spacer(minLength: 4)
                        Text(recording ? L("录制中") : L("更改"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .cardSurface(
                        radius: 8,
                        fill: recording ? Color.accentColor.opacity(0.08) : Color(nsColor: .textBackgroundColor).opacity(0.7),
                        stroke: recording ? Color.accentColor : (!isValid ? Color.red.opacity(0.6) : Color.primary.opacity(0.12)),
                        lineWidth: recording ? 1.25 : 0.75
                    )
                }
                .buttonStyle(.plain)

                if !spec.isEmpty {
                    Button {
                        stopRecording()
                        spec = ""
                        hint = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L("停用全局快捷键"))
                }
            }

            if let hint {
                Text(hint).font(.caption).foregroundStyle(.orange)
            } else if !isValid {
                Text(L("当前快捷键「%@」格式不受支持，请重新录制。", spec)).font(.caption).foregroundStyle(.red)
            }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        stopRecording()
        recording = true
        onRecordingChanged(true)
        hint = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape), event.modifierFlags.intersection([.control, .option, .command, .shift]).isEmpty {
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection([.control, .option, .command, .shift])
            guard !flags.isEmpty else {
                hint = L("请至少搭配一个修饰键（⌃ ⌥ ⇧ ⌘）")
                return nil
            }
            guard let keyName = Self.keyName(for: event.keyCode) else {
                hint = L("此按键暂不支持作为全局快捷键")
                return nil
            }
            var parts: [String] = []
            if flags.contains(.control) { parts.append("ctrl") }
            if flags.contains(.option) { parts.append("opt") }
            if flags.contains(.shift) { parts.append("shift") }
            if flags.contains(.command) { parts.append("cmd") }
            parts.append(keyName)
            let candidate = parts.joined(separator: "+")
            if HotKeys.parse(candidate) != nil {
                spec = candidate
                hint = nil
                stopRecording()
            } else {
                hint = L("无法识别组合键 %@", candidate)
            }
            return nil
        }
    }

    private func stopRecording() {
        let wasRecording = recording
        recording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if wasRecording { onRecordingChanged(false) }
    }

    private static let keyNames: [UInt16: String] = [
        UInt16(kVK_ANSI_A): "a", UInt16(kVK_ANSI_B): "b", UInt16(kVK_ANSI_C): "c", UInt16(kVK_ANSI_D): "d",
        UInt16(kVK_ANSI_E): "e", UInt16(kVK_ANSI_F): "f", UInt16(kVK_ANSI_G): "g", UInt16(kVK_ANSI_H): "h",
        UInt16(kVK_ANSI_I): "i", UInt16(kVK_ANSI_J): "j", UInt16(kVK_ANSI_K): "k", UInt16(kVK_ANSI_L): "l",
        UInt16(kVK_ANSI_M): "m", UInt16(kVK_ANSI_N): "n", UInt16(kVK_ANSI_O): "o", UInt16(kVK_ANSI_P): "p",
        UInt16(kVK_ANSI_Q): "q", UInt16(kVK_ANSI_R): "r", UInt16(kVK_ANSI_S): "s", UInt16(kVK_ANSI_T): "t",
        UInt16(kVK_ANSI_U): "u", UInt16(kVK_ANSI_V): "v", UInt16(kVK_ANSI_W): "w", UInt16(kVK_ANSI_X): "x",
        UInt16(kVK_ANSI_Y): "y", UInt16(kVK_ANSI_Z): "z",
        UInt16(kVK_ANSI_0): "0", UInt16(kVK_ANSI_1): "1", UInt16(kVK_ANSI_2): "2", UInt16(kVK_ANSI_3): "3",
        UInt16(kVK_ANSI_4): "4", UInt16(kVK_ANSI_5): "5", UInt16(kVK_ANSI_6): "6", UInt16(kVK_ANSI_7): "7",
        UInt16(kVK_ANSI_8): "8", UInt16(kVK_ANSI_9): "9",
        UInt16(kVK_F1): "f1", UInt16(kVK_F2): "f2", UInt16(kVK_F3): "f3", UInt16(kVK_F4): "f4",
        UInt16(kVK_F5): "f5", UInt16(kVK_F6): "f6", UInt16(kVK_F7): "f7", UInt16(kVK_F8): "f8",
        UInt16(kVK_F9): "f9", UInt16(kVK_F10): "f10", UInt16(kVK_F11): "f11", UInt16(kVK_F12): "f12",
        UInt16(kVK_F13): "f13", UInt16(kVK_F14): "f14", UInt16(kVK_F15): "f15", UInt16(kVK_F16): "f16",
        UInt16(kVK_F17): "f17", UInt16(kVK_F18): "f18", UInt16(kVK_F19): "f19", UInt16(kVK_F20): "f20",
        UInt16(kVK_Space): "space", UInt16(kVK_Return): "return", UInt16(kVK_Tab): "tab",
        UInt16(kVK_LeftArrow): "left", UInt16(kVK_RightArrow): "right", UInt16(kVK_UpArrow): "up", UInt16(kVK_DownArrow): "down",
    ]

    private static func keyName(for code: UInt16) -> String? { keyNames[code] }
}
