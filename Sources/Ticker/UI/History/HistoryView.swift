import AppKit
import CoreText
import SwiftUI
import UniformTypeIdentifiers

final class HistoryModel: ObservableObject {
    var onSelection: ((String, Int) -> Void)?
    @Published var metric = "cpu.usage" { didSet { if metric != oldValue { onSelection?(metric, window) } } }
    @Published var window = 60 { didSet { if window != oldValue { onSelection?(metric, window) } } }
    @Published private(set) var windows = HistoryWindows.defaults
    @Published private(set) var keys: [String] = []
    @Published private(set) var allowedKeySet: Set<String> = []
    @Published var snapshot: HistorySnapshot?

    func configure(_ choices: [Int]) {
        guard choices != windows else { return }
        windows = choices
        if !choices.contains(window) { window = choices[0] }
    }

    func update(_ history: HistorySnapshot) {
        guard metric == history.requested, window == history.window else { return }
        if keys != history.keys {
            keys = history.keys
            allowedKeySet = Set(history.keys)
        }
        snapshot = history
        if metric != history.metric { metric = history.metric }
    }
}

func formattedDuration(_ seconds: Int) -> String {
    L10n.duration(seconds)
}

enum HistoryTextMetrics {
    private static let windowAttrs: CFDictionary = makeFontAttrs(NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold))
    private static let axisAttrs: CFDictionary = makeFontAttrs(NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular))
    @MainActor private static var windowWidths: [String: CGFloat] = [:]
    @MainActor private static var axisWidths: [String: CGFloat] = [:]

    private static func makeFontAttrs(_ font: NSFont) -> CFDictionary {
        var key: UnsafeRawPointer? = UnsafeRawPointer(Unmanaged.passUnretained(kCTFontAttributeName).toOpaque())
        var val: UnsafeRawPointer? = UnsafeRawPointer(Unmanaged.passUnretained(font).toOpaque())
        var kcb = kCFTypeDictionaryKeyCallBacks
        var vcb = kCFTypeDictionaryValueCallBacks
        return CFDictionaryCreate(kCFAllocatorDefault, &key, &val, 1, &kcb, &vcb)!
    }

    @MainActor static func clearCache() {
        windowWidths.removeAll()
        axisWidths.removeAll()
    }

    private static func measure(_ text: String, attrs: CFDictionary) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs)!)
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    @MainActor static func windowPillWidth(_ text: String) -> CGFloat {
        if let cached = windowWidths[text] { return cached }
        let w = measure(text, attrs: windowAttrs) + 14
        if windowWidths.count >= 64 { windowWidths.removeAll(keepingCapacity: true) }
        windowWidths[text] = w
        return w
    }

    @MainActor static func axisLabelWidth(_ text: String) -> CGFloat {
        if let cached = axisWidths[text] { return cached }
        let w = measure(text, attrs: axisAttrs)
        if axisWidths.count >= 128 { axisWidths.removeAll(keepingCapacity: true) }
        axisWidths[text] = w
        return w
    }
}

struct HistoryView: View {
    @ObservedObject var model: HistoryModel
    let originMetric: String?
    let metricNamespace: Namespace.ID
    let onReturnToMetrics: (() -> Void)?
    var windowMode: Bool = false
    @Namespace private var windowNamespace
    @State private var sidebarQuery = ""
    @Environment(\.accessibilityReduceMotion) private var reduced

    private enum WindowBarLayout {
        case inline
        case fullWidth
        case scrollable
    }

    private var windowBarLayout: WindowBarLayout {
        let widths = model.windows.map { HistoryTextMetrics.windowPillWidth(formattedDuration($0)) }
        let gaps = CGFloat(max(0, widths.count - 1)) * 2 + 4
        let total = widths.reduce(0, +) + gaps
        if model.windows.count <= 3 && total <= 172 {
            return .inline
        }
        let maxPill = widths.max() ?? 0
        if model.windows.count <= 6 && (maxPill * CGFloat(model.windows.count) + gaps) <= 384 {
            return .fullWidth
        }
        return .scrollable
    }

    var body: some View {
        if windowMode {
            windowBody
        } else {
            popoverBody
        }
    }

