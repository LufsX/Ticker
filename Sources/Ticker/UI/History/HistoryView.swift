import AppKit
import CoreText
import SwiftUI
import UniformTypeIdentifiers

enum HistoryChartTransition: Equatable {
    case metric(direction: Int)
    case window(zoomOut: Bool)
    case overlay
}

final class HistoryModel: ObservableObject {
    var onSelection: ((String, Int) -> Void)?
    var onOverlaySelection: ((String?, Int) -> Void)?
    var onPauseChange: ((Bool) -> Void)?

    private var lastNotifiedOverlay: String?
    private(set) var lastTransition: HistoryChartTransition = .overlay

    @Published var metric = "cpu.usage" {
        didSet {
            guard metric != oldValue else { return }
            if overlayMetric == metric {
                overlayMetric = nil
            }
            onSelection?(metric, window)
        }
    }
    @Published var window = 60 {
        didSet {
            guard window != oldValue else { return }
            onSelection?(metric, window)
            if let overlayMetric {
                onOverlaySelection?(overlayMetric, window)
            }
        }
    }
    @Published var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            onPauseChange?(isPaused)
        }
    }
    @Published var overlayMetric: String? = nil {
        didSet {
            if let next = overlayMetric, next == metric || next.isEmpty {
                overlayMetric = nil
                return
            }
            guard overlayMetric != oldValue else { return }
            if overlayMetric == nil {
                if overlaySnapshot != nil {
                    lastTransition = .overlay
                    overlaySnapshot = nil
                }
            }
            if overlayMetric != lastNotifiedOverlay {
                lastNotifiedOverlay = overlayMetric
                onOverlaySelection?(overlayMetric, window)
            }
        }
    }
    private var cachedWindowLayouts: (options: [Int], language: AppLanguage.Resolved, popover: WindowBarLayout, window: WindowBarLayout)?

    @MainActor fileprivate func windowBarLayouts() -> (popover: WindowBarLayout, window: WindowBarLayout) {
        let language = L10n.resolved
        if let cachedWindowLayouts, cachedWindowLayouts.options == windows, cachedWindowLayouts.language == language {
            return (cachedWindowLayouts.popover, cachedWindowLayouts.window)
        }
        var total = CGFloat(max(0, windows.count - 1)) * 2 + 4
        let gaps = total
        var widest: CGFloat = 0
        for seconds in windows {
            let width = HistoryTextMetrics.windowPillWidth(L10n.duration(seconds))
            total += width
            widest = max(widest, width)
        }
        let popover: WindowBarLayout
        if windows.count <= 3 && total <= 148 { popover = .inline }
        else if windows.count <= 6 && widest * CGFloat(windows.count) + gaps <= 384 { popover = .fullWidth }
        else { popover = .scrollable }
        let window: WindowBarLayout = total <= 260 ? .inline : .scrollable
        cachedWindowLayouts = (windows, language, popover, window)
        return (popover, window)
    }

    @Published private(set) var windows = HistoryWindows.defaults
    @Published private(set) var keys: [String] = []
    @Published private(set) var allowedKeySet: Set<String> = []
    @Published var snapshot: HistorySnapshot? {
        didSet {
            if snapshot == nil && overlaySnapshot != nil {
                overlaySnapshot = nil
            }
        }
    }
    @Published private(set) var overlaySnapshot: HistorySnapshot?

    func configure(_ choices: [Int]) {
        guard choices != windows else { return }
        windows = choices
        if !choices.contains(window) { window = choices[0] }
    }

    private static func metricOrder(_ key: String) -> Int {
        var idx = 0
        for group in TickerMeta.metricGroups(includeCores: true) {
            for k in group.keys {
                if k == key { return idx }
                idx += 1
            }
        }
        return idx
    }

    func update(_ history: HistorySnapshot, forced: Bool = false) {
        guard metric == history.requested, window == history.window else { return }
        let hasMatchingSnapshot = snapshot.map {
            ($0.requested == history.requested || $0.metric == history.metric) && $0.window == history.window
        } ?? false
        if isPaused && !forced && hasMatchingSnapshot {
            return
        }
        if keys != history.keys {
            keys = history.keys
            allowedKeySet = Set(history.keys)
        }
        if let prev = snapshot {
            if prev.metric != history.metric {
                let prevOrd = Self.metricOrder(prev.metric)
                let nextOrd = Self.metricOrder(history.metric)
                let dir = prevOrd != nextOrd ? (nextOrd > prevOrd ? 1 : -1) : (history.metric >= prev.metric ? 1 : -1)
                lastTransition = .metric(direction: dir)
            } else if prev.window != history.window {
                lastTransition = .window(zoomOut: history.window > prev.window)
            }
        }
        snapshot = history
        if metric != history.metric { metric = history.metric }
    }

    func updateOverlay(_ history: HistorySnapshot?, forced: Bool = false) {
        guard let history else {
            if overlaySnapshot != nil {
                lastTransition = .overlay
                overlaySnapshot = nil
            }
            return
        }
        guard let activeOverlay = overlayMetric,
              window == history.window else { return }
        if history.metric != activeOverlay {
            // Unavailable overlay metric fell back to another series in MetricsStore; clear rather than plot the wrong metric.
            if history.requested == activeOverlay, overlaySnapshot != nil {
                lastTransition = .overlay
                overlaySnapshot = nil
            }
            return
        }
        let hasMatchingOverlay = overlaySnapshot.map {
            $0.metric == history.metric && $0.window == history.window
        } ?? false
        if isPaused && !forced && hasMatchingOverlay {
            return
        }
        if overlaySnapshot?.metric != history.metric {
            lastTransition = .overlay
        }
        overlaySnapshot = history
    }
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
    @ViewState private var sidebarQuery = ""
    @ViewState private var exportError: String?
    @ViewState private var exportErrorTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Group {
            if windowMode {
                windowBody
            } else {
                popoverBody
            }
        }
        .onDisappear {
            exportErrorTask?.cancel()
            exportErrorTask = nil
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
        let barLayout = model.windowBarLayouts().popover
        let exportable = exportableSnapshot
        return erasedVStack(alignment: .leading, spacing: 10) {
            erasedVStack(alignment: .leading, spacing: 8) {
                erasedHStack(spacing: 6) {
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
                        .erasedFlexFrame(maxWidth: barLayout == .inline ? (onReturnToMetrics != nil ? 142 : 172) : 210)
                    }
                    Spacer(minLength: 4)
                    HistoryPauseButton(isPaused: $model.isPaused, reduced: reduced)
                    Button {
                        if let exportable { exportCSV(exportable) }
                    } label: {
                        uiIcon("square.and.arrow.up", size: 11, weight: .medium)
                    }
                    .buttonStyle(TickerButtonStyle())
                    .erasedDisabled(exportable == nil)
                    .erasedFixedSize()
                    .erasedHelp(L("导出当前历史数据为 CSV"))
                    if barLayout == .inline {
                        windowBar(layout: .inline)
                    }
                }

                if barLayout != .inline {
                    windowBar(layout: barLayout)
                }
            }

            exportErrorBanner()

            plotStage
        }
        .erasedMotion(.quick, reduced: reduced, value: exportError != nil)
        .erasedPadding(12)
        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @inline(never)
    private var windowBody: AnyView {
        erasedHStack(spacing: 0) {
            erasedVStack(spacing: 0) {
                searchFieldBar(placeholder: L("筛选指标…"), text: $sidebarQuery, reduced: reduced)
                    .erasedPadding(.horizontal, 10)
                    .erasedFrame(height: 48)
                uiDivider(0.32)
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
            .erasedFrame(width: 214)
            .erasedFlexFrame(maxHeight: .infinity)

            uiDivider(0.38)

            erasedVStack(alignment: .leading, spacing: 0) {
                windowTopBar
                    .erasedPadding(.horizontal, 18)
                    .erasedFrame(height: 48)
                uiDivider(0.32)
                exportErrorBanner(hPad: 18, topPad: 10)
                plotStage
                    .padding(horizontal: 18, vertical: 12)
            }
            .erasedMotion(.quick, reduced: reduced, value: exportError != nil)
            .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @inline(never)
    private var windowTopBar: AnyView {
        let displayedMetric = model.snapshot?.metric ?? model.metric
        let info = MetricFormat.label(displayedMetric)
        let tint = TickerMeta.metricColor(for: displayedMetric)
        let barLayout = model.windowBarLayouts().window
        return erasedHStack(spacing: 8) {
            if let onReturnToMetrics {
                returnToOverviewButton(action: onReturnToMetrics)
            }

            erasedHStack(spacing: 7) {
                uiDot(tint, size: 7.5)
                    .erasedMotion(.standard, reduced: reduced, value: displayedMetric)
                erasedHStack(spacing: 7) {
                    uiText(info.name, size: 14, weight: .semibold, style: .primary, lineLimit: 1)
                    if info.caption != info.name {
                        uiText(info.caption, size: 10, weight: .medium, design: .monospaced, style: .secondary, lineLimit: 1)
                            .padding(horizontal: 5.5, vertical: 1.5)
                            .erasedRoundedFill(primaryInk(0.055), radius: 4.5)
                    }
                }
                .id(displayedMetric)
                .erasedTransition(reduced ? .opacity : .asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 3)),
                    removal: .opacity
                ))
            }
            .erasedMotion(.quick, reduced: reduced, value: displayedMetric)
            .layoutPriority(1)

            Spacer(minLength: 6)

            let exportable = exportableSnapshot
            HistoryOverlayPickerControl(
                metric: model.metric,
                overlayMetric: model.overlayMetric,
                allowedKeySet: model.allowedKeySet,
                reduced: reduced,
                language: L10n.resolved,
                onSelect: { next in
                    withAnimation(PanelMotion.tactile(reduced: reduced)) {
                        model.overlayMetric = next
                    }
                }
            )
            .equatable()

            HistoryPauseButton(isPaused: $model.isPaused, reduced: reduced)

            windowBar(layout: barLayout)
                .erasedFlexFrame(maxWidth: barLayout == .scrollable ? 260 : nil)

            ActionButton(title: "CSV", icon: "square.and.arrow.up") {
                if let exportable { exportCSV(exportable) }
            }
            .erasedDisabled(exportable == nil)
            .erasedFixedSize()
            .erasedHelp(L("导出当前历史数据为 CSV"))
        }
    }

    @inline(never)
    private func exportErrorBanner(hPad: CGFloat = 0, topPad: CGFloat = 0) -> AnyView {
        erasedGroup {
            if let exportError {
                IssueBanner(message: exportError, actionTitle: L("关闭"), action: dismissExportError)
                    .padding(horizontal: hPad, top: topPad)
                    .erasedTransition(.badge, reduced: reduced)
            }
        }
    }

    @inline(never)
    private var plotStage: AnyView {
        let snapshot = model.snapshot
        return erasedZStack {
            if let snapshot {
                let activeOverlay = windowMode ? model.overlayMetric : nil
                let activeOverlaySnap = windowMode ? model.overlaySnapshot : nil
                HistoryPlot(
                    snapshot: snapshot,
                    matchedFromOverview: originMetric == snapshot.metric,
                    metricNamespace: metricNamespace,
                    showTitle: !windowMode,
                    isPaused: model.isPaused,
                    overlayMetric: activeOverlay,
                    overlaySnapshot: activeOverlaySnap,
                    switchKind: model.lastTransition
                )
                .erasedTransition()
            } else {
                EmptyStateView(
                    icon: "chart.xyaxis.line",
                    title: L("正在加载历史数据…"),
                    detail: L("正在读取本地记录")
                )
                .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
                .erasedTransition()
            }
        }
        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
        .erasedMotion(.standard, reduced: reduced, value: snapshot == nil)
    }

    @inline(never)
    private func returnToOverviewButton(action: @escaping () -> Void) -> AnyView {
        AnyView(erasedPlainButton(action: action) {
            erasedHStack(spacing: 3) {
                uiIcon("chevron.left", size: 10, weight: .semibold, color: .accentColor)
                uiText(L("概览"), size: 11.5, weight: .medium, color: .accentColor)
            }
            .padding(horizontal: 7, vertical: 4)
            .erasedCapsuleSurface(fill: accentInk(0.12))
        }
        .erasedFixedSize()
        .erasedHelp(L("返回概览 (⌘[)"))
        .keyboardShortcut("[", modifiers: .command))
    }

    private func windowBar(layout: WindowBarLayout) -> some View {
        HistoryWindowBar(windows: model.windows, selected: model.window, language: L10n.resolved,
                         layout: layout, select: { [model] in model.window = $0 }).equatable()
    }

    private func exportCSV(_ snapshot: HistorySnapshot) {
        let panel = NSSavePanel()
        panel.title = L("导出历史数据")
        panel.allowedContentTypes = [.commaSeparatedText]
        let safeMetric = snapshot.metric.replacingOccurrences(of: ".", with: "-")
        panel.nameFieldStringValue = "ticker-\(safeMetric)-\(snapshot.window)s.csv"
        panel.canCreateDirectories = true

        let writeFile: (URL) -> Void = { url in
            Task.detached(priority: .utility) {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime]
                var tsCache: [Int64: String] = [:]
                let totalRows = snapshot.points.count + snapshot.subSeries.reduce(0) { $0 + $1.points.count }
                var csv = "timestamp,metric,value,min,max\n"
                csv.reserveCapacity(totalRows * 52)
                func appendRows(_ metric: String, _ points: [MetricPoint]) {
                    for p in points {
                        let wall = snapshot.wallTimestamp - (snapshot.timestamp - p.timestamp)
                        let secKey = Int64(wall.rounded())
                        let ts: String
                        if let hit = tsCache[secKey] {
                            ts = hit
                        } else {
                            let formatted = iso.string(from: Date(timeIntervalSince1970: Double(secKey)))
                            tsCache[secKey] = formatted
                            ts = formatted
                        }
                        csv += "\(ts),\(metric),\(p.value),\(p.min),\(p.max)\n"
                    }
                }
                appendRows(snapshot.metric, snapshot.points)
                for sub in snapshot.subSeries {
                    appendRows(sub.key, sub.points)
                }
                do {
                    try csv.write(to: url, atomically: true, encoding: .utf8)
                    await MainActor.run { dismissExportError() }
                } catch {
                    let msg = error.localizedDescription
                    await MainActor.run { showExportError(L("导出 CSV 失败：%@", msg)) }
                }
            }
        }

        presentModalPanel(panel) {
            if let url = panel.url { writeFile(url) }
        }
    }

    private func showExportError(_ message: String) {
        exportErrorTask?.cancel()
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            exportError = message
        }
        exportErrorTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            dismissExportError()
        }
    }

    private func dismissExportError() {
        exportErrorTask?.cancel()
        exportErrorTask = nil
        if exportError != nil {
            withAnimation(PanelMotion.quick(reduced: reduced)) {
                exportError = nil
            }
        }
    }

}

