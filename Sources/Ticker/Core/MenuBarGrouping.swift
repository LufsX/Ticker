import Foundation

enum MenuBarClickAction: String, CaseIterable {
    case metrics, auto, history, ports, processes, dashboard, settings
}

/// Main is implicit in JSON and reserves one of the four status items.
enum MenuBarGrouping {
    static let main = "main"
    static let maxExtraGroups = 3
    static let legacyRunnerGroup = "runner"

    static func extraID(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw.utf8.count <= 24, raw != main,
              raw.utf8.allSatisfy({ byte in
                  (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
                      || byte == 45 || byte == 95
              }) else { return nil }
        return raw
    }

    typealias Entry = [String: Any]
    typealias Item = Config.Menu.Item

    static func nextGroupID(in items: [Item]) -> String? {
        let used = Set(items.compactMap(\.group))
        guard used.count < maxExtraGroups else { return nil }
        return (1...maxExtraGroups).map { "g\($0)" }.first { !used.contains($0) }
    }

    // Preserve unknown fields on metric rows while giving drafts, presets and runtime
    // configurations identical indices. Only the first Runner reserves a group.
    private static func normalize<Row>(
        _ rows: [Row], enabled: Bool, standalone: Bool, trailing: Bool,
        isRunner: (Row) -> Bool, group: (Row) -> String?,
        setGroup: (inout Row, String?) -> Void, makeRunner: (String?) -> Row
    ) -> [Row] {
        var extras: [String] = []
        var found = false
        var result: [Row] = []
        result.reserveCapacity(rows.count + 1)
        for var row in rows {
            let icon = isRunner(row)
            if icon && found { continue }
            let raw = group(row)
            var id = extraID(raw)
            if let extra = id, !extras.contains(extra) {
                if extras.count < maxExtraGroups { extras.append(extra) }
                else { id = nil }
            }
            if icon {
                found = true
                row = makeRunner(id)
            } else if raw != id { setGroup(&row, id) }
            result.append(row)
        }
        let separate = standalone && !extras.contains(legacyRunnerGroup)
        guard !found, enabled || separate else { return result }
        // Retain the legacy autosave name and group options. Once materialized,
        // this ID behaves exactly like any other user-defined extra group.
        if separate && extras.count < maxExtraGroups {
            result.append(makeRunner(legacyRunnerGroup))
        } else {
            let first = result.contains { group($0) == nil } ? nil : extras.first
            let index = trailing ? (result.lastIndex { group($0) == first }.map { $0 + 1 } ?? 0)
                                 : (result.firstIndex { group($0) == first } ?? 0)
            result.insert(makeRunner(first), at: index)
        }
        return result
    }

    static func normalized(_ items: [Item], runner: Config.Menu.Runner? = nil,
                           options: [String: Config.Menu.GroupOption]? = nil) -> [Item] {
        normalize(items, enabled: runner?.enabled == true, standalone: runner?.standalone ?? (options?[legacyRunnerGroup] != nil),
                  trailing: runner?.position == "trailing", isRunner: { $0.isRunner }, group: { $0.group },
                  setGroup: { $0.group = $1 }, makeRunner: { Item(metric: Item.runnerMetric, group: $0) })
    }

    static func normalizedRows(_ rows: [Entry], enabled: Bool, standalone: Bool, trailing: Bool) -> [Entry] {
        normalize(rows, enabled: enabled, standalone: standalone, trailing: trailing,
                  isRunner: { $0["metric"] as? String == Item.runnerMetric }, group: { $0["group"] as? String },
                  setGroup: { $0["group"] = $1 }, makeRunner: { Item(metric: Item.runnerMetric, group: $0).toDict() })
    }

    static func slots(for menu: Config.Menu) -> [MenuBarSlotSpec] {
        let items = normalized(menu.items, runner: menu.runner, options: menu.groupOptions)
        var ids = [main]
        var indices: [[Int]] = [[]]
        for (index, item) in items.enumerated() {
            if item.isRunner && !menu.runner.enabled { continue }
            let id = item.group ?? main
            if let slot = ids.firstIndex(of: id) {
                indices[slot].append(index)
            } else {
                ids.append(id)
                indices.append([index])
            }
        }
        var slots: [MenuBarSlotSpec] = []
        for i in ids.indices {
            if indices[i].isEmpty && ids[i] == main && ids.count > 1 { continue }
            var config = menu
            config.presets = nil
            config.groupOptions = nil
            let option = menu.groupOptions?[ids[i]]
            if let option {
                config.layout = option.layout ?? menu.layout
                config.separator = option.separator ?? menu.separator
                config.leftPadding = option.leftPadding ?? menu.leftPadding
                config.rightPadding = option.rightPadding ?? menu.rightPadding
                config.itemSpacing = option.itemSpacing ?? menu.itemSpacing
                config.hideWhenIdle = option.hideWhenIdle ?? menu.hideWhenIdle
            }
            config.items = indices[i].map { items[$0] }
            if config.items.contains(where: \.isRunner) {
                if config.runner.standalone != nil { config.runner.standalone = nil }
            } else {
                config.runner = Config.Menu.Runner()
                config.thresholds = menu.thresholds.filter { key, _ in config.items.contains { $0.metric == key } }
            }
            var automaticTitle = MenuBarSlotSpec.title(for: config)
            if slots.contains(where: { $0.automaticTitle == automaticTitle }) {
                automaticTitle = L("%@（%@）", automaticTitle, ids[i])
            }
            slots.append(MenuBarSlotSpec(slotID: ids[i], indices: indices[i], config: config,
                                         automaticTitle: automaticTitle, option: option))
        }
        return slots
    }
}

struct MenuBarSlotSpec {
    let slotID: String
    let indices: [Int]
    let config: Config.Menu

