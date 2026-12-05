import Foundation
import Observation
import SwiftUI

private enum FieldKind { case text, number, toggle, collection, optionalNumber, optionalText, optionalToggle }

private struct ManagedField {
    let id: String
    let label: String
    let kind: FieldKind
}

@MainActor @Observable
final class SettingsDraft {
    private static let fieldSpecs = """
    t:theme
    t:language
    t:hotkey
    b:updates.autoCheck
    b:updates.autoInstall
    t:updates.channel
    t:updates.mirror
    n:sampling.active:接电活跃
    n:sampling.onBattery:电池供电
    n:sampling.panelOpen:面板展开
    n:sampling.idle:空闲降频
    n:sampling.processes:进程列表
    b:sampling.recordWhileLockedOnAC
    b:sampling.recordWhileLockedOnBattery
    t:menubar.font.name
    t:menubar.font.weight
    n:menubar.font.size:默认字号
    t:menubar.layout
    t:menubar.separator
    n:menubar.leftPadding:左边距
    n:menubar.rightPadding:右边距
    n:menubar.itemSpacing:项目间距
    b:menubar.hideWhenIdle
    b:menubar.runner.enabled
    t:menubar.runner.style
    t:menubar.runner.metric
    t:menubar.runner.position
    N:menubar.runner.minValue:起步阈值
    N:menubar.runner.maxValue:满速阈值
    N:menubar.runner.minSpeed:初始速度
    N:menubar.runner.maxSpeed:最终速度
    B:menubar.runner.pauseBelowMin
    T:menubar.runner.customPath
    T:menubar.runner.defaultAnimation
    T:menubar.runner.activeState
    c:menubar.runner.states
    B:menubar.runner.template
    t:menubar.runner.color
    c:menubar.items
    c:menubar.thresholds
    c:menubar.presets
    n:panel.width:面板宽度
    n:panel.height:面板高度
    b:panel.closeOnClickOutside
    n:panel.autoCloseIdleSeconds:闲置自动关闭时间
    c:panel.cards
    c:panel.hiddenCards
    c:panel.hiddenMetrics
    c:panel.curveWindow
    b:panel.persistHistory
    t:ports.defaultSubPage
    t:ports.processSort
    b:ports.groupProcesses
    n:ports.processLimit:进程显示数量
    n:ports.refresh:端口列表
    b:ports.showEstablished
    b:ports.showListening
    b:ports.devOnly
    t:ports.transport
    b:ports.confirmBeforeKill
    b:ports.gracefulFirst
    c:ports.excludePorts
    c:alerts
    """