private struct HistoryPauseButton: View {
    @Binding var isPaused: Bool
    let reduced: Bool
    @ViewState private var hovered = false

    @inline(never)
    var body: AnyView {
        erasedTactileButton(scale: 0.97) {
            withAnimation(PanelMotion.tactile(reduced: reduced)) {
                isPaused.toggle()
            }
        } label: {
            Image(systemName: isPaused ? "play.fill" : "pause.fill")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isPaused ? Color.orange : (hovered ? .primary : .secondary))
                .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                .erasedFrame(width: 28, height: 22)
                .controlSurface(
                    radius: 5.5,
                    fill: isPaused
                        ? Color.orange.opacity(hovered ? 0.22 : 0.14)
                        : Color(nsColor: .controlBackgroundColor).opacity(hovered ? 0.96 : 0.82),
                    stroke: isPaused
                        ? Color.orange.opacity(hovered ? 0.48 : 0.34)
                        : primaryInk(hovered ? 0.20 : 0.12),
                    tint: isPaused ? Color.orange.opacity(0.16) : nil
                )
                .erasedMotion(.micro, reduced: reduced, value: hovered)
                .erasedMotion(.quick, reduced: reduced, value: isPaused)
                .erasedContentRect()
        }
        .erasedFixedSize()
        .erasedOnHover { hovered = $0 }
        .erasedHelp(isPaused ? L("恢复自动刷新") : L("暂停自动刷新"))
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

