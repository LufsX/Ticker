import Foundation

enum JSONValue {
    @inline(never)
    static func bool(_ raw: Any?) -> Bool? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else { return nil }
        return num.boolValue
    }

    @inline(never)
    static func double(_ raw: Any?, finiteOnly: Bool = true) -> Double? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let value = num.doubleValue
        return (!finiteOnly || value.isFinite) ? value : nil
    }

    @inline(never)
    static func int(_ raw: Any?) -> Int? {
        guard let value = double(raw, finiteOnly: false) else { return nil }
        return Int(exactly: value)
    }
}

// Keep the existential lookup and cast together at a single call site per type.
// Drafts accept bridged numbers. Strict document readers use JSONValue instead.
extension Dictionary where Key == String, Value == Any {
    @inline(never)
    func string(_ key: String) -> String? { self[key] as? String }

    @inline(never)
    func object(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }

    @inline(never)
    func integer(_ key: String) -> Int? { JSONValue.int(self[key]) }

    @inline(never)
    func finiteNumber(_ key: String) -> Double? { JSONValue.double(self[key]) }

    @inline(never)
    func draftFlag(_ key: String) -> Bool? { self[key] as? Bool }

    @inline(never)
    func draftNumber(_ key: String) -> Double? { (self[key] as? NSNumber)?.doubleValue }
}

// Avoid boxing absent fields while encoding sparse menu items and state rules.
private extension Dictionary where Key == String, Value == Any {
    @inline(never)
    mutating func include(_ key: String, _ value: String?) {
        if let value { self[key] = value }
    }

    @inline(never)
    mutating func include(_ key: String, _ value: Double?) {
        if let value { self[key] = value }
    }

    @inline(never)
    mutating func include(_ key: String, _ value: Bool?) {
        if let value { self[key] = value }
    }
}

enum RuleValue: Equatable {
    case number(Double), text(String)

    var jsonValue: Any {
        switch self {
        case .number(let n): return n
        case .text(let s): return s
        }
    }

    static func parse(_ raw: Any?, path: String) throws -> RuleValue {
        if let d = JSONValue.double(raw, finiteOnly: false) { return .number(d) }
        if let s = raw as? String { return .text(s) }
        throw ConfigFile.Problem(message: "\(path) — invalid value")
    }

    static func parseResilient(_ raw: Any?) -> RuleValue? {
        if let d = JSONValue.double(raw) { return .number(d) }
        if let s = raw as? String {
            if let d = Double(s), d.isFinite { return .number(d) }
            return .text(s)
        }
        return nil
    }
}

enum MenuBarFontWeight: String, CaseIterable, Identifiable {
    case light
    case regular
    case medium
    case semibold
    case bold
    case heavy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return L("细体")
        case .regular: return L("常规")
        case .medium: return L("中等")
        case .semibold: return L("半粗")
        case .bold: return L("粗体")
        case .heavy: return L("特粗")
        }
    }
}

enum MenuBarGraph: String, CaseIterable, Identifiable {
    case none
    case sparkline
    case histogram
    case bar
    case ring

    var id: Self { self }

    var needsTrend: Bool { self == .sparkline || self == .histogram }
    var hasWidth: Bool { self == .sparkline || self == .histogram }

    var title: String {
        switch self {
        case .none: return L("无")
        case .sparkline: return L("折线")
        case .histogram: return L("柱状图")
        case .bar: return L("柱条")
        case .ring: return L("圆环")
        }
    }
}

enum MenuBarGraphScale: String, CaseIterable, Identifiable {
    case fixed
    case dynamic

    var id: Self { self }

    var title: String {
        switch self {
        case .fixed: return L("固定")
        case .dynamic: return L("动态")
        }
    }
}

enum MenuBarGraphColor: String, CaseIterable, Identifiable {
    case mono
    case level
    case gradient

    var id: Self { self }

    var title: String {
        switch self {
        case .mono: return L("单色")
        case .level: return L("按量")
        case .gradient: return L("渐变")
        }
    }
}

enum MenuBarLabelPosition: String, CaseIterable, Identifiable {
    case bottom
    case top

    var id: Self { self }

    var title: String {
        switch self {
        case .bottom: return L("下方")
        case .top: return L("上方")
        }
    }
}

enum PanelOverviewLayout: String, CaseIterable, Identifiable, Sendable {
    case list
    case tiles

    var id: Self { self }

    var title: String {
        switch self {
        case .list: return L("列表")
        case .tiles: return L("磁贴")
        }
    }

    var icon: String {
        switch self {
        case .list: return "list.bullet.rectangle"
        case .tiles: return "square.grid.2x2"
        }
    }

    init(configValue: String?) {
        self = configValue?.lowercased() == "tiles" ? .tiles : .list
    }
}

enum ProcessorDisplayMode: String, CaseIterable, Sendable {
    case loadM = "busyMHz" // Keep the saved selection.
    case mPercent
    case frequency
    case usage

    var title: String { self == .mPercent ? "M%" : unit }

    func key(_ device: String) -> String {
        switch self {
        case .usage: device + ".usage"
        case .frequency: device + ".freq"
        case .loadM: device + ".busyMHz"
        case .mPercent: device + ".mPct"
        }
    }

    var isPercent: Bool { self == .usage || self == .mPercent }

    var unit: String {
        switch self {
        case .usage, .mPercent: "%"
        case .frequency: "MHz"
        case .loadM: "M"
        }
    }
}

enum CoreDisplay: String, CaseIterable, Sendable {
    case compact, matrix, detailed

    var title: String {
        switch self {
        case .compact: L("紧凑")
        case .matrix: L("矩阵")
        case .detailed: L("详细")
        }
    }
}

enum PanelTileStyle: String, CaseIterable, Identifiable, Sendable {
    case cores
    case matrix
    case bar
    case ring
    case gauge
    case sparkline
    case pressure
    case flow
    case pulse
    case duplex
    case combined

    var id: Self { self }

    var title: String {
        switch self {
        case .cores: return L("核柱")
        case .matrix: return L("矩阵")
        case .bar: return L("进度条")
        case .ring: return L("圆环")
        case .gauge: return L("仪表盘")
        case .sparkline: return L("折线")
        case .pressure: return L("压力")
        case .flow: return L("流向")
        case .pulse: return L("脉冲")
        case .duplex: return L("镜像")
        case .combined: return L("综合")
        }
    }

    var icon: String {
        switch self {
        case .cores: return "chart.bar.fill"
        case .matrix: return "square.grid.3x3.fill"
        case .bar: return "minus"
        case .ring: return "circle.dashed"
        case .gauge: return "gauge.with.dots.needle.50percent"
        case .sparkline: return "chart.xyaxis.line"
        case .pressure: return "waveform.path.ecg"
        case .flow: return "arrow.triangle.branch"
        case .pulse: return "chart.bar.doc.horizontal"
        case .duplex: return "arrow.up.arrow.down"
        case .combined: return "chart.bar.xaxis"
        }
    }

    static func supported(for tileID: String) -> [PanelTileStyle] {
        switch tileID {
        case "cpu": return [.cores, .combined, .matrix, .ring, .gauge, .sparkline, .bar]
        case "gpu": return [.sparkline, .combined, .matrix, .ring, .gauge, .bar]
        case "memory": return [.ring, .pressure, .bar, .gauge]
        case "disk": return [.bar, .pulse, .ring, .gauge]
        case "network": return [.sparkline, .duplex, .bar]
        case "thermal": return [.gauge, .matrix, .sparkline, .bar, .ring]
        case "power": return [.bar, .flow, .sparkline, .ring]
        case "battery": return [.ring, .bar, .sparkline]
        case "fan": return [.gauge, .ring, .sparkline, .bar]
        case "swap": return [.sparkline, .bar, .ring]
        default: return []
        }
    }
}

enum TileLayoutPreset: Int, CaseIterable, Identifiable, Sendable {
    case balanced
    case minimal
    case developer
    case battery
    case creative

    var id: Self { self }

    var title: String {
        switch self {
        case .balanced: return L("均衡")
        case .minimal: return L("精简")
        case .developer: return L("开发")
        case .battery: return L("续航")
        case .creative: return L("创作")
        }
    }

    var icon: String {
        switch self {
        case .balanced: return "square.grid.2x2"
        case .minimal: return "rectangle.grid.2x2"
        case .developer: return "chevron.left.forwardslash.chevron.right"
        case .battery: return "bolt.batteryblock"
        case .creative: return "sparkles.rectangle.stack"
        }
    }

    private static let layouts = allCases.map { $0.makeTiles() }

