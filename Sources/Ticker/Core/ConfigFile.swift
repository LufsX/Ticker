import Foundation

struct FileStatStamp: Hashable {
    let mtimeSec: Int
    let mtimeNsec: Int
    let size: off_t

    init(mtimeSec: Int = 0, mtimeNsec: Int = 0, size: off_t = 0) {
        self.mtimeSec = mtimeSec
        self.mtimeNsec = mtimeNsec
        self.size = size
    }

    init(_ st: stat) {
        self.mtimeSec = st.st_mtimespec.tv_sec
        self.mtimeNsec = st.st_mtimespec.tv_nsec
        self.size = st.st_size
    }

    static let missing = FileStatStamp(mtimeSec: -1, mtimeNsec: -1, size: -1)
}

final class ConfigFile {
    static let url: URL = {
        if let path = ProcessInfo.processInfo.environment["TICKER_CONFIG"] { return URL(fileURLWithPath: path) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Ticker/config.json")
    }()
    private static let urlPathCString: [CChar] = Array(url.path.utf8CString)
    private struct Stamp: Equatable {
        let inode: ino_t, file: FileStatStamp
    }
    private var modified: Stamp?
    private(set) var config = Config()
    private(set) var issue: String?

    enum QuickAction {
        case runnerEnabled(Bool?)
        case runnerActiveState(String?)
        case theme(String)
        case builtinPreset(MenuBarPreset)
        case savedPreset(Config.Menu.SavedPreset)
        case panelTiles([Config.Panel.Tile])
    }

    static func defaults() throws -> Data {
        try encodeDocument(Config.defaultDocument())
    }

    @inline(never)
    static func encodeJSON(_ object: Any) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    @inline(never)
    static func encodeDocument(_ document: [String: Any]) throws -> Data {
        var result = document
        normalizeGroups(in: &result)
        return try encodeJSON(result)
    }

    // Raw quick actions and drafts preserve unknown fields, including those in saved presets.
    private static func normalizeGroups(in document: inout [String: Any]) {
        func normalize(_ menu: inout [String: Any], preset: Bool = false) {
            var runner = menu.object("runner")
            let enabled = runner?["enabled"] as? Bool == true
            let options = menu.object("groupOptions")
            let standalone = runner?["standalone"] as? Bool ?? (options?[MenuBarGrouping.legacyRunnerGroup] is [String: Any])
            // A quick action may be editing a sparse document before defaults are merged.
            if menu["items"] == nil && (enabled || standalone) {
                menu["items"] = preset ? [] : Config.Menu().items.map { $0.toDict() }
            }
            if var rows = menu["items"] as? [[String: Any]] {
                // Older versions offered clock units for M in both items and saved presets.
                for i in rows.indices {
                    if let unit = rows[i].string("unit"), unit == "MHz" || unit == "GHz",
                       let key = rows[i].string("metric"), MetricFormat.formatKind(for: key) == .loadM {
                        rows[i].removeValue(forKey: "unit")
                    }
                }
                menu["items"] = MenuBarGrouping.normalizedRows(rows, enabled: enabled, standalone: standalone,
                                                             trailing: runner?["position"] as? String == "trailing")
                if runner?["standalone"] is Bool {
                    runner?["standalone"] = nil
                    menu["runner"] = runner
                }
            }
            if let options {
                menu["groupOptions"] = normalizedGroupOptions(options, items: menu["items"] as? [[String: Any]])
            }
        }
        guard var menu = document.object("menubar") else { return }
        normalize(&menu)
        if var presets = menu["presets"] as? [[String: Any]] {
            for index in presets.indices { normalize(&presets[index], preset: true) }
            menu["presets"] = presets
        }
        document["menubar"] = menu
    }

    static func normalizedGroupOptions(_ options: [String: Any], items: [[String: Any]]?) -> [String: Any]? {
        var result = [String: Any]()
        for (id, value) in options where !(value is NSNull) {
            guard items?.contains(where: { ($0.string("group") ?? MenuBarGrouping.main) == id })
                    ?? (id == MenuBarGrouping.main) else { continue }
            guard var fields = value as? [String: Any] else {
                result[id] = value
                continue
            }
            fields = fields.filter { !($0.value is NSNull) }
            if let name = fields.string("name") { fields["name"] = Config.Menu.GroupOption.cleanName(name) }
            if !fields.isEmpty { result[id] = fields }
        }
        return result.isEmpty ? nil : result
    }

    @inline(never)
    static func jsonFields(_ fields: (StaticString, Any?)...) -> [String: Any] {
        var result = [String: Any](minimumCapacity: fields.count)
        for (key, value) in fields {
            if let value { result[key.withUTF8Buffer { String(decoding: $0, as: UTF8.self) }] = value }
        }
        return result
    }

    static func rawDocument(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        return object
    }

    @inline(never)
    @discardableResult
    static func performQuickAction(
        _ action: QuickAction,
        onPanelSaved: ((String, Any?, Data?, Data) -> Void)? = nil
    ) throws -> String {
        let baseline = try contents()
        var document = try baseline.map { try rawDocument($0) } ?? Config.defaultDocument()
        var panelField: String?
        var outcome = ""
        switch action {
        case .runnerEnabled(let target):
            outcome = mutateRunnerEnabled(target, in: &document) ? "on" : "off"
        case .runnerActiveState(let rawState):
            outcome = mutateRunnerActiveState(rawState, in: &document)
        case .theme(let theme):
            document["theme"] = theme
            outcome = theme
        case .builtinPreset(let preset):
            applyBuiltinMenuPreset(preset, in: &document)
            outcome = preset.rawValue
        case .savedPreset(let saved):
            applySavedMenuPreset(saved, in: &document)
            outcome = saved.name
        case .panelTiles(let tiles):
            panelField = "tiles"
            var panel = document.object("panel") ?? [:]
            panel["tiles"] = Config.Panel.Tile.encodeList(tiles)
            document["panel"] = panel
            outcome = "tiles"
        }
        let data = try encodeDocument(document)
        func notifySaved() {
            guard let panelField, let panel = document.object("panel") else { return }
            onPanelSaved?(panelField, panel[panelField], baseline, data)
        }
        do {
            try save(data, replacing: baseline)
        } catch let displaced as Displaced {
            // The swap succeeded. Only the backup moved to a conflict path.
            notifySaved()
            throw displaced
        }
        notifySaved()
        return outcome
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
        var result = merged(Config.defaultDocument(), overrides)
        normalizeGroups(in: &result)
        if var sampling = result.object("sampling") {
            let savedInterval = overrides.object("sampling")?["processes"]
            // Older files used the port interval for both Activity pages; adopt 3s unless longer.
            if savedInterval == nil,
               let refresh = overrides.object("ports")?["refresh"] as? NSNumber {
                sampling["processes"] = max(Config.Sampling.defaultProcessInterval,
                                            min(Config.Sampling.maximumInterval, refresh.doubleValue))
            }
            result["sampling"] = sampling
        }
        if migratingLegacyValues, var menu = result.object("menubar"),
           var runner = menu.object("runner"), runner.string("color") == "" {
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

    static func parseHexColor(_ raw: String) -> UInt32? {
        let utf8 = raw.utf8
        guard utf8.count == 7, utf8.first == UInt8(ascii: "#") else { return nil }
        var value: UInt32 = 0
        for b in utf8.dropFirst() {
            let digit: UInt32
            if b >= 48 && b <= 57 { digit = UInt32(b - 48) }
            else if b >= 65 && b <= 70 { digit = UInt32(b - 55) }
            else if b >= 97 && b <= 102 { digit = UInt32(b - 87) }
            else { return nil }
            value = (value << 4) | digit
        }
        return value
    }

    static func isValidHexColor(_ s: String) -> Bool {
        parseHexColor(s) != nil
    }

    @inline(never)
    private static func isValidRuleText(_ text: String, for metric: String) -> Bool {
        Rules.numericValue(forText: text, metric: metric) != nil
    }

    static func validateGroupOption(_ option: Config.Menu.GroupOption) throws {
        if let layout = option.layout, !tickerInDelimitedSet(layout, "stacked single") {
            throw Problem(message: L("请选择双行或单行布局。"))
        }
        for value in [option.leftPadding, option.rightPadding, option.itemSpacing] {
            if let value, !(0...24).contains(value) {
                throw Problem(message: L("菜单栏间距须为 0 至 24 之间的整数点。"))
            }
        }
        if let action = option.clickAction, MenuBarClickAction(rawValue: action) == nil {
            throw Problem(message: L("分组点击行为无效。"))
        }
    }

    static func decode(_ data: Data, migratingLegacyValues: Bool = true) throws -> Config {
        try decodeWithDocument(data, migratingLegacyValues: migratingLegacyValues).config
    }

    /// Parses and merges the config document once, returning both the validated `Config`
    /// and the un-sanitized merged document for Settings editing.
    static func decodeWithDocument(_ data: Data, migratingLegacyValues: Bool = true) throws -> (config: Config, document: [String: Any]) {
        let mergedDoc = try document(data, migratingLegacyValues: migratingLegacyValues)
        var object = mergedDoc
        logUnknownFields(object)
        func supported(_ metric: String, menuItem: Bool = false) -> Bool {
            if metric.isEmpty || (menuItem ? isMenuItemMetric(metric) : isKnownMetric(metric)) { return true }
            NSLog("Ticker: ignoring unknown metric %@", metric)
            return false
        }
        func supportedEntry(_ value: Any) -> Bool {
            guard let metric = (value as? [String: Any])?.string("metric") else { return true }
            return supported(metric)
        }
        @inline(never)
        func sanitizeRunner(_ r: inout [String: Any]) {
            if let metric = r.string("metric"), !supported(metric) {
                r["metric"] = Config.Menu.Runner().metric
                r.removeValue(forKey: "minValue")
                r.removeValue(forKey: "maxValue")
            }
            if let states = r["states"] as? [Any] {
                r["states"] = states.compactMap { sEntry -> Any? in
                    guard var dict = sEntry as? [String: Any] else { return sEntry }
                    if let sm = dict.string("speedMetric"), !supported(sm) {
                        dict.removeValue(forKey: "speedMetric")
                        dict.removeValue(forKey: "minValue")
                        dict.removeValue(forKey: "maxValue")
                    }
                    let trigger = dict.string("trigger")?.lowercased()
                    if trigger == "idle" || trigger == "alert" || trigger == "manual" { return dict }
                    return supportedEntry(dict) ? dict : nil
                }
            }
        }
        @inline(never)
        func sanitizeItems(_ menu: inout [String: Any]) {
            guard let items = menu["items"] as? [Any] else { return }
            menu["items"] = items.filter { item in
                guard let metric = (item as? [String: Any])?.string("metric") else { return true }
                return supported(metric, menuItem: true)
            }
        }
        if var menu = object.object("menubar") {
            sanitizeItems(&menu)
            if let rules = menu.object("thresholds") { menu["thresholds"] = rules.filter { supported($0.key) } }
            if var runner = menu.object("runner") {
                sanitizeRunner(&runner)
                menu["runner"] = runner
            }
            if let presets = menu["presets"] as? [Any] {
                menu["presets"] = presets.map { entry -> Any in
                    guard var p = entry as? [String: Any] else { return entry }
                    sanitizeItems(&p)
                    if var r = p.object("runner") {
                        sanitizeRunner(&r)
                        p["runner"] = r
                    }
                    return p
                }
            }
            object["menubar"] = menu
        }
        if let alerts = object["alerts"] as? [Any] { object["alerts"] = alerts.filter(supportedEntry) }
        let c = try Config.fromDocument(object)
        @inline(never)
        func check(_ condition: Bool, _ key: UnsafePointer<CChar>) throws {
            if !condition { throw Problem(message: L(key)) }
        }
        let s = c.sampling
        let iv = Config.Sampling.intervals
        try check(c.version == 1, "配置版本必须为 1。")
        try check(tickerInDelimitedSet(c.theme, "system light dark"), "主题必须为 system、light 或 dark。")
        try check(tickerInDelimitedSet(c.language, "system zh-Hans zh-Hant en"), "语言必须为 system、zh-Hans、zh-Hant 或 en。")
        try check(iv.contains(s.active) && iv.contains(s.onBattery) && iv.contains(s.panelOpen) && iv.contains(s.idle), "采样间隔须在 0.25 至 60 秒之间。")
        try check(iv.contains(s.processes), "进程列表刷新间隔须在 0.25 至 60 秒之间。")
        try check(tickerInDelimitedSet(c.ports.defaultSubPage, "ports processes"), "活动默认子页须为 ports 或 processes。")
        try check(tickerInDelimitedSet(c.ports.processSort, "cpu memory power name"), "进程默认排序须为 cpu、memory、power 或 name。")
        try check(c.ports.processLimit == 0 || (10...200).contains(c.ports.processLimit), "进程显示数量须为 0（不限制）或 10 至 200 之间。")
        try check(c.ports.refresh >= Config.Ports.minimumRefreshInterval, "端口列表刷新间隔须至少为 0.25 秒。")
        try check(tickerInDelimitedSet(c.ports.transport, "all tcp udp"), "端口协议筛选须为 all、tcp 或 udp。")
        var hotkeyCombos = Set<UInt64>()
        for hk in [c.hotkey, c.hotkeyDashboard, c.hotkeyHUD, c.hotkeyAwake, c.hotkeyBrief] {
            if hk.isEmpty { continue }
            guard let (key, mods) = HotKeys.parse(hk) else {
                throw Problem(message: L("快捷键需要支持的修饰键和按键，例如 ctrl+opt+t；留空可停用。"))
            }
            guard hotkeyCombos.insert(UInt64(key) << 32 | UInt64(mods)).inserted else {
                throw Problem(message: L("快捷键 %@ 与其他快捷键重复。", hk))
            }
        }
        try check(c.panel.width >= 240, "面板宽度须至少为 240 点。")
        try check((320...1000).contains(c.panel.height), "面板高度须在 320 至 1000 点之间。")
        try check((0...3600).contains(c.panel.autoCloseIdleSeconds), "闲置自动关闭时间须在 0 至 3600 秒之间（0 为关闭）。")
        if c.panel.curveWindow.isEmpty || !c.panel.curveWindow.allSatisfy({ (1...HistoryWindows.maximum).contains($0) }) {
            throw Problem(message: L("曲线窗口需要至少一个 1 至 %d 之间的整数秒数（最长 %d 天）。", HistoryWindows.maximum, HistoryWindows.maximum / 86400))
        }
        try check(c.ports.excludePorts.allSatisfy { (0...65535).contains($0) }, "排除端口须在 0 到 65535 之间。")
        try check(tickerInDelimitedSet(c.updates.channel.lowercased(), "stable nightly"), "更新通道须为 stable 或 nightly。")
        try check(tickerInDelimitedSet(c.updates.mirror.lowercased(), "auto etc ghproxy ghfast direct"), "下载线路设置无效。")
        @inline(never)
        func checkMenuBasics(_ layout: String, _ labelPosition: String?, _ font: Config.Menu.Font, _ labelFont: Config.Menu.LabelFont?, _ lp: Int, _ rp: Int, _ sp: Int) throws {
            try check(tickerInDelimitedSet(layout, "stacked single"), "请选择双行或单行布局。")
            try check(labelPosition.map { tickerInDelimitedSet($0.lowercased(), "bottom top") } ?? true, "标签位置须为 bottom 或 top。")
            try check(!font.name.isEmpty && (6...16).contains(font.size), "菜单栏需要字体名称和 6 至 16 点的字号。")
            try check(font.weight.map { MenuBarFontWeight(rawValue: $0.lowercased()) != nil } ?? true, "字重须为 light、regular、medium、semibold、bold 或 heavy。")
            if let lf = labelFont {
                try check(lf.size.map { (5...11).contains($0) } ?? true, "标签字号须为 5 至 11 点。")
                try check(lf.weight.map { MenuBarFontWeight(rawValue: $0.lowercased()) != nil } ?? true, "字重须为 light、regular、medium、semibold、bold 或 heavy。")
            }
            try check((0...24).contains(lp) && (0...24).contains(rp) && (0...24).contains(sp), "菜单栏间距须为 0 至 24 之间的整数点。")
        }
        @inline(never)
        func checkRunnerSpeedAndColor(_ minSpd: Double?, _ maxSpd: Double?, _ col: String?) throws {
            try check((minSpd.map { (0.2...20).contains($0) } ?? true) && (maxSpd.map { (0.2...20).contains($0) } ?? true), "动态图标速度须在 0.2 至 20 fps 之间。")
            if let col {
                try check(col.lowercased() == "system" || isValidHexColor(col), "动态图标颜色须为 system 或 #RRGGBB 十六进制色值。")
            }
        }
        @inline(never)
        func checkRunnerRange(metric: String, min: Double?, max: Double?) throws {
            let scale = MenuBarRunner.metricScale(for: metric)
            let lo = min ?? scale.defaultMin
            let hi = max ?? scale.defaultMax
            try check(lo.isFinite && hi.isFinite && lo != hi, "动态图标的起步与满速阈值须为不相等的有效数字。")
        }
        let m = c.menubar
        try checkMenuBasics(m.layout, m.labelPosition, m.font, m.labelFont, m.leftPadding, m.rightPadding, m.itemSpacing)
        @inline(never)
        func checkRunner(_ runner: Config.Menu.Runner) throws {
            try check(RunnerStyle(rawValue: runner.style) != nil, "动态图标样式须为 cat、dog、bird、turbine 或 custom。")
            try check(RunnerPosition(rawValue: runner.position) != nil, "动态图标位置须为 leading 或 trailing。")
            try check(isKnownMetric(runner.metric), "动态图标驱动指标无效。")
            try checkRunnerRange(metric: runner.metric, min: runner.minValue, max: runner.maxValue)
            try checkRunnerSpeedAndColor(runner.minSpeed, runner.maxSpeed, runner.color)
            for state in runner.states ?? [] {
                let trimmedName = state.name.trimmingCharacters(in: .whitespacesAndNewlines)
                try check(!trimmedName.isEmpty, "动态图标状态需要非空名称。")
                let trigger = state.resolvedTrigger
                try check(tickerInDelimitedSet(trigger, "metric idle alert manual"), "动态图标状态触发方式须为 metric、idle、alert 或 manual。")
                if trigger == "metric" {
                    let metric = state.metric ?? ""
                    let op = state.op ?? ""
                    try check(!metric.isEmpty && isKnownMetric(metric) && tickerInDelimitedSet(op, "> < >= <= == !=") && state.value != nil && (state.duration ?? 0) >= 0,
                              "动态图标状态指标条件需要有效指标、比较符、目标值和非负持续时间。")
                    if case .text(let value) = state.value, !isValidRuleText(value, for: metric) {
                        throw Problem(message: L("状态 %@ 的条件值无效。", trimmedName))
                    }
                }
                if let st = state.style {
                    try check(RunnerStyle(rawValue: st) != nil, "动态图标样式须为 cat、dog、bird、turbine 或 custom。")
                }
                if let sm = state.speedMetric, !sm.isEmpty {
                    try check(isKnownMetric(sm), "动态图标驱动指标无效。")
                }
                if state.minValue != nil || state.maxValue != nil {
                    let effectiveMetric = (state.speedMetric?.isEmpty == false) ? state.speedMetric! : runner.metric
                    let sameMetric = effectiveMetric == runner.metric
                    try checkRunnerRange(
                        metric: effectiveMetric,
                        min: state.minValue ?? (sameMetric ? runner.minValue : nil),
                        max: state.maxValue ?? (sameMetric ? runner.maxValue : nil)
                    )
                }
                try checkRunnerSpeedAndColor(state.minSpeed, state.maxSpeed, state.color)
            }
        }
        try checkRunner(m.runner)
        @inline(never)
        func checkItem(_ item: Config.Menu.Item) throws {
            if item.isRunner { return }
            try check(!item.metric.isEmpty && (item.sparkWidth.map { (2...256).contains($0) } ?? true), "菜单栏项目需要指标名称，迷你曲线宽度须为 2 至 256 点。")
            try check(item.fontSize.map { (6...16).contains($0) } ?? true, "项目字号须为 6 至 16 点。")
            try check(item.fontWeight.map { MenuBarFontWeight(rawValue: $0.lowercased()) != nil } ?? true, "字重须为 light、regular、medium、semibold、bold 或 heavy。")
            try check(item.labelPosition.map { tickerInDelimitedSet($0.lowercased(), "bottom top") } ?? true, "标签位置须为 bottom 或 top。")
            try check(item.labelFontSize.map { (5...11).contains($0) } ?? true, "标签字号须为 5 至 11 点。")
            try check(item.labelFontWeight.map { MenuBarFontWeight(rawValue: $0.lowercased()) != nil } ?? true, "字重须为 light、regular、medium、semibold、bold 或 heavy。")
            try check(item.graph.map { MenuBarGraph(rawValue: $0.lowercased()) != nil } ?? true, "图表类型须为 none、sparkline、histogram、bar 或 ring。")
            try check(item.graphHeight.map { (6...20).contains($0) } ?? true, "图表高度须为 6 至 20 点。")
            try check(item.graphSpacing.map { (0...16).contains($0) } ?? true, "图表间距须为 0 至 16 点。")
            try check(item.graphScale.map { MenuBarGraphScale(rawValue: $0.lowercased()) != nil } ?? true, "图表量程须为 fixed 或 dynamic。")
            try check(item.graphColor.map { MenuBarGraphColor(rawValue: $0.lowercased()) != nil } ?? true, "图表着色须为 mono、level 或 gradient。")
            if let lo = item.graphMin { try check(lo.isFinite, "图表上下限须为有效数字。") }
            if let hi = item.graphMax { try check(hi.isFinite, "图表上下限须为有效数字。") }
            if let lo = item.graphMin, let hi = item.graphMax {
                try check(lo < hi, "图表下限须小于上限。")
            }
            try check(item.layout.map { tickerInDelimitedSet($0.lowercased(), "single stacked") } ?? true, "项目布局须为 single 或 stacked。")
            if let u = item.unit, !MetricFormat.unitChoices(for: item.metric).contains(u) {
                throw Problem(message: L("%@ 的显示单位无效。", MetricFormat.label(item.metric).name))
            }
        }
        for item in m.items { try checkItem(item) }
        for preset in m.presets ?? [] {
            for item in preset.items { try checkItem(item) }
            if let runner = preset.runner { try checkRunner(runner) }
            try check(!preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "自定义预设需要非空名称。")
            try checkMenuBasics(preset.layout, preset.labelPosition, preset.font, preset.labelFont, preset.leftPadding, preset.rightPadding, preset.itemSpacing)
        }
        for (metric, threshold) in m.thresholds {
            if let dir = threshold.direction {
                try check(tickerInDelimitedSet(dir.lowercased(), "above below"), "阈值方向须为 above 或 below。")
            }
            if let mode = threshold.mode {
                try check(tickerInDelimitedSet(mode.lowercased(), "step smooth"), "阈值过渡模式须为 step 或 smooth。")
            }
            if let base = threshold.baseColor, !isValidHexColor(base) {
                throw Problem(message: L("阈值 %@ 的颜色须为 #RRGGBB 格式。", metric))
            }
            if let stops = threshold.stops {
                guard (1...8).contains(stops.count),
                      stops.allSatisfy({ $0.value.isFinite && ($0.color.map(isValidHexColor) ?? true) }) else {
                    throw Problem(message: L("阈值 %@ 须包含 1 至 8 个有效色阶（颜色为 null 或 #RRGGBB）。", metric))
                }
            } else {
                let warn = threshold.warn ?? 0
                let crit = threshold.crit ?? 0
                let colors = threshold.colors ?? []
                if !(warn.isFinite && crit.isFinite && warn <= crit && colors.count == 3 && colors.allSatisfy({ $0.map(isValidHexColor) ?? true })) {
                    throw Problem(message: L("阈值 %@ 需要 warn ≤ crit 及三个颜色（null 或 #RRGGBB）。", metric))
                }
            }
        }
        for rule in c.alerts {
            if case .text(let value) = rule.value, !isValidRuleText(value, for: rule.metric) {
                throw Problem(message: L("告警 %@ 需要数值。mem.pressure 也可使用 normal、warning 或 critical。", rule.metric))
            }
            let validAction = tickerInDelimitedSet(rule.action, "notify preset awake command")
            try check(!rule.metric.isEmpty && tickerInDelimitedSet(rule.op, "> < >= <= == !=") && validAction && (rule.duration ?? 0) >= 0 && (rule.cooldown.map { (0...86400).contains($0) } ?? true), "告警需要指标、比较符、非负持续时间及有效动作。")
            if rule.action != "notify" {
                let trimmed = rule.target?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                try check(!trimmed.isEmpty, "联动告警动作需要有效的目标参数。")
                if rule.action == "awake" {
                    try check(tickerInDelimitedSet(trimmed.lowercased(), "on off display 15m 30m 60m 1h 2h"), "保持唤醒联动目标须为 on、off、display、15m、30m、60m 或 2h。")
                }
            }
        }
        return (c, mergedDoc)
    }

    static func isMenuItemMetric(_ metric: String) -> Bool {
        metric == Config.Menu.Item.runnerMetric || isKnownMetric(metric)
    }

    static func isKnownMetric(_ metric: String) -> Bool {
        MetricFormat.hasCatalogKey(metric)
            || FanMetricKeys.isHistorySeriesKey(metric)
            || (metric.hasPrefix("cpu.core.") && (Int(metric.dropFirst(9)) ?? -1) >= 0)
    }

    private static func logUnknownFields(_ object: [String: Any]) {
        @inline(never)
        func check(_ value: Any?, _ path: String, _ keys: StaticString) {
            guard let fields = value as? [String: Any] else { return }
            for key in fields.keys where !tickerInDelimitedSet(key, keys) { NSLog("Ticker: ignoring unknown field %@%@", path, key) }
        }
        check(object, "", "version sampling menubar panel ports updates alerts hotkey hotkeyDashboard hotkeyHUD hotkeyAwake hotkeyBrief theme liquidGlass language")
        check(object["updates"], "updates.", "autoCheck autoInstall channel mirror")
        check(object["sampling"], "sampling.", "active onBattery panelOpen idle processes recordWhileLockedOnAC recordWhileLockedOnBattery throttleBackgroundMetrics")
        check(object["panel"], "panel.", "width height layout compactList coreDisplay cards hiddenCards hiddenMetrics tiles curveWindow persistHistory closeOnClickOutside autoCloseIdleSeconds")
        if let panel = object.object("panel"), let tiles = panel["tiles"] as? [Any] {
            for tile in tiles { check(tile, "panel.tiles.", "id span hidden style primary secondary metrics") }
        }
        check(object["ports"], "ports.", "defaultSubPage processSort groupProcesses processLimit refresh showEstablished showListening devOnly transport excludePorts confirmBeforeKill gracefulFirst")
        let menu = object.object("menubar")
        check(menu, "menubar.", "layout labelPosition font labelFont separator leftPadding rightPadding itemSpacing items thresholds hideWhenIdle runner presets groupOptions")
        check(menu?["font"], "menubar.font.", "name size weight")
        check(menu?["labelFont"], "menubar.labelFont.", "name size weight")
        func checkRunner(_ value: Any?, path: String) {
            check(value, path, "enabled style metric position standalone minValue maxValue minSpeed maxSpeed pauseBelowMin customPath defaultAnimation activeState states template color")
            if let runner = value as? [String: Any], let states = runner["states"] as? [Any] {
                for state in states {
                    check(state, path + "states.", "name enabled trigger metric op value for style customPath animation template color speedMetric minValue maxValue minSpeed maxSpeed pauseBelowMin")
                }
            }
        }
        checkRunner(menu?["runner"], path: "menubar.runner.")
        func checkItems(_ items: Any?, path: String) {
            for item in items as? [Any] ?? [] {
                check(item, path, "metric template sparkline sparkWidth graph graphHeight graphSpacing graphScale graphMin graphMax graphColor gradient pairNetwork group layout label labelPosition labelFontName labelFontSize labelFontWeight fontName fontSize fontWeight unit")
            }
        }
        checkItems(menu?["items"], path: "menubar.items.")
        func checkOptions(_ value: Any?, path: String) {
            for (id, fields) in value as? [String: Any] ?? [:] {
                check(fields, path + id + ".", "name layout separator leftPadding rightPadding itemSpacing hideWhenIdle clickAction")
            }
        }
        checkOptions(menu?["groupOptions"], path: "menubar.groupOptions.")
        for preset in menu?["presets"] as? [[String: Any]] ?? [] {
            check(preset, "menubar.presets.", "name layout labelPosition font labelFont separator leftPadding rightPadding itemSpacing hideWhenIdle items runner groupOptions")
            checkOptions(preset["groupOptions"], path: "menubar.presets.groupOptions.")
            check(preset["labelFont"], "menubar.presets.labelFont.", "name size weight")
            checkRunner(preset["runner"], path: "menubar.presets.runner.")
            checkItems(preset["items"], path: "menubar.presets.items.")
        }
        for (key, value) in menu?["thresholds"] as? [String: Any] ?? [:] {
            check(value, "menubar.thresholds." + key + ".", "warn crit colors enabled direction mode baseColor stops")
            if let stops = (value as? [String: Any])?["stops"] as? [Any] {
                for stop in stops { check(stop, "menubar.thresholds." + key + ".stops.", "value color") }
            }
        }
        for rule in object["alerts"] as? [Any] ?? [] { check(rule, "alerts.", "metric op value for action target cooldown notifyRecovery sound") }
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

    @discardableResult
    static func save(_ data: Data, replacing baseline: Data?, migratingLegacyValues: Bool = true) throws -> (config: Config, document: [String: Any]) {
        let decoded = try decodeWithDocument(data, migratingLegacyValues: migratingLegacyValues)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinationError: NSError?, writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do {
                guard try contents() == baseline else { throw Problem(message: L("磁盘配置已在外部修改，当前编辑已保留，请重新载入。")) }
                try install(data, at: target, replacing: baseline)
            } catch { writeError = error }
        }
        if let error = writeError ?? coordinationError { throw error }
        return decoded
    }

    private static func mutateMenu(in document: inout [String: Any], _ body: (inout [String: Any]) -> Void) {
        var menu = document.object("menubar") ?? [:]
        body(&menu)
        document["menubar"] = menu
    }

    private static func mutateRunner(in document: inout [String: Any], _ body: (inout [String: Any]) -> Void) {
        mutateMenu(in: &document) { menu in
            var runner = menu.object("runner") ?? [:]
            body(&runner)
            menu["runner"] = runner
        }
    }

    @inline(never)
    @discardableResult
    static func mutateRunnerEnabled(_ target: Bool?, in document: inout [String: Any]) -> Bool {
        var next = false
        mutateRunner(in: &document) { runner in
            next = target ?? !(runner["enabled"] as? Bool ?? false)
            runner["enabled"] = next
        }
        return next
    }

    @inline(never)
    @discardableResult
    static func mutateRunnerActiveState(_ rawState: String?, in document: inout [String: Any]) -> String {
        let trimmed = rawState?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isAuto = trimmed.isEmpty || trimmed.lowercased() == "auto"
        mutateRunner(in: &document) { runner in
            if isAuto { runner.removeValue(forKey: "activeState") }
            else { runner["activeState"] = trimmed }
        }
        return isAuto ? "auto" : trimmed
    }

    // Built-ins replace metric groups. Preserve a separate Runner and its options,
    // or keep its inline offset (pinning a trailing icon to the new last position).
    static func builtinLayout(_ layout: Config.Menu, replacing rows: [[String: Any]], options raw: Any?)
        -> (items: [[String: Any]], options: [String: Any]?) {
        var items = layout.items.map { $0.toDict() }
        let options = raw as? [String: Any] ?? [:]
        var result = [String: Any]()
        if let index = rows.firstIndex(where: { $0.string("metric") == Config.Menu.Item.runnerMetric }) {
            let id = rows[index]["group"] as? String
            let members = rows.indices.filter { rows[$0]["group"] as? String == id }
            if let id, members.count == 1 {
                items.append(rows[index])
                result[id] = options[id]
            } else {
                let offset = members.firstIndex(of: index) ?? 0
                let end = offset > 0 && members.last == index
                items.insert(["metric": Config.Menu.Item.runnerMetric], at: end ? items.count : min(offset, items.count))
            }
        }
        if var main = options[MenuBarGrouping.main] as? [String: Any] {
            for key in ["layout", "separator", "leftPadding", "rightPadding", "itemSpacing"] {
                main.removeValue(forKey: key)
            }
            if !main.isEmpty { result[MenuBarGrouping.main] = main }
        }
        return (items, result.isEmpty ? nil : result)
    }

    @inline(never)
    static func applyBuiltinMenuPreset(_ preset: MenuBarPreset, in document: inout [String: Any]) {
        normalizeGroups(in: &document)
        mutateMenu(in: &document) { menu in
            let layout = preset.makeMenu()
            var font = menu.object("font") ?? [:]
            font["name"] = layout.font.name
            font["size"] = layout.font.size
            font["weight"] = layout.font.weight
            menu["font"] = font
            menu["layout"] = layout.layout
            menu["labelPosition"] = layout.labelPosition
            menu["labelFont"] = layout.labelFont?.toDict()
            menu["separator"] = layout.separator
            menu["leftPadding"] = layout.leftPadding
            menu["rightPadding"] = layout.rightPadding
            menu["itemSpacing"] = layout.itemSpacing
            let replacement = builtinLayout(layout, replacing: menu["items"] as? [[String: Any]] ?? [], options: menu["groupOptions"])
            menu["items"] = replacement.items
            menu["groupOptions"] = replacement.options
        }
    }

    @inline(never)
    static func applySavedMenuPreset(_ saved: Config.Menu.SavedPreset, in document: inout [String: Any]) {
        mutateMenu(in: &document) { menu in
            // Older presets omit the optional caption fields and inherit the defaults.
            menu.removeValue(forKey: "labelPosition")
            menu.removeValue(forKey: "labelFont")
            menu.removeValue(forKey: "groupOptions")
            for (key, value) in saved.toDict() where key != "name" {
                menu[key] = value
            }
        }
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

    private static func diskStamp() -> Stamp? {
        var info = stat()
        guard stat(urlPathCString, &info) == 0 else { return nil }
        return Stamp(inode: info.st_ino, file: FileStatStamp(info))
    }

    var hasDiskChange: Bool { modified != Self.diskStamp() }

    func reload() -> Bool {
        let stamp = Self.diskStamp()
        guard modified != stamp else { return false }
        modified = stamp
        issue = nil
        config = Config()
        guard stamp != nil else { return true }
        do {
            let data = try Data(contentsOf: Self.url)
            do { config = try Self.decode(data) }
            catch { try? Self.backup(data); throw error }
        } catch {
            issue = L("配置读取失败，已恢复默认显示。 %@", error.localizedDescription)
            NSLog("Ticker: %@", issue!)
        }
        return true
    }
}