    @ViewState private var showCores = false
    @ViewState private var hoverTracker = ScrollRowHoverTracker()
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
        TickerMeta.filteredMetricGroups(
            includeCores: true,
            allowedKeys: allowedKeys.isEmpty ? nil : allowedKeys,
            alwaysInclude: selectedMetric.isEmpty ? nil : selectedMetric,
            excludeStaticMetadata: true,
            matching: { matches($0, trimmedQuery: trimmedQuery) }
        ).map { g in
            var primaries: [String] = []
            var cores: [String] = []
            for key in g.keys {
                if key.hasPrefix("cpu.core.") { cores.append(key) } else { primaries.append(key) }
            }
            return SectionModel(id: g.id, title: g.title, icon: g.icon, primaryKeys: primaries, coreKeys: cores)
        }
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
    private func sidebarItemView(_ item: SidebarItem, coresOpen: Bool, hasActiveCoreCollapsed: Bool) -> AnyView {
        switch item {
        case .header(_, let title, let icon, let first):
            return erasedHStack(spacing: 6) {
                uiIcon(icon, size: 11.5, weight: .semibold, style: .secondary)
                    .erasedFrame(width: 15, alignment: .center)
                uiText(title, size: 12.5, weight: .semibold, color: primaryInk(0.84))
            }
            .erasedPadding(top: first ? 0 : 12, leading: 6, bottom: 3, trailing: 8)

        case .metric(let key, let title, let tint, let indented):
            return AnyView(HistorySidebarRow(
                key: key,
                title: title,
                tint: tint,
                active: selectedMetric == key,
                indented: indented,
                reduced: reduced,
                sidebarNamespace: sidebarNamespace,
                onSelect: { selectedKey in
                    withAnimation(PanelMotion.tactile(reduced: reduced)) {
                        onSelect(selectedKey)
                    }
                }
            )
            .equatable()
            .id(key))

        case .coresToggle(_, let count):
            return erasedPlainButton {
                withAnimation(PanelMotion.snappy(reduced: reduced)) {
                    showCores.toggle()
                }
            } label: {
                erasedHStack(spacing: 6) {
                    uiIcon("chevron.right", size: 8.5, weight: .semibold, color: hasActiveCoreCollapsed ? Color.accentColor : Color.secondary.opacity(0.65))
                        .rotationEffect(.degrees(coresOpen ? 90 : 0))
                        .erasedFrame(width: 12, alignment: .center)
                    uiText(L("单核占用 (%d)", count), size: 11.5, weight: hasActiveCoreCollapsed ? .semibold : .medium, color: hasActiveCoreCollapsed ? .primary : .secondary)
                    Spacer(minLength: 0)
                }
                .erasedPadding(top: 5, leading: 14, bottom: 5, trailing: 8)
                .background {
                    if hasActiveCoreCollapsed {
                        selectionSurface(radius: 6.5)
                            .matchedGeometryEffect(id: "history-sidebar-pill", in: sidebarNamespace)
                    }
                }
                .erasedContentRect()
            }
        }
    }

