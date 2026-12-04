import Foundation
import SwiftUI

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
    T:menubar.runner.defaultAnimation:默认动作
    T:menubar.runner.activeState:固定状态
    c:menubar.runner.states:状态与图标
    B:menubar.runner.template:自适应单色模板
    t:menubar.runner.color:图标颜色
    c:menubar.items:显示项目
    c:menubar.thresholds:阈值与颜色
    c:menubar.presets:自定义预设
    n:panel.width:面板宽度
    n:panel.height:面板高度
    b:panel.closeOnClickOutside:点击弹窗外自动关闭
    n:panel.autoCloseIdleSeconds:闲置自动关闭时间
    c:panel.cards:卡片顺序
    c:panel.hiddenCards:隐藏卡片
    c:panel.hiddenMetrics:隐藏参数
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

    // Only this draft's unpublished imports are disposable. Saved assets may be referenced by backups.
    private var pendingRunners = Set<String>()

    func useImportedRunner(_ name: String, template: Bool) {
        selectRunnerAsset(name, template: template)
        pendingRunners.insert(name)
    }

    func registerPendingRunner(_ name: String) {
        pendingRunners.insert(name)
    }

    func selectRunnerAsset(_ name: String, template: Bool) {
        var next = values
        next["menubar.runner.enabled"] = "true"
        next["menubar.runner.style"] = RunnerStyle.custom.rawValue
        next["menubar.runner.customPath"] = name
        next.removeValue(forKey: "menubar.runner.defaultAnimation")
        next["menubar.runner.template"] = template ? "true" : "false"
        values = next
    }

    private func referencedRunnerPaths(in map: [String: Any]) -> Set<String> {
        var used = Set<String>()
        if let base = map["menubar.runner.customPath"] as? String, !base.isEmpty { used.insert(base) }
        if let states = map["menubar.runner.states"] as? [[String: Any]] {
            for row in states {
                if let p = row["customPath"] as? String, !p.isEmpty { used.insert(p) }
            }
        }
        return used
    }

    @Published var values = [String: Any]() {
        didSet {
            if !pendingRunners.isEmpty {
                let referenced = referencedRunnerPaths(in: values)
                let orphaned = pendingRunners.subtracting(referenced)
                for path in orphaned {
                    try? FileManager.default.removeItem(at: MenuBarRunner.runnersDirectory.appendingPathComponent(path))
                    pendingRunners.remove(path)
                }
            }
            let nextDirty = !(values as NSDictionary).isEqual(to: original)
            if dirty != nextDirty { dirty = nextDirty }
            if savedBanner && nextDirty { savedBanner = false }
        }
    }
    @Published var previewRunnerState: String?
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

    var savedMenuPresets: [[String: Any]] {
        values["menubar.presets"] as? [[String: Any]] ?? []
    }

    func saveCurrentMenuPreset(named rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let menu = previewMenuConfig()
        let preset = Config.Menu.SavedPreset(
            name: name,
            layout: menu.layout,
            font: menu.font,
            separator: menu.separator,
            leftPadding: menu.leftPadding,
            rightPadding: menu.rightPadding,
            itemSpacing: menu.itemSpacing,
            hideWhenIdle: menu.hideWhenIdle,
            items: menu.items,
            runner: menu.runner
        )
        guard let encoded = try? JSONEncoder().encode(preset),
              let dict = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any] else { return }
        var list = savedMenuPresets
        if let idx = list.firstIndex(where: { ($0["name"] as? String) == name }) {
            list[idx] = dict
        } else {
            list.append(dict)
        }
        var next = values
        next["menubar.presets"] = list
        values = next
    }

    func applySavedMenuPreset(at index: Int) {
        let list = savedMenuPresets
        guard list.indices.contains(index) else { return }
        let entry = list[index]
        var next = values
        if let layout = entry["layout"] as? String { next["menubar.layout"] = layout }
        if let font = entry["font"] as? [String: Any] {
            if let name = font["name"] as? String { next["menubar.font.name"] = name }
            if let size = (font["size"] as? NSNumber)?.doubleValue { next["menubar.font.size"] = cleanNumberString(size) }
            if let weight = font["weight"] as? String { next["menubar.font.weight"] = weight }
            else { next.removeValue(forKey: "menubar.font.weight") }
        }
        if let sep = entry["separator"] as? String { next["menubar.separator"] = sep }
        if let lp = (entry["leftPadding"] as? NSNumber)?.intValue { next["menubar.leftPadding"] = String(lp) }
        if let rp = (entry["rightPadding"] as? NSNumber)?.intValue { next["menubar.rightPadding"] = String(rp) }
        if let sp = (entry["itemSpacing"] as? NSNumber)?.intValue { next["menubar.itemSpacing"] = String(sp) }
        if let h = entry["hideWhenIdle"] as? Bool { next["menubar.hideWhenIdle"] = h ? "true" : "false" }
        if let items = entry["items"] as? [[String: Any]] { next["menubar.items"] = items }
        if let runner = entry["runner"] as? [String: Any] {
            let boolKeys = ["enabled", "pauseBelowMin", "template"]
            let strKeys = ["style", "metric", "position", "customPath", "defaultAnimation", "activeState", "color"]
            let numKeys = ["minValue", "maxValue", "minSpeed", "maxSpeed"]
            for k in boolKeys {
                if let b = runner[k] as? Bool { next["menubar.runner." + k] = b ? "true" : "false" }
                else { next.removeValue(forKey: "menubar.runner." + k) }
            }
            for k in strKeys {
                if let s = runner[k] as? String, !s.isEmpty { next["menubar.runner." + k] = s }
                else { next.removeValue(forKey: "menubar.runner." + k) }
            }
            for k in numKeys {
                if let n = (runner[k] as? NSNumber)?.doubleValue { next["menubar.runner." + k] = cleanNumberString(n) }
                else { next.removeValue(forKey: "menubar.runner." + k) }
            }
            if let states = runner["states"] as? [[String: Any]], !states.isEmpty {
                next["menubar.runner.states"] = states
            } else {
                next.removeValue(forKey: "menubar.runner.states")
            }
        }
        previewRunnerState = nil
        values = next
    }

    func deleteSavedMenuPreset(at index: Int) {
        var list = savedMenuPresets
        guard list.indices.contains(index) else { return }
        list.remove(at: index)
        var next = values
        if list.isEmpty { next.removeValue(forKey: "menubar.presets") }
        else { next["menubar.presets"] = list }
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
        if let a = str("menubar.runner.defaultAnimation"), !a.isEmpty { menu.runner.defaultAnimation = a }
        if let s = str("menubar.runner.activeState"), !s.isEmpty { menu.runner.activeState = s }
        if let rawStates = values["menubar.runner.states"] as? [[String: Any]], !rawStates.isEmpty {
            menu.runner.states = rawStates.compactMap { entry in
                guard let name = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
                let val: RuleValue?
                if let n = entry["value"] as? NSNumber {
                    val = .number(n.doubleValue)
                } else if let s = entry["value"] as? String {
                    val = Double(s).map(RuleValue.number) ?? .text(s)
                } else {
                    val = nil
                }
                return Config.Menu.Runner.StateRule(
                    name: name,
                    enabled: entry["enabled"] as? Bool,
                    trigger: entry["trigger"] as? String,
                    metric: entry["metric"] as? String,
                    op: entry["op"] as? String,
                    value: val,
                    duration: (entry["for"] as? NSNumber)?.doubleValue,
                    style: entry["style"] as? String,
                    customPath: entry["customPath"] as? String,
                    animation: entry["animation"] as? String,
                    template: entry["template"] as? Bool,
                    color: entry["color"] as? String,
                    speedMetric: entry["speedMetric"] as? String,
                    minValue: (entry["minValue"] as? NSNumber)?.doubleValue,
                    maxValue: (entry["maxValue"] as? NSNumber)?.doubleValue,
                    minSpeed: (entry["minSpeed"] as? NSNumber)?.doubleValue,
                    maxSpeed: (entry["maxSpeed"] as? NSNumber)?.doubleValue,
                    pauseBelowMin: entry["pauseBelowMin"] as? Bool
                )
            }
        }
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
                    gradient: entry["gradient"] as? Bool,
                    pairNetwork: entry["pairNetwork"] as? Bool,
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
            pendingRunners.removeAll()
            baseline = data
            original = values
            load()
            savedBanner = true
            return true
        } catch let error as ConfigFile.Displaced {
            pendingRunners.removeAll()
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