    private var exportableSnapshot: HistorySnapshot? {
        guard let snapshot = model.snapshot,
              snapshot.metric == model.metric,
              snapshot.window == model.window,
              !snapshot.points.isEmpty else { return nil }
        return snapshot
    }

    @inline(never)
    private var popoverBody: AnyView {
        let barLayout = windowBarLayout
        let exportable = exportableSnapshot
        return AnyView(VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if let onReturnToMetrics {
                        returnToOverviewButton(action: onReturnToMetrics)
                    }
                    if !model.keys.isEmpty {
                        CategorizedMetricPicker(
                            label: L("指标"),
                            selection: $model.metric,
                            includeCores: true,
                            allowedKeys: model.allowedKeySet
                        )
                        .equatable()
                        .labelsHidden()
                        .frame(maxWidth: barLayout == .inline ? (onReturnToMetrics != nil ? 142 : 172) : 210)
                    }
                    Spacer(minLength: 4)
                    Button {
                        if let exportable { exportCSV(exportable) }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(TickerButtonStyle())
                    .disabled(exportable == nil)
                    .fixedSize()
                    .help(L("导出当前历史数据为 CSV"))
                    if barLayout == .inline {
                        windowBar(layout: .inline)
                    }
                }

                if barLayout != .inline {
                    windowBar(layout: barLayout)
                }
            }

            plotStage
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
    }