    @inline(never)
    var body: AnyView {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let coresOpen = showCores || !trimmed.isEmpty
        let items = buildItems(trimmedQuery: trimmed, coresOpen: coresOpen)
        let hasActiveCoreCollapsed = !coresOpen && selectedMetric.hasPrefix("cpu.core.")

        return erasedZStack {
            if items.isEmpty {
                erasedVStack(spacing: 6) {
                    uiIcon("magnifyingglass", size: 18, weight: .light, style: .tertiary)
                    uiText(L("未找到匹配指标"), size: 11.5, style: .secondary)
                }
                .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
                .erasedTransition()
            } else {
                ScrollViewReader { proxy in
                    AnyView(ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(items) { item in
                                sidebarItemView(item, coresOpen: coresOpen, hasActiveCoreCollapsed: hasActiveCoreCollapsed)
                            }
                        }
                        .erasedMotion(.reorder, reduced: reduced, value: trimmed)
                        .erasedMotion(.snappy, reduced: reduced, value: coresOpen)
                        .padding(horizontal: 10, vertical: 12)
                        .erasedFlexFrame(maxWidth: .infinity, alignment: .topLeading)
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
                .erasedTransition()
            }
        }
        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
        .erasedMotion(.quick, reduced: reduced, value: items.isEmpty)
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
    let onSelect: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key && lhs.title == rhs.title && lhs.active == rhs.active
            && lhs.indented == rhs.indented && lhs.reduced == rhs.reduced
    }

    @ViewState private var hovered = false

    @inline(never)
    var body: AnyView {
        let isHovered = hovered && !active
        let titleColor: Color = active ? .primary : (isHovered ? primaryInk(0.9) : .secondary)
        return AnyView(erasedPlainButton {
            onSelect(key)
        } label: {
            erasedHStack(spacing: 6) {
                uiDot(tint.opacity(active ? 1.0 : 0.72), size: 5)
                    .erasedFrame(width: 12, alignment: .center)
                uiText(title, size: indented ? 11 : 11.5, weight: active ? .semibold : .regular, color: titleColor, lineLimit: 1, truncation: .tail)
                Spacer(minLength: 0)
            }
            .erasedPadding(top: 5, leading: indented ? 26 : 14, bottom: 5, trailing: 8)
            .background {
                if active {
                    selectionSurface(radius: 6.5)
                        .matchedGeometryEffect(id: "history-sidebar-pill", in: sidebarNamespace)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(primaryInk(0.045))
                }
            }
            .erasedMotion(.micro, reduced: reduced, value: isHovered)
            .erasedContentRect()
        }
        .onEnvironmentScrollHover(id: key, isHovered: $hovered))
    }
}

private enum WindowBarLayout { case inline, fullWidth, scrollable }

private struct HistoryWindowBar: View, Equatable {
    let windows: [Int]
    let selected: Int
    let language: AppLanguage.Resolved
    let layout: WindowBarLayout
    let select: (Int) -> Void
    @Namespace private var windowNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.windows == rhs.windows && lhs.selected == rhs.selected && lhs.language == rhs.language && lhs.layout == rhs.layout
    }

