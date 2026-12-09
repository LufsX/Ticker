import Foundation

enum RuleValue: Equatable {
    case number(Double), text(String)

    var jsonValue: Any {
        switch self {
        case .number(let n): return n
        case .text(let s): return s
        }
    }

    static func parse(_ raw: Any?, path: String) throws -> RuleValue {
        if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
            return .number(num.doubleValue)
        }
        if let s = raw as? String {
            return .text(s)
        }
        throw ConfigFile.Problem(message: "\(path) — invalid value")
    }

    static func parseResilient(_ raw: Any?) -> RuleValue? {
        if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
            let d = num.doubleValue
            return d.isFinite ? .number(d) : nil
        }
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
    case bar
    case ring

    var id: Self { self }

    var title: String {
        switch self {
        case .none: return L("无")
        case .sparkline: return L("折线")
        case .bar: return L("柱条")
        case .ring: return L("圆环")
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
                var d: [String: Any] = ["name": name, "size": size]
                if let weight { d["weight"] = weight }
                return d
            }
        }
        struct Item: Equatable {
            var metric: String
            var template: String? = nil
            var sparkline: Bool?, sparkWidth: Double?
            var graph: String? = nil
            var gradient: Bool? = nil
            var pairNetwork: Bool? = nil
            var layout: String? = nil
            var label: String?, fontName: String?, fontSize: Double?, fontWeight: String?, unit: String?

            var resolvedGraph: MenuBarGraph {
                if let graph, let parsed = MenuBarGraph(rawValue: graph.lowercased()) { return parsed }
                return sparkline == true ? .sparkline : .none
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
                var d: [String: Any] = ["metric": metric]
                if let template { d["template"] = template }
                if let sparkline { d["sparkline"] = sparkline }
                if let sparkWidth { d["sparkWidth"] = sparkWidth }
                if let graph { d["graph"] = graph }
                if let gradient { d["gradient"] = gradient }
                if let pairNetwork { d["pairNetwork"] = pairNetwork }
                if let layout { d["layout"] = layout }
                if let label { d["label"] = label }
                if let fontName { d["fontName"] = fontName }
                if let fontSize { d["fontSize"] = fontSize }
                if let fontWeight { d["fontWeight"] = fontWeight }
                if let unit { d["unit"] = unit }
                return d
            }

            static func fromResilientDict(_ raw: [String: Any]) -> Item? {
                guard let metric = raw["metric"] as? String, !metric.isEmpty else { return nil }
                return Item(
                    metric: metric,
                    template: raw["template"] as? String,
                    sparkline: raw["sparkline"] as? Bool,
                    sparkWidth: (raw["sparkWidth"] as? NSNumber)?.doubleValue,
                    graph: raw["graph"] as? String,
                    gradient: raw["gradient"] as? Bool,
                    pairNetwork: raw["pairNetwork"] as? Bool,
                    layout: raw["layout"] as? String,
                    label: raw["label"] as? String,
                    fontName: raw["fontName"] as? String,
                    fontSize: (raw["fontSize"] as? NSNumber)?.doubleValue,
                    fontWeight: raw["fontWeight"] as? String,
                    unit: raw["unit"] as? String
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
                warn: Double,
                crit: Double,
                colors: [String?],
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

            init(
                enabled: Bool? = nil,
                direction: String? = nil,
                mode: String? = nil,
                baseColor: String? = nil,
                stops: [Stop]
            ) {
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
                    var d: [String: Any] = ["name": name]
                    if let enabled { d["enabled"] = enabled }
                    if let trigger { d["trigger"] = trigger }
                    if let metric { d["metric"] = metric }
                    if let op { d["op"] = op }
                    if let value { d["value"] = value.jsonValue }
                    if let duration { d["for"] = duration }
                    if let style { d["style"] = style }
                    if let customPath { d["customPath"] = customPath }
                    if let animation { d["animation"] = animation }
                    if let template { d["template"] = template }
                    if let color { d["color"] = color }
                    if let speedMetric { d["speedMetric"] = speedMetric }
                    if let minValue { d["minValue"] = minValue }
                    if let maxValue { d["maxValue"] = maxValue }
                    if let minSpeed { d["minSpeed"] = minSpeed }
                    if let maxSpeed { d["maxSpeed"] = maxSpeed }
                    if let pauseBelowMin { d["pauseBelowMin"] = pauseBelowMin }
                    return d
                }

                static func fromResilientDict(_ raw: [String: Any]) -> StateRule? {
                    guard let name = (raw["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !name.isEmpty else { return nil }
                    return StateRule(
                        name: name,
                        enabled: raw["enabled"] as? Bool,
                        trigger: raw["trigger"] as? String,
                        metric: raw["metric"] as? String,
                        op: raw["op"] as? String,
                        value: RuleValue.parseResilient(raw["value"]),
                        duration: (raw["for"] as? NSNumber)?.doubleValue,
                        style: raw["style"] as? String,
                        customPath: raw["customPath"] as? String,
                        animation: raw["animation"] as? String,
                        template: raw["template"] as? Bool,
                        color: raw["color"] as? String,
                        speedMetric: raw["speedMetric"] as? String,
                        minValue: (raw["minValue"] as? NSNumber)?.doubleValue,
                        maxValue: (raw["maxValue"] as? NSNumber)?.doubleValue,
                        minSpeed: (raw["minSpeed"] as? NSNumber)?.doubleValue,
                        maxSpeed: (raw["maxSpeed"] as? NSNumber)?.doubleValue,
                        pauseBelowMin: raw["pauseBelowMin"] as? Bool
                    )
                }
            }

            private final class Box: Equatable, @unchecked Sendable {
                var enabled = false
                var style = "cat"
                var metric = "cpu.usage"
                var position = "leading"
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

                init() {}
                init(copying o: Box) {
                    enabled = o.enabled; style = o.style; metric = o.metric; position = o.position
                    minValue = o.minValue; maxValue = o.maxValue; minSpeed = o.minSpeed; maxSpeed = o.maxSpeed
                    pauseBelowMin = o.pauseBelowMin; customPath = o.customPath; defaultAnimation = o.defaultAnimation
                    activeState = o.activeState; states = o.states; template = o.template; color = o.color
                }

                static func == (l: Box, r: Box) -> Bool {
                    if l === r { return true }
                    return l.enabled == r.enabled && l.style == r.style && l.metric == r.metric
                        && l.position == r.position && l.minValue == r.minValue && l.maxValue == r.maxValue
                        && l.minSpeed == r.minSpeed && l.maxSpeed == r.maxSpeed && l.pauseBelowMin == r.pauseBelowMin
                        && l.customPath == r.customPath && l.defaultAnimation == r.defaultAnimation
                        && l.activeState == r.activeState && l.states == r.states
                        && l.template == r.template && l.color == r.color
                }
            }

            private var box = Box()
            private mutating func uniq() -> Box {
                if !isKnownUniquelyReferenced(&box) { box = Box(copying: box) }
                return box
            }

            var enabled: Bool { get { box.enabled } set { uniq().enabled = newValue } }
            var style: String { get { box.style } set { uniq().style = newValue } }
            var metric: String { get { box.metric } set { uniq().metric = newValue } }
            var position: String { get { box.position } set { uniq().position = newValue } }
            var minValue: Double? { get { box.minValue } set { uniq().minValue = newValue } }
            var maxValue: Double? { get { box.maxValue } set { uniq().maxValue = newValue } }
            var minSpeed: Double? { get { box.minSpeed } set { uniq().minSpeed = newValue } }
            var maxSpeed: Double? { get { box.maxSpeed } set { uniq().maxSpeed = newValue } }
            var pauseBelowMin: Bool? { get { box.pauseBelowMin } set { uniq().pauseBelowMin = newValue } }
            var customPath: String? { get { box.customPath } set { uniq().customPath = newValue } }
            var defaultAnimation: String? { get { box.defaultAnimation } set { uniq().defaultAnimation = newValue } }
            var activeState: String? { get { box.activeState } set { uniq().activeState = newValue } }
            var states: [StateRule]? { get { box.states } set { uniq().states = newValue } }
            var template: Bool? { get { box.template } set { uniq().template = newValue } }
            var color: String? { get { box.color } set { uniq().color = newValue } }

            init() {}

            func toDict() -> [String: Any] {
                var d: [String: Any] = [
                    "enabled": enabled,
                    "style": style,
                    "metric": metric,
                    "position": position
                ]
                if let minValue { d["minValue"] = minValue }
                if let maxValue { d["maxValue"] = maxValue }
                if let minSpeed { d["minSpeed"] = minSpeed }
                if let maxSpeed { d["maxSpeed"] = maxSpeed }
                if let pauseBelowMin { d["pauseBelowMin"] = pauseBelowMin }
                if let customPath { d["customPath"] = customPath }
                if let defaultAnimation { d["defaultAnimation"] = defaultAnimation }
                if let activeState { d["activeState"] = activeState }
                if let states { d["states"] = states.map { $0.toDict() } }
                if let template { d["template"] = template }
                if let color { d["color"] = color }
                return d
            }
        }
        struct SavedPreset: Equatable {
            var name: String
            var layout: String = "stacked"
            var font = Font()
            var separator = " | "
            var leftPadding = 1
            var rightPadding = 1
            var itemSpacing = 1
            var hideWhenIdle: Bool? = nil
            var items: [Item] = []
            var runner: Runner? = nil

            init(
                name: String, layout: String = "stacked", font: Font = Font(), separator: String = " | ",
                leftPadding: Int = 1, rightPadding: Int = 1, itemSpacing: Int = 1,
                hideWhenIdle: Bool? = nil, items: [Item] = [], runner: Runner? = nil
            ) {
                self.name = name; self.layout = layout; self.font = font; self.separator = separator
                self.leftPadding = leftPadding; self.rightPadding = rightPadding; self.itemSpacing = itemSpacing
                self.hideWhenIdle = hideWhenIdle; self.items = items; self.runner = runner
            }

            func toDict() -> [String: Any] {
                var d: [String: Any] = [
                    "name": name,
                    "layout": layout,
                    "font": font.toDict(),
                    "separator": separator,
                    "leftPadding": leftPadding,
                    "rightPadding": rightPadding,
                    "itemSpacing": itemSpacing,
                    "items": items.map { $0.toDict() }
                ]
                if let hideWhenIdle { d["hideWhenIdle"] = hideWhenIdle }
                if let runner { d["runner"] = runner.toDict() }
                return d
            }
        }

        private final class Box: Equatable, @unchecked Sendable {
            var layout = "stacked"
            var font = Font(), separator = " | ", hideWhenIdle = false
            var leftPadding = 1, rightPadding = 1, itemSpacing = 1
            var items = ["cpu.usage", "mem.pct", "temp.cpu", "net.up", "net.down"].map { Item(metric: $0) }
            var thresholds = ["cpu.usage": Threshold(warn: 60, crit: 85, colors: [nil, "#FF9F0A", "#FF453A"])]
            var runner = Runner()
            var presets: [SavedPreset]? = nil

            init() {}
            init(copying o: Box) {
                layout = o.layout; font = o.font; separator = o.separator; hideWhenIdle = o.hideWhenIdle
                leftPadding = o.leftPadding; rightPadding = o.rightPadding; itemSpacing = o.itemSpacing
                items = o.items; thresholds = o.thresholds; runner = o.runner; presets = o.presets
            }

            static func == (l: Box, r: Box) -> Bool {
                if l === r { return true }
                return l.layout == r.layout && l.font == r.font && l.separator == r.separator
                    && l.hideWhenIdle == r.hideWhenIdle && l.leftPadding == r.leftPadding
                    && l.rightPadding == r.rightPadding && l.itemSpacing == r.itemSpacing
                    && l.items == r.items && l.thresholds == r.thresholds
                    && l.runner == r.runner && l.presets == r.presets
            }
        }

        private var box = Box()
        private mutating func uniq() -> Box {
            if !isKnownUniquelyReferenced(&box) { box = Box(copying: box) }
            return box
        }

        init() {}
        init(
            layout: String = "stacked",
            font: Font = Font(),
            separator: String = " | ",
            hideWhenIdle: Bool = false,
            leftPadding: Int = 1,
            rightPadding: Int = 1,
            itemSpacing: Int = 1,
            items: [Item] = ["cpu.usage", "mem.pct", "temp.cpu", "net.up", "net.down"].map { Item(metric: $0) },
            thresholds: [String: Threshold] = ["cpu.usage": Threshold(warn: 60, crit: 85, colors: [nil, "#FF9F0A", "#FF453A"])],
            runner: Runner = Runner(),
            presets: [SavedPreset]? = nil
        ) {
            box.layout = layout; box.font = font; box.separator = separator; box.hideWhenIdle = hideWhenIdle
            box.leftPadding = leftPadding; box.rightPadding = rightPadding; box.itemSpacing = itemSpacing
            box.items = items; box.thresholds = thresholds; box.runner = runner; box.presets = presets
        }

        var layout: String { get { box.layout } set { uniq().layout = newValue } }
        var font: Font { get { box.font } set { uniq().font = newValue } }
        var separator: String { get { box.separator } set { uniq().separator = newValue } }
        var hideWhenIdle: Bool { get { box.hideWhenIdle } set { uniq().hideWhenIdle = newValue } }
        var leftPadding: Int { get { box.leftPadding } set { uniq().leftPadding = newValue } }
        var rightPadding: Int { get { box.rightPadding } set { uniq().rightPadding = newValue } }
        var itemSpacing: Int { get { box.itemSpacing } set { uniq().itemSpacing = newValue } }
        var items: [Item] { get { box.items } set { uniq().items = newValue } }
        var thresholds: [String: Threshold] { get { box.thresholds } set { uniq().thresholds = newValue } }
        var runner: Runner { get { box.runner } set { uniq().runner = newValue } }
        var presets: [SavedPreset]? { get { box.presets } set { uniq().presets = newValue } }
    }
    struct Panel {
        var width = 320.0, height = 540.0
        var cards = ["cpu", "gpu", "memory", "network", "thermal", "disk", "battery", "bluetooth", "fan"]
        var hiddenCards: [String] = []
        var hiddenMetrics: [String] = []
        var curveWindow = [60, 300, 3600]
        var persistHistory = false
        var closeOnClickOutside = true
        var autoCloseIdleSeconds = 60.0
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

    private final class Storage: @unchecked Sendable {
        var version = 1, sampling = Sampling(), menubar = Menu(), panel = Panel(), ports = Ports(), updates = Updates()
        var alerts = [
            Alert(metric: "cpu.usage", op: ">", value: .number(90), duration: 30, action: "notify"),
            Alert(metric: "mem.pressure", op: "==", value: .text("critical"), duration: nil, action: "notify")
        ]
        var hotkey = "ctrl+opt+t", theme = "system", language = "system"

        init() {}
        init(copying o: Storage) {
            version = o.version; sampling = o.sampling; menubar = o.menubar; panel = o.panel
            ports = o.ports; updates = o.updates; alerts = o.alerts
            hotkey = o.hotkey; theme = o.theme; language = o.language
        }
    }

    private var storage = Storage()
    private mutating func uniq() -> Storage {
        if !isKnownUniquelyReferenced(&storage) { storage = Storage(copying: storage) }
        return storage
    }

    init() {}

    var version: Int { get { storage.version } set { uniq().version = newValue } }
    var sampling: Sampling { get { storage.sampling } set { uniq().sampling = newValue } }
    var menubar: Menu { get { storage.menubar } set { uniq().menubar = newValue } }
    var panel: Panel { get { storage.panel } set { uniq().panel = newValue } }
    var ports: Ports { get { storage.ports } set { uniq().ports = newValue } }
    var updates: Updates { get { storage.updates } set { uniq().updates = newValue } }
    var alerts: [Alert] { get { storage.alerts } set { uniq().alerts = newValue } }
    var hotkey: String { get { storage.hotkey } set { uniq().hotkey = newValue } }
    var theme: String { get { storage.theme } set { uniq().theme = newValue } }
    var language: String { get { storage.language } set { uniq().language = newValue } }
}

extension Config {
    private static let defaultDocumentJSON: StaticString = """
    {"version":1,"hotkey":"ctrl+opt+t","theme":"system","language":"system",\
    "sampling":{"active":1.0,"onBattery":2.0,"panelOpen":1.0,"idle":5.0,"processes":3.0,"recordWhileLockedOnAC":false,"recordWhileLockedOnBattery":false,"throttleBackgroundMetrics":true},\
    "menubar":{"layout":"stacked","font":{"name":"System-Regular","size":11.0},"separator":" | ","hideWhenIdle":false,"leftPadding":1,"rightPadding":1,"itemSpacing":1,\
    "items":[{"metric":"cpu.usage"},{"metric":"mem.pct"},{"metric":"temp.cpu"},{"metric":"net.up"},{"metric":"net.down"}],\
    "thresholds":{"cpu.usage":{"warn":60.0,"crit":85.0,"colors":[null,"#FF9F0A","#FF453A"]}},\
    "runner":{"enabled":false,"style":"cat","metric":"cpu.usage","position":"leading"}},\
    "panel":{"width":320.0,"height":540.0,"cards":["cpu","gpu","memory","network","thermal","disk","battery","bluetooth","fan"],"hiddenCards":[],"hiddenMetrics":[],"curveWindow":[60,300,3600],"persistHistory":false,"closeOnClickOutside":true,"autoCloseIdleSeconds":60.0},\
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
        static func fail(_ path: String, _ desc: String) throws -> Never {
            throw ConfigFile.Problem(message: "\(path) — \(desc)")
        }

        private func fullPath(_ key: String) -> String { path.isEmpty ? key : "\(path).\(key)" }

        @inline(never)
        func optBool(_ k: String) throws -> Bool? {
            guard let v = dict[k], !(v is NSNull) else { return nil }
            guard let num = v as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else {
                try Self.fail(fullPath(k), "expected boolean")
            }
            return num.boolValue
        }
        @inline(never)
        func reqBool(_ k: String) throws -> Bool {
            guard let b = try optBool(k) else { try Self.fail(fullPath(k), "missing boolean") }
            return b
        }
        @inline(never)
        func optDouble(_ k: String) throws -> Double? {
            guard let v = dict[k], !(v is NSNull) else { return nil }
            guard let num = v as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
                try Self.fail(fullPath(k), "expected number")
            }
            return num.doubleValue
        }
        @inline(never)
        func reqDouble(_ k: String) throws -> Double {
            guard let n = try optDouble(k) else { try Self.fail(fullPath(k), "missing number") }
            return n
        }
        @inline(never)
        func optInt(_ k: String) throws -> Int? {
            guard let n = try optDouble(k) else { return nil }
            guard let i = Int(exactly: n) else { try Self.fail(fullPath(k), "expected integer") }
            return i
        }
        @inline(never)
        func reqInt(_ k: String) throws -> Int {
            guard let i = try optInt(k) else { try Self.fail(fullPath(k), "missing integer") }
            return i
        }
        @inline(never)
        func optStr(_ k: String) throws -> String? {
            guard let v = dict[k], !(v is NSNull) else { return nil }
            guard let s = v as? String else { try Self.fail(fullPath(k), "expected string") }
            return s
        }
        @inline(never)
        func reqStr(_ k: String) throws -> String {
            guard let s = try optStr(k) else { try Self.fail(fullPath(k), "missing string") }
            return s
        }
        @inline(never)
        func reqChild(_ k: String) throws -> DocReader {
            let full = fullPath(k)
            guard let sub = dict[k] as? [String: Any] else { try Self.fail(full, "expected object") }
            return DocReader(dict: sub, path: full)
        }
        @inline(never)
        func reqArr(_ k: String) throws -> [Any] {
            let full = fullPath(k)
            guard let arr = dict[k] as? [Any] else { try Self.fail(full, "expected array") }
            return arr
        }
        @inline(never)
        func strArray(_ k: String) throws -> [String] {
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
        func intArray(_ k: String) throws -> [Int] {
            let full = fullPath(k)
            let arr = try reqArr(k)
            var out: [Int] = []
            out.reserveCapacity(arr.count)
            for elem in arr {
                guard let num = elem as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID(),
                      let i = Int(exactly: num.doubleValue) else { try Self.fail(full, "expected integer array") }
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
    private static func parseItems(_ arr: [Any], _ p: String) throws -> [Menu.Item] {
        var out: [Menu.Item] = []
        out.reserveCapacity(arr.count)
        for (idx, raw) in arr.enumerated() {
            let ip = "\(p)[\(idx)]"
            guard let d = raw as? [String: Any] else { try DocReader.fail(ip, "expected object") }
            let r = DocReader(dict: d, path: ip)
            out.append(Menu.Item(
                metric: try r.reqStr("metric"),
                template: try r.optStr("template"),
                sparkline: try r.optBool("sparkline"),
                sparkWidth: try r.optDouble("sparkWidth"),
                graph: try r.optStr("graph"),
                gradient: try r.optBool("gradient"),
                pairNetwork: try r.optBool("pairNetwork"),
                layout: try r.optStr("layout"),
                label: try r.optStr("label"),
                fontName: try r.optStr("fontName"),
                fontSize: try r.optDouble("fontSize"),
                fontWeight: try r.optStr("fontWeight"),
                unit: try r.optStr("unit")
            ))
        }
        return out
    }

    @inline(never)
    private static func parseRunner(_ r: DocReader) throws -> Menu.Runner {
        var out = Menu.Runner()
        out.enabled = try r.optBool("enabled") ?? false
        out.style = try r.optStr("style") ?? "cat"
        out.metric = try r.optStr("metric") ?? "cpu.usage"
        out.position = try r.optStr("position") ?? "leading"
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
        if let rawStates = r.dict["states"], !(rawStates is NSNull) {
            guard let arr = rawStates as? [Any] else { try DocReader.fail("\(r.path).states", "expected array") }
            var list: [Menu.Runner.StateRule] = []
            list.reserveCapacity(arr.count)
            for (idx, elem) in arr.enumerated() {
                let sp = "\(r.path).states[\(idx)]"
                guard let sd = elem as? [String: Any] else { try DocReader.fail(sp, "expected object") }
                let sr = DocReader(dict: sd, path: sp)
                let rv: RuleValue?
                if let v = sd["value"], !(v is NSNull) {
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
    static func fromDocument(_ rootDict: [String: Any]) throws -> Config {
        let root = DocReader(dict: rootDict, path: "")
        var cfg = Config()
        cfg.version = try root.reqInt("version")
        cfg.hotkey = try root.reqStr("hotkey")
        cfg.theme = try root.reqStr("theme")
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

        let md = try root.reqChild("menubar")
        let fd = try md.reqChild("font")
        let rd = try md.reqChild("runner")
        let td = try md.reqChild("thresholds").dict
        var thresholds: [String: Menu.Threshold] = [:]
        thresholds.reserveCapacity(td.count)
        for (metric, rawT) in td {
            let tp = "menubar.thresholds.\(metric)"
            guard let entry = rawT as? [String: Any] else { try DocReader.fail(tp, "expected object") }
            let tr = DocReader(dict: entry, path: tp)
            var colors: [String?]?
            if let rawColors = entry["colors"], !(rawColors is NSNull) {
                guard let arr = rawColors as? [Any] else { try DocReader.fail("\(tp).colors", "expected array") }
                colors = try arr.map { elem in
                    if elem is NSNull { return nil }
                    guard let s = elem as? String else { try DocReader.fail("\(tp).colors", "expected string or null") }
                    return s
                }
            }
            var stops: [Menu.Threshold.Stop]?
            if let rawStops = entry["stops"], !(rawStops is NSNull) {
                guard let arr = rawStops as? [Any] else { try DocReader.fail("\(tp).stops", "expected array") }
                stops = try arr.enumerated().map { idx, elem in
                    let stp = "\(tp).stops[\(idx)]"
                    guard let sDict = elem as? [String: Any] else { try DocReader.fail(stp, "expected object") }
                    let sr = DocReader(dict: sDict, path: stp)
                    return Menu.Threshold.Stop(value: try sr.reqDouble("value"), color: try sr.optStr("color"))
                }
            }
            var th = Menu.Threshold(enabled: try tr.optBool("enabled"),
                                    direction: try tr.optStr("direction"),
                                    mode: try tr.optStr("mode"),
                                    baseColor: try tr.optStr("baseColor"),
                                    stops: [])
            th.stops = stops
            th.warn = try tr.optDouble("warn")
            th.crit = try tr.optDouble("crit")
            th.colors = colors
            thresholds[metric] = th
        }

        var presets: [Menu.SavedPreset]?
        if let rawPresets = md.dict["presets"], !(rawPresets is NSNull) {
            guard let arr = rawPresets as? [Any] else { try DocReader.fail("menubar.presets", "expected array") }
            var list: [Menu.SavedPreset] = []
            list.reserveCapacity(arr.count)
            for (idx, elem) in arr.enumerated() {
                let pp = "menubar.presets[\(idx)]"
                guard let pd = elem as? [String: Any] else { try DocReader.fail(pp, "expected object") }
                let pr = DocReader(dict: pd, path: pp)
                let pFont: Menu.Font
                if let pf = pd["font"], !(pf is NSNull) {
                    guard let pfd = pf as? [String: Any] else { try DocReader.fail("\(pp).font", "expected object") }
                    pFont = try parseFont(DocReader(dict: pfd, path: "\(pp).font"))
                } else {
                    pFont = Menu.Font()
                }
                let pItems: [Menu.Item]
                if let pi = pd["items"], !(pi is NSNull) {
                    guard let pia = pi as? [Any] else { try DocReader.fail("\(pp).items", "expected array") }
                    pItems = try parseItems(pia, "\(pp).items")
                } else {
                    pItems = []
                }
                let pRunner: Menu.Runner?
                if let rObj = pd["runner"], !(rObj is NSNull) {
                    guard let prd = rObj as? [String: Any] else { try DocReader.fail("\(pp).runner", "expected object") }
                    pRunner = try parseRunner(DocReader(dict: prd, path: "\(pp).runner"))
                } else {
                    pRunner = nil
                }
                list.append(Menu.SavedPreset(
                    name: try pr.reqStr("name"),
                    layout: try pr.optStr("layout") ?? "stacked",
                    font: pFont,
                    separator: try pr.optStr("separator") ?? " | ",
                    leftPadding: try pr.optInt("leftPadding") ?? 1,
                    rightPadding: try pr.optInt("rightPadding") ?? 1,
                    itemSpacing: try pr.optInt("itemSpacing") ?? 1,
                    hideWhenIdle: try pr.optBool("hideWhenIdle"),
                    items: pItems,
                    runner: pRunner
                ))
            }
            presets = list
        }

        cfg.menubar = Menu(
            layout: try md.reqStr("layout"),
            font: try parseFont(fd),
            separator: try md.reqStr("separator"),
            hideWhenIdle: try md.reqBool("hideWhenIdle"),
            leftPadding: try md.reqInt("leftPadding"),
            rightPadding: try md.reqInt("rightPadding"),
            itemSpacing: try md.reqInt("itemSpacing"),
            items: try parseItems(try md.reqArr("items"), "menubar.items"),
            thresholds: thresholds,
            runner: try parseRunner(rd),
            presets: presets
        )

        let pnd = try root.reqChild("panel")
        cfg.panel = Panel(
            width: try pnd.reqDouble("width"),
            height: try pnd.reqDouble("height"),
            cards: try pnd.strArray("cards"),
            hiddenCards: try pnd.strArray("hiddenCards"),
            hiddenMetrics: try pnd.strArray("hiddenMetrics"),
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

        let rawAlerts = try root.reqArr("alerts")
        var alerts: [Alert] = []
        alerts.reserveCapacity(rawAlerts.count)
        for (idx, elem) in rawAlerts.enumerated() {
            let ap = "alerts[\(idx)]"
            guard let ad = elem as? [String: Any] else { try DocReader.fail(ap, "expected object") }
            guard let rawVal = ad["value"], !(rawVal is NSNull) else { try DocReader.fail("\(ap).value", "missing value") }
            let ar = DocReader(dict: ad, path: ap)
            alerts.append(Alert(
                metric: try ar.reqStr("metric"),
                op: try ar.reqStr("op"),
                value: try RuleValue.parse(rawVal, path: "\(ap).value"),
                duration: try ar.optDouble("for"),
                action: try ar.reqStr("action"),
                cooldown: try ar.optDouble("cooldown"),
                notifyRecovery: try ar.optBool("notifyRecovery"),
                sound: try ar.optBool("sound")
            ))
        }
        cfg.alerts = alerts
        return cfg
    }
}

func tickerInDelimitedSet(_ word: String, _ delimited: StaticString, separator: UInt8 = 32) -> Bool {
    guard !word.isEmpty else { return false }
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
