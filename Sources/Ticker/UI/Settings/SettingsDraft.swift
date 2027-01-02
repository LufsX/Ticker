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
    b:liquidGlass
    t:language
    t:hotkey
    T:hotkeyDashboard
    T:hotkeyHUD
    T:hotkeyAwake
    T:hotkeyBrief
    b:updates.autoCheck
    b:updates.autoInstall
    t:updates.channel
    t:updates.mirror
    n:sampling.active:接通电源时
    n:sampling.onBattery:使用电池时
    n:sampling.panelOpen:打开面板时
    n:sampling.idle:空闲时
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
    B:menubar.runner.standalone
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
    c:menubar.groupOptions
    c:menubar.thresholds
    c:menubar.presets
    n:panel.width:面板宽度
    n:panel.height:面板高度
    t:panel.layout
    b:panel.compactList
    t:panel.coreDisplay
    b:panel.closeOnClickOutside
    n:panel.autoCloseIdleSeconds:闲置自动关闭时间
    c:panel.cards
    c:panel.hiddenCards
    c:panel.hiddenMetrics
    c:panel.tiles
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
    @ObservationIgnored private var cachedMenuLayout: Config.Menu?
    @ObservationIgnored private var cachedEditorSlots: (language: AppLanguage.Resolved, slots: [MenuBarSlotSpec])?
    @ObservationIgnored private var cachedPanelTiles: [Config.Panel.Tile]?
    @ObservationIgnored private var statesParsed = false
    @ObservationIgnored private var cachedStates: [Config.Menu.Runner.StateRule]?
    @ObservationIgnored private var cachedItemsRev = -1
    @ObservationIgnored private var cachedItems: [Config.Menu.Item] = []
    @ObservationIgnored private var cachedGroupsRev = -1
    @ObservationIgnored private var cachedGroups: [String: Config.Menu.GroupOption]?
    @ObservationIgnored private var cachedThresholdsRev = -1
    @ObservationIgnored private var cachedThresholds: [String: Config.Menu.Threshold] = [:]

    struct FocusRequest: Hashable {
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
    private var panelTilesRev = 0
    private(set) var reloadRevision = 0
    private(set) var samplingRev = 0
    private(set) var portsRev = 0
    private(set) var alertsRev = 0
    private(set) var menuPresetsRev = 0
    private(set) var menuRunnerRev = 0
    private var runnerEnabledRev = 0
    private var runnerStyleRev = 0
    private var runnerSpeedRev = 0
    private var menuGroupsRev = 0
    private(set) var menuLayoutRev = 0
    private(set) var menuItemsRev = 0
    private(set) var menuThresholdsRev = 0
    private(set) var menuPreviewRev = 0
    // A replacement can have identical rows. Discard transient editor state even then.
    private(set) var menuEditorRev = 0

    var previewRunnerState: String?
    private(set) var dirty = false
    var runtimeIssue: String?
    var message = ""
    var savedBanner = false
    var repair = false
    var loaded = false

    private enum Domain: Int, CaseIterable {
        case general, panel, panelTiles, sampling, ports, alerts
        case menuPresets, menuRunner, runnerEnabled, runnerStyle, runnerSpeed, menuLayout, menuItems, menuGroups, menuThresholds

        static func of(_ key: String) -> Domain {
            if key.hasPrefix("menubar.runner.") {
                switch key {
                case "menubar.runner.enabled": return .runnerEnabled
                case "menubar.runner.style": return .runnerStyle
                case "menubar.runner.minValue", "menubar.runner.maxValue", "menubar.runner.minSpeed",
                     "menubar.runner.maxSpeed", "menubar.runner.metric", "menubar.runner.pauseBelowMin": return .runnerSpeed
                default: return .menuRunner
                }
            }
            if key == "menubar.thresholds" { return .menuThresholds }
            if key == "menubar.items" { return .menuItems }
            if key == "menubar.groupOptions" { return .menuGroups }
            if key == "menubar.presets" { return .menuPresets }
            if key.hasPrefix("menubar.") { return .menuLayout }
            if key == "panel.tiles" { return .panelTiles }
            if key.hasPrefix("panel.") { return .panel }
            if key.hasPrefix("sampling.") { return .sampling }
            if key.hasPrefix("ports.") { return .ports }
            if key == "alerts" { return .alerts }
            return .general
        }

        var affectsMenuPreview: Bool {
            switch self {
            case .menuRunner, .runnerEnabled, .runnerStyle, .runnerSpeed,
                 .menuThresholds, .menuItems, .menuGroups, .menuLayout: return true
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
        case .panelTiles: _ = panelTilesRev
        case .sampling: _ = samplingRev
        case .ports: _ = portsRev
        case .alerts: _ = alertsRev
        case .menuPresets: _ = menuPresetsRev
        case .menuRunner: _ = menuRunnerRev
        case .runnerEnabled: _ = runnerEnabledRev
        case .runnerStyle: _ = runnerStyleRev
        case .runnerSpeed: _ = runnerSpeedRev
        case .menuLayout: _ = menuLayoutRev
        case .menuItems: _ = menuItemsRev
        case .menuGroups: _ = menuGroupsRev
        case .menuThresholds: _ = menuThresholdsRev
        }
    }

    private func bump(_ domain: Domain) {
        switch domain {
        case .general: generalRev &+= 1
        case .panel: panelRev &+= 1
        case .panelTiles:
            cachedPanelTiles = nil
            panelTilesRev &+= 1
        case .sampling: samplingRev &+= 1
        case .ports: portsRev &+= 1
        case .alerts: alertsRev &+= 1
        case .menuPresets: menuPresetsRev &+= 1
        case .menuRunner: menuRunnerRev &+= 1
        case .runnerEnabled:
            cachedEditorSlots = nil
            runnerEnabledRev &+= 1
        case .runnerStyle: runnerStyleRev &+= 1
        case .runnerSpeed: runnerSpeedRev &+= 1
        case .menuLayout:
            cachedMenuLayout = nil
            menuLayoutRev &+= 1
        case .menuItems:
            cachedEditorSlots = nil
            cachedMenuLayout = nil
            cachedGroupsRev = -1
            menuItemsRev &+= 1
        case .menuGroups:
            cachedEditorSlots = nil
            cachedMenuLayout = nil
            menuGroupsRev &+= 1
        case .menuThresholds: menuThresholdsRev &+= 1
        }
    }

    private func bumpAllDomains() {
        for domain in Domain.allCases { bump(domain) }
        menuPreviewRev &+= 1
    }

    private func commitChanges(for changedKeys: [String]) {
        var changedKeys = changedKeys
        // Once inserted, the runner row retains its position even while disabled.
        let enabling = changedKeys.contains("menubar.runner.enabled") && storage.string("menubar.runner.enabled") == "true"
        let itemsChanged = changedKeys.contains("menubar.items") || changedKeys.contains("menubar.runner.standalone")
        if itemsChanged || enabling {
            let current = storage["menubar.items"] as? [[String: Any]] ?? []
            if itemsChanged || !current.contains(where: { $0.string("metric") == Config.Menu.Item.runnerMetric }) {
                let rows = MenuBarGrouping.normalizedRows(current,
                    enabled: storage.string("menubar.runner.enabled") == "true",
                    standalone: storage.string("menubar.runner.standalone") == "true",
                    trailing: storage.string("menubar.runner.position") == "trailing")
                if applyStorageUpdate(rows, forKey: "menubar.items") { changedKeys.append("menubar.items") }
                if applyStorageUpdate(nil, forKey: "menubar.runner.standalone") { changedKeys.append("menubar.runner.standalone") }
                if let options = storage.object("menubar.groupOptions") {
                    let remaining = ConfigFile.normalizedGroupOptions(options, items: rows)
                    if applyStorageUpdate(remaining, forKey: "menubar.groupOptions") { changedKeys.append("menubar.groupOptions") }
                }
            }
        }
        var domainMask: UInt = 0
        var touchedMenuPreview = false
        for key in changedKeys {
            if Self.valuesEqual(storage[key], original[key]) { dirtyKeys.remove(key) }
            else { dirtyKeys.insert(key) }
            let domain = Domain.of(key)
            domainMask |= 1 << domain.rawValue
            if domain.affectsMenuPreview { touchedMenuPreview = true }
            if key == "menubar.layout" { domainMask |= 1 << Domain.menuGroups.rawValue }
            else if key == "menubar.runner.states" { statesParsed = false }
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

    @inline(never)
    func string(forKey key: String) -> String? {
        value(forKey: key) as? String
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
            get: { self.string(forKey: key) ?? fallback },
            set: { self.setValue($0, forKey: key) }
        )
    }

    func boolBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { self.string(forKey: key) == "true" },
            set: { self.setValue($0 ? "true" : "false", forKey: key) }
        )
    }

    func doubleBinding(_ key: String, default fallback: Double) -> Binding<Double> {
        Binding(
            get: {
                guard let text = self.string(forKey: key), let v = Double(text), v.isFinite else { return fallback }
                return v
            },
            set: { self.setValue(cleanNumberString($0, decimals: 2), forKey: key) }
        )
    }

    func intBinding(_ key: String, default fallback: Int) -> Binding<Int> {
        Binding(
            get: { Int(Double(self.string(forKey: key) ?? "") ?? Double(fallback)) },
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
        menuEditorRev &+= 1
        reloadRevision &+= 1
        let doc = Config.defaultDocument()
        let lookup = doc as NSDictionary
        var updates = [String: Any?]()
        updates.reserveCapacity(Self.allFields.count)
        for field in Self.allFields {
            updates.updateValue(Self.encodeField(field.kind, value: lookup.value(forKeyPath: field.id)), forKey: field.id)
        }
        previewRunnerState = nil
        setValues(updates)
        return doc.string("theme") ?? "system"
    }

    private func resetCaches() {
        dirtyKeys.removeAll()
        cachedPreviewMenu = nil
        cachedMenuLayout = nil
        statesParsed = false
        cachedGroupsRev = -1
        cachedGroups = nil
        cachedStates = nil
        cachedItemsRev = -1
        cachedItems = []
        cachedThresholdsRev = -1
        cachedThresholds = [:]
        dirty = false
        savedBanner = false
    }

    func releaseSavedValues() {
        invalidateDiskChecks()
        guard loaded, !dirty else { return }
        baseline = nil
        document = [:]
        original = [:]
        storage = [:]
        resetCaches()
        loaded = false
        bumpAllDomains()
    }

    // Reading the configuration must not block a status-button click. A save,
    // reload or newer disk check can supersede the read while it is in flight.
    @ObservationIgnored private var diskReadRevision = 0
    @ObservationIgnored private var inflightDiskCheck: Task<Void, Never>?
    @ObservationIgnored private var lastDiskCheckUptime: TimeInterval = -.infinity

    private func invalidateDiskChecks() {
        diskReadRevision &+= 1
        inflightDiskCheck?.cancel()
        inflightDiskCheck = nil
        lastDiskCheckUptime = -.infinity
    }

    nonisolated private static func readDisk() async throws -> Data? {
        try ConfigFile.contents()
    }

    func checkDiskOnOpen() async {
        if let existing = inflightDiskCheck {
            await existing.value
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if loaded, now - lastDiskCheckUptime < 0.15 {
            return
        }
        diskReadRevision &+= 1
        let revision = diskReadRevision
        let task = Task { @MainActor [weak self] in
            do {
                let data = try await Self.readDisk()
                guard let self, !Task.isCancelled, revision == self.diskReadRevision else { return }
                try self.reconcileDisk(data)
                self.lastDiskCheckUptime = ProcessInfo.processInfo.systemUptime
            } catch {
                guard let self, !Task.isCancelled, revision == self.diskReadRevision else { return }
                self.message = error.localizedDescription
            }
            if let self, revision == self.diskReadRevision {
                self.inflightDiskCheck = nil
            }
        }
        inflightDiskCheck = task
        await task.value
    }

    func checkDisk() {
        invalidateDiskChecks()
        do {
            try reconcileDisk(ConfigFile.contents())
            lastDiskCheckUptime = ProcessInfo.processInfo.systemUptime
        } catch {
            message = error.localizedDescription
        }
    }

    // Only advance drafts based on the exact document this quick action replaced.
    func acceptSavedPanelField(_ field: String, value: Any?, replacing previous: Data?, saved: Data) {
        guard loaded, !repair, baseline == previous, var panel = document.object("panel") else { return }
        invalidateDiskChecks()
        baseline = saved
        panel[field] = value
        document["panel"] = panel
        let key = "panel." + field
        original[key] = value
        if !dirtyKeys.contains(key) { storage[key] = value }
        commitChanges(for: [key])
    }

    private func reconcileDisk(_ current: Data?) throws {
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
    }

    func load() {
        invalidateDiskChecks()
        do {
            try load(disk: ConfigFile.contents())
            lastDiskCheckUptime = ProcessInfo.processInfo.systemUptime
        } catch {
            message = error.localizedDescription
        }
    }

    private func load(disk: Data?, validated: [String: Any]? = nil) throws {
        let data = try disk ?? ConfigFile.defaults()
        var fields = [String: Any]()
        do {
            let object = try validated ?? ConfigFile.decodeWithDocument(data).document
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
        previewRunnerState = nil
        reloadRevision &+= 1
        menuEditorRev &+= 1
        resetCaches()
        loaded = true
        bumpAllDomains()
    }

    @inline(never)
    func applyMenuPreset(_ preset: MenuBarPreset) {
        menuEditorRev &+= 1
        let menu = preset.makeMenu()
        let replacement = ConfigFile.builtinLayout(menu, replacing: storage["menubar.items"] as? [[String: Any]] ?? [],
                                                   options: storage["menubar.groupOptions"])
        setValues([
            "menubar.items": replacement.items,
            "menubar.groupOptions": replacement.options,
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
            runner: menu.runner,
            groupOptions: menu.groupOptions
        )
        let dict = preset.toDict()
        var list = storage["menubar.presets"] as? [[String: Any]] ?? []
        if let idx = list.firstIndex(where: { $0.string("name") == name }) {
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
        menuEditorRev &+= 1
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
            } else if field.id == "menubar.items" {
                updates[field.id] = [[String: Any]]()
            } else if subKey == "groupOptions" || field.id == "menubar.font.weight" || field.id == "menubar.labelPosition" || field.id.hasPrefix("menubar.labelFont.") {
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
            guard let cur = Double(storage.string(key) ?? ""), let exp = Double(target) else { return false }
            return abs(cur - exp) < 0.001
        }
    }

    var menuItems: [Config.Menu.Item] {
        if cachedItemsRev != menuItemsRev {
            cachedItemsRev = menuItemsRev
            if let rawItems = storage["menubar.items"] as? [[String: Any]] {
                cachedItems = MenuBarGrouping.normalized(rawItems.map { row in
                    Config.Menu.Item.fromResilientDict(row) ?? Config.Menu.Item(metric: "", group: row.string("group"))
                })
            } else {
                cachedItems = []
            }
        }
        return cachedItems
    }

    private var groupOptions: [String: Config.Menu.GroupOption]? {
        _ = menuItemsRev // Normalization discards options for groups no longer present.
        if cachedGroupsRev != menuGroupsRev {
            cachedGroupsRev = menuGroupsRev
            let options = storage["menubar.groupOptions"] as? [String: [String: Any]]
            cachedGroups = Config.Menu.GroupOption.normalized(
                options?.mapValues(Config.Menu.GroupOption.fromResilientDict), items: menuItems
            )
        }
        return cachedGroups
    }

    var panelTiles: [Config.Panel.Tile] {
        _ = panelTilesRev
        if let cachedPanelTiles { return cachedPanelTiles }
        let tiles = Config.Panel.Tile.parseList(storage["panel.tiles"])
        cachedPanelTiles = tiles
        return tiles
    }

    // Group titles, ordering and pairing depend only on the rows, group overrides,
    // global layout mode and icon visibility. The icon label observes its own style.
    func menuEditorSlots() -> [MenuBarSlotSpec] {
        _ = menuItemsRev
        _ = menuGroupsRev
        _ = runnerEnabledRev
        let language = L10n.resolved
        if let cachedEditorSlots, cachedEditorSlots.language == language { return cachedEditorSlots.slots }
        var menu = Config.Menu(layout: menuLayoutMode, items: menuItems, thresholds: [:], groupOptions: groupOptions)
        menu.runner.enabled = string(forKey: "menubar.runner.enabled") == "true"
        let slots = MenuBarGrouping.slots(for: menu)
        cachedEditorSlots = (language, slots)
        return slots
    }

    private var menuLayoutMode: String {
        _ = menuGroupsRev
        return storage.string("menubar.layout") == "single" ? "single" : "stacked"
    }

    private func menuNumber(_ key: String) -> Double? {
        guard let s = storage.string(key), let v = Double(s), v.isFinite else { return nil }
        return v
    }

    @inline(never)
    func menuLayoutConfig() -> Config.Menu {
        _ = menuLayoutRev
        _ = menuItemsRev
        _ = menuGroupsRev
        if let cachedMenuLayout { return cachedMenuLayout }
        func str(_ key: String) -> String? { storage.string(key) }
        func clampPad(_ key: String) -> Int {
            Int(min(24, max(0, menuNumber(key) ?? 1)))
        }
        var menu = Config.Menu(layout: menuLayoutMode, items: menuItems, thresholds: [:], groupOptions: groupOptions)
        if let rawPos = str("menubar.labelPosition")?.lowercased(), MenuBarLabelPosition(rawValue: rawPos) != nil {
            menu.labelPosition = rawPos
        }
        let fontName = str("menubar.font.name") ?? "System-Regular"
        menu.font.name = fontName.isEmpty ? "System-Regular" : fontName
        if let rawWeight = str("menubar.font.weight")?.lowercased(), MenuBarFontWeight(rawValue: rawWeight) != nil {
            menu.font.weight = rawWeight
        }
        if let rawSize = menuNumber("menubar.font.size") {
            menu.font.size = min(16, max(6, rawSize))
        }
        var labelFont = Config.Menu.LabelFont()
        if let lfName = str("menubar.labelFont.name"), !lfName.isEmpty {
            labelFont.name = lfName
        }
        if let lfWeight = str("menubar.labelFont.weight")?.lowercased(), MenuBarFontWeight(rawValue: lfWeight) != nil {
            labelFont.weight = lfWeight
        }
        if let lfSize = menuNumber("menubar.labelFont.size") {
            labelFont.size = min(11, max(5, lfSize))
        }
        menu.labelFont = labelFont.isEmpty ? nil : labelFont
        menu.separator = str("menubar.separator") ?? " | "
        menu.leftPadding = clampPad("menubar.leftPadding")
        menu.rightPadding = clampPad("menubar.rightPadding")
        menu.itemSpacing = clampPad("menubar.itemSpacing")
        menu.hideWhenIdle = str("menubar.hideWhenIdle") == "true"
        cachedMenuLayout = menu
        return menu
    }

    /// Builds a resilient `Config.Menu` from in-progress edits for real-time preview.
    @inline(never)
    func previewMenuConfig() -> Config.Menu {
        _ = menuPreviewRev
        if let cachedPreviewMenu { return cachedPreviewMenu }
        var menu = menuLayoutConfig()
        func str(_ key: String) -> String? { storage.string(key) }
        var runner = Config.Menu.Runner()
        runner.enabled = str("menubar.runner.enabled") == "true"
        runner.standalone = str("menubar.runner.standalone") == "true"
        if let style = str("menubar.runner.style"), RunnerStyle(rawValue: style) != nil { runner.style = style }
        if let metric = str("menubar.runner.metric"), ConfigFile.isKnownMetric(metric) { runner.metric = metric }
        if let pos = str("menubar.runner.position"), RunnerPosition(rawValue: pos) != nil { runner.position = pos }
        runner.minValue = menuNumber("menubar.runner.minValue")
        runner.maxValue = menuNumber("menubar.runner.maxValue")
        if let v = menuNumber("menubar.runner.minSpeed"), MenuBarRunner.speedRange.contains(v) { runner.minSpeed = v }
        if let v = menuNumber("menubar.runner.maxSpeed"), MenuBarRunner.speedRange.contains(v) { runner.maxSpeed = v }
        if let p = str("menubar.runner.pauseBelowMin") { runner.pauseBelowMin = (p == "true") }
        if let p = str("menubar.runner.customPath"), !p.isEmpty { runner.customPath = p }
        if let a = str("menubar.runner.defaultAnimation"), !a.isEmpty { runner.defaultAnimation = a }
        if let s = str("menubar.runner.activeState"), !s.isEmpty { runner.activeState = s }

        if !statesParsed {
            statesParsed = true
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
            func assign(_ value: Any?, to path: ArraySlice<Substring>, in dict: inout [String: Any]) {
                guard let first = path.first else { return }
                let key = String(first)
                if path.count == 1 { dict[key] = value; return }
                let existing = dict.object(key)
                guard existing != nil || value != nil else { return }
                var child = existing ?? [:]
                assign(value, to: path.dropFirst(), in: &child)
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
                        assign(nil, to: path, in: &object)
                        continue
                    }
                    let text = entry as? String ?? ""
                    let value: Any
                    switch field.kind {
                    case .text: value = text
                    case .optionalText:
                        if text.isEmpty { assign(nil, to: path, in: &object); continue }
                        value = text
                    case .toggle, .optionalToggle: value = text == "true"
                    case .number:
                        guard let number = Double(text), number.isFinite else {
                            throw ConfigFile.Problem(message: L("%@需要有效数字。", L10n.string(field.label)))
                        }
                        value = number
                    case .optionalNumber:
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty { assign(nil, to: path, in: &object); continue }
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
            let saved = try ConfigFile.save(data, replacing: baseline, migratingLegacyValues: false)
            try load(disk: data, validated: saved.document)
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