    var tiles: [Config.Panel.Tile] {
        Self.layouts[rawValue]
    }

    private func makeTiles() -> [Config.Panel.Tile] {
        typealias T = Config.Panel.Tile
        switch self {
        case .balanced:
            return T.defaults
        case .minimal:
            return T.complete([
                T(id: "cpu", span: 1, style: .matrix),
                T(id: "memory", span: 1, style: .pressure),
                T(id: "network", span: 1, style: .duplex),
                T(id: "disk", span: 1),
                T(id: "battery", span: 2),
                T(id: "bluetooth", span: 2),
            ])
        case .developer:
            return T.complete([
                T(id: "cpu", span: 1, style: .matrix),
                T(id: "memory", span: 1, style: .pressure),
                T(id: "ports", span: 2),
                T(id: "processes", span: 2),
                T(id: "disk", span: 1, style: .pulse),
                T(id: "network", span: 1, style: .duplex),
                T(id: "power", span: 2, style: .flow),
            ])
        case .battery:
            return T.complete([
                T(id: "power", span: 2, style: .flow),
                T(id: "battery", span: 2, style: .sparkline),
                T(id: "thermal", span: 1, style: .matrix),
                T(id: "cpu", span: 1, style: .matrix),
                T(id: "bluetooth", span: 2),
            ])
        case .creative:
            return T.complete([
                T(id: "cpu", span: 1, style: .matrix),
                T(id: "gpu", span: 1, style: .matrix),
                T(id: "memory", span: 1),
                T(id: "disk", span: 1, style: .pulse),
                T(id: "power", span: 2, style: .flow),
                T(id: "thermal", span: 1, style: .matrix),
                T(id: "fan", span: 1),
                T(id: "processes", span: 2),
            ])
        }
    }
}

struct Config: Sendable {
    struct Sampling: Sendable {
        static let minimumInterval = 0.25
        static let maximumInterval = 60.0
        static let intervals = minimumInterval...maximumInterval
        static let defaultProcessInterval = 3.0

        var active = 1.0, onBattery = 2.0, panelOpen = 1.0, idle = 5.0
        var processes = Sampling.defaultProcessInterval
        var recordWhileLockedOnAC = false
        var recordWhileLockedOnBattery = false
        var throttleBackgroundMetrics = true
    }
    struct Menu: Equatable, Sendable {
        struct Font: Equatable, Sendable {
            var name = "System-Regular", size = 11.0, weight: String? = nil

            var resolvedWeight: MenuBarFontWeight {
                if let weight, let parsed = MenuBarFontWeight(rawValue: weight.lowercased()) {
                    return parsed
                }
                return name == "System-Bold" ? .bold : .regular
            }

            func toDict() -> [String: Any] {
                ConfigFile.jsonFields(
                    ("name", name),
                    ("size", size),
                    ("weight", weight)
                )
            }
        }
        struct LabelFont: Equatable, Sendable {
            var name: String? = nil
            var size: Double? = nil
            var weight: String? = nil

            var isEmpty: Bool { name == nil && size == nil && weight == nil }

            func toDict() -> [String: Any] {
                ConfigFile.jsonFields(
                    ("name", name),
                    ("size", size),
                    ("weight", weight)
                )
            }
        }
        struct Item: Equatable {
            static let runnerMetric = "runner"
            var isRunner: Bool { metric == Self.runnerMetric }

            var metric: String
            var template: String? = nil
            var sparkline: Bool?, sparkWidth: Double?
            var graph: String? = nil
            var graphHeight: Double? = nil
            var graphSpacing: Double? = nil
            var graphScale: String? = nil
            var graphMin: Double? = nil
            var graphMax: Double? = nil
            var graphColor: String? = nil
            var gradient: Bool? = nil
            var pairNetwork: Bool? = nil
            var group: String? = nil
            var layout: String? = nil
            var label: String?, fontName: String?, fontSize: Double?, fontWeight: String?, unit: String?
            var labelPosition: String? = nil
            var labelFontName: String? = nil
            var labelFontSize: Double? = nil
            var labelFontWeight: String? = nil

            var resolvedGraph: MenuBarGraph {
                if let graph, let parsed = MenuBarGraph(rawValue: graph.lowercased()) { return parsed }
                return sparkline == true ? .sparkline : .none
            }

            var resolvedGraphScale: MenuBarGraphScale {
                if let graphScale, let parsed = MenuBarGraphScale(rawValue: graphScale.lowercased()) { return parsed }
                return .fixed
            }

            var resolvedGraphColor: MenuBarGraphColor {
                if let graphColor, let parsed = MenuBarGraphColor(rawValue: graphColor.lowercased()) { return parsed }
                return gradient == true ? .gradient : .mono
            }

            func resolvedLabelPosition(defaultPosition: String?) -> MenuBarLabelPosition {
                if let labelPosition, let parsed = MenuBarLabelPosition(rawValue: labelPosition.lowercased()) {
                    return parsed
                }
                if let defaultPosition, let parsed = MenuBarLabelPosition(rawValue: defaultPosition.lowercased()) {
                    return parsed
                }
                return .bottom
            }

            func resolvedStacked(defaultLayout: String) -> Bool {
                if let layout {
                    let low = layout.lowercased()
                    if low == "stacked" { return true }
                    if low == "single" { return false }
                }
                return defaultLayout == "stacked"
            }

            var displayTemplate: String {
                guard let template else { return MetricFormat.menuTemplate(for: metric) }
                // A bare arrow is the built-in network format. An item switched to
                // another metric must use that metric's unit and direction.
                if template == "↑{v}" || template == "↓{v}" { return MetricFormat.menuTemplate(for: metric) }
                return template
            }

            func toDict() -> [String: Any] {
                if isRunner { return ConfigFile.jsonFields(("metric", metric), ("group", MenuBarGrouping.extraID(group))) }
                var fields = [String: Any](minimumCapacity: 24)
                fields.include("metric", metric)
                fields.include("template", template)
                fields.include("sparkline", sparkline)
                fields.include("sparkWidth", sparkWidth)
                fields.include("graph", graph)
                fields.include("graphHeight", graphHeight)
                fields.include("graphSpacing", graphSpacing)
                fields.include("graphScale", graphScale)
                fields.include("graphMin", graphMin)
                fields.include("graphMax", graphMax)
                fields.include("graphColor", graphColor)
                fields.include("gradient", gradient)
                fields.include("pairNetwork", pairNetwork)
                fields.include("group", MenuBarGrouping.extraID(group))
                fields.include("layout", layout)
                fields.include("label", label)
                fields.include("labelPosition", labelPosition)
                fields.include("labelFontName", labelFontName)
                fields.include("labelFontSize", labelFontSize)
                fields.include("labelFontWeight", labelFontWeight)
                fields.include("fontName", fontName)
                fields.include("fontSize", fontSize)
                fields.include("fontWeight", fontWeight)
                fields.include("unit", unit)
                return fields
            }

            static func fromResilientDict(_ raw: [String: Any]) -> Item? {
                guard let metric = raw.string("metric"), !metric.isEmpty else { return nil }
                return Item(
                    metric: metric,
                    template: raw.string("template"),
                    sparkline: raw.draftFlag("sparkline"),
                    sparkWidth: raw.draftNumber("sparkWidth"),
                    graph: raw.string("graph"),
                    graphHeight: raw.draftNumber("graphHeight"),
                    graphSpacing: raw.draftNumber("graphSpacing"),
                    graphScale: raw.string("graphScale"),
                    graphMin: raw.draftNumber("graphMin"),
                    graphMax: raw.draftNumber("graphMax"),
                    graphColor: raw.string("graphColor"),
                    gradient: raw.draftFlag("gradient"),
                    pairNetwork: raw.draftFlag("pairNetwork"),
                    group: MenuBarGrouping.extraID(raw.string("group")),
                    layout: raw.string("layout"),
                    label: raw.string("label"),
                    fontName: raw.string("fontName"),
                    fontSize: raw.draftNumber("fontSize"),
                    fontWeight: raw.string("fontWeight"),
                    unit: raw.string("unit"),
                    labelPosition: raw.string("labelPosition"),
                    labelFontName: raw.string("labelFontName"),
                    labelFontSize: raw.draftNumber("labelFontSize"),
                    labelFontWeight: raw.string("labelFontWeight")
                )
            }
        }
        struct Threshold: Equatable {
            struct Stop: Equatable {
                var value: Double
                var color: String?
            }

            enum Direction: String, CaseIterable, Identifiable {
                case above
                case below
                var id: String { rawValue }
            }

