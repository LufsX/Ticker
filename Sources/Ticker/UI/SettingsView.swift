import AppKit
import Carbon
import ServiceManagement
import SwiftUI

private enum SettingsCategory: String, CaseIterable, Identifiable {
    case menu = "菜单栏"
    case panel = "面板"
    case general = "通用"
    case sampling = "采样"
    case ports = "端口"
    case alerts = "告警"

    var id: Self { self }

    var order: Int {
        switch self {
        case .menu: return 0
        case .panel: return 1
        case .general: return 2
        case .sampling: return 3
        case .ports: return 4
        case .alerts: return 5
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .menu: return "menubar.rectangle"
        case .panel: return "rectangle.grid.1x2"
        case .sampling: return "timer"
        case .ports: return "network"
        case .alerts: return "bell.badge"
        }
    }
}

private enum FieldKind { case text, number, toggle, collection }

private struct ManagedField {
    let id: String
    let label: String
    let kind: FieldKind
}

enum MenuBarPreset: String, CaseIterable, Identifiable {
    case stackedClassic = "双行经典"
    case minimalSingle = "极简单行"
    case developerFull = "开发全览"
    case sparklineCompact = "迷你曲线"

    var id: Self { self }

    var icon: String {
        switch self {
        case .stackedClassic: return "rectangle.split.1x2"
        case .minimalSingle: return "minus"
        case .developerFull: return "cpu"
        case .sparklineCompact: return "waveform.path.ecg"
        }
    }
}

enum SamplingPreset: String, CaseIterable, Identifiable {
    case balanced = "均衡默认"
    case powerSaver = "极致省电"
    case responsive = "高频监控"

    var id: Self { self }
}

@MainActor
final class SettingsDraft: ObservableObject {
    private static let allFields: [ManagedField] = [
        ManagedField(id: "theme", label: "外观", kind: .text),
        ManagedField(id: "hotkey", label: "全局快捷键", kind: .text),
        ManagedField(id: "sampling.active", label: "正常间隔", kind: .number),
        ManagedField(id: "sampling.onBattery", label: "电池供电", kind: .number),
        ManagedField(id: "sampling.panelOpen", label: "面板打开", kind: .number),
        ManagedField(id: "sampling.idle", label: "空闲间隔", kind: .number),
        ManagedField(id: "menubar.font.name", label: "默认字体", kind: .text),
        ManagedField(id: "menubar.font.weight", label: "默认字重", kind: .text),
        ManagedField(id: "menubar.font.size", label: "默认字号", kind: .number),
        ManagedField(id: "menubar.layout", label: "排列方式", kind: .text),
        ManagedField(id: "menubar.separator", label: "分隔符", kind: .text),
        ManagedField(id: "menubar.leftPadding", label: "左边距", kind: .number),
        ManagedField(id: "menubar.rightPadding", label: "右边距", kind: .number),
        ManagedField(id: "menubar.itemSpacing", label: "项目间距", kind: .number),
        ManagedField(id: "menubar.hideWhenIdle", label: "空闲时隐藏", kind: .toggle),
        ManagedField(id: "menubar.items", label: "显示项目", kind: .collection),
        ManagedField(id: "menubar.thresholds", label: "阈值与颜色", kind: .collection),
        ManagedField(id: "panel.width", label: "面板宽度", kind: .number),
        ManagedField(id: "panel.closeOnClickOutside", label: "点击弹窗外自动关闭", kind: .toggle),
        ManagedField(id: "panel.autoCloseIdleSeconds", label: "闲置自动关闭时间", kind: .number),
        ManagedField(id: "panel.cards", label: "卡片顺序", kind: .collection),
        ManagedField(id: "panel.hiddenCards", label: "隐藏卡片", kind: .collection),
        ManagedField(id: "panel.curveWindow", label: "曲线窗口", kind: .collection),
        ManagedField(id: "panel.persistHistory", label: "重启后保留历史", kind: .toggle),
        ManagedField(id: "ports.refresh", label: "刷新间隔", kind: .number),
        ManagedField(id: "ports.showEstablished", label: "显示已建立的连接", kind: .toggle),
        ManagedField(id: "ports.showListening", label: "显示监听端口", kind: .toggle),
        ManagedField(id: "ports.devOnly", label: "默认仅显示开发服务", kind: .toggle),
        ManagedField(id: "ports.transport", label: "默认协议筛选", kind: .text),
        ManagedField(id: "ports.confirmBeforeKill", label: "结束进程前确认", kind: .toggle),
        ManagedField(id: "ports.gracefulFirst", label: "优先请求进程正常退出", kind: .toggle),
        ManagedField(id: "ports.excludePorts", label: "排除端口", kind: .collection),
        ManagedField(id: "alerts", label: "告警规则", kind: .collection),
    ]

    private var baseline: Data?
    private var document = [String: Any]()
    private var original = [String: Any]()