    @inline(never)
    var body: AnyView {
        switch layout {
        case .inline:
            return windowButtonsStrip(expand: false)
                .erasedPadding(2)
                .background(SegmentSurface(radius: 8))
                .erasedFixedSize(horizontal: true, vertical: false)

        case .fullWidth:
            return AnyView(windowButtonsStrip(expand: true)
                .erasedPadding(2)
                .erasedFlexFrame(maxWidth: .infinity)
                .background(SegmentSurface(radius: 8)))

        case .scrollable:
            return AnyView(ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    windowButtonsStrip(expand: false)
                        .padding(horizontal: 6, vertical: 2)
                }
                .mask(
                    erasedHStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .erasedFrame(width: 10)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .erasedFrame(width: 14)
                    }
                )
                .onChange(of: selected) { _, next in
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        proxy.scrollTo(next)
                    }
                }
            }
            .background(SegmentSurface(radius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)))
        }
    }

    @inline(never)
    private func windowButtonsStrip(expand: Bool) -> AnyView {
        erasedHStack(spacing: 2) {
            ForEach(windows, id: \.self) { seconds in
                let active = selected == seconds
                erasedPlainButton {
                    withAnimation(PanelMotion.tactile(reduced: reduced)) {
                        select(seconds)
                    }
                } label: {
                    uiText(
                        L10n.duration(seconds),
                        size: 10.5,
                        weight: active ? .semibold : .medium,
                        color: active ? .primary : .secondary,
                        monospacedDigit: true,
                        lineLimit: 1,
                        minScale: expand ? 0.85 : 1
                    )
                    .padding(horizontal: expand ? 4 : 7, vertical: 2.5)
                    .erasedFlexFrame(maxWidth: expand ? .infinity : nil)
                    .erasedFixedSize(horizontal: !expand, vertical: true)
                    .background {
                        if active {
                            SegmentSurface(radius: 6, selected: true)
                                .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5)
                                .matchedGeometryEffect(id: "history-window-pill", in: windowNamespace)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .id(seconds)
            }
        }
        .erasedMotion(.tactile, reduced: reduced, value: selected)
    }
}

private struct HistoryOverlayPickerControl: View, Equatable {
    let metric: String
    let overlayMetric: String?
    let allowedKeySet: Set<String>
    let reduced: Bool
    let language: AppLanguage.Resolved
    let onSelect: (String?) -> Void

    @ViewState private var overlayHovered = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.metric == rhs.metric
            && lhs.overlayMetric == rhs.overlayMetric
            && lhs.allowedKeySet == rhs.allowedKeySet
            && lhs.reduced == rhs.reduced
            && lhs.language == rhs.language
    }

    private static let overlaySuggestionTable = """
    temp.*:fan.rpm power.total cpu.power cpu.usage
    fan.rpm:fan.target temp.cpu temp.gpu power.total
    fan.target:fan.rpm temp.cpu temp.gpu power.total
    fan.*:fan.rpm temp.cpu temp.soc power.total
    power.total|cpu.power|dram.power|battery.systemLoad:cpu.freq temp.cpu cpu.usage gpu.power
    gpu.power|ane.power:gpu.freq gpu.usage temp.gpu power.total
    cpu.mPct.s:cpu.usage.s cpu.busyMHz.s cpu.freq.s cpu.mPct
    cpu.mPct.p:cpu.usage.p cpu.busyMHz.p cpu.freq.p cpu.mPct
    cpu.mPct.e:cpu.usage.e cpu.busyMHz.e cpu.freq.e cpu.mPct
    cpu.mPct:cpu.usage cpu.busyMHz cpu.power temp.cpu
    gpu.mPct:gpu.usage gpu.busyMHz gpu.freq gpu.power
    cpu.busyMHz.s:cpu.usage.s cpu.freq.s cpu.mPct.s cpu.power
    cpu.busyMHz.p:cpu.usage.p cpu.freq.p cpu.mPct.p cpu.power
    cpu.busyMHz.e:cpu.usage.e cpu.freq.e cpu.mPct.e cpu.power
    cpu.busyMHz:cpu.usage cpu.mPct cpu.power temp.cpu
    gpu.busyMHz:gpu.usage gpu.freq gpu.mPct gpu.power
    cpu.freq*:cpu.power power.total temp.cpu cpu.usage
    gpu.freq:gpu.power gpu.usage temp.gpu power.total
    cpu.*:cpu.freq cpu.power temp.cpu mem.pct
    gpu.*:gpu.freq gpu.power temp.gpu gpu.usage
    net.down:net.up disk.write cpu.usage
    net.up:net.down disk.read cpu.usage
    mem.*:swap.used mem.pressurePct mem.pressure cpu.usage
    swap.*:mem.pct mem.used mem.pressurePct
    disk.read:disk.write cpu.usage mem.pct
    disk.write:disk.read cpu.usage mem.pct
    disk.*:disk.io mem.pct cpu.usage
    battery.*:battery.systemLoad power.total battery.temp temp.cpu
    thermal.state:temp.cpu fan.rpm power.total
    *:temp.cpu fan.rpm power.total cpu.freq
    """

    @inline(never)
    private func suggestedOverlayKeys() -> [String] {
        for line in Self.overlaySuggestionTable.split(separator: "\n") {
            guard let sep = line.firstIndex(of: ":") else { continue }
            let matched = line[..<sep].split(separator: "|").contains { pat in
                pat.last == "*" ? metric.hasPrefix(pat.dropLast()) : metric == pat
            }
            guard matched else { continue }
            var out: [String] = []
            for token in line[line.index(after: sep)...].split(separator: " ") {
                let k = String(token)
                if k != metric && !MetricsStore.isStaticMetadataKey(k) && (allowedKeySet.isEmpty || allowedKeySet.contains(k)) {
                    out.append(k)
                    if out.count >= 4 { break }
                }
            }
            return out
        }
        return []
    }

    private func overlayMetricGroups() -> [MetricGroup] {
        TickerMeta.filteredMetricGroups(
            includeCores: false,
            allowedKeys: allowedKeySet.isEmpty ? nil : allowedKeySet,
            alwaysInclude: overlayMetric,
            excluding: metric,
            excludeStaticMetadata: true
        )
    }

    @inline(never)
    private func overlayMenuItem(_ key: String) -> AnyView {
        let selected = overlayMetric == key
        return AnyView(Button {
            onSelect(selected ? nil : key)
        } label: {
            if selected {
                Label(MetricFormat.label(key).name, systemImage: "checkmark")
            } else {
                Text(MetricFormat.label(key).name)
            }
        })
    }

    @inline(never)
    private var overlayMenuContents: AnyView {
        let suggestions = suggestedOverlayKeys()
        let groups = overlayMetricGroups()
        return AnyView(Group {
            if overlayMetric != nil {
                Button { onSelect(nil) } label: {
                    Label(L("关闭叠加"), systemImage: "xmark.circle")
                }
                Divider()
            }

            if !suggestions.isEmpty {
                Section(L("推荐搭配")) {
                    ForEach(suggestions, id: \.self) { key in
                        overlayMenuItem(key)
                    }
                }
                Divider()
            }

            ForEach(groups) { group in
                Menu(group.title) {
                    ForEach(group.keys, id: \.self) { key in
                        overlayMenuItem(key)
                    }
                }
            }
        })
    }

    @inline(never)
    var body: AnyView {
        let activeKey = overlayMetric
        let isActive = activeKey != nil
        let color = activeKey.map { HistoryPlot.overlayColor(primaryKey: metric, overlayKey: $0) } ?? .clear
        let motion = PanelMotion.tactile(reduced: reduced)
        let fill: Color = isActive
            ? color.opacity(overlayHovered ? 0.16 : 0.11)
            : Color(nsColor: .controlBackgroundColor).opacity(overlayHovered ? 0.96 : 0.82)
        let stroke: Color = isActive
            ? color.opacity(overlayHovered ? 0.44 : 0.32)
            : primaryInk(overlayHovered ? 0.20 : 0.12)
        return erasedHStack(spacing: 0) {
            Menu {
                overlayMenuContents
            } label: {
                erasedHStack(spacing: 4.5) {
                    if let activeKey {
                        uiDot(color, size: 5.5)
                        uiText(MetricFormat.label(activeKey).name, size: 11, weight: .medium, lineLimit: 1, truncation: .tail)
                            .erasedFlexFrame(maxWidth: 102, alignment: .leading)
                    } else {
                        uiIcon("square.2.layers.3d", size: 10.5, weight: .medium)
                        uiText(L("对比"), size: 11, weight: .medium)
                    }
                    uiIcon("chevron.down", size: 8, weight: .semibold)
                        .erasedOpacity(0.62)
                }
                .erasedPadding(leading: isActive ? 7.5 : 8.5, trailing: isActive ? 5.5 : 8.5)
                .erasedFrame(height: 22)
                .erasedBackground(Color.clear)
                .erasedContentRect()
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .erasedFixedSize()
            .erasedHelp(L("叠加对比其他指标"))

            if isActive {
                erasedHStack(spacing: 0) {
                    Rectangle()
                        .fill(color.opacity(0.28))
                        .erasedFrame(width: 0.75, height: 11)

                    erasedPlainButton {
                        onSelect(nil)
                    } label: {
                        uiIcon("xmark", size: 8.5, weight: .bold, color: color)
                            .erasedFrame(width: 20, height: 22)
                            .erasedContentRect()
                    }
                    .erasedHelp(L("关闭叠加"))
                }
                .erasedTransition(.badge, reduced: reduced)
            }
        }
        .controlSurface(radius: 5.5, fill: fill, stroke: stroke, tint: isActive ? fill : nil)
        .erasedFixedSize()
        .erasedOnHover { overlayHovered = $0 }
        .erasedMotion(.micro, reduced: reduced, value: overlayHovered)
        .erasedAnimation(motion, value: activeKey)
    }
}