            enum BlendMode: String, CaseIterable, Identifiable {
                case step
                case smooth
                var id: String { rawValue }
            }

            var warn: Double? = nil
            var crit: Double? = nil
            var colors: [String?]? = nil
            var enabled: Bool? = nil
            var direction: String? = nil // "above" | "below"
            var mode: String? = nil      // "step" | "smooth"
            var baseColor: String? = nil
            var stops: [Stop]? = nil

            init(
                warn: Double? = nil,
                crit: Double? = nil,
                colors: [String?]? = nil,
                enabled: Bool? = nil,
                direction: String? = nil,
                mode: String? = nil,
                baseColor: String? = nil,
                stops: [Stop]? = nil
            ) {
                self.warn = warn
                self.crit = crit
                self.colors = colors
                self.enabled = enabled
                self.direction = direction
                self.mode = mode
                self.baseColor = baseColor
                self.stops = stops
            }

            var isEnabled: Bool { enabled ?? true }
            var resolvedDirection: Direction { Direction(rawValue: (direction ?? "above").lowercased()) ?? .above }
            var resolvedMode: BlendMode { BlendMode(rawValue: (mode ?? "step").lowercased()) ?? .step }

            var resolvedBaseColor: String? {
                let candidate = (stops?.isEmpty == false) ? baseColor : ((colors?.first ?? nil) ?? baseColor)
                guard let hex = candidate, ConfigFile.isValidHexColor(hex) else { return nil }
                return hex
            }

            /// Stops ordered in trigger progression: ascending for `.above`, descending for `.below`.
            var resolvedStops: [Stop] {
                let dir = resolvedDirection
                let validHex: (String?) -> String? = { hex in
                    guard let hex, ConfigFile.isValidHexColor(hex) else { return nil }
                    return hex
                }
                var raw: [Stop]
                if let stops, !stops.isEmpty {
                    raw = stops.compactMap { s in
                        guard s.value.isFinite else { return nil }
                        return Stop(value: s.value, color: validHex(s.color))
                    }
                } else {
                    let list = colors ?? []
                    let c1 = list.count > 1 ? validHex(list[1]) : nil
                    let c2 = list.count > 2 ? validHex(list[2]) : nil
                    let w = warn ?? 60
                    let cr = max(w, crit ?? 85)
                    raw = [Stop(value: w, color: c1), Stop(value: cr, color: c2)]
                }
                tickerInsertionSort(&raw) { dir == .above ? $0.value < $1.value : $0.value > $1.value }
                return raw
            }
        }
        struct Runner: Equatable, Sendable {
            struct StateRule: Equatable {
                var name: String
                var enabled: Bool? = nil
                var trigger: String? = nil      // "metric" | "idle" | "alert" | "manual"
                var metric: String? = nil
                var op: String? = nil
                var value: RuleValue? = nil
                var duration: Double? = nil     // JSON key "for"
                var style: String? = nil
                var customPath: String? = nil
                var animation: String? = nil
                var template: Bool? = nil
                var color: String? = nil
                var speedMetric: String? = nil
                var minValue: Double? = nil
                var maxValue: Double? = nil
                var minSpeed: Double? = nil
                var maxSpeed: Double? = nil
                var pauseBelowMin: Bool? = nil

                var isEnabled: Bool { enabled ?? true }

                var resolvedTrigger: String {
                    if let raw = trigger?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty {
                        return raw
                    }
                    return (metric?.isEmpty == false) ? "metric" : "manual"
                }

                func toDict() -> [String: Any] {
                    var fields = [String: Any](minimumCapacity: 18)
                    fields.include("name", name)
                    fields.include("enabled", enabled)
                    fields.include("trigger", trigger)
                    fields.include("metric", metric)
                    fields.include("op", op)
                    fields["value"] = value?.jsonValue
                    fields.include("for", duration)
                    fields.include("style", style)
                    fields.include("customPath", customPath)
                    fields.include("animation", animation)
                    fields.include("template", template)
                    fields.include("color", color)
                    fields.include("speedMetric", speedMetric)
                    fields.include("minValue", minValue)
                    fields.include("maxValue", maxValue)
                    fields.include("minSpeed", minSpeed)
                    fields.include("maxSpeed", maxSpeed)
                    fields.include("pauseBelowMin", pauseBelowMin)
                    return fields
                }

                static func fromResilientDict(_ raw: [String: Any]) -> StateRule? {
                    guard let name = raw.string("name")?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !name.isEmpty else { return nil }
                    return StateRule(
                        name: name,
                        enabled: raw.draftFlag("enabled"),
                        trigger: raw.string("trigger"),
                        metric: raw.string("metric"),
                        op: raw.string("op"),
                        value: RuleValue.parseResilient(raw["value"]),
                        duration: raw.draftNumber("for"),
                        style: raw.string("style"),
                        customPath: raw.string("customPath"),
                        animation: raw.string("animation"),
                        template: raw.draftFlag("template"),
                        color: raw.string("color"),
                        speedMetric: raw.string("speedMetric"),
                        minValue: raw.draftNumber("minValue"),
                        maxValue: raw.draftNumber("maxValue"),
                        minSpeed: raw.draftNumber("minSpeed"),
                        maxSpeed: raw.draftNumber("maxSpeed"),
                        pauseBelowMin: raw.draftFlag("pauseBelowMin")
                    )
                }
            }

            private struct Fields: Equatable {
                var enabled = false
                var style = "cat"
                var metric = "cpu.usage"
                var position = "leading"
                var standalone: Bool? = nil
                var minValue: Double? = nil
                var maxValue: Double? = nil
                var minSpeed: Double? = nil
                var maxSpeed: Double? = nil
                var pauseBelowMin: Bool? = nil
                var customPath: String? = nil
                var defaultAnimation: String? = nil
                var activeState: String? = nil
                var states: [StateRule]? = nil
                var template: Bool? = nil
                var color: String? = nil
            }

            private final class Box: Equatable, @unchecked Sendable {
                var f: Fields
                init(_ f: Fields = Fields()) { self.f = f }
                static func == (l: Box, r: Box) -> Bool { l === r || l.f == r.f }
            }

            private var box = Box()
            @inline(never)
            private mutating func uniq() -> Box {
                if !isKnownUniquelyReferenced(&box) { box = Box(box.f) }
                return box
            }

            var enabled: Bool { get { box.f.enabled } set { uniq().f.enabled = newValue } }
            var style: String { get { box.f.style } set { uniq().f.style = newValue } }
            var metric: String { get { box.f.metric } set { uniq().f.metric = newValue } }
            var position: String { get { box.f.position } set { uniq().f.position = newValue } }
            var standalone: Bool? {
                get { box.f.standalone }
                set { uniq().f.standalone = newValue == true ? true : nil }
            }
            var minValue: Double? { get { box.f.minValue } set { uniq().f.minValue = newValue } }
            var maxValue: Double? { get { box.f.maxValue } set { uniq().f.maxValue = newValue } }
            var minSpeed: Double? { get { box.f.minSpeed } set { uniq().f.minSpeed = newValue } }
            var maxSpeed: Double? { get { box.f.maxSpeed } set { uniq().f.maxSpeed = newValue } }
            var pauseBelowMin: Bool? { get { box.f.pauseBelowMin } set { uniq().f.pauseBelowMin = newValue } }
            var customPath: String? { get { box.f.customPath } set { uniq().f.customPath = newValue } }
            var defaultAnimation: String? { get { box.f.defaultAnimation } set { uniq().f.defaultAnimation = newValue } }
            var activeState: String? { get { box.f.activeState } set { uniq().f.activeState = newValue } }
            var states: [StateRule]? { get { box.f.states } set { uniq().f.states = newValue } }
            var template: Bool? { get { box.f.template } set { uniq().f.template = newValue } }
            var color: String? { get { box.f.color } set { uniq().f.color = newValue } }

            init() {}

            func toDict() -> [String: Any] {
                var fields = [String: Any](minimumCapacity: 16)
                fields.include("enabled", enabled)
                fields.include("style", style)
                fields.include("metric", metric)
                fields.include("position", position)
                fields.include("standalone", standalone)
                fields.include("minValue", minValue)
                fields.include("maxValue", maxValue)
                fields.include("minSpeed", minSpeed)
                fields.include("maxSpeed", maxSpeed)
                fields.include("pauseBelowMin", pauseBelowMin)
                fields.include("customPath", customPath)
                fields.include("defaultAnimation", defaultAnimation)
                fields.include("activeState", activeState)
                fields["states"] = states?.map { $0.toDict() }
                fields.include("template", template)
                fields.include("color", color)
                return fields
            }
        }
        struct GroupOption: Equatable {
            var name: String?
            var layout: String?
            var separator: String?
            var leftPadding: Int?
            var rightPadding: Int?
            var itemSpacing: Int?
            var hideWhenIdle: Bool?
            var clickAction: String?