    @inline(never)
    private var windowBody: AnyView {
        AnyView(HStack(spacing: 0) {
            VStack(spacing: 0) {
                searchFieldBar(placeholder: L("筛选指标…"), text: $sidebarQuery, reduced: reduced)
                    .padding(.horizontal, 10)
                    .frame(height: 48)
                Divider().opacity(0.32)
                HistoryMetricSidebar(
                    allowedKeys: model.allowedKeySet,
                    selectedMetric: model.metric,
                    query: sidebarQuery,
                    scrollOnAppear: originMetric != nil,
                    lang: L10n.resolved,
                    reduced: reduced
                ) { nextKey in
                    withAnimation(PanelMotion.tactile(reduced: reduced)) {
                        model.metric = nextKey
                    }
                }
                .equatable()
            }
            .frame(width: 214)
            .frame(maxHeight: .infinity)

            Divider().opacity(0.38)

            VStack(alignment: .leading, spacing: 0) {
                windowTopBar
                    .padding(.horizontal, 18)
                    .frame(height: 48)
                Divider().opacity(0.32)
                plotStage
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
    }

    private var windowModeBarLayout: WindowBarLayout {
        let widths = model.windows.map { HistoryTextMetrics.windowPillWidth(formattedDuration($0)) }
        let gaps = CGFloat(max(0, widths.count - 1)) * 2 + 4
        let total = widths.reduce(0, +) + gaps
        return total <= 430 ? .inline : .scrollable
    }

    @inline(never)
    private var windowTopBar: AnyView {
        let info = MetricFormat.label(model.metric)
        let tint = TickerMeta.metricColor(for: model.metric)
        let barLayout = windowModeBarLayout
        return AnyView(HStack(spacing: 10) {
            if let onReturnToMetrics {
                returnToOverviewButton(action: onReturnToMetrics)
            }

            HStack(spacing: 7) {
                Circle()
                    .fill(tint)
                    .frame(width: 7.5, height: 7.5)
                Text(info.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if info.caption != info.name {
                    Text(info.caption)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                        .lineLimit(1)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            let exportable = exportableSnapshot
            windowBar(layout: barLayout)
                .frame(maxWidth: barLayout == .scrollable ? 420 : nil)

            ActionButton(title: "CSV", icon: "square.and.arrow.up") {
                if let exportable { exportCSV(exportable) }
            }
            .disabled(exportable == nil)
            .fixedSize()
            .help(L("导出当前历史数据为 CSV"))
        })
    }

    @inline(never)
    private var plotStage: AnyView {
        if let snapshot = model.snapshot, snapshot.metric == model.metric, snapshot.window == model.window {
            return AnyView(HistoryPlot(
                snapshot: snapshot,
                matchedFromOverview: originMetric == model.metric,
                metricNamespace: metricNamespace,
                showTitle: !windowMode
            ))
        }
        return AnyView(EmptyStateView(
            icon: "chart.xyaxis.line",
            title: L("正在加载历史采样…"),
            detail: L("正在收集数据点，请稍候")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity))
    }

    @inline(never)
    private func returnToOverviewButton(action: @escaping () -> Void) -> AnyView {
        AnyView(Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10, weight: .semibold))
                Text(L("概览"))
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.12), in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(L("返回概览 (⌘[)"))
        .keyboardShortcut("[", modifiers: .command))
    }

    @inline(never)
    private func windowBar(layout: WindowBarLayout) -> AnyView {
        switch layout {
        case .inline:
            return AnyView(windowButtonsStrip(expand: false)
                .padding(2)
                .background(SegmentSurface(radius: 8))
                .fixedSize(horizontal: true, vertical: false))

        case .fullWidth:
            return AnyView(windowButtonsStrip(expand: true)
                .padding(2)
                .frame(maxWidth: .infinity)
                .background(SegmentSurface(radius: 8)))

        case .scrollable:
            return AnyView(ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    windowButtonsStrip(expand: false)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                }
                .mask(
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 10)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 14)
                    }
                )
                .onChange(of: model.window) { _, next in
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        proxy.scrollTo(next, anchor: .center)
                    }
                }
            }
            .background(SegmentSurface(radius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)))
        }
    }

    @inline(never)
    private func windowButtonsStrip(expand: Bool) -> AnyView {
        AnyView(HStack(spacing: 2) {
            ForEach(model.windows, id: \.self) { seconds in
                let active = model.window == seconds
                Button {
                    withAnimation(PanelMotion.tactile(reduced: reduced)) {
                        model.window = seconds
                    }
                } label: {
                    Text(formattedDuration(seconds))
                        .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(expand ? 0.85 : 1)
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, expand ? 4 : 7)
                        .padding(.vertical, 4)
                        .frame(maxWidth: expand ? .infinity : nil)
                        .fixedSize(horizontal: !expand, vertical: true)
                        .background {
                            if active {
                                SegmentSurface(radius: 6, selected: true)
                                    .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "history-window-pill", in: windowNamespace)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .id(seconds)
            }
        }
        .animation(PanelMotion.tactile(reduced: reduced), value: model.window))
    }

    private func exportCSV(_ snapshot: HistorySnapshot) {
        let panel = NSSavePanel()
        panel.title = L("导出历史数据")
        panel.allowedContentTypes = [.commaSeparatedText]
        let safeMetric = snapshot.metric.replacingOccurrences(of: ".", with: "-")
        panel.nameFieldStringValue = "ticker-\(safeMetric)-\(snapshot.window)s.csv"
        panel.canCreateDirectories = true

        let writeFile: (URL) -> Void = { url in
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            var csv = "timestamp,metric,value,min,max\n"
            csv.reserveCapacity(snapshot.points.count * 52)
            for p in snapshot.points {
                let wall = snapshot.wallTimestamp - (snapshot.timestamp - p.timestamp)
                let ts = iso.string(from: Date(timeIntervalSince1970: wall))
                csv += "\(ts),\(snapshot.metric),\(p.value),\(p.min),\(p.max)\n"
            }
            try? csv.write(to: url, atomically: true, encoding: .utf8)
        }

        if let hostWindow = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.level != .statusBar }) {
            panel.beginSheetModal(for: hostWindow) { response in
                if response == .OK, let url = panel.url { writeFile(url) }
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            if panel.runModal() == .OK, let url = panel.url { writeFile(url) }
        }
    }

}

// MARK: - Window-Mode Categorized Metric Sidebar

private struct HistoryMetricSidebar: View, Equatable {
    let allowedKeys: Set<String>
    let selectedMetric: String
    let query: String
    let scrollOnAppear: Bool
    let lang: AppLanguage.Resolved
    let reduced: Bool
    let onSelect: (String) -> Void

