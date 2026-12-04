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
    private static let fieldSpecs = """
    t:theme:外观
    t:language:语言
    t:hotkey:全局快捷键
    n:sampling.active:接电活跃
    n:sampling.onBattery:电池供电
    n:sampling.panelOpen:面板展开
    n:sampling.idle:空闲降频
    n:sampling.processes:进程列表
    b:sampling.recordWhileLockedOnAC:接电时继续记录
    b:sampling.recordWhileLockedOnBattery:电池供电时继续记录
    t:menubar.font.name:默认字体
    t:menubar.font.weight:默认字重
    n:menubar.font.size:默认字号
    t:menubar.layout:排列方式
    t:menubar.separator:分隔符
    n:menubar.leftPadding:左边距
    n:menubar.rightPadding:右边距
    n:menubar.itemSpacing:项目间距
    b:menubar.hideWhenIdle:空闲时隐藏
    b:menubar.runner.enabled:启用动态图标
    t:menubar.runner.style:动画样式
    t:menubar.runner.metric:驱动指标
    t:menubar.runner.position:显示位置
    N:menubar.runner.minValue:起步阈值
    N:menubar.runner.maxValue:满速阈值
    N:menubar.runner.minSpeed:初始速度
    N:menubar.runner.maxSpeed:最终速度
    B:menubar.runner.pauseBelowMin:低于起步时暂停
    T:menubar.runner.customPath:自定义动画
    B:menubar.runner.template:自适应单色模板
    t:menubar.runner.color:图标颜色
    c:menubar.items:显示项目
    c:menubar.thresholds:阈值与颜色
    n:panel.width:面板宽度
    b:panel.closeOnClickOutside:点击弹窗外自动关闭
    n:panel.autoCloseIdleSeconds:闲置自动关闭时间
    c:panel.cards:卡片顺序
    c:panel.hiddenCards:隐藏卡片
    c:panel.curveWindow:曲线窗口
    b:panel.persistHistory:重启后保留历史
    t:ports.defaultSubPage:默认子页
    t:ports.processSort:进程排序
    b:ports.groupProcesses:默认合并同名进程
    n:ports.processLimit:进程显示数量
    n:ports.refresh:端口列表
    b:ports.showEstablished:已建立连接
    b:ports.showListening:监听与绑定
    b:ports.devOnly:仅开发服务
    t:ports.transport:协议类型
    b:ports.confirmBeforeKill:结束前确认
    b:ports.gracefulFirst:优先优雅退出
    c:ports.excludePorts:排除端口
    c:alerts:告警规则
    """

    private static var allFields: [ManagedField] {
        fieldSpecs.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 2)
            guard parts.count == 3 else { return nil }
            let kind: FieldKind
            switch parts[0] {
            case "t": kind = .text
            case "n": kind = .number
            case "b": kind = .toggle
            case "c": kind = .collection
            case "N": kind = .optionalNumber
            case "T": kind = .optionalText
            case "B": kind = .optionalToggle
            default: return nil
            }
            return ManagedField(id: String(parts[1]), label: String(parts[2]), kind: kind)
        }
    }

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
    @Published private(set) var loadRevision = 0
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
            loadRevision &+= 1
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
        func str(_ key: String) -> String? { values[key] as? String }
        func num(_ key: String) -> Double? {
            guard let s = str(key), let v = Double(s), v.isFinite else { return nil }
            return v
        }
        func clampPad(_ key: String) -> Int {
            min(24, max(0, Int(num(key) ?? 1)))
        }
        var menu = Config.Menu()
        let layout = str("menubar.layout") ?? "stacked"
        menu.layout = (layout == "single" || layout == "stacked") ? layout : "stacked"
        let fontName = str("menubar.font.name") ?? "System-Regular"
        menu.font.name = fontName.isEmpty ? "System-Regular" : fontName
        if let rawWeight = str("menubar.font.weight")?.lowercased(), MenuBarFontWeight(rawValue: rawWeight) != nil {
            menu.font.weight = rawWeight
        }
        if let rawSize = num("menubar.font.size") {
            menu.font.size = min(16, max(6, rawSize))
        }
        menu.separator = str("menubar.separator") ?? " | "
        menu.leftPadding = clampPad("menubar.leftPadding")
        menu.rightPadding = clampPad("menubar.rightPadding")
        menu.itemSpacing = clampPad("menubar.itemSpacing")
        menu.hideWhenIdle = str("menubar.hideWhenIdle") == "true"
        menu.runner.enabled = str("menubar.runner.enabled") == "true"
        if let style = str("menubar.runner.style"), RunnerStyle(rawValue: style) != nil { menu.runner.style = style }
        if let metric = str("menubar.runner.metric"), ConfigFile.isKnownMetric(metric) { menu.runner.metric = metric }
        if let pos = str("menubar.runner.position"), RunnerPosition(rawValue: pos) != nil { menu.runner.position = pos }
        menu.runner.minValue = num("menubar.runner.minValue")
        menu.runner.maxValue = num("menubar.runner.maxValue")
        if let v = num("menubar.runner.minSpeed"), MenuBarRunner.speedRange.contains(v) { menu.runner.minSpeed = v }
        if let v = num("menubar.runner.maxSpeed"), MenuBarRunner.speedRange.contains(v) { menu.runner.maxSpeed = v }
        if let p = str("menubar.runner.pauseBelowMin") { menu.runner.pauseBelowMin = (p == "true") }
        if let p = str("menubar.runner.customPath"), !p.isEmpty { menu.runner.customPath = p }
        if let t = str("menubar.runner.template") { menu.runner.template = (t == "true") }
        if let c = str("menubar.runner.color")?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty { menu.runner.color = c }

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
                          ConfigFile.isValidHexColor(hex) else { return nil }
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
            Button(L("放弃并重载"), role: .destructive) {
                withAnimation(PanelMotion.snappy(reduced: reduced)) { draft.load() }
            }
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
                    .animation(PanelMotion.snappy(reduced: reduced), value: draft.loadRevision)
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
                            CapsuleSurface(fill: Color.accentColor.opacity(0.14), stroke: Color.accentColor.opacity(0.35))
                                .matchedGeometryEffect(id: "settings-cat-pill", in: categoryNamespace)
                        } else if isHovered {
                            Capsule(style: .continuous).fill(Color.primary.opacity(0.055))
                        }
                    }
                    .animation(PanelMotion.quick(reduced: reduced), value: isHovered)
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
                ChoiceChipStrip(
                    choices: AppLanguage.allCases.map { ($0.rawValue, $0.nativeTitle) },
                    selection: stringBinding("language", default: "system")
                )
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
                        withConfigFileURL { url in
                            if !NSWorkspace.shared.open(url) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                    }

                    ActionButton(title: L("在访达中显示"), icon: "folder") {
                        withConfigFileURL { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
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

    private func withConfigFileURL(_ body: (URL) -> Void) {
        do {
            let url = try ConfigFile.ensureExists()
            draft.checkDisk()
            body(url)
        } catch {
            draft.message = error.localizedDescription
        }
    }

    private func exportConfigFile() {
        let panel = NSSavePanel()
        panel.title = L("导出配置")
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "ticker-config.json"
        panel.canCreateDirectories = true
        presentModalPanel(panel) {
            guard let url = panel.url else { return }
            do {
                let data = try ConfigFile.contents() ?? ConfigFile.defaults()
                try data.write(to: url, options: .atomic)
                draft.message = L("配置已导出至 %@", url.lastPathComponent)
            } catch {
                draft.message = error.localizedDescription
            }
        }
    }

    private func importConfigFile() {
        let panel = NSOpenPanel()
        panel.title = L("导入配置")
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        presentModalPanel(panel) {
            guard let url = panel.url else { return }
            do {
                let data = try Data(contentsOf: url)
                let current = try ConfigFile.contents()
                var message = L("已导入配置并生效")
                do { try ConfigFile.save(data, replacing: current) }
                catch let displaced as ConfigFile.Displaced { message = displaced.localizedDescription }
                withAnimation(PanelMotion.snappy(reduced: reduced)) { draft.load() }
                onSaved()
                draft.message = message
            } catch {
                draft.message = L("导入失败：%@", error.localizedDescription)
            }
        }
    }

    @inline(never)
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
                        ChoiceChipStrip(
                            choices: [("stacked", L("双行标签")), ("single", L("单行紧凑"))],
                            selection: stringBinding("menubar.layout", default: "stacked")
                        )
                        Spacer()
                    }

                    FormRow(L("分隔符"), width: labelWidth, primary: true) {
                        let sep = stringBinding("menubar.separator", default: " | ")
                        HStack(spacing: 5) {
                            ChoiceChipStrip(
                                choices: [(" | ", L("竖线 │")), (" · ", L("圆点 ·")), (" ", L("空格")), ("", L("无"))],
                                selection: sep
                            )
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
                        Text("\(cleanNumberString(sizeBinding.wrappedValue)) pt")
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

    @inline(never)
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
                            ChoiceChipStrip(
                                choices: [15, 30, 60, 180, 300].map { (String($0), L10n.duration($0)) },
                                selection: Binding(
                                    get: { String(Int(idleSec.wrappedValue.rounded())) },
                                    set: { if let v = Double($0) { idleSec.wrappedValue = v } }
                                )
                            )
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
                    ChoiceChipStrip(
                        choices: [("420", L("标准 420")), ("480", L("舒适 480")), ("540", L("宽屏 540"))],
                        selection: Binding(
                            get: { String(Int(max(420, widthVal.wrappedValue).rounded())) },
                            set: { if let v = Double($0) { widthVal.wrappedValue = v } }
                        )
                    )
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

            sectionCard(title: L("锁屏与息屏记录"), icon: "lock.shield", subtitle: L("锁屏或息屏时按空闲频率继续记录历史与告警（系统休眠时始终暂停）")) {
                VStack(alignment: .leading, spacing: 9) {
                    toggleRow(
                        L("接电时继续记录"),
                        detail: L("接通电源时锁屏或息屏仍采集数据，适合长时间任务监控"),
                        key: "sampling.recordWhileLockedOnAC"
                    )
                    Divider().opacity(0.45)
                    toggleRow(
                        L("电池供电时继续记录"),
                        detail: L("未接电源时锁屏或息屏仍采集数据，可能略微增加待机耗电"),
                        key: "sampling.recordWhileLockedOnBattery"
                    )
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

    @inline(never)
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

    @inline(never)
    private func activityOptions(_ title: String, selection: Binding<String>, choices: [(id: String, label: String)]) -> some View {
        HStack {
            Text(title).font(.system(size: 12))
            Spacer()
            ChoiceChipStrip(choices: choices.map { ($0.id, $0.label) }, selection: selection)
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
                    VStack(alignment: .leading, spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L("进程显示数量")).font(.system(size: 12, weight: .medium))
                            Text(L("列表中最多显示的进程数，选不限制可查看全部")).font(.caption).foregroundStyle(.secondary)
                        }
                        let limit = intBinding("ports.processLimit", default: 40)
                        let presets: [(String, String)] = [("20", "20"), ("40", "40"), ("80", "80"), ("150", "150"), ("0", L("不限制"))]
                        HStack(spacing: 4) {
                            ChoiceChipStrip(
                                choices: presets,
                                selection: Binding(
                                    get: { String(limit.wrappedValue) },
                                    set: { if let v = Int($0) { limit.wrappedValue = v } }
                                ),
                                compact: true,
                                animate: true
                            )
                            if !presets.contains(where: { $0.0 == String(limit.wrappedValue) }) {
                                StatusPill(text: "\(limit.wrappedValue)", color: .accentColor)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }

            sectionCard(title: L("端口默认筛选"), icon: "line.3.horizontal.decrease.circle", subtitle: L("打开端口页时的默认筛选，页内仍可随时切换")) {
                VStack(alignment: .leading, spacing: 9) {
                    toggleRow(L("监听与绑定"), key: "ports.showListening")
                    toggleRow(L("已建立连接"), key: "ports.showEstablished")
                    toggleRow(L("仅开发服务"), detail: L("保留开发服务与自定义端口，过滤系统及临时回环端口"), key: "ports.devOnly")
                    Divider().opacity(0.45)
                    activityOptions(L("协议类型"), selection: stringBinding("ports.transport", default: "all"),
                                    choices: [("all", L("全部")), ("tcp", L("仅 TCP")), ("udp", L("仅 UDP"))])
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
                if draft.dirty {
                    confirmReload = true
                } else {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { draft.load() }
                }
            }
            .buttonStyle(TickerButtonStyle())
            .disabled(!draft.loaded)

            Button {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    if draft.save() { onSaved() }
                }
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
        let state: (icon: String?, text: String, color: Color)? = {
            if !errorText.isEmpty { return ("exclamationmark.triangle.fill", errorText, .orange) }
            if draft.dirty { return (nil, L("未保存（⌘S）"), .secondary) }
            if draft.savedBanner { return ("checkmark.circle.fill", L("已保存"), .green) }
            return nil
        }()
        if let state {
            HStack(spacing: 5) {
                if let icon = state.icon {
                    Image(systemName: icon)
                        .font(.system(size: 11))
                        .foregroundStyle(state.color)
                } else {
                    Circle().fill(Color.orange).frame(width: 6, height: 6)
                }
                Text(state.text)
                    .font(.caption)
                    .foregroundStyle(!errorText.isEmpty ? .primary : state.color)
                    .lineLimit(2)
            }
            .transition(reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.92, anchor: .leading)))
        }
    }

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
    @Environment(\.accessibilityReduceMotion) private var reduced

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
            .animation(PanelMotion.quick(reduced: reduced), value: hovered)
            .animation(PanelMotion.quick(reduced: reduced), value: active)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct LoginItemSetting: View {
    @State private var status: SMAppService.Status = .notRegistered
    @State private var error: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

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
                .transition(.opacity)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .transition(.opacity)
            }
        }
        .animation(PanelMotion.snappy(reduced: reduced), value: status)
        .animation(PanelMotion.snappy(reduced: reduced), value: error)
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

                    RunnerDualFieldRow(
                        draft: draft,
                        rowTitle: L("速度阈值"),
                        labelWidth: labelWidth,
                        lowLabel: L("起步"),
                        lowKey: "menubar.runner.minValue",
                        lowDefault: MenuBarRunner.metricScale(for: metric).defaultMin,
                        highLabel: L("满速"),
                        highKey: "menubar.runner.maxValue",
                        highDefault: MenuBarRunner.metricScale(for: metric).defaultMax,
                        uiScale: MenuBarRunner.metricScale(for: metric).uiScale,
                        unit: MenuBarRunner.metricScale(for: metric).uiUnit,
                        precision: 100
                    )
                    RunnerDualFieldRow(
                        draft: draft,
                        rowTitle: L("动画速度"),
                        labelWidth: labelWidth,
                        lowLabel: L("初始"),
                        lowKey: "menubar.runner.minSpeed",
                        lowDefault: MenuBarRunner.defaultMinSpeed,
                        highLabel: L("最终"),
                        highKey: "menubar.runner.maxSpeed",
                        highDefault: MenuBarRunner.defaultMaxSpeed,
                        uiScale: 1,
                        unit: "fps",
                        precision: 10
                    )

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
                                ChoiceChipStrip(
                                    choices: [
                                        ("threshold", L("跟随阈值")),
                                        ("system", L("跟随系统")),
                                        ("custom", L("自定义"))
                                    ],
                                    selection: Binding(
                                        get: { colorMode },
                                        set: { picked in
                                            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                                switch picked {
                                                case "threshold": draft.values.removeValue(forKey: "menubar.runner.color")
                                                case "system": draft.values["menubar.runner.color"] = "system"
                                                default: if !isCustomColor { draft.values["menubar.runner.color"] = "#0A84FF" }
                                                }
                                            }
                                        }
                                    ),
                                    compact: true
                                )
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
                        ChoiceChipStrip(
                            choices: RunnerPosition.allCases.map { ($0.rawValue, $0.title) },
                            selection: Binding(
                                get: { position },
                                set: { draft.values["menubar.runner.position"] = $0 }
                            )
                        )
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

private struct RunnerDualFieldRow: View {
    @ObservedObject var draft: SettingsDraft
    let rowTitle: String
    let labelWidth: CGFloat
    let lowLabel: String
    let lowKey: String
    let lowDefault: Double
    let highLabel: String
    let highKey: String
    let highDefault: Double
    let uiScale: Double
    let unit: String
    let precision: Double
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func formatted(_ raw: Double) -> String {
        let v = raw / uiScale
        let rounded = (v * precision).rounded() / precision
        if let integer = Int(exactly: rounded) { return String(integer) }
        return String(rounded.isFinite ? rounded : v)
    }

    private func fieldBinding(_ key: String, fallback: Double) -> Binding<String> {
        Binding(
            get: {
                if let str = draft.values[key] as? String, let raw = Double(str), raw.isFinite {
                    return formatted(raw)
                }
                return formatted(fallback)
            },
            set: { text in
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                var next = draft.values
                if trimmed.isEmpty {
                    next.removeValue(forKey: key)
                } else if uiScale != 1, let displayVal = Double(trimmed), displayVal.isFinite {
                    let rawVal = displayVal * uiScale
                    next[key] = Int(exactly: rawVal).map(String.init) ?? String(rawVal)
                } else {
                    next[key] = trimmed
                }
                draft.values = next
            }
        )
    }

    private var hasCustom: Bool {
        draft.values[lowKey] != nil || draft.values[highKey] != nil
    }

    var body: some View {
        FormRow(rowTitle, width: labelWidth, primary: true) {
            HStack(spacing: 5) {
                Text(lowLabel).font(.system(size: 11)).foregroundStyle(.secondary)
                TextField(formatted(lowDefault), text: fieldBinding(lowKey, fallback: lowDefault))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 56)
                    .monospacedDigit()
                Text("–").foregroundStyle(.tertiary)
                Text(highLabel).font(.system(size: 11)).foregroundStyle(.secondary)
                TextField(formatted(highDefault), text: fieldBinding(highKey, fallback: highDefault))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 56)
                    .monospacedDigit()
                if !unit.isEmpty {
                    Text(unit).font(.caption).foregroundStyle(.secondary)
                }
                if hasCustom {
                    Button(L("默认")) {
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            var next = draft.values
                            next.removeValue(forKey: lowKey)
                            next.removeValue(forKey: highKey)
                            draft.values = next
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .transition(.opacity)
                }
            }
            .animation(PanelMotion.quick(reduced: reduced), value: hasCustom)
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

        presentModalPanel(panel) {
            if !panel.urls.isEmpty { startImport(panel.urls) }
        }
    }
}

@MainActor
@inline(never)
private func presentModalPanel(_ panel: NSSavePanel, onOK: @escaping () -> Void) {
    if let window = NSApp.keyWindow {
        panel.beginSheetModal(for: window) { if $0 == .OK { onOK() } }
    } else if panel.runModal() == .OK {
        onOK()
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
                        backdropButton(isDark: true, icon: "moon.fill", helpText: L("深色背景"))
                        backdropButton(isDark: false, icon: "sun.max.fill", helpText: L("浅色背景"))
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

    @inline(never)
    private func backdropButton(isDark: Bool, icon: String, helpText: String) -> some View {
        let active = darkBackdrop == isDark
        return Button {
            withAnimation(PanelMotion.snappy(reduced: reduced)) { darkBackdrop = isDark }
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

    @inline(never)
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
            .background(CapsuleSurface(
                fill: active ? tint.opacity(0.16) : Color.primary.opacity(0.045),
                stroke: active ? tint.opacity(0.45) : Color.primary.opacity(0.08)
            ))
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
    @Environment(\.accessibilityReduceMotion) private var reduced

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
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            stopRecording()
                            spec = ""
                            hint = nil
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .transition(reduced ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                    .help(L("停用全局快捷键"))
                }
            }

            if let hint {
                Text(hint).font(.caption).foregroundStyle(.orange)
                    .transition(.opacity)
            } else if !isValid {
                Text(L("当前快捷键「%@」格式不受支持，请重新录制。", spec)).font(.caption).foregroundStyle(.red)
                    .transition(.opacity)
            }
        }
        .animation(PanelMotion.quick(reduced: reduced), value: recording)
        .animation(PanelMotion.quick(reduced: reduced), value: spec.isEmpty)
        .animation(PanelMotion.quick(reduced: reduced), value: hint)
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
            guard let keyName = HotKeys.keyName(for: event.keyCode) else {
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
}