            static let nameLimit = 32
            static func cleanName(_ raw: String?) -> String? {
                guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
                return text.prefix(nameLimit).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var trimmedName: String? { Self.cleanName(name) }
            var hasLayout: Bool {
                layout != nil || separator != nil || leftPadding != nil || rightPadding != nil || itemSpacing != nil
            }
            var isEmpty: Bool { !hasLayout && hideWhenIdle == nil && clickAction == nil && trimmedName == nil }

            @inline(never)
            func toDict() -> [String: Any] {
                ConfigFile.jsonFields(
                    ("name", trimmedName), ("layout", layout), ("separator", separator),
                    ("leftPadding", leftPadding), ("rightPadding", rightPadding), ("itemSpacing", itemSpacing),
                    ("hideWhenIdle", hideWhenIdle), ("clickAction", clickAction)
                )
            }

            static func fromResilientDict(_ raw: [String: Any]) -> Self {
                func spacing(_ key: String) -> Int? {
                    JSONValue.int(raw[key]).map { min(24, max(0, $0)) }
                }
                let layout = raw.string("layout")
                let action = raw.string("clickAction").flatMap(MenuBarClickAction.init)
                return Self(name: cleanName(raw.string("name")),
                            layout: layout == "single" || layout == "stacked" ? layout : nil,
                            separator: raw.string("separator"), leftPadding: spacing("leftPadding"),
                            rightPadding: spacing("rightPadding"), itemSpacing: spacing("itemSpacing"),
                            hideWhenIdle: JSONValue.bool(raw["hideWhenIdle"]), clickAction: action?.rawValue)
            }

            static func normalized(_ options: [String: Self]?, items: [Item]) -> [String: Self]? {
                guard let options, !options.isEmpty else { return nil }
                let result = options.filter { id, option in
                    !option.isEmpty && items.contains { ($0.group ?? MenuBarGrouping.main) == id }
                }
                return result.isEmpty ? nil : result
            }
        }

        struct SavedPreset: Equatable {
            var name: String
            var layout: String = "stacked"
            var labelPosition: String? = nil
            var font = Font()
            var labelFont: LabelFont? = nil
            var separator = " | "
            var leftPadding = 1
            var rightPadding = 1
            var itemSpacing = 1
            var hideWhenIdle: Bool? = nil
            var items: [Item] = []
            var runner: Runner? = nil
            var groupOptions: [String: GroupOption]?

            init(
                name: String, layout: String = "stacked", labelPosition: String? = nil,
                font: Font = Font(), labelFont: LabelFont? = nil, separator: String = " | ",
                leftPadding: Int = 1, rightPadding: Int = 1, itemSpacing: Int = 1,
                hideWhenIdle: Bool? = nil, items: [Item] = [], runner: Runner? = nil,
                groupOptions: [String: GroupOption]? = nil
            ) {
                self.name = name; self.layout = layout; self.labelPosition = labelPosition
                self.font = font; self.labelFont = labelFont; self.separator = separator
                self.leftPadding = leftPadding; self.rightPadding = rightPadding; self.itemSpacing = itemSpacing
                self.hideWhenIdle = hideWhenIdle; self.items = items; self.runner = runner
                self.groupOptions = groupOptions
            }

            @inline(never)
            func toDict() -> [String: Any] {
                let normalizedItems = MenuBarGrouping.normalized(items, runner: runner, options: groupOptions)
                var runner = runner
                if runner?.standalone != nil { runner?.standalone = nil }
                let options = GroupOption.normalized(groupOptions, items: normalizedItems)
                return ConfigFile.jsonFields(
                    ("name", name),
                    ("layout", layout),
                    ("labelPosition", labelPosition),
                    ("font", font.toDict()),
                    ("labelFont", labelFont.flatMap { $0.isEmpty ? nil : $0.toDict() }),
                    ("separator", separator),
                    ("leftPadding", leftPadding),
                    ("rightPadding", rightPadding),
                    ("itemSpacing", itemSpacing),
                    ("items", normalizedItems.map { $0.toDict() }),
                    ("groupOptions", options?.mapValues { $0.toDict() }),
                    ("hideWhenIdle", hideWhenIdle),
                    ("runner", runner?.toDict())
                )
            }
        }

        private struct Fields: Equatable {
            var layout = "stacked"
            var labelPosition: String? = nil
            var font = Font(), labelFont: LabelFont? = nil, separator = " | ", hideWhenIdle = false
            var leftPadding = 1, rightPadding = 1, itemSpacing = 1
            var items = ["cpu.usage", "mem.pct", "temp.cpu", "net.up", "net.down"].map { Item(metric: $0) }
            var thresholds = ["cpu.usage": Threshold(warn: 60, crit: 85, colors: [nil, "#FF9F0A", "#FF453A"])]
            var runner = Runner()
            var presets: [SavedPreset]? = nil
            var groupOptions: [String: GroupOption]? = nil
        }

        private final class Box: Equatable, @unchecked Sendable {
            var f: Fields
            init(_ f: Fields = Fields()) { self.f = f }
            static func == (l: Box, r: Box) -> Bool { l === r || l.f == r.f }
        }

        private var box = Box()
        @inline(never)
        private mutating func uniq() -> Box {
            if !isKnownUniquelyReferenced(&box) { box = Box(box.f) }
            return box
        }

        init() {}
        init(
            layout: String = "stacked",
            labelPosition: String? = nil,
            font: Font = Font(),
            labelFont: LabelFont? = nil,
            separator: String = " | ",
            hideWhenIdle: Bool = false,
            leftPadding: Int = 1,
            rightPadding: Int = 1,
            itemSpacing: Int = 1,
            items: [Item] = ["cpu.usage", "mem.pct", "temp.cpu", "net.up", "net.down"].map { Item(metric: $0) },
            thresholds: [String: Threshold] = ["cpu.usage": Threshold(warn: 60, crit: 85, colors: [nil, "#FF9F0A", "#FF453A"])],
            runner: Runner = Runner(),
            presets: [SavedPreset]? = nil,
            groupOptions: [String: GroupOption]? = nil
        ) {
            box = Box(Fields(
                layout: layout, labelPosition: labelPosition, font: font, labelFont: labelFont,
                separator: separator, hideWhenIdle: hideWhenIdle,
                leftPadding: leftPadding, rightPadding: rightPadding, itemSpacing: itemSpacing,
                items: items, thresholds: thresholds, runner: runner, presets: presets, groupOptions: groupOptions
            ))
        }

        var layout: String { get { box.f.layout } set { uniq().f.layout = newValue } }
        var labelPosition: String? { get { box.f.labelPosition } set { uniq().f.labelPosition = newValue } }
        var font: Font { get { box.f.font } set { uniq().f.font = newValue } }
        var labelFont: LabelFont? { get { box.f.labelFont } set { uniq().f.labelFont = newValue } }
        var separator: String { get { box.f.separator } set { uniq().f.separator = newValue } }
        var hideWhenIdle: Bool { get { box.f.hideWhenIdle } set { uniq().f.hideWhenIdle = newValue } }
        var leftPadding: Int { get { box.f.leftPadding } set { uniq().f.leftPadding = newValue } }
        var rightPadding: Int { get { box.f.rightPadding } set { uniq().f.rightPadding = newValue } }
        var itemSpacing: Int { get { box.f.itemSpacing } set { uniq().f.itemSpacing = newValue } }
        var items: [Item] { get { box.f.items } set { uniq().f.items = newValue } }
        var thresholds: [String: Threshold] { get { box.f.thresholds } set { uniq().f.thresholds = newValue } }
        var runner: Runner { get { box.f.runner } set { uniq().f.runner = newValue } }
        var presets: [SavedPreset]? { get { box.f.presets } set { uniq().f.presets = newValue } }
        var groupOptions: [String: GroupOption]? { get { box.f.groupOptions } set { uniq().f.groupOptions = newValue } }
    }
    struct Panel {
        struct Tile: Equatable, Identifiable, Sendable {
            static func encodeList(_ tiles: [Tile]) -> [[String: Any]]? {
                tiles == defaults ? nil : tiles.map { $0.toDict() }
            }