    @State private var showCores = false
    @State private var hoverTracker = ScrollRowHoverTracker()
    @Namespace private var sidebarNamespace

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.allowedKeys == rhs.allowedKeys
            && lhs.selectedMetric == rhs.selectedMetric
            && lhs.query == rhs.query
            && lhs.scrollOnAppear == rhs.scrollOnAppear
            && lhs.lang == rhs.lang
            && lhs.reduced == rhs.reduced
    }

    private struct SectionModel: Identifiable {
        let id: String
        let title: String
        let icon: String
        let primaryKeys: [String]
        let coreKeys: [String]
    }

    private func matches(_ key: String, trimmedQuery: String) -> Bool {
        if trimmedQuery.isEmpty { return true }
        let label = MetricFormat.label(key)
        return label.name.localizedCaseInsensitiveContains(trimmedQuery)
            || label.caption.localizedCaseInsensitiveContains(trimmedQuery)
            || key.localizedCaseInsensitiveContains(trimmedQuery)
    }

    private func buildSections(trimmedQuery: String) -> [SectionModel] {
        let baseGroups = TickerMeta.metricGroups(includeCores: true)
        var sections: [SectionModel] = []
        var groupedKeys = Set<String>()

        for g in baseGroups {
            var primaries: [String] = []
            var cores: [String] = []
            for key in g.keys {
                guard !MetricsStore.isStaticMetadataKey(key) else { continue }
                let included = allowedKeys.isEmpty || allowedKeys.contains(key) || key == selectedMetric
                guard included else { continue }
                groupedKeys.insert(key)
                guard matches(key, trimmedQuery: trimmedQuery) else { continue }
                if key.hasPrefix("cpu.core.") {
                    cores.append(key)
                } else {
                    primaries.append(key)
                }
            }
            if !primaries.isEmpty || !cores.isEmpty {
                sections.append(SectionModel(id: g.id, title: g.title, icon: g.icon, primaryKeys: primaries, coreKeys: cores))
            }
        }

        var extras: [String] = []
        for key in allowedKeys.sorted() where !groupedKeys.contains(key) && !MetricsStore.isStaticMetadataKey(key) {
            if matches(key, trimmedQuery: trimmedQuery) { extras.append(key) }
        }
        if !selectedMetric.isEmpty && !groupedKeys.contains(selectedMetric) && !extras.contains(selectedMetric)
            && !MetricsStore.isStaticMetadataKey(selectedMetric)
            && matches(selectedMetric, trimmedQuery: trimmedQuery) {
            extras.append(selectedMetric)
        }
        if !extras.isEmpty {
            sections.append(SectionModel(id: "other", title: L("其他"), icon: "ellipsis.circle", primaryKeys: extras, coreKeys: []))
        }
        return sections
    }

    private enum SidebarItem: Identifiable {
        case header(id: String, title: String, icon: String, first: Bool)
        case metric(key: String, title: String, tint: Color, indented: Bool)
        case coresToggle(sectionID: String, count: Int)

        var id: String {
            switch self {
            case .header(let id, _, _, _): return "hdr:\(id)"
            case .metric(let key, _, _, _): return key
            case .coresToggle(let id, _): return "cores:\(id)"
            }
        }
    }

    private func buildItems(trimmedQuery: String, coresOpen: Bool) -> [SidebarItem] {
        let sections = buildSections(trimmedQuery: trimmedQuery)
        var out: [SidebarItem] = []
        out.reserveCapacity(64)
        for (idx, section) in sections.enumerated() {
            out.append(.header(id: section.id, title: section.title, icon: section.icon, first: idx == 0))
            for key in section.primaryKeys {
                out.append(.metric(key: key, title: MetricFormat.label(key).name, tint: TickerMeta.metricColor(for: key), indented: false))
            }
            if !section.coreKeys.isEmpty {
                out.append(.coresToggle(sectionID: section.id, count: section.coreKeys.count))
                if coresOpen {
                    for key in section.coreKeys {
                        out.append(.metric(key: key, title: MetricFormat.label(key).name, tint: TickerMeta.metricColor(for: key), indented: true))
                    }
                }
            }
        }
        return out
    }

    @inline(never)
    var body: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let coresOpen = showCores || !trimmed.isEmpty
        let items = buildItems(trimmedQuery: trimmed, coresOpen: coresOpen)
        let hasActiveCoreCollapsed = !coresOpen && selectedMetric.hasPrefix("cpu.core.")

        if items.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(.tertiary)
                Text(L("未找到匹配指标"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                AnyView(ScrollView {
                    AnyView(LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(items) { item in
                            switch item {
                            case .header(_, let title, let icon, let first):
                                HStack(spacing: 6) {
                                    Image(systemName: icon)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 15, alignment: .center)
                                    Text(title)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(Color.primary.opacity(0.84))
                                }
                                .padding(.leading, 6)
                                .padding(.trailing, 8)
                                .padding(.top, first ? 0 : 12)
                                .padding(.bottom, 3)

                            case .metric(let key, let title, let tint, let indented):
                                HistorySidebarRow(
                                    key: key,
                                    title: title,
                                    tint: tint,
                                    active: selectedMetric == key,
                                    indented: indented,
                                    reduced: reduced,
                                    sidebarNamespace: sidebarNamespace,
                                    hoverTracker: hoverTracker,
                                    onSelect: { selectedKey in
                                        withAnimation(PanelMotion.tactile(reduced: reduced)) {
                                            onSelect(selectedKey)
                                        }
                                    }
                                )
                                .equatable()
                                .id(key)

                            case .coresToggle(_, let count):
                                Button {
                                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                                        showCores.toggle()
                                    }
                                } label: {
                                    AnyView(HStack(spacing: 6) {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 8.5, weight: .semibold))
                                            .foregroundStyle(hasActiveCoreCollapsed ? Color.accentColor : Color.secondary.opacity(0.65))
                                            .rotationEffect(.degrees(coresOpen ? 90 : 0))
                                            .frame(width: 12, alignment: .center)
                                        Text(L("单核占用 (%d)", count))
                                            .font(.system(size: 11.5, weight: hasActiveCoreCollapsed ? .semibold : .medium))
                                            .foregroundStyle(hasActiveCoreCollapsed ? Color.primary : Color.secondary)
                                        Spacer(minLength: 0)
                                    })
                                    .padding(.leading, 14)
                                    .padding(.trailing, 8)
                                    .padding(.vertical, 5)
                                    .background {
                                        if hasActiveCoreCollapsed {
                                            RoundedCardSurface(radius: 6.5, fill: Color.accentColor.opacity(0.14), stroke: Color.accentColor.opacity(0.28), lineWidth: 0.6)
                                                .matchedGeometryEffect(id: "history-sidebar-pill", in: sidebarNamespace)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    })
                    .padding(.horizontal, 10)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .trackScrollActivity(hoverTracker)
                })
                .onAppear {
                    let expandingCores = selectedMetric.hasPrefix("cpu.core.") && !showCores
                    if expandingCores { showCores = true }
                    if scrollOnAppear {
                        let target = selectedMetric
                        if expandingCores {
                            DispatchQueue.main.async {
                                proxy.scrollTo(target, anchor: .center)
                            }
                        } else {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
                .onChange(of: selectedMetric) { _, next in
                    if next.hasPrefix("cpu.core.") { showCores = true }
                }
            }
        }
    }
}

private struct HistorySidebarRow: View, Equatable {
    let key: String
    let title: String
    let tint: Color
    let active: Bool
    let indented: Bool
    let reduced: Bool
    let sidebarNamespace: Namespace.ID
    let hoverTracker: ScrollRowHoverTracker
    let onSelect: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key && lhs.title == rhs.title && lhs.active == rhs.active
            && lhs.indented == rhs.indented && lhs.reduced == rhs.reduced
    }

    @State private var hovered = false

    var body: some View {
        let isHovered = hovered && !active
        let titleColor: Color = active ? .primary : (isHovered ? .primary.opacity(0.9) : .secondary)
        Button {
            onSelect(key)
        } label: {
            AnyView(HStack(spacing: 6) {
                Circle()
                    .fill(tint.opacity(active ? 1.0 : 0.72))
                    .frame(width: 5, height: 5)
                    .frame(width: 12, alignment: .center)
                Text(title)
                    .font(.system(size: indented ? 11 : 11.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            })
            .padding(.leading, indented ? 26 : 14)
            .padding(.trailing, 8)
            .padding(.vertical, 5)
            .background {
                if active {
                    RoundedCardSurface(radius: 6.5, fill: Color.accentColor.opacity(0.14), stroke: Color.accentColor.opacity(0.28), lineWidth: 0.6)
                        .matchedGeometryEffect(id: "history-sidebar-pill", in: sidebarNamespace)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                }
            }
            .animation(PanelMotion.micro(reduced: reduced), value: isHovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onScrollRowHover(hoverTracker, id: key, isHovered: $hovered)
    }
}