    @Published var values = [String: Any]() {
        didSet {
            let nextDirty = !(values as NSDictionary).isEqual(to: original)
            if dirty != nextDirty { dirty = nextDirty }
            if savedBanner && nextDirty { savedBanner = false }
        }
    }
    @Published private(set) var dirty = false
    @Published var runtimeIssue: String?
    @Published var message = ""
    @Published var savedBanner = false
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
                var detail = "磁盘配置已在外部修改，当前编辑已保留。可复制内容后点击重新载入。"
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
                    case .number: fields[field.id] = (value as? NSNumber)?.stringValue
                    case .text: fields[field.id] = value as? String
                    }
                }
                document = object
                repair = false
                message = ""
            } catch {
                fields = [:]
                repair = true
                message = "配置文件无法解析。可一键恢复默认设置，原文件会自动保留为 .bak 备份。"
            }
            baseline = disk
            original = fields
            values = fields
            savedBanner = false
            loaded = true
        } catch {
            message = error.localizedDescription
        }
    }

    func applyMenuPreset(_ preset: MenuBarPreset) {
        var menu = Config.Menu()
        switch preset {
        case .stackedClassic:
            break // Config.Menu() default is stacked classic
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

    func applySamplingPreset(_ preset: SamplingPreset) {
        var next = values
        switch preset {
        case .balanced:
            next["sampling.active"] = "1"
            next["sampling.onBattery"] = "2"
            next["sampling.panelOpen"] = "1"
            next["sampling.idle"] = "5"
        case .powerSaver:
            next["sampling.active"] = "2"
            next["sampling.onBattery"] = "4"
            next["sampling.panelOpen"] = "1.5"
            next["sampling.idle"] = "10"
        case .responsive:
            next["sampling.active"] = "0.5"
            next["sampling.onBattery"] = "1"
            next["sampling.panelOpen"] = "0.5"
            next["sampling.idle"] = "3"
        }
        values = next
    }

    /// Builds a resilient `Config.Menu` from in-progress edits for real-time preview.
    func previewMenuConfig() -> Config.Menu {
        var menu = Config.Menu()
        let layout = values["menubar.layout"] as? String ?? "stacked"
        menu.layout = ["stacked", "single"].contains(layout) ? layout : "stacked"
        let fontName = values["menubar.font.name"] as? String ?? "System-Regular"
        menu.font.name = fontName.isEmpty ? "System-Regular" : fontName
        if let rawWeight = (values["menubar.font.weight"] as? String)?.lowercased(),
           MenuBarFontWeight(rawValue: rawWeight) != nil {
            menu.font.weight = rawWeight
        }
        if let rawSize = Double(values["menubar.font.size"] as? String ?? ""), rawSize.isFinite {
            menu.font.size = min(16, max(6, rawSize))
        }
        menu.separator = values["menubar.separator"] as? String ?? " | "
        menu.leftPadding = min(24, max(0, Int(Double(values["menubar.leftPadding"] as? String ?? "1") ?? 1)))
        menu.rightPadding = min(24, max(0, Int(Double(values["menubar.rightPadding"] as? String ?? "1") ?? 1)))
        menu.itemSpacing = min(24, max(0, Int(Double(values["menubar.itemSpacing"] as? String ?? "1") ?? 1)))
        menu.hideWhenIdle = (values["menubar.hideWhenIdle"] as? String) == "true"

        if let rawItems = values["menubar.items"] as? [[String: Any]] {
            menu.items = rawItems.compactMap { entry in
                guard let metric = entry["metric"] as? String else { return nil }
                return Config.Menu.Item(
                    metric: metric,
                    template: entry["template"] as? String,
                    sparkline: entry["sparkline"] as? Bool,
                    sparkWidth: (entry["sparkWidth"] as? NSNumber)?.doubleValue,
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
                          hex.count == 7, hex.first == "#", hex.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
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
            let data: Data
            if repair {
                data = try ConfigFile.defaults()
            } else {
                for field in Self.allFields {
                    guard let entry = values[field.id] as? NSObject, !entry.isEqual(original[field.id]) else { continue }
                    let text = entry as? String ?? ""
                    let value: Any
                    switch field.kind {
                    case .text: value = text
                    case .toggle: value = text == "true"
                    case .number:
                        guard let number = Double(text), number.isFinite else {
                            throw ConfigFile.Problem(message: field.label + "需要有效数字。")
                        }
                        value = number
                    case .collection: value = entry
                    }
                    assign(value, to: field.id.split(separator: ".")[...], in: &object)
                }
                data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            }
            try ConfigFile.save(data, replacing: baseline)
            baseline = data
            original = values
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

// MARK: - Main Settings View

struct SettingsView: View {
    @ObservedObject var draft: SettingsDraft
    let previewSamples: PreviewSampleModel
    let onRecordingHotkey: (Bool) -> Void
    let onClearHistoryCache: () async throws -> Void
    let onSaved: () -> Void

    @State private var category: SettingsCategory = .menu
    @State private var categoryDirection: Int = 1
    @State private var hoveredCategory: SettingsCategory?
    @State private var confirmReload = false
    @Namespace private var categoryNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func stringBinding(_ key: String, default fallback: String = "") -> Binding<String> {
        Binding(
            get: { draft.values[key] as? String ?? fallback },
            set: { draft.values[key] = $0 }
        )
    }

    private func boolBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { (draft.values[key] as? String) == "true" },
            set: { draft.values[key] = $0 ? "true" : "false" }
        )
    }

    private func doubleBinding(_ key: String, default fallback: Double) -> Binding<Double> {
        Binding(
            get: { Double(draft.values[key] as? String ?? "") ?? fallback },
            set: {
                let rounded = ($0 * 100).rounded() / 100
                draft.values[key] = rounded.rounded() == rounded ? String(Int(rounded)) : String(rounded)
            }
        )
    }

    private func intBinding(_ key: String, default fallback: Int) -> Binding<Int> {
        Binding(
            get: { Int(Double(draft.values[key] as? String ?? "") ?? Double(fallback)) },
            set: { draft.values[key] = String($0) }
        )
    }

    private func anyBinding(_ key: String, fallback: Any) -> Binding<Any> {
        Binding(
            get: { draft.values[key] ?? fallback },
            set: { draft.values[key] = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if draft.repair {
                repairView
            } else {
                categoryBar
                Divider().opacity(0.5)
                ScrollView {
                    let slide: AnyTransition = reduced
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .offset(x: CGFloat(categoryDirection) * 12)),
                            removal: .opacity
                        )
                    LazyVStack(alignment: .leading, spacing: 10) {
                        categoryContent
                    }
                    .id(category)
                    .transition(slide)
                    .padding(12)
                    .animation(PanelMotion.snappy(reduced: reduced), value: category)
                }
                .disabled(!draft.loaded)
            }
            Divider().opacity(0.6)
            footerBar
        }
        .alert("放弃未保存的更改并重新载入？", isPresented: $confirmReload) {
            Button("取消", role: .cancel) {}
            Button("放弃并重载", role: .destructive) { draft.load() }
        } message: {
            Text("当前编辑中的改动将被丢弃，并恢复为磁盘上的配置。")
        }
    }

    private var categoryBar: some View {
        HStack(spacing: 3) {
            ForEach(SettingsCategory.allCases) { item in
                let selected = category == item
                let isHovered = hoveredCategory == item && !selected
                Button {
                    let all = SettingsCategory.allCases
                    let oldIdx = all.firstIndex(of: category) ?? 0
                    let newIdx = all.firstIndex(of: item) ?? 0
                    categoryDirection = newIdx >= oldIdx ? 1 : -1
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        category = item
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: item.icon)
                            .font(.system(size: 10, weight: selected ? .semibold : .regular))
                        Text(item.rawValue)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selected ? Color.accentColor : (isHovered ? Color.primary : Color.secondary))
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 5.5)
                    .background {
                        if selected {
                            Capsule(style: .continuous)
                                .fill(Color.accentColor.opacity(0.14))
                                .overlay(Capsule(style: .continuous).strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 0.75))
                                .matchedGeometryEffect(id: "settings-cat-pill", in: categoryNamespace)
                        } else if isHovered {
                            Capsule(style: .continuous)
                                .fill(Color.primary.opacity(0.055))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { over in hoveredCategory = over ? item : (hoveredCategory == item ? nil : hoveredCategory) }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    @ViewBuilder
    private var categoryContent: some View {
        switch category {
        case .general: generalSection
        case .menu: menuSection
        case .panel: panelSection
        case .sampling: samplingSection
        case .ports: portsSection
        case .alerts: alertsSection
        }
    }

    // MARK: General Tab

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: "外观", icon: "circle.lefthalf.filled") {
                HStack(spacing: 8) {
                    themeOption("system", title: "跟随系统", icon: "macwindow.on.rectangle")
                    themeOption("light", title: "浅色", icon: "sun.max.fill")
                    themeOption("dark", title: "深色", icon: "moon.stars.fill")
                }
            }

            SurfaceCard(padding: 11, cornerRadius: 10) {
                LoginItemSetting()
            }

            sectionCard(title: "全局快捷键", icon: "command") {
                HotkeyRecorderControl(spec: stringBinding("hotkey"), onRecordingChanged: onRecordingHotkey)
            }

            sectionCard(title: "配置文件", icon: "doc.text", subtitle: ConfigFile.url.path) {
                HStack(spacing: 8) {
                    Button {
                        do {
                            let url = try ConfigFile.ensureExists()
                            draft.checkDisk()
                            if !NSWorkspace.shared.open(url) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        } catch {
                            draft.message = error.localizedDescription
                        }
                    } label: {
                        Label("打开 JSON", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        do {
                            let url = try ConfigFile.ensureExists()
                            draft.checkDisk()
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        } catch {
                            draft.message = error.localizedDescription
                        }
                    } label: {
                        Label("在访达中显示", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private func themeOption(_ tag: String, title: String, icon: String) -> some View {
        let current = draft.values["theme"] as? String ?? "system"
        let active = current == tag
        return Button {
            withAnimation(PanelMotion.quick(reduced: reduced)) {
                draft.values["theme"] = tag
            }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundStyle(active ? Color.accentColor : .secondary)
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(active ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(active ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: active ? 1.25 : 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: Menu Bar Tab

    @ViewBuilder
    private var menuSection: some View {
        let menuConfig = draft.previewMenuConfig()
        MenuBarPreviewCard(config: menuConfig, samples: previewSamples)

        sectionCard(title: "预设", icon: "sparkles") {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(MenuBarPreset.allCases) { preset in
                        PresetTileButton(title: preset.rawValue, icon: preset.icon) {
                            withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                draft.applyMenuPreset(preset)
                            }
                        }
                    }
                }
            }

            sectionCard(title: "排版", icon: "textformat.size") {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text("排列方式").font(.system(size: 12)).frame(width: 64, alignment: .leading)
                        let layout = stringBinding("menubar.layout", default: "stacked")
                        HStack(spacing: 5) {
                            FilterChipButton(title: "双行标签", active: layout.wrappedValue == "stacked") {
                                layout.wrappedValue = "stacked"
                            }
                            FilterChipButton(title: "单行紧凑", active: layout.wrappedValue == "single") {
                                layout.wrappedValue = "single"
                            }
                        }
                        Spacer()
                    }

                    HStack {
                        Text("分隔符").font(.system(size: 12)).frame(width: 64, alignment: .leading)
                        let sep = stringBinding("menubar.separator", default: " | ")
                        HStack(spacing: 5) {
                            ForEach([(" | ", "竖线 │"), (" · ", "圆点 ·"), (" ", "空格"), ("", "无")], id: \.0) { val, title in
                                FilterChipButton(title: title, active: sep.wrappedValue == val) {
                                    sep.wrappedValue = val
                                }
                            }
                            if ![" | ", " · ", " ", ""].contains(sep.wrappedValue) {
                                StatusPill(text: "自定义「\(sep.wrappedValue)」", color: .accentColor)
                            }
                        }
                        Spacer()
                    }

                    HStack(spacing: 8) {
                        Text("默认字体").font(.system(size: 12)).frame(width: 64, alignment: .leading)
                        FontFamilyPicker(selection: Binding(
                            get: {
                                let name = draft.values["menubar.font.name"] as? String ?? "System-Regular"
                                return name == "System-Bold" ? "System-Regular" : name
                            },
                            set: { draft.values["menubar.font.name"] = $0 }
                        ))
                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 8) {
                        Text("默认字重").font(.system(size: 12)).frame(width: 64, alignment: .leading)
                        FontWeightSelector(currentWeight: menuConfig.font.resolvedWeight) { weight in
                            var next = draft.values
                            next["menubar.font.weight"] = weight.rawValue
                            if next["menubar.font.name"] as? String == "System-Bold" {
                                next["menubar.font.name"] = "System-Regular"
                            }
                            draft.values = next
                        }
                    }

                    HStack(spacing: 8) {
                        Text("默认字号").font(.system(size: 12)).frame(width: 64, alignment: .leading)
                        let sizeBinding = doubleBinding("menubar.font.size", default: 11)
                        SmoothSlider(value: sizeBinding, range: 6...16, step: 0.5)
                        Text("\(sizeBinding.wrappedValue.formatted()) pt")
                            .font(.system(size: 11.5).monospacedDigit())
                            .frame(width: 40, alignment: .trailing)
                    }

                    Divider().opacity(0.45)

                    HStack(spacing: 12) {
                        spacingSlider("左边距", key: "menubar.leftPadding")
                        spacingSlider("右边距", key: "menubar.rightPadding")
                        spacingSlider("项间距", key: "menubar.itemSpacing")
                    }

                    Divider().opacity(0.45)

                    switchRow("空闲时隐藏", detail: "60 秒无操作后收起为圆点", isOn: boolBinding("menubar.hideWhenIdle"))
                }
            }

            sectionCard(title: "显示项目", icon: "list.bullet.rectangle", subtitle: "拖拽排序，点右侧按钮自定义样式") {
                MenuBarItemsEditor(
                    value: anyBinding("menubar.items", fallback: []),
                    isStacked: (draft.values["menubar.layout"] as? String ?? "stacked") == "stacked"
                )
            }

        sectionCard(title: "阈值配色", icon: "paintpalette", subtitle: "按原始单位比较") {
            ThresholdsEditor(value: anyBinding("menubar.thresholds", fallback: [:]))
        }
    }

    private func spacingSlider(_ title: String, key: String) -> some View {
        let val = intBinding(key, default: 1)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Text("\(val.wrappedValue) pt").font(.system(size: 11, weight: .medium).monospacedDigit())
            }
            SmoothSlider(value: Binding(
                get: { Double(val.wrappedValue) },
                set: { val.wrappedValue = Int($0.rounded()) }
            ), range: 0...24, step: 1)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Panel Tab

    @ViewBuilder
    private var panelSection: some View {
        sectionCard(title: "自动关闭", icon: "macwindow.badge.plus") {
            VStack(alignment: .leading, spacing: 10) {
                toggleRow("点击外部关闭", detail: "关闭后弹窗固定显示", key: "panel.closeOnClickOutside")

                Divider().opacity(0.45)

                let idleSec = doubleBinding("panel.autoCloseIdleSeconds", default: 60)
                let idleEnabled = idleSec.wrappedValue > 0
                switchRow("闲置自动关闭", detail: "无操作超时自动收起", isOn: Binding(
                    get: { idleEnabled },
                    set: { enabled in idleSec.wrappedValue = enabled ? (idleSec.wrappedValue > 0 ? idleSec.wrappedValue : 60) : 0 }
                ))

                if idleEnabled {
                    HStack(spacing: 5) {
                        ForEach([(15.0, "15 秒"), (30.0, "30 秒"), (60.0, "1 分钟"), (180.0, "3 分钟"), (300.0, "5 分钟")], id: \.0) { sec, title in
                            FilterChipButton(title: title, active: abs(idleSec.wrappedValue - sec) < 0.5) {
                                idleSec.wrappedValue = sec
                            }
                        }
                    }
                    HStack(spacing: 6) {
                        Text("自定义").font(.caption).foregroundStyle(.secondary)
                        TextField("60", text: stringBinding("panel.autoCloseIdleSeconds", default: "60"))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 62)
                            .monospacedDigit()
                        Stepper("", value: idleSec, in: 5...3600, step: 15)
                            .labelsHidden()
                        Text("秒").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }

        sectionCard(title: "面板宽度", icon: "arrow.left.and.right") {
                VStack(alignment: .leading, spacing: 8) {
                    let widthVal = doubleBinding("panel.width", default: 420)
                    HStack(spacing: 10) {
                        SmoothSlider(value: Binding(
                            get: { min(560, max(420, widthVal.wrappedValue)) },
                            set: { widthVal.wrappedValue = $0 }
                        ), range: 420...560, step: 10)
                        Text("\(Int(max(420, widthVal.wrappedValue).rounded())) pt")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .frame(width: 48, alignment: .trailing)
                    }
                    HStack(spacing: 6) {
                        ForEach([(420.0, "标准 420"), (480.0, "舒适 480"), (540.0, "宽屏 540")], id: \.0) { w, title in
                            FilterChipButton(title: title, active: abs(max(420, widthVal.wrappedValue) - w) < 1) {
                                widthVal.wrappedValue = w
                            }
                        }
                    }
                }
            }

            sectionCard(title: "概览卡片", icon: "rectangle.grid.1x2", subtitle: "拖拽排序，开关控制显隐") {
                PanelCardsEditor(
                    cardsValue: anyBinding("panel.cards", fallback: Config.Panel().cards),
                    hiddenValue: anyBinding("panel.hiddenCards", fallback: [String]())
                )
            }

        sectionCard(title: "历史记录", icon: "clock.arrow.circlepath") {
            VStack(alignment: .leading, spacing: 10) {
                CurveWindowsEditor(value: anyBinding("panel.curveWindow", fallback: [60, 300, 3600]))
                Divider().opacity(0.45)
                switchRow("重启后保留历史", detail: "本地定期缓存，最长 \(HistoryWindows.maximum / 86400) 天", isOn: boolBinding("panel.persistHistory"))
                HistoryCacheRow(clear: onClearHistoryCache)
            }
        }
    }

    // MARK: Sampling Tab

    private var samplingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: "预设", icon: "leaf") {
                HStack(spacing: 6) {
                    ForEach(SamplingPreset.allCases) { preset in
                        let icon: String = preset == .powerSaver ? "battery.100percent" : (preset == .responsive ? "bolt.fill" : "dial.medium")
                        PresetTileButton(title: preset.rawValue, icon: icon) {
                            withAnimation(PanelMotion.quick(reduced: reduced)) {
                                draft.applySamplingPreset(preset)
                            }
                        }
                    }
                }
            }

            sectionCard(title: "采样间隔", icon: "timer", subtitle: "0.25–60 秒，间隔越长越省电") {
                VStack(alignment: .leading, spacing: 10) {
                    samplingRow("正常", detail: "接电使用", key: "sampling.active")
                    Divider().opacity(0.45)
                    samplingRow("电池", detail: "未接电源", key: "sampling.onBattery")
                    Divider().opacity(0.45)
                    samplingRow("面板打开", detail: "弹窗可见时", key: "sampling.panelOpen")
                    Divider().opacity(0.45)
                    samplingRow("空闲", detail: "60 秒无操作后", key: "sampling.idle")
                }
            }
        }
    }

    private func samplingRow(_ title: String, detail: String, key: String) -> some View {
        let text = stringBinding(key, default: "1")
        let num = doubleBinding(key, default: 1)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            TextField("0.25–60", text: text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 60)
                .monospacedDigit()
            Stepper("", value: num, in: 0.25...60, step: 0.25)
                .labelsHidden()
            Text("秒").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Ports Tab

    private var portsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: "默认筛选", icon: "line.3.horizontal.decrease.circle", subtitle: "进入端口页时的初始筛选，列表顶部仍可随时临时切换") {
                VStack(alignment: .leading, spacing: 9) {
                    toggleRow("监听与绑定", key: "ports.showListening")
                    toggleRow("已建立连接", key: "ports.showEstablished")
                    toggleRow("仅开发服务", detail: "Node、Python、Go 及本地数据库等", key: "ports.devOnly")
                    Divider().opacity(0.45)
                    HStack {
                        Text("协议类型").font(.system(size: 12))
                        Spacer()
                        let proto = stringBinding("ports.transport", default: "all")
                        HStack(spacing: 5) {
                            ForEach([("all", "全部"), ("tcp", "仅 TCP"), ("udp", "仅 UDP")], id: \.0) { val, title in
                                FilterChipButton(title: title, active: proto.wrappedValue == val) {
                                    proto.wrappedValue = val
                                }
                            }
                        }
                    }
                }
            }

            sectionCard(title: "扫描与结束", icon: "network") {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("刷新间隔").font(.system(size: 12, weight: .medium))
                            Text("仅端口页可见时扫描").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        TextField("2", text: stringBinding("ports.refresh", default: "2"))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 60)
                            .monospacedDigit()
                        Stepper("", value: doubleBinding("ports.refresh", default: 2), in: 0.25...30, step: 0.5)
                            .labelsHidden()
                        Text("秒").font(.caption).foregroundStyle(.secondary)
                    }
                    Divider().opacity(0.45)
                    toggleRow("结束前确认", key: "ports.confirmBeforeKill")
                    toggleRow("优先优雅退出", detail: "先发 SIGTERM 等待 3 秒", key: "ports.gracefulFirst")
                }
            }

            sectionCard(title: "排除端口", icon: "eye.slash", subtitle: "始终隐藏的本地端口号") {
                ExcludedPortsEditor(value: anyBinding("ports.excludePorts", fallback: [22]))
            }
        }
    }

    private func toggleRow(_ title: String, detail: String? = nil, key: String) -> some View {
        switchRow(title, detail: detail, isOn: boolBinding(key))
    }

    private func switchRow(_ title: String, detail: String? = nil, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12))
                if let detail, !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(title)
        }
    }

    // MARK: Alerts Tab

    private var alertsSection: some View {
        sectionCard(title: "告警规则", icon: "bell.badge", subtitle: "越过阈值且持续达标时通知一次") {
            AlertsEditor(value: anyBinding("alerts", fallback: []))
        }
    }

    // MARK: Repair & Footer

    private var repairView: some View {
        EmptyStateView(
            icon: "wrench.and.screwdriver",
            title: "配置文件格式异常",
            detail: draft.message.isEmpty ? "无法解析当前 config.json，点击右下角恢复默认设置（原文件将自动备份为 .bak）。" : draft.message
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            statusIndicator
            Spacer(minLength: 6)
            Button("还原") {
                if draft.dirty { confirmReload = true } else { draft.load() }
            }
            .controlSize(.small)
            .disabled(!draft.loaded)

            Button {
                if draft.save() { onSaved() }
            } label: {
                Text(draft.repair ? "恢复默认" : "保存")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .keyboardShortcut("s")
            .disabled(!draft.dirty && !draft.repair)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
    }

    @ViewBuilder
    private var statusIndicator: some View {
        let errorText = [draft.runtimeIssue, draft.message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        if !errorText.isEmpty {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        } else if draft.dirty {
            HStack(spacing: 5) {
                Circle().fill(Color.orange).frame(width: 6, height: 6)
                Text("未保存（⌘S）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if draft.savedBanner {
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
                Text("已保存")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            .transition(.opacity)
        } else {
            EmptyView()
        }
    }

    private func sectionCard<Content: View>(
        title: String,
        icon: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        SurfaceCard(padding: 11, cornerRadius: 10) {
            VStack(alignment: .leading, spacing: 9) {
                SettingsSectionHeader(title: title, icon: icon, subtitle: subtitle)
                content()
            }
        }
    }
}

private struct SettingsSectionHeader: View {
    let title: String
    let icon: String
    let subtitle: String?

    var body: some View {
        HStack(alignment: .center, spacing: 7) {
            SectionIconBadge(icon: icon, tint: .accentColor)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
        }
    }
}

private struct FontWeightSelector: View {
    let currentWeight: MenuBarFontWeight
    let select: (MenuBarFontWeight) -> Void
    @Namespace private var weightNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MenuBarFontWeight.allCases) { weight in
                let active = currentWeight == weight
                Button {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) { select(weight) }
                } label: {
                    Text(weight.title)
                        .font(.system(size: 10.5, weight: weight.swiftUIWeight))
                        .foregroundStyle(active ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background {
                            if active {
                                SegmentSurface(radius: 5.5, selected: true)
                                    .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "menubar-weight-pill", in: weightNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(SegmentSurface(radius: 7.5))
    }
}

private struct PresetTileButton: View {
    let title: String
    let icon: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5.5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(hovered ? Color.accentColor : Color.secondary)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(hovered ? Color.accentColor.opacity(0.1) : Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(hovered ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct LoginItemSetting: View {
    @State private var status: SMAppService.Status = .notRegistered
    @State private var error: String?

    private var isRegistered: Bool {
        status == .enabled || status == .requiresApproval
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                SectionIconBadge(icon: "power", tint: .accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("登录时启动").font(.system(size: 12.5, weight: .semibold))
                    Text("开机自动运行，切换即生效")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(get: { isRegistered }, set: setRegistered))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("登录时启动")
            }

            if status == .requiresApproval {
                HStack(spacing: 8) {
                    Text("需在系统设置中允许")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("打开登录项", action: SMAppService.openSystemSettingsLoginItems)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
        }
        .onAppear(perform: refreshStatus)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStatus()
        }
    }

    private func refreshStatus() {
        let current = SMAppService.mainApp.status
        if status != current { error = nil }
        status = current
    }

    private func setRegistered(_ enabled: Bool) {
        refreshStatus()
        guard enabled != isRegistered else { return }
        let service = SMAppService.mainApp
        error = nil
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
        } catch {
            self.error = "无法更改登录项。\(error.localizedDescription)"
        }
        status = service.status
    }
}

// MARK: - Live Menu Bar Preview (Powered by Real MenuDSL + MenuBarRenderer)

@MainActor
private final class MenuBarPreviewCache: ObservableObject {
    private var lastConfig: Config.Menu?
    private var dsl = MenuDSL(Config.Menu())
    private var buffer: [MenuBarSegment] = []
    private var renderer = MenuBarRenderer(Config.Menu())
    func segments(
        config: Config.Menu,
        values: [String: Double],
        trends: [String: [MetricPoint]],
        previewStress: Bool
    ) -> (renderer: MenuBarRenderer, segments: [MenuBarSegment]) {
        if lastConfig != config {
            lastConfig = config
            dsl = MenuDSL(config)
            renderer = MenuBarRenderer(config)
        }
        var mergedValues = values
        for item in config.items where mergedValues[item.metric] == nil {
            mergedValues[item.metric] = TickerMeta.previewSamples[item.metric]
        }
        if previewStress {
            for (metric, rule) in config.thresholds {
                mergedValues[metric] = rule.crit + max(1, (rule.crit - rule.warn) * 0.25)
            }
        }
        var activeTrends = trends
        for item in config.items where item.sparkline == true {
            if (activeTrends[item.metric]?.count ?? 0) < 2 {
                let base = mergedValues[item.metric] ?? 40
                let pattern: [Double] = [0.65, 0.78, 0.72, 0.90, 0.84, 1.05, 0.96, 1.0]
                activeTrends[item.metric] = pattern.enumerated().map { idx, factor in
                    MetricPoint(timestamp: Double(idx), value: max(0, base * factor), segment: 0)
                }
            }
        }
        dsl.updateSegments(&buffer, values: mergedValues, trends: activeTrends)
        return (renderer, buffer)
    }
}

private struct MenuBarPreviewDrawing: NSViewRepresentable {
    let renderer: MenuBarRenderer
    let segments: [MenuBarSegment]
    let dark: Bool

    final class DrawingView: NSView {
        var renderer: MenuBarRenderer?
        var segments: [MenuBarSegment] = []

        override func draw(_ dirtyRect: NSRect) {
            renderer?.draw(segments, scale: window?.backingScaleFactor ?? 2)
        }
    }

    func makeNSView(context: Context) -> DrawingView { DrawingView() }

    func updateNSView(_ view: DrawingView, context: Context) {
        let appearance: NSAppearance.Name = dark ? .darkAqua : .aqua
        if view.appearance?.name != appearance {
            view.appearance = NSAppearance(named: appearance)
            view.needsDisplay = true
        }
        if view.renderer !== renderer || view.segments != segments {
            view.renderer = renderer
            view.segments = segments
            view.needsDisplay = true
        }
    }
}

private struct MenuBarPreviewCard: View {
    let config: Config.Menu
    @ObservedObject var samples: PreviewSampleModel

    @StateObject private var cache = MenuBarPreviewCache()
    @State private var darkBackdrop = (NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    @State private var previewStress = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let preview = cache.segments(
            config: config,
            values: samples.frame.values,
            trends: samples.frame.trends,
            previewStress: previewStress
        )
        let width = preview.renderer.width
        let totalWidth = width + CGFloat(config.leftPadding + config.rightPadding)
        SurfaceCard(padding: 10, cornerRadius: 10, highlighted: true) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    SectionIconBadge(icon: "eye.fill", tint: .accentColor)
                    Text("菜单栏预览")
                        .font(.system(size: 12.5, weight: .semibold))
                    StatusPill(text: "\(Int(totalWidth.rounded())) pt", color: .secondary)
                    Spacer(minLength: 4)
                    if !config.thresholds.isEmpty {
                        FilterChipButton(title: "告警色", icon: "flame.fill", active: previewStress) {
                            previewStress.toggle()
                        }
                    }
                    HStack(spacing: 2) {
                        ForEach([(true, "moon.fill", "深色背景"), (false, "sun.max.fill", "浅色背景")], id: \.0) { isDark, icon, helpText in
                            let active = darkBackdrop == isDark
                            Button { darkBackdrop = isDark } label: {
                                Image(systemName: icon)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(active ? .primary : .secondary)
                                    .frame(width: 22, height: 20)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(active ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                                            .shadow(color: active ? .black.opacity(0.08) : .clear, radius: 1, y: 0.5)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(helpText)
                        }
                    }
                    .padding(2)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        Spacer(minLength: 10)
                        if width * displayScale <= 16384 {
                            MenuBarPreviewDrawing(renderer: preview.renderer, segments: preview.segments, dark: darkBackdrop)
                                .frame(width: width, height: MenuBarRenderer.barHeight)
                                .padding(.leading, CGFloat(config.leftPadding))
                                .padding(.trailing, CGFloat(config.rightPadding))
                                .frame(height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(darkBackdrop ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
                                )
                        }
                        HStack(spacing: 8) {
                            Image(systemName: "wifi")
                            Image(systemName: "battery.75percent")
                            Text("12:30").monospacedDigit()
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(darkBackdrop ? Color.white.opacity(0.85) : Color.black.opacity(0.82))
                        .padding(.trailing, 10)
                    }
                    .frame(minWidth: 374, minHeight: 28, alignment: .trailing)
                }
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            darkBackdrop
                                ? LinearGradient(colors: [Color(red: 0.13, green: 0.15, blue: 0.20), Color(red: 0.17, green: 0.19, blue: 0.24)], startPoint: .leading, endPoint: .trailing)
                                : LinearGradient(colors: [Color(red: 0.89, green: 0.91, blue: 0.95), Color(red: 0.94, green: 0.95, blue: 0.97)], startPoint: .leading, endPoint: .trailing)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                )
            }
        }
    }
}

// MARK: - Interactive Hotkey Recorder

private struct HotkeyRecorderControl: View {
    @Binding var spec: String
    let onRecordingChanged: (Bool) -> Void
    @State private var recording = false
    @State private var monitor: Any?
    @State private var hint: String?

    private var tokens: [String] {
        guard !spec.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return spec.lowercased().split(separator: "+").map { part in
            switch part.trimmingCharacters(in: .whitespaces) {
            case "ctrl", "control": return "⌃"
            case "opt", "option", "alt": return "⌥"
            case "shift": return "⇧"
            case "cmd", "command": return "⌘"
            case "space": return "Space"
            case "return": return "↩"
            case "tab": return "⇥"
            case "escape": return "⎋"
            case "left": return "←"
            case "right": return "→"
            case "up": return "↑"
            case "down": return "↓"
            default: return part.uppercased()
            }
        }
    }

    private var isValid: Bool {
        spec.isEmpty || HotKeys.parse(spec) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    if recording { stopRecording() } else { startRecording() }
                } label: {
                    HStack(spacing: 5) {
                        if recording {
                            Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                            Text("按下组合键（Esc 取消）")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                        } else if tokens.isEmpty {
                            Text("点击录制快捷键")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(tokens.enumerated()), id: \.offset) { _, badge in
                                Text(badge)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
                            }
                        }
                        Spacer(minLength: 4)
                        Text(recording ? "录制中" : "更改")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(recording ? Color.accentColor.opacity(0.08) : Color(nsColor: .textBackgroundColor).opacity(0.7))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                recording ? Color.accentColor : (!isValid ? Color.red.opacity(0.6) : Color.primary.opacity(0.12)),
                                lineWidth: recording ? 1.25 : 0.75
                            )
                    )
                }
                .buttonStyle(.plain)

                if !spec.isEmpty {
                    Button {
                        stopRecording()
                        spec = ""
                        hint = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("停用全局快捷键")
                }
            }

            if let hint {
                Text(hint).font(.caption).foregroundStyle(.orange)
            } else if !isValid {
                Text("当前快捷键「\(spec)」格式不受支持，请重新录制。").font(.caption).foregroundStyle(.red)
            }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        stopRecording()
        recording = true
        onRecordingChanged(true)
        hint = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape), event.modifierFlags.intersection([.control, .option, .command, .shift]).isEmpty {
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection([.control, .option, .command, .shift])
            guard !flags.isEmpty else {
                hint = "请至少搭配一个修饰键（⌃ ⌥ ⇧ ⌘）"
                return nil
            }
            guard let keyName = Self.keyName(for: event.keyCode) else {
                hint = "此按键暂不支持作为全局快捷键"
                return nil
            }
            var parts: [String] = []
            if flags.contains(.control) { parts.append("ctrl") }
            if flags.contains(.option) { parts.append("opt") }
            if flags.contains(.shift) { parts.append("shift") }
            if flags.contains(.command) { parts.append("cmd") }
            parts.append(keyName)
            let candidate = parts.joined(separator: "+")
            if HotKeys.parse(candidate) != nil {
                spec = candidate
                hint = nil
                stopRecording()
            } else {
                hint = "无法识别组合键 \(candidate)"
            }
            return nil
        }
    }

    private func stopRecording() {
        let wasRecording = recording
        recording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if wasRecording { onRecordingChanged(false) }
    }

    private static let keyNames: [UInt16: String] = [
        UInt16(kVK_ANSI_A): "a", UInt16(kVK_ANSI_B): "b", UInt16(kVK_ANSI_C): "c", UInt16(kVK_ANSI_D): "d",
        UInt16(kVK_ANSI_E): "e", UInt16(kVK_ANSI_F): "f", UInt16(kVK_ANSI_G): "g", UInt16(kVK_ANSI_H): "h",
        UInt16(kVK_ANSI_I): "i", UInt16(kVK_ANSI_J): "j", UInt16(kVK_ANSI_K): "k", UInt16(kVK_ANSI_L): "l",
        UInt16(kVK_ANSI_M): "m", UInt16(kVK_ANSI_N): "n", UInt16(kVK_ANSI_O): "o", UInt16(kVK_ANSI_P): "p",
        UInt16(kVK_ANSI_Q): "q", UInt16(kVK_ANSI_R): "r", UInt16(kVK_ANSI_S): "s", UInt16(kVK_ANSI_T): "t",
        UInt16(kVK_ANSI_U): "u", UInt16(kVK_ANSI_V): "v", UInt16(kVK_ANSI_W): "w", UInt16(kVK_ANSI_X): "x",
        UInt16(kVK_ANSI_Y): "y", UInt16(kVK_ANSI_Z): "z",
        UInt16(kVK_ANSI_0): "0", UInt16(kVK_ANSI_1): "1", UInt16(kVK_ANSI_2): "2", UInt16(kVK_ANSI_3): "3",
        UInt16(kVK_ANSI_4): "4", UInt16(kVK_ANSI_5): "5", UInt16(kVK_ANSI_6): "6", UInt16(kVK_ANSI_7): "7",
        UInt16(kVK_ANSI_8): "8", UInt16(kVK_ANSI_9): "9",
        UInt16(kVK_F1): "f1", UInt16(kVK_F2): "f2", UInt16(kVK_F3): "f3", UInt16(kVK_F4): "f4",
        UInt16(kVK_F5): "f5", UInt16(kVK_F6): "f6", UInt16(kVK_F7): "f7", UInt16(kVK_F8): "f8",
        UInt16(kVK_F9): "f9", UInt16(kVK_F10): "f10", UInt16(kVK_F11): "f11", UInt16(kVK_F12): "f12",
        UInt16(kVK_F13): "f13", UInt16(kVK_F14): "f14", UInt16(kVK_F15): "f15", UInt16(kVK_F16): "f16",
        UInt16(kVK_F17): "f17", UInt16(kVK_F18): "f18", UInt16(kVK_F19): "f19", UInt16(kVK_F20): "f20",
        UInt16(kVK_Space): "space", UInt16(kVK_Return): "return", UInt16(kVK_Tab): "tab",
        UInt16(kVK_LeftArrow): "left", UInt16(kVK_RightArrow): "right", UInt16(kVK_UpArrow): "up", UInt16(kVK_DownArrow): "down",
    ]

    private static func keyName(for code: UInt16) -> String? { keyNames[code] }
}