            var id: String
            var span: Int
            var hidden: Bool = false
            var style: PanelTileStyle? = nil
            var primary: ProcessorDisplayMode = .loadM
            var secondary: ProcessorDisplayMode? = .mPercent
            var metrics: [String] = []

            var summaryKeys: [String] {
                switch id {
                case "load": ["cpu.mPct", "gpu.mPct", "mem.pressure", "battery.systemLoad"]
                case "cooling": ["temp.cpu", "temp.gpu", "fan.rpm", "thermal.state"]
                case "pressure": ["mem.pressure", "swap.used", "mem.compressed", "thermal.state"]
                case "energy": ["battery.systemLoad"]
                default: metrics
                }
            }

            var isProcessor: Bool { id == "cpu" || id == "gpu" }
            var isCustom: Bool { id.hasPrefix("custom.") }
            static let customDefaults = ["cpu.mPct", "gpu.mPct", "battery.systemLoad", "mem.pressure"]

            static func isCustomID(_ id: String) -> Bool {
                id.hasPrefix("custom.") && UUID(uuidString: String(id.dropFirst(7))) != nil
            }

            mutating func choose(_ mode: ProcessorDisplayMode?, primary isPrimary: Bool) {
                if isPrimary, let mode {
                    if secondary == mode { secondary = primary }
                    primary = mode
                } else {
                    secondary = mode == primary ? nil : mode
                }
            }

            var resolvedStyle: PanelTileStyle {
                style ?? PanelTileStyle.supported(for: id).first ?? .bar
            }

            static func allowsHalfWidth(_ id: String) -> Bool {
                id != "system" && id != "processes"
            }

            static func clampedSpan(_ span: Int, for id: String) -> Int {
                allowsHalfWidth(id) ? (span == 1 ? 1 : 2) : 2
            }

            private static func cleanStyle(_ raw: String?, for id: String) -> PanelTileStyle? {
                guard let raw else { return nil }
                let allowed = PanelTileStyle.supported(for: id)
                guard !allowed.isEmpty,
                      let parsed = PanelTileStyle(rawValue: raw.lowercased()),
                      allowed.contains(parsed),
                      parsed != allowed[0] else {
                    return nil
                }
                return parsed
            }

            static let defaults: [Tile] = [
                Tile(id: "system", span: 2),
                Tile(id: "cpu", span: 1),
                Tile(id: "gpu", span: 1),
                Tile(id: "memory", span: 1),
                Tile(id: "disk", span: 1),
                Tile(id: "network", span: 1),
                Tile(id: "thermal", span: 1),
                Tile(id: "power", span: 2),
                Tile(id: "battery", span: 2),
                Tile(id: "processes", span: 2),
                Tile(id: "fan", span: 2),
                Tile(id: "load", span: 2, hidden: true),
                Tile(id: "cooling", span: 1, hidden: true),
                Tile(id: "pressure", span: 1, hidden: true),
                Tile(id: "energy", span: 2, hidden: true),
                Tile(id: "ports", span: 2, hidden: true),
                Tile(id: "swap", span: 1, hidden: true),
                Tile(id: "bluetooth", span: 2, hidden: true),
            ]

            static func complete(_ visible: [Tile]) -> [Tile] {
                var result = visible
                let seen = Set(result.map(\.id))
                for fallback in defaults where !seen.contains(fallback.id) {
                    var hiddenCopy = fallback
                    hiddenCopy.hidden = true
                    result.append(hiddenCopy)
                }
                return result
            }

            private static let defaultByID = Dictionary(uniqueKeysWithValues: defaults.map { ($0.id, $0) })

            static func parseList(_ raw: Any?) -> [Tile] {
                guard let entries = raw as? [Any], !entries.isEmpty else { return defaults }
                var seen = Set<String>()
                var tiles: [Tile] = []
                tiles.reserveCapacity(defaults.count)
                for case let entry as [String: Any] in entries {
                    guard let id = entry.string("id"), !seen.contains(id) else { continue }
                    if isCustomID(id) {
                        var keys: [String] = []
                        for key in entry["metrics"] as? [String] ?? [] where ConfigFile.isKnownMetric(key) && !keys.contains(key) {
                            keys.append(key)
                            if keys.count == 4 { break }
                        }
                        guard keys.count >= 2 else { continue }
                        seen.insert(id)
                        tiles.append(Tile(id: id, span: clampedSpan(entry.integer("span") ?? 2, for: id),
                                          hidden: JSONValue.bool(entry["hidden"]) ?? false, metrics: keys))
                        continue
                    }
                    guard let fallback = defaultByID[id] else { continue }
                    seen.insert(id)
                    let primary = entry.string("primary").flatMap(ProcessorDisplayMode.init(rawValue:)) ?? .loadM
                    let secondary: ProcessorDisplayMode? = entry.string("secondary") == "none" ? nil :
                        (entry.string("secondary").flatMap(ProcessorDisplayMode.init(rawValue:)) ?? (primary == .mPercent ? .loadM : .mPercent))
                    tiles.append(Tile(
                        id: id,
                        span: clampedSpan(entry.integer("span") ?? fallback.span, for: id),
                        hidden: JSONValue.bool(entry["hidden"]) ?? false,
                        style: cleanStyle(entry.string("style"), for: id),
                        primary: primary, secondary: secondary == primary ? nil : secondary
                    ))
                }
                for fallback in defaults where !seen.contains(fallback.id) {
                    tiles.append(fallback)
                }
                return tiles
            }

            func toDict() -> [String: Any] {
                ConfigFile.jsonFields(
                    ("id", id),
                    ("span", span),
                    ("hidden", hidden ? true : nil),
                    ("style", style?.rawValue),
                    ("primary", isProcessor ? primary.rawValue : nil),
                    ("secondary", isProcessor ? secondary?.rawValue ?? "none" : nil),
                    ("metrics", isCustom ? metrics : nil)
                )
            }
        }

        var width = 320.0, height = 540.0
        var layout = "list"
        var compactList = false
        var coreDisplay: CoreDisplay = .detailed
        var cards = ["cpu", "gpu", "memory", "power", "network", "thermal", "disk", "battery", "bluetooth", "fan"]
        var hiddenCards: [String] = []
        var hiddenMetrics: [String] = []
        var tiles: [Tile] = Tile.defaults
        var curveWindow = [60, 300, 3600]
        var persistHistory = false
        var closeOnClickOutside = true
        var autoCloseIdleSeconds = 60.0

        var resolvedLayout: PanelOverviewLayout { PanelOverviewLayout(configValue: layout) }
    }
    struct Ports {
        static let minimumRefreshInterval = 0.25

        var defaultSubPage = "ports"
        var processSort = "cpu"
        var groupProcesses = false
        var processLimit = 40
        var refresh = 2.0, showEstablished = false, showListening = true, devOnly = false, transport = "all"
        var excludePorts = [22], confirmBeforeKill = true, gracefulFirst = true
    }
    struct Alert {
        var metric: String, op: String, value: RuleValue, duration: Double?, action: String
        var target: String? = nil
        var cooldown: Double? = nil
        var notifyRecovery: Bool? = nil
        var sound: Bool? = nil
    }
    struct Updates {
        var autoCheck = false
        var autoInstall = false
        var channel = "stable"
        var mirror = "direct"
    }

    private struct Fields {
        var version = 1, sampling = Sampling(), menubar = Menu(), panel = Panel(), ports = Ports(), updates = Updates()
        var alerts = [
            Alert(metric: "cpu.usage", op: ">", value: .number(90), duration: 30, action: "notify"),
            Alert(metric: "mem.pressure", op: "==", value: .text("critical"), duration: nil, action: "notify")
        ]
        var hotkey = "ctrl+opt+t", theme = "system", language = "system"
        var hotkeyDashboard = "", hotkeyHUD = "", hotkeyAwake = "", hotkeyBrief = ""
        var liquidGlass = true
    }

    private final class Storage: @unchecked Sendable {
        var f: Fields
        init(_ f: Fields = Fields()) { self.f = f }
    }

    private var storage = Storage()
    @inline(never)
    private mutating func uniq() -> Storage {
        if !isKnownUniquelyReferenced(&storage) { storage = Storage(storage.f) }
        return storage
    }

    init() {}

