import Foundation

enum RuleValue: Codable, Equatable {
    case number(Double), text(String)
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let number = try? value.decode(Double.self) { self = .number(number) }
        else { self = .text(try value.decode(String.self)) }
    }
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
        struct Threshold: Codable, Equatable { var warn: Double, crit: Double, colors: [String?] }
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
    struct Updates: Codable, Equatable {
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

final class ConfigFile {
    static let url: URL = {
        if let path = ProcessInfo.processInfo.environment["TICKER_CONFIG"] { return URL(fileURLWithPath: path) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Ticker/config.json")
    }()
    private static let urlPathCString: [CChar] = Array(url.path.utf8CString)
    private struct Stamp: Equatable {
        let inode: ino_t, size: off_t, seconds: Int, nanos: Int
    }
    private var modified: Stamp?
    private(set) var config = Config()
    private(set) var issue: String?

    static func defaults() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Config())
    }

    private static let cachedDefaultDocument: [String: Any] = {
        (try? JSONSerialization.jsonObject(with: defaults()) as? [String: Any]) ?? [:]
    }()

    static func jsonObject<T: Encodable>(from value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    static func rawDocument(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        return object
    }

    @inline(never)
    static func updateDocument(_ mutate: (inout [String: Any]) throws -> Void) throws {
        let baseline = try contents()
        var document = try rawDocument(try baseline ?? defaults())
        try mutate(&document)
        let data = try JSONSerialization.data(
            withJSONObject: document,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try save(data, replacing: baseline)
    }

    static func document(_ data: Data, migratingLegacyValues: Bool = true) throws -> [String: Any] {
        func merged(_ base: [String: Any], _ overrides: [String: Any], path: String = "") -> [String: Any] {
            var result = base
            for (key, value) in overrides {
                let field = path + key
                if field != "menubar.thresholds", let x = base[key] as? [String: Any], let y = value as? [String: Any] {
                    result[key] = merged(x, y, path: field + ".")
                } else { result[key] = value }
            }
            return result
        }
        let overrides = try rawDocument(data)
        var result = merged(cachedDefaultDocument, overrides)
        if var sampling = result["sampling"] as? [String: Any] {
            let savedInterval = (overrides["sampling"] as? [String: Any])?["processes"]
            // Older files used the port interval for both Activity pages; adopt 3s unless longer.
            if savedInterval == nil,
               let refresh = (overrides["ports"] as? [String: Any])?["refresh"] as? NSNumber {
                sampling["processes"] = max(Config.Sampling.defaultProcessInterval,
                                            min(Config.Sampling.maximumInterval, refresh.doubleValue))
            }
            result["sampling"] = sampling
        }
        if migratingLegacyValues, var menu = result["menubar"] as? [String: Any],
           var runner = menu["runner"] as? [String: Any], runner["color"] as? String == "" {
            runner.removeValue(forKey: "color")
            menu["runner"] = runner
            result["menubar"] = menu
        }
        return result
    }

    struct Problem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func isValidHexColor(_ s: String) -> Bool {
        let utf8 = s.utf8
        guard utf8.count == 7, utf8.first == UInt8(ascii: "#") else { return false }
        for b in utf8.dropFirst() {
            let ok = (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102)
            if !ok { return false }
        }
        return true
    }

    private static func inWordSet(_ word: String, _ spaceSeparated: StaticString) -> Bool {
        !word.utf8.contains(32) && tickerInDelimitedSet(word, spaceSeparated)
    }

    static func decode(_ data: Data, migratingLegacyValues: Bool = true) throws -> Config {
        var object = try document(data, migratingLegacyValues: migratingLegacyValues)
        logUnknownFields(object)
        func supported(_ metric: String) -> Bool {
            if metric.isEmpty || isKnownMetric(metric) { return true }
            NSLog("Ticker: ignoring unknown metric %@", metric)
            return false
        }
        func supportedEntry(_ value: Any) -> Bool {
            guard let metric = (value as? [String: Any])?["metric"] as? String else { return true }
            return supported(metric)
        }
        func sanitizeRunner(_ r: inout [String: Any]) {
            if let metric = r["metric"] as? String, !supported(metric) {
                r["metric"] = Config.Menu.Runner().metric
                r.removeValue(forKey: "minValue")
                r.removeValue(forKey: "maxValue")
            }
            if let states = r["states"] as? [Any] {
                r["states"] = states.compactMap { sEntry -> Any? in
                    guard var dict = sEntry as? [String: Any] else { return sEntry }
                    if let sm = dict["speedMetric"] as? String, !supported(sm) {
                        dict.removeValue(forKey: "speedMetric")
                        dict.removeValue(forKey: "minValue")
                        dict.removeValue(forKey: "maxValue")
                    }
                    let trigger = (dict["trigger"] as? String)?.lowercased()
                    if trigger == "idle" || trigger == "alert" || trigger == "manual" { return dict }
                    return supportedEntry(dict) ? dict : nil
                }
            }
        }
        if var menu = object["menubar"] as? [String: Any] {
            if let items = menu["items"] as? [Any] { menu["items"] = items.filter(supportedEntry) }
            if let rules = menu["thresholds"] as? [String: Any] { menu["thresholds"] = rules.filter { supported($0.key) } }
            if var runner = menu["runner"] as? [String: Any] {
                sanitizeRunner(&runner)
                menu["runner"] = runner
            }
            if let presets = menu["presets"] as? [Any] {
                menu["presets"] = presets.map { entry -> Any in
                    guard var p = entry as? [String: Any] else { return entry }
                    if let items = p["items"] as? [Any] { p["items"] = items.filter(supportedEntry) }
                    if var r = p["runner"] as? [String: Any] {
                        sanitizeRunner(&r)
                        p["runner"] = r
                    }
                    return p
                }
            }
            object["menubar"] = menu
        }
        if let alerts = object["alerts"] as? [Any] { object["alerts"] = alerts.filter(supportedEntry) }
        let json = try JSONSerialization.data(withJSONObject: object)
        let c: Config
        do { c = try JSONDecoder().decode(Config.self, from: json) }
        catch let error as DecodingError {
            let context: DecodingError.Context
            switch error {
            case .typeMismatch(_, let value), .valueNotFound(_, let value), .keyNotFound(_, let value), .dataCorrupted(let value): context = value
            @unknown default: throw error
            }
            throw Problem(message: context.codingPath.map { $0.stringValue }.joined(separator: ".") + " — " + context.debugDescription)
        }
        @inline(never)
        func check(_ condition: Bool, _ key: String) throws {
            if !condition { throw Problem(message: L10n.string(key)) }
        }
        let s = c.sampling
        let iv = Config.Sampling.intervals
        try check(c.version == 1, "配置版本必须为 1。")
        try check(inWordSet(c.theme, "system light dark"), "主题必须为 system、light 或 dark。")
        try check(inWordSet(c.language, "system zh-Hans zh-Hant en"), "语言必须为 system、zh-Hans、zh-Hant 或 en。")
        try check(iv.contains(s.active) && iv.contains(s.onBattery) && iv.contains(s.panelOpen) && iv.contains(s.idle), "采样间隔须在 0.25 至 60 秒之间。")
        try check(iv.contains(s.processes), "进程列表刷新间隔须在 0.25 至 60 秒之间。")
        try check(inWordSet(c.ports.defaultSubPage, "ports processes"), "活动默认子页须为 ports 或 processes。")
        try check(inWordSet(c.ports.processSort, "cpu memory name"), "进程默认排序须为 cpu、memory 或 name。")
        try check(c.ports.processLimit == 0 || (10...200).contains(c.ports.processLimit), "进程显示数量须为 0（不限制）或 10 至 200 之间。")
        try check(c.ports.refresh >= Config.Ports.minimumRefreshInterval, "端口列表刷新间隔须至少为 0.25 秒。")
        try check(inWordSet(c.ports.transport, "all tcp udp"), "端口协议筛选须为 all、tcp 或 udp。")
        try check(c.hotkey.isEmpty || HotKeys.parse(c.hotkey) != nil, "快捷键需要支持的修饰键和按键，例如 ctrl+opt+t；留空可停用。")
        try check(c.panel.width >= 240, "面板宽度须至少为 240 点。")
        try check((320...1000).contains(c.panel.height), "面板高度须在 320 至 1000 点之间。")
        try check((0...3600).contains(c.panel.autoCloseIdleSeconds), "闲置自动关闭时间须在 0 至 3600 秒之间（0 为关闭）。")
        if c.panel.curveWindow.isEmpty || !c.panel.curveWindow.allSatisfy({ (1...HistoryWindows.maximum).contains($0) }) {
            throw Problem(message: L("曲线窗口需要至少一个 1 至 %d 之间的整数秒数（最长 %d 天）。", HistoryWindows.maximum, HistoryWindows.maximum / 86400))
        }
        try check(c.ports.excludePorts.allSatisfy { (0...65535).contains($0) }, "排除端口须在 0 到 65535 之间。")
        try check(inWordSet(c.updates.channel.lowercased(), "stable nightly"), "更新通道须为 stable 或 nightly。")
        try check(inWordSet(c.updates.mirror.lowercased(), "auto etc ghproxy ghfast direct"), "下载线路设置无效。")
        func checkMenuBasics(_ layout: String, _ font: Config.Menu.Font, _ lp: Int, _ rp: Int, _ sp: Int) throws {
            try check(inWordSet(layout, "stacked single"), "请选择双行或单行布局。")
            try check(!font.name.isEmpty && (6...16).contains(font.size), "菜单栏需要字体名称和 6 至 16 点的字号。")
            try check(font.weight.map { MenuBarFontWeight(rawValue: $0.lowercased()) != nil } ?? true, "字重须为 light、regular、medium、semibold、bold 或 heavy。")
            try check((0...24).contains(lp) && (0...24).contains(rp) && (0...24).contains(sp), "菜单栏间距须为 0 至 24 之间的整数点。")
        }
        func checkRunnerSpeedAndColor(_ minSpd: Double?, _ maxSpd: Double?, _ col: String?) throws {
            try check((minSpd.map { (0.2...20).contains($0) } ?? true) && (maxSpd.map { (0.2...20).contains($0) } ?? true), "动态图标速度须在 0.2 至 20 fps 之间。")
            if let col {
                try check(col.lowercased() == "system" || isValidHexColor(col), "动态图标颜色须为 system 或 #RRGGBB 十六进制色值。")
            }
        }
        let m = c.menubar
        try checkMenuBasics(m.layout, m.font, m.leftPadding, m.rightPadding, m.itemSpacing)
        try check(RunnerStyle(rawValue: m.runner.style) != nil, "动态图标样式须为 cat、dog、bird、turbine 或 custom。")
        try check(RunnerPosition(rawValue: m.runner.position) != nil, "动态图标位置须为 leading 或 trailing。")
        try check(isKnownMetric(m.runner.metric), "动态图标驱动指标无效。")
        let runnerScale = MenuBarRunner.metricScale(for: m.runner.metric)
        let rMin = m.runner.minValue ?? runnerScale.defaultMin
        let rMax = m.runner.maxValue ?? runnerScale.defaultMax
        try check(rMin.isFinite && rMax.isFinite && rMin != rMax, "动态图标的起步与满速阈值须为不相等的有效数字。")
        try checkRunnerSpeedAndColor(m.runner.minSpeed, m.runner.maxSpeed, m.runner.color)
        for state in m.runner.states ?? [] {
            let trimmedName = state.name.trimmingCharacters(in: .whitespacesAndNewlines)
            try check(!trimmedName.isEmpty, "动态图标状态需要非空名称。")
            let trigger = state.resolvedTrigger
            try check(inWordSet(trigger, "metric idle alert manual"), "动态图标状态触发方式须为 metric、idle、alert 或 manual。")
            if trigger == "metric" {
                let metric = state.metric ?? ""
                let op = state.op ?? ""
                try check(!metric.isEmpty && isKnownMetric(metric) && inWordSet(op, "> < >= <= == !=") && state.value != nil && (state.duration ?? 0) >= 0,
                          "动态图标状态指标条件需要有效指标、比较符、目标值和非负持续时间。")
                if case .text(let value) = state.value {
                    let low = value.lowercased()
                    let ok = (metric == "mem.pressure" && inWordSet(low, "normal warning critical"))
                        || (metric == "battery.state" && inWordSet(low, "battery charging ac"))
                    if !ok {
                        throw Problem(message: L("状态 %@ 的条件值无效。", trimmedName))
                    }
                }
            }
            if let st = state.style {
                try check(RunnerStyle(rawValue: st) != nil, "动态图标样式须为 cat、dog、bird、turbine 或 custom。")
            }
            if let sm = state.speedMetric, !sm.isEmpty {
                try check(isKnownMetric(sm), "动态图标驱动指标无效。")
            }
            if state.minValue != nil || state.maxValue != nil {
                let effectiveMetric = (state.speedMetric?.isEmpty == false) ? state.speedMetric! : m.runner.metric
                let scale = MenuBarRunner.metricScale(for: effectiveMetric)
                let lo = state.minValue ?? (effectiveMetric == m.runner.metric ? (m.runner.minValue ?? scale.defaultMin) : scale.defaultMin)
                let hi = state.maxValue ?? (effectiveMetric == m.runner.metric ? (m.runner.maxValue ?? scale.defaultMax) : scale.defaultMax)
                try check(lo.isFinite && hi.isFinite && lo != hi, "动态图标的起步与满速阈值须为不相等的有效数字。")
            }
            try checkRunnerSpeedAndColor(state.minSpeed, state.maxSpeed, state.color)
        }
        for item in m.items {
            try check(!item.metric.isEmpty && (item.sparkWidth.map { (2...256).contains($0) } ?? true), "菜单栏项目需要指标名称，迷你曲线宽度须为 2 至 256 点。")
            try check(item.fontSize.map { (6...16).contains($0) } ?? true, "项目字号须为 6 至 16 点。")
            try check(item.fontWeight.map { MenuBarFontWeight(rawValue: $0.lowercased()) != nil } ?? true, "字重须为 light、regular、medium、semibold、bold 或 heavy。")
            try check(item.graph.map { MenuBarGraph(rawValue: $0.lowercased()) != nil } ?? true, "微图表类型须为 none、sparkline、bar 或 ring。")
            try check(item.layout.map { inWordSet($0.lowercased(), "single stacked") } ?? true, "项目布局须为 single 或 stacked。")
            if let u = item.unit, !MetricFormat.unitChoices(for: item.metric).contains(u) {
                throw Problem(message: L("%@ 的显示单位无效。", MetricFormat.label(item.metric).name))
            }
        }
        for preset in m.presets ?? [] {
            try check(!preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "自定义预设需要非空名称。")
            try checkMenuBasics(preset.layout, preset.font, preset.leftPadding, preset.rightPadding, preset.itemSpacing)
        }
        for (metric, threshold) in m.thresholds {
            if !(threshold.warn <= threshold.crit && threshold.colors.count == 3 && threshold.colors.allSatisfy({ $0.map(isValidHexColor) ?? true })) {
                throw Problem(message: L("阈值 %@ 需要 warn ≤ crit 及三个颜色（null 或 #RRGGBB）。", metric))
            }
        }
        for rule in c.alerts {
            if case .text(let value) = rule.value, !(rule.metric == "mem.pressure" && inWordSet(value.lowercased(), "normal warning critical")) {
                throw Problem(message: L("告警 %@ 需要数值。mem.pressure 也可使用 normal、warning 或 critical。", rule.metric))
            }
            try check(!rule.metric.isEmpty && inWordSet(rule.op, "> < >= <= == !=") && rule.action == "notify" && (rule.duration ?? 0) >= 0 && (rule.cooldown.map { (0...86400).contains($0) } ?? true), "告警需要指标、比较符、非负持续时间及 notify 动作。")
        }
        return c
    }

    static func isKnownMetric(_ metric: String) -> Bool {
        MetricFormat.labels[metric] != nil || (metric.hasPrefix("cpu.core.") && (Int(metric.dropFirst(9)) ?? -1) >= 0)
    }

    static let metrics = MetricFormat.labels.keys

    private static func logUnknownFields(_ object: [String: Any]) {
        @inline(never)
        func check(_ value: Any?, _ path: String, _ keys: StaticString) {
            guard let fields = value as? [String: Any] else { return }
            for key in fields.keys where !inWordSet(key, keys) { NSLog("Ticker: ignoring unknown field %@%@", path, key) }
        }
        check(object, "", "version sampling menubar panel ports updates alerts hotkey theme language")
        check(object["updates"], "updates.", "autoCheck autoInstall channel mirror")
        check(object["sampling"], "sampling.", "active onBattery panelOpen idle processes recordWhileLockedOnAC recordWhileLockedOnBattery")
        check(object["panel"], "panel.", "width height cards hiddenCards hiddenMetrics curveWindow persistHistory closeOnClickOutside autoCloseIdleSeconds")
        check(object["ports"], "ports.", "defaultSubPage processSort groupProcesses processLimit refresh showEstablished showListening devOnly transport excludePorts confirmBeforeKill gracefulFirst")
        let menu = object["menubar"] as? [String: Any]
        check(menu, "menubar.", "layout font separator leftPadding rightPadding itemSpacing items thresholds hideWhenIdle runner presets")
        check(menu?["font"], "menubar.font.", "name size weight")
        check(menu?["runner"], "menubar.runner.", "enabled style metric position minValue maxValue minSpeed maxSpeed pauseBelowMin customPath defaultAnimation activeState states template color")
        if let runner = menu?["runner"] as? [String: Any], let states = runner["states"] as? [Any] {
            for state in states {
                check(state, "menubar.runner.states.", "name enabled trigger metric op value for style customPath animation template color speedMetric minValue maxValue minSpeed maxSpeed pauseBelowMin")
            }
        }
        for preset in menu?["presets"] as? [Any] ?? [] {
            check(preset, "menubar.presets.", "name layout font separator leftPadding rightPadding itemSpacing hideWhenIdle items runner")
        }
        for item in menu?["items"] as? [Any] ?? [] { check(item, "menubar.items.", "metric template sparkline sparkWidth graph gradient pairNetwork layout label fontName fontSize fontWeight unit") }
        for (key, value) in menu?["thresholds"] as? [String: Any] ?? [:] { check(value, "menubar.thresholds." + key + ".", "warn crit colors") }
        for rule in object["alerts"] as? [Any] ?? [] { check(rule, "alerts.", "metric op value for action cooldown notifyRecovery sound") }
    }

    static func contents() throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    @discardableResult
    static func ensureExists() throws -> URL {
        if !FileManager.default.fileExists(atPath: url.path) {
            do {
                try save(try defaults(), replacing: nil)
            } catch {
                // If created concurrently, keep the existing file intact.
                if !FileManager.default.fileExists(atPath: url.path) { throw error }
            }
        }
        return url
    }

    private static let backupLock = NSLock()
    private static func backup(_ data: Data) throws {
        backupLock.lock()
        defer { backupLock.unlock() }
        let backup = url.appendingPathExtension("bak")
        try data.write(to: backup, options: .atomic)
    }

    static func save(_ data: Data, replacing baseline: Data?, migratingLegacyValues: Bool = true) throws {
        _ = try decode(data, migratingLegacyValues: migratingLegacyValues)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinationError: NSError?, writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do {
                guard try contents() == baseline else { throw Problem(message: L("磁盘配置已在外部修改，当前编辑已保留，请重新载入。")) }
                try install(data, at: target, replacing: baseline)
            } catch { writeError = error }
        }
        if let error = writeError ?? coordinationError { throw error }
    }

    @inline(never)
    @discardableResult
    static func mutateRunnerEnabled(_ target: Bool?, in document: inout [String: Any]) -> Bool {
        var menu = document["menubar"] as? [String: Any] ?? [:]
        var runner = menu["runner"] as? [String: Any] ?? [:]
        let next = target ?? !(runner["enabled"] as? Bool ?? false)
        runner["enabled"] = next
        menu["runner"] = runner
        document["menubar"] = menu
        return next
    }

    @inline(never)
    @discardableResult
    static func mutateRunnerActiveState(_ rawState: String?, in document: inout [String: Any]) -> String {
        var menu = document["menubar"] as? [String: Any] ?? [:]
        var runner = menu["runner"] as? [String: Any] ?? [:]
        let trimmed = rawState?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed.lowercased() == "auto" {
            runner.removeValue(forKey: "activeState")
            menu["runner"] = runner
            document["menubar"] = menu
            return "auto"
        }
        runner["activeState"] = trimmed
        menu["runner"] = runner
        document["menubar"] = menu
        return trimmed
    }

    @inline(never)
    static func applyBuiltinMenuPreset(_ preset: MenuBarPreset, in document: inout [String: Any]) throws {
        var menu = document["menubar"] as? [String: Any] ?? [:]
        let layout = preset.makeMenu()
        var font = menu["font"] as? [String: Any] ?? [:]
        font["name"] = layout.font.name
        font["size"] = layout.font.size
        font["weight"] = layout.font.weight
        menu["font"] = font
        menu["layout"] = layout.layout
        menu["separator"] = layout.separator
        menu["leftPadding"] = layout.leftPadding
        menu["rightPadding"] = layout.rightPadding
        menu["itemSpacing"] = layout.itemSpacing
        menu["items"] = try jsonObject(from: layout.items)
        document["menubar"] = menu
    }

    @inline(never)
    static func applySavedMenuPreset(_ saved: Config.Menu.SavedPreset, in document: inout [String: Any]) throws {
        var menu = document["menubar"] as? [String: Any] ?? [:]
        menu["layout"] = saved.layout
        menu["font"] = try jsonObject(from: saved.font)
        menu["separator"] = saved.separator
        menu["leftPadding"] = saved.leftPadding
        menu["rightPadding"] = saved.rightPadding
        menu["itemSpacing"] = saved.itemSpacing
        if let hideWhenIdle = saved.hideWhenIdle { menu["hideWhenIdle"] = hideWhenIdle }
        menu["items"] = try jsonObject(from: saved.items)
        if let runner = saved.runner { menu["runner"] = try jsonObject(from: runner) }
        document["menubar"] = menu
    }

    struct Displaced: LocalizedError {
        let location: URL
        var errorDescription: String? { L("设置已写入，先前的磁盘版本保留在 %@", location.path) }
    }

    // Keep the displaced inode, including writes from editors that bypass NSFileCoordinator.
    private static func install(_ data: Data, at target: URL, replacing baseline: Data?) throws {
        let displaced = target.appendingPathExtension("conflict-" + UUID().uuidString)
        try data.write(to: displaced, options: .withoutOverwriting)
        let flags = baseline == nil ? RENAME_EXCL : RENAME_SWAP
        guard renameatx_np(AT_FDCWD, displaced.path, AT_FDCWD, target.path, UInt32(flags)) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: displaced)
            if code == EEXIST || code == ENOENT { throw Problem(message: L("磁盘配置已在外部修改，当前编辑已保留，请重新载入。")) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        guard let baseline else { return }
        // A second swap to roll back could itself displace a newer edit.
        guard (try? Data(contentsOf: displaced)) == baseline else { throw Displaced(location: displaced) }
        backupLock.lock()
        defer { backupLock.unlock() }
        if rename(displaced.path, target.appendingPathExtension("bak").path) != 0 {
            throw Displaced(location: displaced)
        }
    }

    func reload() -> Bool {
        var info = stat()
        let stamp = stat(Self.urlPathCString, &info) == 0 ? Stamp(inode: info.st_ino, size: info.st_size,
                                                                  seconds: info.st_mtimespec.tv_sec, nanos: info.st_mtimespec.tv_nsec) : nil
        guard modified != stamp else { return false }
        modified = stamp
        issue = nil
        config = Config()
        guard stamp != nil else { return true }
        do {
            let data = try Data(contentsOf: Self.url)
            do { config = try Self.decode(data) }
            catch { try Self.backup(data); throw error }
        } catch {
            issue = L("配置读取失败，已恢复默认显示。 %@", error.localizedDescription)
            NSLog("Ticker: %@", issue!)
        }
        return true
    }
}