    private static let allFields: [ManagedField] = {
        fieldSpecs.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 2)
            guard parts.count >= 2 else { return nil }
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
            let label = parts.count > 2 ? String(parts[2]) : ""
            return ManagedField(id: String(parts[1]), label: label, kind: kind)
        }
    }()

    @ObservationIgnored private var baseline: Data?
    @ObservationIgnored private var document = [String: Any]()
    @ObservationIgnored private var original = [String: Any]()
    @ObservationIgnored private var storage = [String: Any]()
    @ObservationIgnored private var dirtyKeys = Set<String>()
    @ObservationIgnored private var cachedPreviewMenu: Config.Menu?
    @ObservationIgnored private var cachedStatesRev = -1
    @ObservationIgnored private var cachedStates: [Config.Menu.Runner.StateRule]?
    @ObservationIgnored private var cachedItemsRev = -1
    @ObservationIgnored private var cachedItems: [Config.Menu.Item] = []
    @ObservationIgnored private var cachedThresholdsRev = -1
    @ObservationIgnored private var cachedThresholds: [String: Config.Menu.Threshold] = [:]

    // Only this draft's unpublished imports are disposable. Saved assets may be referenced by backups.
    @ObservationIgnored private var pendingRunners = Set<String>()

    // Domain-scoped revision tokens so editing one section never invalidates sibling cards.
    private(set) var generalRev = 0
    private(set) var panelRev = 0
    private(set) var samplingRev = 0
    private(set) var portsRev = 0
    private(set) var alertsRev = 0
    private(set) var menuPresetsRev = 0
    private(set) var menuRunnerRev = 0
    private(set) var menuLayoutRev = 0
    private(set) var menuItemsRev = 0
    private(set) var menuThresholdsRev = 0
    private(set) var menuPreviewRev = 0

    var previewRunnerState: String?
    private(set) var dirty = false
    var runtimeIssue: String?
    var message = ""
    var savedBanner = false
    private(set) var loadRevision = 0
    var repair = false
    var loaded = false

    private static func valuesEqual(_ lhs: Any?, _ rhs: Any?) -> Bool {
        if lhs == nil && rhs == nil { return true }
        guard let a = lhs as? NSObject, let b = rhs as? NSObject else { return false }
        return a.isEqual(b)
    }

    private func touchDomain(for key: String) {
        if key.hasPrefix("menubar.runner.") { _ = menuRunnerRev; return }
        if key == "menubar.thresholds" { _ = menuThresholdsRev; return }
        if key == "menubar.items" { _ = menuItemsRev; return }
        if key == "menubar.presets" { _ = menuPresetsRev; return }
        if key.hasPrefix("menubar.") { _ = menuLayoutRev; return }
        if key.hasPrefix("panel.") { _ = panelRev; return }
        if key.hasPrefix("sampling.") { _ = samplingRev; return }
        if key.hasPrefix("ports.") { _ = portsRev; return }
        if key == "alerts" { _ = alertsRev; return }
        _ = generalRev
    }

    private func bumpAllDomains() {
        generalRev &+= 1
        panelRev &+= 1
        samplingRev &+= 1
        portsRev &+= 1
        alertsRev &+= 1
        menuPresetsRev &+= 1
        menuRunnerRev &+= 1
        menuLayoutRev &+= 1
        menuItemsRev &+= 1
        menuThresholdsRev &+= 1
        menuPreviewRev &+= 1
    }

    private func commitChanges(for changedKeys: [String]) {
        var touchedMenuPreview = false
        var touchedRunnerPaths = false
        var bumpGeneral = false, bumpPanel = false, bumpSampling = false, bumpPorts = false, bumpAlerts = false
        var bumpPresets = false, bumpRunner = false, bumpLayout = false, bumpItems = false, bumpThresholds = false

        for key in changedKeys {
            if Self.valuesEqual(storage[key], original[key]) {
                dirtyKeys.remove(key)
            } else {
                dirtyKeys.insert(key)
            }

            if key.hasPrefix("menubar.runner.") {
                bumpRunner = true
                touchedMenuPreview = true
                if key == "menubar.runner.customPath" || key == "menubar.runner.states" {
                    touchedRunnerPaths = true
                }
            } else if key == "menubar.thresholds" {
                bumpThresholds = true
                touchedMenuPreview = true
            } else if key == "menubar.items" {
                bumpItems = true
                touchedMenuPreview = true
            } else if key == "menubar.presets" {
                bumpPresets = true
            } else if key.hasPrefix("menubar.") {
                bumpLayout = true
                touchedMenuPreview = true
                if key == "menubar.layout" { bumpItems = true }
            } else if key.hasPrefix("panel.") {
                bumpPanel = true
            } else if key.hasPrefix("sampling.") {
                bumpSampling = true
            } else if key.hasPrefix("ports.") {
                bumpPorts = true
                if key == "ports.refresh" { bumpSampling = true }
            } else if key == "alerts" {
                bumpAlerts = true
            } else {
                bumpGeneral = true
            }
        }

        if touchedMenuPreview { cachedPreviewMenu = nil }
        if touchedRunnerPaths && !pendingRunners.isEmpty {
            let referenced = referencedRunnerPaths(in: storage)
            let orphaned = pendingRunners.subtracting(referenced)
            for path in orphaned {
                try? FileManager.default.removeItem(at: MenuBarRunner.runnersDirectory.appendingPathComponent(path))
                pendingRunners.remove(path)
            }
        }

        let nextDirty = !dirtyKeys.isEmpty
        if dirty != nextDirty { dirty = nextDirty }
        if savedBanner && nextDirty { savedBanner = false }

        if bumpGeneral { generalRev &+= 1 }
        if bumpPanel { panelRev &+= 1 }
        if bumpSampling { samplingRev &+= 1 }
        if bumpPorts { portsRev &+= 1 }
        if bumpAlerts { alertsRev &+= 1 }
        if bumpPresets { menuPresetsRev &+= 1 }
        if bumpRunner { menuRunnerRev &+= 1 }
        if bumpLayout { menuLayoutRev &+= 1 }
        if bumpItems { menuItemsRev &+= 1 }
        if bumpThresholds { menuThresholdsRev &+= 1 }
        if touchedMenuPreview { menuPreviewRev &+= 1 }
    }

    func value(forKey key: String) -> Any? {
        touchDomain(for: key)
        return storage[key]
    }

    func rawValue(forKey key: String) -> Any? {
        storage[key]
    }

    func setValue(_ value: Any?, forKey key: String) {
        let prev = storage[key]
        if let value {
            guard !Self.valuesEqual(prev, value) else { return }
            storage[key] = value
        } else {
            guard prev != nil else { return }
            storage.removeValue(forKey: key)
        }
        commitChanges(for: [key])
    }

    func setValues(_ updates: [String: Any?]) {
        guard !updates.isEmpty else { return }
        var changed: [String] = []
        changed.reserveCapacity(updates.count)
        for (key, maybeValue) in updates {
            let prev = storage[key]
            if let value = maybeValue {
                if !Self.valuesEqual(prev, value) {
                    storage[key] = value
                    changed.append(key)
                }
            } else if prev != nil {
                storage.removeValue(forKey: key)
                changed.append(key)
            }
        }
        guard !changed.isEmpty else { return }
        commitChanges(for: changed)
    }

    func stringBinding(_ key: String, default fallback: String = "") -> Binding<String> {
        Binding(
            get: { self.value(forKey: key) as? String ?? fallback },
            set: { self.setValue($0, forKey: key) }
        )
    }

    func boolBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { (self.value(forKey: key) as? String) == "true" },
            set: { self.setValue($0 ? "true" : "false", forKey: key) }
        )
    }

    func doubleBinding(_ key: String, default fallback: Double) -> Binding<Double> {
        Binding(
            get: {
                guard let text = self.value(forKey: key) as? String, let v = Double(text), v.isFinite else { return fallback }
                return v
            },
            set: {
                let scaled = $0 * 100
                let rounded = scaled.isFinite ? scaled.rounded() / 100 : $0
                let formatted = Int(exactly: rounded).map(String.init) ?? String(rounded)
                self.setValue(formatted, forKey: key)
            }
        )
    }

    func intBinding(_ key: String, default fallback: Int) -> Binding<Int> {
        Binding(
            get: { Int(Double(self.value(forKey: key) as? String ?? "") ?? Double(fallback)) },
            set: { self.setValue(String($0), forKey: key) }
        )
    }

    func anyBinding(_ key: String, fallback: Any) -> Binding<Any> {
        Binding(
            get: { self.value(forKey: key) ?? fallback },
            set: { self.setValue($0, forKey: key) }
        )
    }

    func useImportedRunner(_ name: String, template: Bool) {
        selectRunnerAsset(name, template: template)
        pendingRunners.insert(name)
    }

    func registerPendingRunner(_ name: String) {
        pendingRunners.insert(name)
    }

    func selectRunnerAsset(_ name: String, template: Bool) {
        setValues([
            "menubar.runner.enabled": "true",
            "menubar.runner.style": RunnerStyle.custom.rawValue,
            "menubar.runner.customPath": name,
            "menubar.runner.defaultAnimation": nil,
            "menubar.runner.template": template ? "true" : "false",
        ])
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

    func releaseSavedValues() {
        guard loaded, !dirty else { return }
        baseline = nil
        document = [:]
        original = [:]
        storage = [:]
        dirtyKeys.removeAll()
        cachedPreviewMenu = nil
        cachedStatesRev = -1
        cachedStates = nil
        cachedItemsRev = -1
        cachedItems = []
        cachedThresholdsRev = -1
        cachedThresholds = [:]
        dirty = false
        savedBanner = false
        loaded = false
        bumpAllDomains()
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
                try load(disk: current)
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func load() {
        do {
            try load(disk: ConfigFile.contents())
        } catch {
            message = error.localizedDescription
        }
    }

    private func load(disk: Data?) throws {
        let data = try disk ?? ConfigFile.defaults()
        var fields = [String: Any]()
        do {
            _ = try ConfigFile.decode(data)
            let object = try ConfigFile.document(data)
            let lookup = object as NSDictionary
            for field in Self.allFields {
                let value = lookup.value(forKeyPath: field.id)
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
        storage = fields
        dirtyKeys.removeAll()
        cachedPreviewMenu = nil
        cachedStatesRev = -1
        cachedStates = nil
        cachedItemsRev = -1
        cachedItems = []
        cachedThresholdsRev = -1
        cachedThresholds = [:]
        dirty = false
        savedBanner = false
        loaded = true
        loadRevision &+= 1
        bumpAllDomains()
    }

    func applyMenuPreset(_ preset: MenuBarPreset) {
        let menu = preset.makeMenu()
        guard let items = try? ConfigFile.jsonObject(from: menu.items) else { return }
        setValues([
            "menubar.items": items,
            "menubar.font.name": menu.font.name,
            "menubar.font.weight": menu.font.resolvedWeight.rawValue,
            "menubar.font.size": String(menu.font.size),
            "menubar.separator": menu.separator,
            "menubar.leftPadding": String(menu.leftPadding),
            "menubar.rightPadding": String(menu.rightPadding),
            "menubar.itemSpacing": String(menu.itemSpacing),
            "menubar.layout": menu.layout,
        ])
    }

    var savedMenuPresets: [[String: Any]] {
        _ = menuPresetsRev
        return storage["menubar.presets"] as? [[String: Any]] ?? []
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
        guard let dict = (try? ConfigFile.jsonObject(from: preset)) as? [String: Any] else { return }
        var list = storage["menubar.presets"] as? [[String: Any]] ?? []
        if let idx = list.firstIndex(where: { ($0["name"] as? String) == name }) {
            list[idx] = dict
        } else {
            list.append(dict)
        }
        setValue(list, forKey: "menubar.presets")
    }

    func applySavedMenuPreset(at index: Int) {
        let list = storage["menubar.presets"] as? [[String: Any]] ?? []
        guard list.indices.contains(index) else { return }
        let entry = list[index]
        var updates: [String: Any?] = [:]
        if let layout = entry["layout"] as? String { updates["menubar.layout"] = layout }
        if let font = entry["font"] as? [String: Any] {
            if let name = font["name"] as? String { updates["menubar.font.name"] = name }
            if let size = (font["size"] as? NSNumber)?.doubleValue { updates["menubar.font.size"] = cleanNumberString(size) }
            if let weight = font["weight"] as? String { updates["menubar.font.weight"] = weight }
            else { updates["menubar.font.weight"] = nil }
        }
        if let sep = entry["separator"] as? String { updates["menubar.separator"] = sep }
        if let lp = (entry["leftPadding"] as? NSNumber)?.intValue { updates["menubar.leftPadding"] = String(lp) }
        if let rp = (entry["rightPadding"] as? NSNumber)?.intValue { updates["menubar.rightPadding"] = String(rp) }
        if let sp = (entry["itemSpacing"] as? NSNumber)?.intValue { updates["menubar.itemSpacing"] = String(sp) }
        if let h = entry["hideWhenIdle"] as? Bool { updates["menubar.hideWhenIdle"] = h ? "true" : "false" }
        if let items = entry["items"] as? [[String: Any]] { updates["menubar.items"] = items }
        if let runner = entry["runner"] as? [String: Any] {
            for spec in "b:enabled b:pauseBelowMin b:template s:style s:metric s:position s:customPath s:defaultAnimation s:activeState s:color n:minValue n:maxValue n:minSpeed n:maxSpeed".split(separator: " ") {
                let k = String(spec.dropFirst(2))
                let raw = runner[k]
                let encoded: String?
                switch spec.first {
                case "b": encoded = (raw as? Bool).map { $0 ? "true" : "false" }
                case "s": encoded = (raw as? String).flatMap { $0.isEmpty ? nil : $0 }
                default:  encoded = (raw as? NSNumber).map { cleanNumberString($0.doubleValue) }
                }
                updates["menubar.runner." + k] = encoded
            }
            if let states = runner["states"] as? [[String: Any]], !states.isEmpty {
                updates["menubar.runner.states"] = states
            } else {
                updates["menubar.runner.states"] = nil
            }
        }
        previewRunnerState = nil
        setValues(updates)
    }

    func deleteSavedMenuPreset(at index: Int) {
        var list = storage["menubar.presets"] as? [[String: Any]] ?? []
        guard list.indices.contains(index) else { return }
        list.remove(at: index)
        setValue(list.isEmpty ? nil : list, forKey: "menubar.presets")
    }

    func applySamplingPreset(_ preset: SamplingPreset) {
        let p = preset.intervals
        setValues([
            "sampling.active": p.active,
            "sampling.onBattery": p.onBattery,
            "sampling.panelOpen": p.panelOpen,
            "sampling.idle": p.idle,
            "sampling.processes": p.processes,
            "ports.refresh": p.ports,
        ])
    }

    func matchesSamplingPreset(_ preset: SamplingPreset) -> Bool {
        _ = samplingRev
        _ = portsRev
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
            guard let cur = Double(storage[key] as? String ?? ""), let exp = Double(target) else { return false }
            return abs(cur - exp) < 0.001
        }
    }

    @inline(never)
    private static func jsonData(for object: Any) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object)
    }

    private static func decodeFragment<T: Decodable>(_ type: T.Type, from object: Any) -> T? {
        guard let data = jsonData(for: object) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Direct in-memory conversion for threshold dictionaries (avoids JSONSerialization + JSONDecoder on every edit).
    private static func parseThresholds(_ rawRules: [String: [String: Any]]) -> [String: Config.Menu.Threshold] {
        var out: [String: Config.Menu.Threshold] = [:]
        out.reserveCapacity(rawRules.count)
        for (metric, entry) in rawRules {
            let enabled = entry["enabled"] as? Bool
            let direction = entry["direction"] as? String
            let mode = entry["mode"] as? String
            let baseColor = entry["baseColor"] as? String
            if let rawStops = entry["stops"] as? [[String: Any]], !rawStops.isEmpty {
                let stops = rawStops.compactMap { s -> Config.Menu.Threshold.Stop? in
                    guard let v = (s["value"] as? NSNumber)?.doubleValue, v.isFinite else { return nil }
                    return Config.Menu.Threshold.Stop(value: v, color: s["color"] as? String)
                }
                out[metric] = Config.Menu.Threshold(
                    enabled: enabled, direction: direction, mode: mode, baseColor: baseColor, stops: stops
                )
            } else {
                let warn = (entry["warn"] as? NSNumber)?.doubleValue ?? 60
                let crit = (entry["crit"] as? NSNumber)?.doubleValue ?? 85
                let rawColors = entry["colors"] as? [Any] ?? []
                let colors: [String?] = rawColors.map { $0 as? String }
                out[metric] = Config.Menu.Threshold(
                    warn: warn, crit: crit, colors: colors,
                    enabled: enabled, direction: direction, mode: mode, baseColor: baseColor, stops: nil
                )
            }
        }
        return out
    }

    /// Builds a resilient `Config.Menu` from in-progress edits for real-time preview.
    func previewMenuConfig() -> Config.Menu {
        _ = menuPreviewRev
        if let cachedPreviewMenu { return cachedPreviewMenu }
        func str(_ key: String) -> String? { storage[key] as? String }
        func num(_ key: String) -> Double? {
            guard let s = str(key), let v = Double(s), v.isFinite else { return nil }
            return v
        }
        func clampPad(_ key: String) -> Int {
            Int(min(24, max(0, num(key) ?? 1)))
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

        if cachedStatesRev != menuRunnerRev {
            cachedStatesRev = menuRunnerRev
            if let rawStates = storage["menubar.runner.states"] as? [[String: Any]], !rawStates.isEmpty {
                let normalizedStates = rawStates.compactMap { entry -> [String: Any]? in
                    guard let name = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
                    var normalized = entry
                    normalized["name"] = name
                    if let s = entry["value"] as? String, let n = Double(s), n.isFinite {
                        normalized["value"] = n
                    }
                    return normalized
                }
                cachedStates = Self.decodeFragment([Config.Menu.Runner.StateRule].self, from: normalizedStates)
                    ?? normalizedStates.compactMap { Self.decodeFragment(Config.Menu.Runner.StateRule.self, from: $0) }
            } else {
                cachedStates = nil
            }
        }
        menu.runner.states = cachedStates

        if let t = str("menubar.runner.template") { menu.runner.template = (t == "true") }
        if let c = str("menubar.runner.color")?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty { menu.runner.color = c }

        if cachedItemsRev != menuItemsRev {
            cachedItemsRev = menuItemsRev
            if let rawItems = storage["menubar.items"] as? [[String: Any]] {
                cachedItems = Self.decodeFragment([Config.Menu.Item].self, from: rawItems)
                    ?? rawItems.compactMap { Self.decodeFragment(Config.Menu.Item.self, from: $0) }
            } else {
                cachedItems = []
            }
        }
        menu.items = cachedItems

        if cachedThresholdsRev != menuThresholdsRev {
            cachedThresholdsRev = menuThresholdsRev
            if let rawRules = storage["menubar.thresholds"] as? [String: [String: Any]] {
                cachedThresholds = Self.parseThresholds(rawRules)
            } else {
                cachedThresholds = [:]
            }
        }
        menu.thresholds = cachedThresholds

        cachedPreviewMenu = menu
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
                    let cur = storage[field.id] as? NSObject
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
                            throw ConfigFile.Problem(message: L("%@需要有效数字。", L10n.string(field.label)))
                        }
                        value = number
                    case .optionalNumber:
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty { remove(at: path, in: &object); continue }
                        guard let number = Double(trimmed), number.isFinite else {
                            throw ConfigFile.Problem(message: L("%@需要有效数字。", L10n.string(field.label)))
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
            original = storage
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