    var version: Int { get { storage.f.version } set { uniq().f.version = newValue } }
    var sampling: Sampling { get { storage.f.sampling } set { uniq().f.sampling = newValue } }
    var menubar: Menu { get { storage.f.menubar } set { uniq().f.menubar = newValue } }
    var panel: Panel { get { storage.f.panel } set { uniq().f.panel = newValue } }
    var ports: Ports { get { storage.f.ports } set { uniq().f.ports = newValue } }
    var updates: Updates { get { storage.f.updates } set { uniq().f.updates = newValue } }
    var alerts: [Alert] { get { storage.f.alerts } set { uniq().f.alerts = newValue } }
    var hotkey: String { get { storage.f.hotkey } set { uniq().f.hotkey = newValue } }
    var hotkeyDashboard: String { get { storage.f.hotkeyDashboard } set { uniq().f.hotkeyDashboard = newValue } }
    var hotkeyHUD: String { get { storage.f.hotkeyHUD } set { uniq().f.hotkeyHUD = newValue } }
    var hotkeyAwake: String { get { storage.f.hotkeyAwake } set { uniq().f.hotkeyAwake = newValue } }
    var hotkeyBrief: String { get { storage.f.hotkeyBrief } set { uniq().f.hotkeyBrief = newValue } }
    var liquidGlass: Bool { get { storage.f.liquidGlass } set { uniq().f.liquidGlass = newValue } }
    var theme: String { get { storage.f.theme } set { uniq().f.theme = newValue } }
    var language: String { get { storage.f.language } set { uniq().f.language = newValue } }
}

extension Config {
    private static let defaultDocumentJSON: StaticString = """
    {"version":1,"hotkey":"ctrl+opt+t","theme":"system","liquidGlass":true,"language":"system",\
    "sampling":{"active":1.0,"onBattery":2.0,"panelOpen":1.0,"idle":5.0,"processes":3.0,"recordWhileLockedOnAC":false,"recordWhileLockedOnBattery":false,"throttleBackgroundMetrics":true},\
    "menubar":{"layout":"stacked","font":{"name":"System-Regular","size":11.0},"separator":" | ","hideWhenIdle":false,"leftPadding":1,"rightPadding":1,"itemSpacing":1,\
    "items":[{"metric":"cpu.usage"},{"metric":"mem.pct"},{"metric":"temp.cpu"},{"metric":"net.up"},{"metric":"net.down"}],\
    "thresholds":{"cpu.usage":{"warn":60.0,"crit":85.0,"colors":[null,"#FF9F0A","#FF453A"]}},\
    "runner":{"enabled":false,"style":"cat","metric":"cpu.usage","position":"leading"}},\
    "panel":{"width":320.0,"height":540.0,"layout":"list","compactList":false,"coreDisplay":"detailed","cards":["cpu","gpu","memory","power","network","thermal","disk","battery","bluetooth","fan"],"hiddenCards":[],"hiddenMetrics":[],"curveWindow":[60,300,3600],"persistHistory":false,"closeOnClickOutside":true,"autoCloseIdleSeconds":60.0},\
    "ports":{"defaultSubPage":"ports","processSort":"cpu","groupProcesses":false,"processLimit":40,"refresh":2.0,"showEstablished":false,"showListening":true,"devOnly":false,"transport":"all","excludePorts":[22],"confirmBeforeKill":true,"gracefulFirst":true},\
    "updates":{"autoCheck":false,"autoInstall":false,"channel":"stable","mirror":"direct"},\
    "alerts":[{"metric":"cpu.usage","op":">","value":90.0,"for":30.0,"action":"notify"},{"metric":"mem.pressure","op":"==","value":"critical","action":"notify"}]}
    """