    let automaticTitle: String
    let option: Config.Menu.GroupOption?
    var title: String { option?.trimmedName ?? automaticTitle }
    var hideWhenIdle: Bool { config.hideWhenIdle }
    var clickAction: MenuBarClickAction { option?.clickAction.flatMap(MenuBarClickAction.init) ?? .metrics }
    var hasRunner: Bool { config.runner.enabled }
    var metricCount: Int { config.items.count - (hasRunner ? 1 : 0) }
    var hasMetrics: Bool { metricCount > 0 }
    var isRunnerOnly: Bool { hasRunner && !hasMetrics }
    var primaryMetric: String? { config.items.first { ConfigFile.isKnownMetric($0.metric) }?.metric }

    var resolvedAction: MenuBarClickAction {
        guard clickAction == .auto else { return clickAction }
        if isRunnerOnly { return .dashboard }
        guard let first = primaryMetric else { return .metrics }
        if metricCount == 1 { return .history }
        return MetricFormat.isNetworkRate(first) && config.items.allSatisfy { $0.isRunner || MetricFormat.isNetworkRate($0.metric) }
            ? .history : .metrics
    }

    static func title(for config: Config.Menu) -> String {
        let metrics = config.items.filter { !$0.isRunner }
        if metrics.isEmpty { return config.runner.enabled ? L("动态图标") : L("主分组") }
        if metrics.count == 1 { return MetricFormat.label(metrics[0].metric).name }
        var names: [String] = []
        for item in metrics {
            let name = MetricFormat.isNetworkRate(item.metric) ? L("网络") : MetricFormat.label(item.metric).name
            if !names.contains(name) { names.append(name) }
            if names.count == 3 { break }
        }
        return names.dropFirst().reduce(names[0]) { L("%@、%@", $0, $1) }
    }

    struct NetworkPair {
        let lead: Int
        let tail: Int
        let paired: Bool
    }

    /// Use local adjacency for layout, but retain both original indices for edits.
    var networkPairs: [NetworkPair] {
        var pairs: [NetworkPair] = []
        var consumed = false
        for i in indices.indices.dropLast() {
            let first = config.items[i], second = config.items[i + 1]
            guard first.canPairNetwork(with: second, layout: config.layout) else {
                consumed = false
                continue
            }
            consumed = !consumed && first.pairNetwork != false && second.pairNetwork != false
            pairs.append(NetworkPair(lead: indices[i], tail: indices[i + 1], paired: consumed))
        }
        return pairs
    }
}

extension Config.Menu.Item {
    func canPairNetwork(with other: Self, layout: String) -> Bool {
        MetricFormat.isNetworkRate(metric) && MetricFormat.isNetworkRate(other.metric) && metric != other.metric
            && resolvedStacked(defaultLayout: layout) && other.resolvedStacked(defaultLayout: layout)
            && (label ?? "").isEmpty && (other.label ?? "").isEmpty
    }
}
