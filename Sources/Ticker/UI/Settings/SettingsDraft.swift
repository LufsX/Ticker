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
    b:sampling.throttleBackgroundMetrics
    t:menubar.font.name
    t:menubar.font.weight
    n:menubar.font.size:默认字号
    T:menubar.labelPosition
    T:menubar.labelFont.name
    T:menubar.labelFont.weight
    N:menubar.labelFont.size:标签字号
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

    struct FocusRequest: Equatable {
        let id: Int
        let category: SettingsCategory
        let cardIndex: Int?
    }

    var pendingFocus: FocusRequest?
    @ObservationIgnored private var nextFocusID = 0

    func focus(category: SettingsCategory, cardIndex: Int? = nil) {
        nextFocusID &+= 1
        pendingFocus = FocusRequest(id: nextFocusID, category: category, cardIndex: cardIndex)
    }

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
    var repair = false
    var loaded = false

    private enum Domain: Int, CaseIterable {
        case general, panel, sampling, ports, alerts
        case menuPresets, menuRunner, menuLayout, menuItems, menuThresholds

        static func of(_ key: String) -> Domain {
            if key.hasPrefix("menubar.runner.") { return .menuRunner }
            if key == "menubar.thresholds" { return .menuThresholds }
            if key == "menubar.items" { return .menuItems }
            if key == "menubar.presets" { return .menuPresets }
            if key.hasPrefix("menubar.") { return .menuLayout }
            if key.hasPrefix("panel.") { return .panel }
            if key.hasPrefix("sampling.") { return .sampling }
            if key.hasPrefix("ports.") { return .ports }
            if key == "alerts" { return .alerts }
            return .general
        }

        var affectsMenuPreview: Bool {
            switch self {
            case .menuRunner, .menuThresholds, .menuItems, .menuLayout: return true
            default: return false
            }
        }
    }

    private static func valuesEqual(_ lhs: Any?, _ rhs: Any?) -> Bool {
        if lhs == nil && rhs == nil { return true }
        guard let a = lhs as? NSObject, let b = rhs as? NSObject else { return false }
        return a.isEqual(b)
    }

    private func touchDomain(for key: String) {
        switch Domain.of(key) {
        case .general: _ = generalRev
        case .panel: _ = panelRev
        case .sampling: _ = samplingRev
        case .ports: _ = portsRev
        case .alerts: _ = alertsRev
        case .menuPresets: _ = menuPresetsRev
        case .menuRunner: _ = menuRunnerRev
        case .menuLayout: _ = menuLayoutRev
        case .menuItems: _ = menuItemsRev
        case .menuThresholds: _ = menuThresholdsRev
        }
    }

    private func bump(_ domain: Domain) {
        switch domain {
        case .general: generalRev &+= 1
        case .panel: panelRev &+= 1
        case .sampling: samplingRev &+= 1
        case .ports: portsRev &+= 1
        case .alerts: alertsRev &+= 1
        case .menuPresets: menuPresetsRev &+= 1
        case .menuRunner: menuRunnerRev &+= 1
        case .menuLayout: menuLayoutRev &+= 1
        case .menuItems: menuItemsRev &+= 1
        case .menuThresholds: menuThresholdsRev &+= 1
        }
    }

    private func bumpAllDomains() {
        for domain in Domain.allCases { bump(domain) }
        menuPreviewRev &+= 1
    }

    private func commitChanges(for changedKeys: [String]) {
        var domainMask: UInt16 = 0
        var touchedMenuPreview = false
        for key in changedKeys {
            if Self.valuesEqual(storage[key], original[key]) { dirtyKeys.remove(key) }
            else { dirtyKeys.insert(key) }
            let domain = Domain.of(key)
            domainMask |= 1 << domain.rawValue
            if domain.affectsMenuPreview { touchedMenuPreview = true }
            if key == "menubar.layout" || key == "menubar.labelPosition" { domainMask |= 1 << Domain.menuItems.rawValue }
            else if key == "ports.refresh" { domainMask |= 1 << Domain.sampling.rawValue }
        }
        if touchedMenuPreview { cachedPreviewMenu = nil }

        let nextDirty = !dirtyKeys.isEmpty
        if dirty != nextDirty { dirty = nextDirty }
        if savedBanner && nextDirty { savedBanner = false }

        for domain in Domain.allCases where (domainMask & (1 << domain.rawValue)) != 0 { bump(domain) }
        if touchedMenuPreview { menuPreviewRev &+= 1 }
    }

    func value(forKey key: String) -> Any? {
        touchDomain(for: key)
        return storage[key]
    }

    func rawValue(forKey key: String) -> Any? {
        storage[key]
    }

    private func applyStorageUpdate(_ value: Any?, forKey key: String) -> Bool {
        let prev = storage[key]
        if let value {
            guard !Self.valuesEqual(prev, value) else { return false }
            storage[key] = value
            return true
        }
        guard prev != nil else { return false }
        storage.removeValue(forKey: key)
        return true
    }

    func setValue(_ value: Any?, forKey key: String) {
        if applyStorageUpdate(value, forKey: key) { commitChanges(for: [key]) }
    }

    func setValues(_ updates: [String: Any?]) {
        guard !updates.isEmpty else { return }
        let changed = updates.compactMap { applyStorageUpdate($0.value, forKey: $0.key) ? $0.key : nil }
        if !changed.isEmpty { commitChanges(for: changed) }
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
            set: { self.setValue(cleanNumberString($0, decimals: 2), forKey: key) }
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

    func selectRunnerAsset(_ name: String, template: Bool) {
        setValues([
            "menubar.runner.enabled": "true",
            "menubar.runner.style": RunnerStyle.custom.rawValue,
            "menubar.runner.customPath": name,
            "menubar.runner.defaultAnimation": nil,
            "menubar.runner.template": template ? "true" : "false",
        ])
    }

    private static func encodeField(_ kind: FieldKind, value: Any?) -> Any? {
        switch kind {
        case .collection: return value
        case .toggle: return (value as? Bool) == true ? "true" : "false"
        case .optionalToggle: return (value as? Bool).map { $0 ? "true" : "false" }
        case .number, .optionalNumber: return (value as? NSNumber)?.stringValue
        case .text, .optionalText: return value as? String
        }
    }

    @inline(never)
    @discardableResult
    func resetToDefaults() -> String {
        let doc = Config.defaultDocument()
        let lookup = doc as NSDictionary
        var updates = [String: Any?]()
        updates.reserveCapacity(Self.allFields.count)
        for field in Self.allFields {
            updates.updateValue(Self.encodeField(field.kind, value: lookup.value(forKeyPath: field.id)), forKey: field.id)
        }
        previewRunnerState = nil
        setValues(updates)
        return doc["theme"] as? String ?? "system"
    }

    private func resetCaches() {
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
    }

    func releaseSavedValues() {
        guard loaded, !dirty else { return }
        baseline = nil
        document = [:]
        original = [:]
        storage = [:]
        resetCaches()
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
                fields[field.id] = Self.encodeField(field.kind, value: lookup.value(forKeyPath: field.id))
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
        resetCaches()
        loaded = true
        bumpAllDomains()
    }

    @inline(never)
    func applyMenuPreset(_ preset: MenuBarPreset) {
        let menu = preset.makeMenu()
        let items = menu.items.map { $0.toDict() }
        setValues([
            "menubar.items": items,
            "menubar.labelPosition": menu.labelPosition,
            "menubar.labelFont.name": menu.labelFont?.name,
            "menubar.labelFont.weight": menu.labelFont?.weight,
            "menubar.labelFont.size": menu.labelFont?.size.map { cleanNumberString($0) },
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

    @inline(never)
    func saveCurrentMenuPreset(named rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let menu = previewMenuConfig()
        let preset = Config.Menu.SavedPreset(
            name: name,
            layout: menu.layout,
            labelPosition: menu.labelPosition,
            font: menu.font,
            labelFont: menu.labelFont,
            separator: menu.separator,
            leftPadding: menu.leftPadding,
            rightPadding: menu.rightPadding,
            itemSpacing: menu.itemSpacing,
            hideWhenIdle: menu.hideWhenIdle,
            items: menu.items,
            runner: menu.runner
        )
        let dict = preset.toDict()
        var list = storage["menubar.presets"] as? [[String: Any]] ?? []
        if let idx = list.firstIndex(where: { ($0["name"] as? String) == name }) {
            list[idx] = dict
        } else {
            list.append(dict)
        }
        setValue(list, forKey: "menubar.presets")
    }

    @inline(never)
    func applySavedMenuPreset(at index: Int) {
        let list = storage["menubar.presets"] as? [[String: Any]] ?? []
        guard list.indices.contains(index) else { return }
        let entry = list[index]
        let hasFont = entry["font"] is [String: Any]
        let hasRunner = entry["runner"] is [String: Any]
        let lookup = entry as NSDictionary
        var updates: [String: Any?] = [:]

        for field in Self.allFields where field.id.hasPrefix("menubar.") {
            let subKey = String(field.id.dropFirst("menubar.".count))
            if subKey == "thresholds" || subKey == "presets" { continue }
            let isRunner = subKey.hasPrefix("runner.")
            if isRunner && !hasRunner { continue }
            if subKey.hasPrefix("font.") && !hasFont { continue }

            let raw = lookup.value(forKeyPath: subKey)
            if isRunner {
                let encoded: Any?
                switch field.kind {
                case .toggle, .optionalToggle: encoded = (raw as? Bool).map { $0 ? "true" : "false" }
                case .text, .optionalText: encoded = (raw as? String).flatMap { $0.isEmpty ? nil : $0 }
                case .number, .optionalNumber: encoded = (raw as? NSNumber).map { cleanNumberString($0.doubleValue) }
                case .collection: encoded = (raw as? [[String: Any]]).flatMap { $0.isEmpty ? nil : $0 }
                }
                updates.updateValue(encoded, forKey: field.id)
            } else if let raw, !(raw is NSNull) {
                let encoded: Any? = (field.kind == .number || field.kind == .optionalNumber)
                    ? (raw as? NSNumber).map { cleanNumberString($0.doubleValue) }
                    : Self.encodeField(field.kind, value: raw)
                if let encoded { updates.updateValue(encoded, forKey: field.id) }
            } else if field.id == "menubar.font.weight" || field.id == "menubar.labelPosition" || field.id.hasPrefix("menubar.labelFont.") {
                updates.updateValue(nil, forKey: field.id)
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

    @inline(never)
    func applySamplingPreset(_ preset: SamplingPreset) {
        setValues(Dictionary(uniqueKeysWithValues: preset.keyValuePairs.map { ($0.0, $0.1 as Any?) }))
    }

    @inline(never)
    func matchesSamplingPreset(_ preset: SamplingPreset) -> Bool {
        _ = samplingRev
        _ = portsRev
        return preset.keyValuePairs.allSatisfy { key, target in
            guard let cur = Double(storage[key] as? String ?? ""), let exp = Double(target) else { return false }
            return abs(cur - exp) < 0.001
        }
    }

    /// Builds a resilient `Config.Menu` from in-progress edits for real-time preview.
    @inline(never)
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
        if let rawPos = str("menubar.labelPosition")?.lowercased(), MenuBarLabelPosition(rawValue: rawPos) != nil {
            menu.labelPosition = rawPos
        }
        let fontName = str("menubar.font.name") ?? "System-Regular"
        menu.font.name = fontName.isEmpty ? "System-Regular" : fontName
        if let rawWeight = str("menubar.font.weight")?.lowercased(), MenuBarFontWeight(rawValue: rawWeight) != nil {
            menu.font.weight = rawWeight
        }
        if let rawSize = num("menubar.font.size") {
            menu.font.size = min(16, max(6, rawSize))
        }
        var labelFont = Config.Menu.LabelFont()
        if let lfName = str("menubar.labelFont.name"), !lfName.isEmpty {
            labelFont.name = lfName
        }
        if let lfWeight = str("menubar.labelFont.weight")?.lowercased(), MenuBarFontWeight(rawValue: lfWeight) != nil {
            labelFont.weight = lfWeight
        }
        if let lfSize = num("menubar.labelFont.size") {
            labelFont.size = min(11, max(5, lfSize))
        }
        menu.labelFont = labelFont.isEmpty ? nil : labelFont
        menu.separator = str("menubar.separator") ?? " | "
        menu.leftPadding = clampPad("menubar.leftPadding")
        menu.rightPadding = clampPad("menubar.rightPadding")
        menu.itemSpacing = clampPad("menubar.itemSpacing")
        menu.hideWhenIdle = str("menubar.hideWhenIdle") == "true"
        var runner = Config.Menu.Runner()
        runner.enabled = str("menubar.runner.enabled") == "true"
        if let style = str("menubar.runner.style"), RunnerStyle(rawValue: style) != nil { runner.style = style }
        if let metric = str("menubar.runner.metric"), ConfigFile.isKnownMetric(metric) { runner.metric = metric }
        if let pos = str("menubar.runner.position"), RunnerPosition(rawValue: pos) != nil { runner.position = pos }
        runner.minValue = num("menubar.runner.minValue")
        runner.maxValue = num("menubar.runner.maxValue")
        if let v = num("menubar.runner.minSpeed"), MenuBarRunner.speedRange.contains(v) { runner.minSpeed = v }
        if let v = num("menubar.runner.maxSpeed"), MenuBarRunner.speedRange.contains(v) { runner.maxSpeed = v }
        if let p = str("menubar.runner.pauseBelowMin") { runner.pauseBelowMin = (p == "true") }
        if let p = str("menubar.runner.customPath"), !p.isEmpty { runner.customPath = p }
        if let a = str("menubar.runner.defaultAnimation"), !a.isEmpty { runner.defaultAnimation = a }
        if let s = str("menubar.runner.activeState"), !s.isEmpty { runner.activeState = s }

        if cachedStatesRev != menuRunnerRev {
            cachedStatesRev = menuRunnerRev
            if let rawStates = storage["menubar.runner.states"] as? [[String: Any]], !rawStates.isEmpty {
                let parsed = rawStates.compactMap(Config.Menu.Runner.StateRule.fromResilientDict)
                cachedStates = parsed.isEmpty ? nil : parsed
            } else {
                cachedStates = nil
            }
        }
        runner.states = cachedStates

        if let t = str("menubar.runner.template") { runner.template = (t == "true") }
        if let c = str("menubar.runner.color")?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty { runner.color = c }
        menu.runner = runner

        if cachedItemsRev != menuItemsRev {
            cachedItemsRev = menuItemsRev
            if let rawItems = storage["menubar.items"] as? [[String: Any]] {
                cachedItems = rawItems.compactMap(Config.Menu.Item.fromResilientDict)
            } else {
                cachedItems = []
            }
        }
        menu.items = cachedItems

        if cachedThresholdsRev != menuThresholdsRev {
            cachedThresholdsRev = menuThresholdsRev
            if let rawRules = storage["menubar.thresholds"] as? [String: [String: Any]] {
                cachedThresholds = rawRules.mapValues { ThresholdDraftRule.parse($0).toConfigThreshold() }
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
                data = try ConfigFile.encodeDocument(object)
            }
            try ConfigFile.save(data, replacing: baseline, migratingLegacyValues: false)
            baseline = data
            original = storage
            load()
            savedBanner = true
            return true
        } catch let error as ConfigFile.Displaced {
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