    @inline(never)
    static func defaultDocument() -> [String: Any] {
        defaultDocumentJSON.withUTF8Buffer { buf in
            let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: buf.baseAddress!), count: buf.count, deallocator: .none)
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }
    }

    private struct DocReader {
        let dict: [String: Any]
        let path: String

        @inline(never)
        static func fail(_ path: String, _ desc: UnsafePointer<CChar>) throws -> Never {
            throw ConfigFile.Problem(message: "\(path) — \(String(cString: desc))")
        }

        private func fullPath(_ key: UnsafePointer<CChar>) -> String {
            let k = String(cString: key)
            return path.isEmpty ? k : "\(path).\(k)"
        }

        @inline(never)
        func value(_ key: UnsafePointer<CChar>) -> Any? {
            guard let raw = dict[String(cString: key)], !(raw is NSNull) else { return nil }
            return raw
        }

        @inline(never)
        func optBool(_ k: UnsafePointer<CChar>) throws -> Bool? {
            guard let v = value(k) else { return nil }
            guard let b = JSONValue.bool(v) else { try Self.fail(fullPath(k), "expected boolean") }
            return b
        }
        @inline(never)
        func reqBool(_ k: UnsafePointer<CChar>) throws -> Bool {
            guard let b = try optBool(k) else { try Self.fail(fullPath(k), "missing boolean") }
            return b
        }
        @inline(never)
        func optDouble(_ k: UnsafePointer<CChar>) throws -> Double? {
            guard let v = value(k) else { return nil }
            guard let d = JSONValue.double(v, finiteOnly: false) else { try Self.fail(fullPath(k), "expected number") }
            return d
        }
        @inline(never)
        func reqDouble(_ k: UnsafePointer<CChar>) throws -> Double {
            guard let n = try optDouble(k) else { try Self.fail(fullPath(k), "missing number") }
            return n
        }
        @inline(never)
        func optInt(_ k: UnsafePointer<CChar>) throws -> Int? {
            guard let n = try optDouble(k) else { return nil }
            guard let i = Int(exactly: n) else { try Self.fail(fullPath(k), "expected integer") }
            return i
        }
        @inline(never)
        func reqInt(_ k: UnsafePointer<CChar>) throws -> Int {
            guard let i = try optInt(k) else { try Self.fail(fullPath(k), "missing integer") }
            return i
        }
        @inline(never)
        func optStr(_ k: UnsafePointer<CChar>) throws -> String? {
            guard let v = value(k) else { return nil }
            guard let s = v as? String else { try Self.fail(fullPath(k), "expected string") }
            return s
        }
        @inline(never)
        func reqStr(_ k: UnsafePointer<CChar>) throws -> String {
            guard let s = try optStr(k) else { try Self.fail(fullPath(k), "missing string") }
            return s
        }
        @inline(never)
        func optChild(_ k: UnsafePointer<CChar>) throws -> DocReader? {
            guard let raw = value(k) else { return nil }
            return try Self.object(raw, at: fullPath(k))
        }
        @inline(never)
        func reqChild(_ k: UnsafePointer<CChar>) throws -> DocReader {
            guard let child = try optChild(k) else { try Self.fail(fullPath(k), "expected object") }
            return child
        }
        @inline(never)
        static func object(_ raw: Any, at path: String) throws -> DocReader {
            guard let dict = raw as? [String: Any] else { try fail(path, "expected object") }
            return DocReader(dict: dict, path: path)
        }
        @inline(never)
        func optArr(_ k: UnsafePointer<CChar>) throws -> [Any]? {
            guard let raw = value(k) else { return nil }
            guard let array = raw as? [Any] else { try Self.fail(fullPath(k), "expected array") }
            return array
        }
        @inline(never)
        func reqArr(_ k: UnsafePointer<CChar>) throws -> [Any] {
            guard let arr = try optArr(k) else { try Self.fail(fullPath(k), "expected array") }
            return arr
        }
        @inline(never)
        func strArray(_ k: UnsafePointer<CChar>) throws -> [String] {
            let full = fullPath(k)
            let arr = try reqArr(k)
            var out: [String] = []
            out.reserveCapacity(arr.count)
            for elem in arr {
                guard let s = elem as? String else { try Self.fail(full, "expected string array") }
                out.append(s)
            }
            return out
        }
        @inline(never)
        func intArray(_ k: UnsafePointer<CChar>) throws -> [Int] {
            let full = fullPath(k)
            let arr = try reqArr(k)
            var out: [Int] = []
            out.reserveCapacity(arr.count)
            for elem in arr {
                guard let i = JSONValue.int(elem) else { try Self.fail(full, "expected integer array") }
                out.append(i)
            }
            return out
        }
    }

    @inline(never)
    private static func parseFont(_ r: DocReader) throws -> Menu.Font {
        Menu.Font(
            name: try r.optStr("name") ?? "System-Regular",
            size: try r.optDouble("size") ?? 11.0,
            weight: try r.optStr("weight")
        )
    }

    @inline(never)
    private static func parseLabelFont(_ r: DocReader) throws -> Menu.LabelFont {
        Menu.LabelFont(
            name: try r.optStr("name"),
            size: try r.optDouble("size"),
            weight: try r.optStr("weight")
        )
    }

    @inline(never)
    private static func parseItems(_ arr: [Any], _ p: String) throws -> [Menu.Item] {
        var out: [Menu.Item] = []
        out.reserveCapacity(arr.count)
        for (idx, raw) in arr.enumerated() {
            let r = try DocReader.object(raw, at: "\(p)[\(idx)]")
            out.append(Menu.Item(
                metric: try r.reqStr("metric"),
                template: try r.optStr("template"),
                sparkline: try r.optBool("sparkline"),
                sparkWidth: try r.optDouble("sparkWidth"),
                graph: try r.optStr("graph"),
                graphHeight: try r.optDouble("graphHeight"),
                graphSpacing: try r.optDouble("graphSpacing"),
                graphScale: try r.optStr("graphScale"),
                graphMin: try r.optDouble("graphMin"),
                graphMax: try r.optDouble("graphMax"),
                graphColor: try r.optStr("graphColor"),
                gradient: try r.optBool("gradient"),
                pairNetwork: try r.optBool("pairNetwork"),
                group: try r.optStr("group"),
                layout: try r.optStr("layout"),
                label: try r.optStr("label"),
                fontName: try r.optStr("fontName"),
                fontSize: try r.optDouble("fontSize"),
                fontWeight: try r.optStr("fontWeight"),
                unit: try r.optStr("unit"),
                labelPosition: try r.optStr("labelPosition"),
                labelFontName: try r.optStr("labelFontName"),
                labelFontSize: try r.optDouble("labelFontSize"),
                labelFontWeight: try r.optStr("labelFontWeight")
            ))
        }
        return MenuBarGrouping.normalized(out)
    }

    @inline(never)
    private static func parseGroupOptions(_ parent: DocReader, items: [Menu.Item]) throws -> [String: Menu.GroupOption]? {
        guard let options = try parent.optChild("groupOptions") else { return nil }
        var result = [String: Menu.GroupOption]()
        for (id, raw) in options.dict {
            let r = try DocReader.object(raw, at: "\(options.path).\(id)")
            let option = Menu.GroupOption(
                name: Menu.GroupOption.cleanName(try r.optStr("name")),
                layout: try r.optStr("layout"), separator: try r.optStr("separator"),
                leftPadding: try r.optInt("leftPadding"), rightPadding: try r.optInt("rightPadding"),
                itemSpacing: try r.optInt("itemSpacing"), hideWhenIdle: try r.optBool("hideWhenIdle"),
                clickAction: try r.optStr("clickAction")
            )
            try ConfigFile.validateGroupOption(option)
            result[id] = option
        }
        return Menu.GroupOption.normalized(result, items: items)
    }

    @inline(never)
    private static func parseRunner(_ r: DocReader) throws -> Menu.Runner {
        var out = Menu.Runner()
        out.enabled = try r.optBool("enabled") ?? false
        out.style = try r.optStr("style") ?? "cat"
        out.metric = try r.optStr("metric") ?? "cpu.usage"
        out.position = try r.optStr("position") ?? "leading"
        out.standalone = try r.optBool("standalone")
        out.minValue = try r.optDouble("minValue")
        out.maxValue = try r.optDouble("maxValue")
        out.minSpeed = try r.optDouble("minSpeed")
        out.maxSpeed = try r.optDouble("maxSpeed")
        out.pauseBelowMin = try r.optBool("pauseBelowMin")
        out.customPath = try r.optStr("customPath")
        out.defaultAnimation = try r.optStr("defaultAnimation")
        out.activeState = try r.optStr("activeState")
        out.template = try r.optBool("template")
        out.color = try r.optStr("color")
        if let arr = try r.optArr("states") {
            var list: [Menu.Runner.StateRule] = []
            list.reserveCapacity(arr.count)
            for (idx, elem) in arr.enumerated() {
                let sp = "\(r.path).states[\(idx)]"
                let sr = try DocReader.object(elem, at: sp)
                let rv: RuleValue?
                if let v = sr.value("value") {
                    rv = try RuleValue.parse(v, path: "\(sp).value")
                } else {
                    rv = nil
                }
                list.append(Menu.Runner.StateRule(
                    name: try sr.reqStr("name"),
                    enabled: try sr.optBool("enabled"),
                    trigger: try sr.optStr("trigger"),
                    metric: try sr.optStr("metric"),
                    op: try sr.optStr("op"),
                    value: rv,
                    duration: try sr.optDouble("for"),
                    style: try sr.optStr("style"),
                    customPath: try sr.optStr("customPath"),
                    animation: try sr.optStr("animation"),
                    template: try sr.optBool("template"),
                    color: try sr.optStr("color"),
                    speedMetric: try sr.optStr("speedMetric"),
                    minValue: try sr.optDouble("minValue"),
                    maxValue: try sr.optDouble("maxValue"),
                    minSpeed: try sr.optDouble("minSpeed"),
                    maxSpeed: try sr.optDouble("maxSpeed"),
                    pauseBelowMin: try sr.optBool("pauseBelowMin")
                ))
            }
            out.states = list
        }
        return out
    }

    @inline(never)
    private static func parseThresholds(_ td: [String: Any]) throws -> [String: Menu.Threshold] {
        var thresholds: [String: Menu.Threshold] = [:]
        thresholds.reserveCapacity(td.count)
        for (metric, rawT) in td {
            let tp = "menubar.thresholds.\(metric)"
            let tr = try DocReader.object(rawT, at: tp)
            var colors: [String?]?
            if let arr = try tr.optArr("colors") {
                colors = try arr.map { elem in
                    if elem is NSNull { return nil }
                    guard let s = elem as? String else { try DocReader.fail("\(tp).colors", "expected string or null") }
                    return s
                }
            }
            var stops: [Menu.Threshold.Stop]?
            if let arr = try tr.optArr("stops") {
                stops = try arr.enumerated().map { idx, elem in
                    let sr = try DocReader.object(elem, at: "\(tp).stops[\(idx)]")
                    return Menu.Threshold.Stop(value: try sr.reqDouble("value"), color: try sr.optStr("color"))
                }
            }
            thresholds[metric] = Menu.Threshold(
                warn: try tr.optDouble("warn"),
                crit: try tr.optDouble("crit"),
                colors: colors,
                enabled: try tr.optBool("enabled"),
                direction: try tr.optStr("direction"),
                mode: try tr.optStr("mode"),
                baseColor: try tr.optStr("baseColor"),
                stops: stops
            )
        }
        return thresholds
    }

    @inline(never)
    private static func parsePresets(_ arr: [Any]) throws -> [Menu.SavedPreset] {
        var list: [Menu.SavedPreset] = []
        list.reserveCapacity(arr.count)
        for (idx, elem) in arr.enumerated() {
            let pp = "menubar.presets[\(idx)]"
            let pr = try DocReader.object(elem, at: pp)
            let pFont = try pr.optChild("font").map(parseFont) ?? Menu.Font()
            let pLabelFont: Menu.LabelFont?
            if let lf = try pr.optChild("labelFont") {
                let parsed = try parseLabelFont(lf)
                pLabelFont = parsed.isEmpty ? nil : parsed
            } else {
                pLabelFont = nil
            }
            let pItems = try pr.optArr("items").map { try parseItems($0, "\(pp).items") } ?? []
            let pRunner = try pr.optChild("runner").map(parseRunner)
            list.append(Menu.SavedPreset(
                name: try pr.reqStr("name"),
                layout: try pr.optStr("layout") ?? "stacked",
                labelPosition: try pr.optStr("labelPosition"),
                font: pFont,
                labelFont: pLabelFont,
                separator: try pr.optStr("separator") ?? " | ",
                leftPadding: try pr.optInt("leftPadding") ?? 1,
                rightPadding: try pr.optInt("rightPadding") ?? 1,
                itemSpacing: try pr.optInt("itemSpacing") ?? 1,
                hideWhenIdle: try pr.optBool("hideWhenIdle"),
                items: pItems,
                runner: pRunner,
                groupOptions: try parseGroupOptions(pr, items: pItems)
            ))
        }
        return list
    }

    @inline(never)
    private static func parseAlerts(_ rawAlerts: [Any]) throws -> [Alert] {
        var alerts: [Alert] = []
        alerts.reserveCapacity(rawAlerts.count)
        for (idx, elem) in rawAlerts.enumerated() {
            let ap = "alerts[\(idx)]"
            let ar = try DocReader.object(elem, at: ap)
            guard let rawVal = ar.value("value") else { try DocReader.fail("\(ap).value", "missing value") }
            alerts.append(Alert(
                metric: try ar.reqStr("metric"),
                op: try ar.reqStr("op"),
                value: try RuleValue.parse(rawVal, path: "\(ap).value"),
                duration: try ar.optDouble("for"),
                action: try ar.reqStr("action"),
                target: try ar.optStr("target"),
                cooldown: try ar.optDouble("cooldown"),
                notifyRecovery: try ar.optBool("notifyRecovery"),
                sound: try ar.optBool("sound")
            ))
        }
        return alerts
    }

    @inline(never)
    private static func parseMenu(_ md: DocReader) throws -> Menu {
        let fd = try md.reqChild("font")
        let rd = try md.reqChild("runner")
        let thresholds = try parseThresholds(try md.reqChild("thresholds").dict)
        let presets = try md.optArr("presets").map(parsePresets)
        let parsedLabelFont: Menu.LabelFont?
        if let lfd = try md.optChild("labelFont") {
            let parsed = try parseLabelFont(lfd)
            parsedLabelFont = parsed.isEmpty ? nil : parsed
        } else {
            parsedLabelFont = nil
        }
        let menuItems = try parseItems(try md.reqArr("items"), "menubar.items")
        let menuRunner = try parseRunner(rd)
        return Menu(
            layout: try md.reqStr("layout"),
            labelPosition: try md.optStr("labelPosition"),
            font: try parseFont(fd),
            labelFont: parsedLabelFont,
            separator: try md.reqStr("separator"),
            hideWhenIdle: try md.reqBool("hideWhenIdle"),
            leftPadding: try md.reqInt("leftPadding"),
            rightPadding: try md.reqInt("rightPadding"),
            itemSpacing: try md.reqInt("itemSpacing"),
            items: menuItems,
            thresholds: thresholds,
            runner: menuRunner,
            presets: presets,
            groupOptions: try parseGroupOptions(md, items: menuItems)
        )
    }

    @inline(never)
    static func fromDocument(_ rootDict: [String: Any]) throws -> Config {
        let root = DocReader(dict: rootDict, path: "")
        var cfg = Config()
        cfg.version = try root.reqInt("version")
        cfg.hotkey = try root.reqStr("hotkey")
        cfg.hotkeyDashboard = try root.optStr("hotkeyDashboard") ?? ""
        cfg.hotkeyHUD = try root.optStr("hotkeyHUD") ?? ""
        cfg.hotkeyAwake = try root.optStr("hotkeyAwake") ?? ""
        cfg.hotkeyBrief = try root.optStr("hotkeyBrief") ?? ""
        cfg.theme = try root.reqStr("theme")
        cfg.liquidGlass = try root.reqBool("liquidGlass")
        cfg.language = try root.reqStr("language")

        let sd = try root.reqChild("sampling")
        cfg.sampling = Sampling(
            active: try sd.reqDouble("active"),
            onBattery: try sd.reqDouble("onBattery"),
            panelOpen: try sd.reqDouble("panelOpen"),
            idle: try sd.reqDouble("idle"),
            processes: try sd.reqDouble("processes"),
            recordWhileLockedOnAC: try sd.reqBool("recordWhileLockedOnAC"),
            recordWhileLockedOnBattery: try sd.reqBool("recordWhileLockedOnBattery"),
            throttleBackgroundMetrics: try sd.reqBool("throttleBackgroundMetrics")
        )

        cfg.menubar = try parseMenu(try root.reqChild("menubar"))

        let pnd = try root.reqChild("panel")
        cfg.panel = Panel(
            width: try pnd.reqDouble("width"),
            height: try pnd.reqDouble("height"),
            layout: PanelOverviewLayout(configValue: pnd.dict.string("layout")).rawValue,
            compactList: JSONValue.bool(pnd.dict["compactList"]) ?? false,
            coreDisplay: pnd.dict.string("coreDisplay").flatMap(CoreDisplay.init(rawValue:)) ?? .detailed,
            cards: try pnd.strArray("cards"),
            hiddenCards: try pnd.strArray("hiddenCards"),
            hiddenMetrics: try pnd.strArray("hiddenMetrics"),
            tiles: Panel.Tile.parseList(pnd.dict["tiles"]),
            curveWindow: try pnd.intArray("curveWindow"),
            persistHistory: try pnd.reqBool("persistHistory"),
            closeOnClickOutside: try pnd.reqBool("closeOnClickOutside"),
            autoCloseIdleSeconds: try pnd.reqDouble("autoCloseIdleSeconds")
        )

        let prd = try root.reqChild("ports")
        cfg.ports = Ports(
            defaultSubPage: try prd.reqStr("defaultSubPage"),
            processSort: try prd.reqStr("processSort"),
            groupProcesses: try prd.reqBool("groupProcesses"),
            processLimit: try prd.reqInt("processLimit"),
            refresh: try prd.reqDouble("refresh"),
            showEstablished: try prd.reqBool("showEstablished"),
            showListening: try prd.reqBool("showListening"),
            devOnly: try prd.reqBool("devOnly"),
            transport: try prd.reqStr("transport"),
            excludePorts: try prd.intArray("excludePorts"),
            confirmBeforeKill: try prd.reqBool("confirmBeforeKill"),
            gracefulFirst: try prd.reqBool("gracefulFirst")
        )

        let ud = try root.reqChild("updates")
        cfg.updates = Updates(
            autoCheck: try ud.reqBool("autoCheck"),
            autoInstall: try ud.reqBool("autoInstall"),
            channel: try ud.reqStr("channel"),
            mirror: try ud.reqStr("mirror")
        )

        cfg.alerts = try parseAlerts(try root.reqArr("alerts"))
        return cfg
    }
}

