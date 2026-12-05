import Foundation

enum RuleValue: Codable, Equatable {
    case number(Double), text(String)
    @inline(never)
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let number = try? value.decode(Double.self) { self = .number(number) }
        else { self = .text(try value.decode(String.self)) }
    }
    @inline(never)
    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .number(let n): try value.encode(n)
        case .text(let s): try value.encode(s)
        }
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

struct Config: Codable {
    struct Sampling: Codable {
        static let minimumInterval = 0.25
        static let maximumInterval = 60.0
        static let intervals = minimumInterval...maximumInterval
        static let defaultProcessInterval = 3.0

        var active = 1.0, onBattery = 2.0, panelOpen = 1.0, idle = 5.0
        var processes = Sampling.defaultProcessInterval
        var recordWhileLockedOnAC = false
        var recordWhileLockedOnBattery = false
    }
    struct Menu: Codable, Equatable {
        struct Font: Codable, Equatable {
            var name = "System-Regular", size = 11.0, weight: String? = nil

            var resolvedWeight: MenuBarFontWeight {
                if let weight, let parsed = MenuBarFontWeight(rawValue: weight.lowercased()) {
                    return parsed
                }
                return name == "System-Bold" ? .bold : .regular
            }
        }
        struct Item: Codable, Equatable {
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
        }
        struct Threshold: Codable, Equatable {
            struct Stop: Codable, Equatable {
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
                let raw: [Stop]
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
                return raw.sorted { dir == .above ? $0.value < $1.value : $0.value > $1.value }
            }
        }
        struct Runner: Codable, Equatable {
            struct StateRule: Codable, Equatable {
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

                enum CodingKeys: String, CodingKey {
                    case name, enabled, trigger, metric, op, value, duration = "for"
                    case style, customPath, animation, template, color
                    case speedMetric, minValue, maxValue, minSpeed, maxSpeed, pauseBelowMin
                }

                var isEnabled: Bool { enabled ?? true }

                var resolvedTrigger: String {
                    if let raw = trigger?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty {
                        return raw
                    }
                    return (metric?.isEmpty == false) ? "metric" : "manual"
                }
            }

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

            @inline(never)
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
                style = try c.decodeIfPresent(String.self, forKey: .style) ?? "cat"
                metric = try c.decodeIfPresent(String.self, forKey: .metric) ?? "cpu.usage"
                position = try c.decodeIfPresent(String.self, forKey: .position) ?? "leading"
                minValue = try c.decodeIfPresent(Double.self, forKey: .minValue)
                maxValue = try c.decodeIfPresent(Double.self, forKey: .maxValue)
                minSpeed = try c.decodeIfPresent(Double.self, forKey: .minSpeed)
                maxSpeed = try c.decodeIfPresent(Double.self, forKey: .maxSpeed)
                pauseBelowMin = try c.decodeIfPresent(Bool.self, forKey: .pauseBelowMin)
                customPath = try c.decodeIfPresent(String.self, forKey: .customPath)
                defaultAnimation = try c.decodeIfPresent(String.self, forKey: .defaultAnimation)
                activeState = try c.decodeIfPresent(String.self, forKey: .activeState)
                states = try c.decodeIfPresent([StateRule].self, forKey: .states)
                template = try c.decodeIfPresent(Bool.self, forKey: .template)
                color = try c.decodeIfPresent(String.self, forKey: .color)
            }
        }
        struct SavedPreset: Codable, Equatable {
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

            @inline(never)
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                name = try c.decode(String.self, forKey: .name)
                layout = try c.decodeIfPresent(String.self, forKey: .layout) ?? "stacked"
                font = try c.decodeIfPresent(Font.self, forKey: .font) ?? Font()
                separator = try c.decodeIfPresent(String.self, forKey: .separator) ?? " | "
                leftPadding = try c.decodeIfPresent(Int.self, forKey: .leftPadding) ?? 1
                rightPadding = try c.decodeIfPresent(Int.self, forKey: .rightPadding) ?? 1
                itemSpacing = try c.decodeIfPresent(Int.self, forKey: .itemSpacing) ?? 1
                hideWhenIdle = try c.decodeIfPresent(Bool.self, forKey: .hideWhenIdle)
                items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
                runner = try c.decodeIfPresent(Runner.self, forKey: .runner)
            }
        }
        var layout = "stacked"
        var font = Font(), separator = " | ", hideWhenIdle = false
        var leftPadding = 1, rightPadding = 1, itemSpacing = 1
        var items = ["cpu.usage", "mem.pct", "temp.cpu", "net.up", "net.down"].map { Item(metric: $0) }
        var thresholds = ["cpu.usage": Threshold(warn: 60, crit: 85, colors: [nil, "#FF9F0A", "#FF453A"])]
        var runner = Runner()
        var presets: [SavedPreset]? = nil
    }
    struct Panel: Codable {
        var width = 320.0, height = 540.0
        var cards = ["cpu", "gpu", "memory", "network", "thermal", "disk", "battery", "bluetooth", "fan"]
        var hiddenCards: [String] = []
        var hiddenMetrics: [String] = []
        var curveWindow = [60, 300, 3600]
        var persistHistory = false
        var closeOnClickOutside = true
        var autoCloseIdleSeconds = 60.0
    }
    struct Ports: Codable {
        static let minimumRefreshInterval = 0.25

        var defaultSubPage = "ports"
        var processSort = "cpu"
        var groupProcesses = false
        var processLimit = 40
        var refresh = 2.0, showEstablished = false, showListening = true, devOnly = false, transport = "all"
        var excludePorts = [22], confirmBeforeKill = true, gracefulFirst = true
    }
    struct Alert: Codable {
        var metric: String, op: String, value: RuleValue, duration: Double?, action: String
        var cooldown: Double? = nil
        var notifyRecovery: Bool? = nil
        var sound: Bool? = nil
        enum CodingKeys: String, CodingKey {
            case metric, op, value, duration = "for", action, cooldown, notifyRecovery, sound
        }
    }
    struct Updates: Codable {
        var autoCheck = false
        var autoInstall = false
        var channel = "stable"
        var mirror = "direct"
    }
    var version = 1, sampling = Sampling(), menubar = Menu(), panel = Panel(), ports = Ports(), updates = Updates()
    var alerts = [Alert(metric: "cpu.usage", op: ">", value: .number(90), duration: 30, action: "notify"), Alert(metric: "mem.pressure", op: "==", value: .text("critical"), duration: nil, action: "notify")]
    var hotkey = "ctrl+opt+t", theme = "system", language = "system"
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
    let hay = Array(text.utf8)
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