func tickerInDelimitedSet(_ word: String, _ delimited: StaticString, separator: UInt8 = 32) -> Bool {
    guard !word.isEmpty, !word.utf8.contains(separator) else { return false }
    let w = word.utf8
    let n = w.count
    return delimited.withUTF8Buffer { buf in
        guard buf.count >= n else { return false }
        var i = 0
        while i <= buf.count - n {
            if (i == 0 || buf[i - 1] == separator) && (i + n == buf.count || buf[i + n] == separator) {
                var idx = w.startIndex
                var j = 0
                while j < n && buf[i + j] == w[idx] {
                    w.formIndex(after: &idx)
                    j += 1
                }
                if j == n { return true }
            }
            i += 1
        }
        return false
    }
}

func tickerContainsAnyToken(_ text: String, _ spaceSeparated: StaticString, prefixOnly: Bool = false) -> Bool {
    var copy = text
    return copy.withUTF8 { hay in
        guard !hay.isEmpty else { return false }
        return spaceSeparated.withUTF8Buffer { buf in
            var start = 0
            while start < buf.count {
                var end = start
                while end < buf.count && buf[end] != 32 { end += 1 }
                let len = end - start
                if len > 0 && len <= hay.count {
                    let maxPos = prefixOnly ? 0 : (hay.count - len)
                    var p = 0
                    while p <= maxPos {
                        var k = 0
                        while k < len && hay[p + k] == buf[start + k] { k += 1 }
                        if k == len { return true }
                        p += 1
                    }
                }
                start = end + 1
            }
            return false
        }
    }
}

func tickerInsertionSort<T>(_ items: inout [T], by precedes: (T, T) -> Bool) {
    guard items.count > 1 else { return }
    for i in 1..<items.count {
        let key = items[i]
        var j = i
        while j > 0 && precedes(key, items[j - 1]) {
            items[j] = items[j - 1]
            j -= 1
        }
        if j != i { items[j] = key }
    }
}

extension Config.Menu {
    func matchesSavedPreset(_ preset: Config.Menu.SavedPreset) -> Bool {
        let inheritsRunner = preset.runner == nil && !preset.items.contains(where: \.isRunner)
        let effectiveItems = inheritsRunner ? items.filter { !$0.isRunner } : items
        guard layout == preset.layout,
              (labelPosition?.lowercased() ?? "bottom") == (preset.labelPosition?.lowercased() ?? "bottom"),
              labelFont == preset.labelFont,
              font == preset.font,
              separator == preset.separator,
              leftPadding == preset.leftPadding,
              rightPadding == preset.rightPadding,
              itemSpacing == preset.itemSpacing,
              (groupOptions ?? [:]) == (preset.groupOptions ?? [:]),
              effectiveItems == MenuBarGrouping.normalized(preset.items, runner: preset.runner, options: preset.groupOptions) else {
            return false
        }
        if let h = preset.hideWhenIdle, hideWhenIdle != h { return false }
        if let r = preset.runner, runner != r { return false }
        return true
    }
}
