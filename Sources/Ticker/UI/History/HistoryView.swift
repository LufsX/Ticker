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
            let width = HistoryTextMetrics.windowPillWidth(formattedDuration(seconds))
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

    func forceUpdate(_ history: HistorySnapshot) {
        update(history, forced: true)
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
    @State private var sidebarQuery = ""
    @State private var overlayHovered = false
    @State private var exportError: String?
    @State private var exportErrorTask: Task<Void, Never>?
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
                    HistoryPauseButton(isPaused: $model.isPaused, reduced: reduced)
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

            if let exportError {
                IssueBanner(message: exportError, actionTitle: L("关闭")) {
                    dismissExportError()
                }
                .transition(PanelMotion.badge(reduced: reduced))
            }

            plotStage
        }
        .animation(PanelMotion.quick(reduced: reduced), value: exportError != nil)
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
                if let exportError {
                    IssueBanner(message: exportError, actionTitle: L("关闭")) {
                        dismissExportError()
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .transition(PanelMotion.badge(reduced: reduced))
                }
                plotStage
                    .padding(horizontal: 18, vertical: 12)
            }
            .animation(PanelMotion.quick(reduced: reduced), value: exportError != nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
    }

    @inline(never)
    private var windowTopBar: AnyView {
        let displayedMetric = model.snapshot?.metric ?? model.metric
        let info = MetricFormat.label(displayedMetric)
        let tint = TickerMeta.metricColor(for: displayedMetric)
        let barLayout = model.windowBarLayouts().window
        return AnyView(HStack(spacing: 8) {
            if let onReturnToMetrics {
                returnToOverviewButton(action: onReturnToMetrics)
            }

            HStack(spacing: 7) {
                Circle()
                    .fill(tint)
                    .frame(width: 7.5, height: 7.5)
                    .animation(PanelMotion.standard(reduced: reduced), value: displayedMetric)
                HStack(spacing: 7) {
                    Text(info.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if info.caption != info.name {
                        Text(info.caption)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(horizontal: 5.5, vertical: 1.5)
                            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                            .lineLimit(1)
                    }
                }
                .id(displayedMetric)
                .transition(reduced ? .opacity : .asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 3)),
                    removal: .opacity
                ))
            }
            .animation(PanelMotion.quick(reduced: reduced), value: displayedMetric)
            .layoutPriority(1)

            Spacer(minLength: 6)

            let exportable = exportableSnapshot
            overlayPickerControl

            HistoryPauseButton(isPaused: $model.isPaused, reduced: reduced)

            windowBar(layout: barLayout)
                .frame(maxWidth: barLayout == .scrollable ? 260 : nil)

            ActionButton(title: "CSV", icon: "square.and.arrow.up") {
                if let exportable { exportCSV(exportable) }
            }
            .disabled(exportable == nil)
            .fixedSize()
            .help(L("导出当前历史数据为 CSV"))
        })
    }

    private struct OverlayGroup: Identifiable {
        let id: String
        let title: String
        let keys: [String]
    }

    private static let overlaySuggestionTable = """
    temp.*:fan.rpm power.total cpu.power cpu.usage
    fan.*:temp.cpu temp.soc power.total thermal.state
    power.total|cpu.power|dram.power|battery.systemLoad:cpu.freq temp.cpu cpu.usage gpu.power
    gpu.power|ane.power:gpu.freq gpu.usage temp.gpu power.total
    cpu.freq*:cpu.power power.total temp.cpu cpu.usage
    gpu.freq:gpu.power gpu.usage temp.gpu power.total
    cpu.*:cpu.freq cpu.power temp.cpu mem.pct
    gpu.*:gpu.freq gpu.power temp.gpu gpu.usage
    net.down:net.up disk.write cpu.usage
    net.up:net.down disk.read cpu.usage
    mem.*:swap.used mem.pressure cpu.usage
    swap.*:mem.pct mem.used mem.pressure
    disk.read:disk.write cpu.usage mem.pct
    disk.write:disk.read cpu.usage mem.pct
    disk.*:disk.io mem.pct cpu.usage
    battery.*:battery.systemLoad power.total battery.temp temp.cpu
    thermal.state:temp.cpu fan.rpm power.total
    *:temp.cpu fan.rpm power.total cpu.freq
    """

    @inline(never)
    private func suggestedOverlayKeys(for primary: String) -> [String] {
        let allowed = model.allowedKeySet
        for line in Self.overlaySuggestionTable.split(separator: "\n") {
            guard let sep = line.firstIndex(of: ":") else { continue }
            let matched = line[..<sep].split(separator: "|").contains { pat in
                pat.last == "*" ? primary.hasPrefix(pat.dropLast()) : primary == pat
            }
            guard matched else { continue }
            var out: [String] = []
            for token in line[line.index(after: sep)...].split(separator: " ") {
                let k = String(token)
                if k != primary && !MetricsStore.isStaticMetadataKey(k) && (allowed.isEmpty || allowed.contains(k)) {
                    out.append(k)
                    if out.count >= 4 { break }
                }
            }
            return out
        }
        return []
    }

    private func overlayMetricGroups() -> [OverlayGroup] {
        let allowed = model.allowedKeySet
        let primary = model.metric
        var groups: [OverlayGroup] = []
        var groupedKeys = Set<String>()
        for g in TickerMeta.metricGroups(includeCores: false) {
            var list: [String] = []
            for key in g.keys where key != primary && !MetricsStore.isStaticMetadataKey(key) {
                let included = allowed.isEmpty || allowed.contains(key) || key == model.overlayMetric
                if included {
                    groupedKeys.insert(key)
                    list.append(key)
                }
            }
            if !list.isEmpty {
                groups.append(OverlayGroup(id: g.id, title: g.title, keys: list))
            }
        }
        var extras: [String] = []
        for key in allowed.sorted() where key != primary && !key.hasPrefix("cpu.core.") && !groupedKeys.contains(key) && !MetricsStore.isStaticMetadataKey(key) {
            extras.append(key)
        }
        if !extras.isEmpty {
            groups.append(OverlayGroup(id: "other", title: L("其他"), keys: extras))
        }
        return groups
    }

    @ViewBuilder
    private func overlayMenuItem(_ key: String) -> some View {
        let selected = model.overlayMetric == key
        Button {
            withAnimation(PanelMotion.tactile(reduced: reduced)) {
                model.overlayMetric = selected ? nil : key
            }
        } label: {
            if selected {
                Label(MetricFormat.label(key).name, systemImage: "checkmark")
            } else {
                Text(MetricFormat.label(key).name)
            }
        }
    }

    @ViewBuilder
    private var overlayMenuContents: some View {
        if model.overlayMetric != nil {
            Button {
                withAnimation(PanelMotion.tactile(reduced: reduced)) {
                    model.overlayMetric = nil
                }
            } label: {
                Label(L("关闭叠加"), systemImage: "xmark.circle")
            }
            Divider()
        }

        let suggestions = suggestedOverlayKeys(for: model.metric)
        if !suggestions.isEmpty {
            Section(L("推荐搭配")) {
                ForEach(suggestions, id: \.self) { key in
                    overlayMenuItem(key)
                }
            }
            Divider()
        }

        ForEach(overlayMetricGroups()) { group in
            Menu(group.title) {
                ForEach(group.keys, id: \.self) { key in
                    overlayMenuItem(key)
                }
            }
        }
    }

    @inline(never)
    private var overlayPickerControl: AnyView {
        let activeKey = model.overlayMetric
        let isActive = activeKey != nil
        let color = activeKey.map { HistoryPlot.overlayColor(primaryKey: model.metric, overlayKey: $0) } ?? .clear
        let motion = PanelMotion.tactile(reduced: reduced)
        let fill: Color = isActive
            ? color.opacity(overlayHovered ? 0.16 : 0.11)
            : Color(nsColor: .controlBackgroundColor).opacity(overlayHovered ? 0.96 : 0.82)
        let stroke: Color = isActive
            ? color.opacity(overlayHovered ? 0.44 : 0.32)
            : Color.primary.opacity(overlayHovered ? 0.20 : 0.12)
        return AnyView(HStack(spacing: 0) {
            Menu {
                overlayMenuContents
            } label: {
                HStack(spacing: 4.5) {
                    if let activeKey {
                        Circle()
                            .fill(color)
                            .frame(width: 5.5, height: 5.5)
                        Text(MetricFormat.label(activeKey).name)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 102, alignment: .leading)
                    } else {
                        Image(systemName: "square.2.layers.3d")
                            .font(.system(size: 10.5, weight: .medium))
                        Text(L("对比"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .opacity(0.62)
                }
                .foregroundStyle(.primary)
                .padding(.leading, isActive ? 7.5 : 8.5)
                .padding(.trailing, isActive ? 5.5 : 8.5)
                .frame(height: 22)
                .background(Color.clear)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("叠加对比其他指标"))

            if isActive {
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(color.opacity(0.28))
                        .frame(width: 0.75, height: 11)

                    Button {
                        withAnimation(motion) { model.overlayMetric = nil }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(color)
                            .frame(width: 20, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("关闭叠加"))
                }
                .transition(PanelMotion.badge(reduced: reduced))
            }
        }
        .cardSurface(radius: 5.5, fill: fill, stroke: stroke)
        .fixedSize()
        .onHover { overlayHovered = $0 }
        .animation(PanelMotion.micro(reduced: reduced), value: overlayHovered)
        .animation(motion, value: activeKey))
    }

    @inline(never)
    private var plotStage: AnyView {
        let snapshot = model.snapshot
        return AnyView(ZStack {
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
                .transition(.opacity)
            } else {
                EmptyStateView(
                    icon: "chart.xyaxis.line",
                    title: L("正在加载历史采样…"),
                    detail: L("正在收集数据点，请稍候")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(PanelMotion.standard(reduced: reduced), value: snapshot == nil))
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
            .padding(horizontal: 7, vertical: 4)
            .background(Color.accentColor.opacity(0.12), in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(L("返回概览 (⌘[)"))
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
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            var csv = "timestamp,metric,value,min,max\n"
            csv.reserveCapacity(snapshot.points.count * 52)
            for p in snapshot.points {
                let wall = snapshot.wallTimestamp - (snapshot.timestamp - p.timestamp)
                let ts = iso.string(from: Date(timeIntervalSince1970: wall))
                csv += "\(ts),\(snapshot.metric),\(p.value),\(p.min),\(p.max)\n"
            }
            do {
                try csv.write(to: url, atomically: true, encoding: .utf8)
                dismissExportError()
            } catch {
                showExportError(L("导出 CSV 失败：%@", error.localizedDescription))
            }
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
    @State private var hovered = false

    var body: some View {
        Button {
            withAnimation(PanelMotion.tactile(reduced: reduced)) {
                isPaused.toggle()
            }
        } label: {
            Image(systemName: isPaused ? "play.fill" : "pause.fill")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isPaused ? Color.orange : (hovered ? .primary : .secondary))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: 22)
                .cardSurface(
                    radius: 5.5,
                    fill: isPaused
                        ? Color.orange.opacity(hovered ? 0.22 : 0.14)
                        : Color(nsColor: .controlBackgroundColor).opacity(hovered ? 0.96 : 0.82),
                    stroke: isPaused
                        ? Color.orange.opacity(hovered ? 0.48 : 0.34)
                        : Color.primary.opacity(hovered ? 0.20 : 0.12)
                )
                .animation(PanelMotion.micro(reduced: reduced), value: hovered)
                .animation(PanelMotion.quick(reduced: reduced), value: isPaused)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.97))
        .fixedSize()
        .onHover { hovered = $0 }
        .help(isPaused ? L("恢复自动刷新") : L("暂停自动刷新"))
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

        ZStack {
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
                .transition(.opacity)
            } else {
                ScrollViewReader { proxy in
                    AnyView(ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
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
                        }
                        .animation(PanelMotion.reorder(reduced: reduced), value: trimmed)
                        .animation(PanelMotion.snappy(reduced: reduced), value: coresOpen)
                        .padding(horizontal: 10, vertical: 12)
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
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(PanelMotion.quick(reduced: reduced), value: items.isEmpty)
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
                        .padding(horizontal: 6, vertical: 2)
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
                .onChange(of: selected) { _, next in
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
            ForEach(windows, id: \.self) { seconds in
                let active = selected == seconds
                Button {
                    withAnimation(PanelMotion.tactile(reduced: reduced)) {
                        select(seconds)
                    }
                } label: {
                    Text(formattedDuration(seconds))
                        .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(expand ? 0.85 : 1)
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(horizontal: expand ? 4 : 7, vertical: 2.5)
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
        .animation(PanelMotion.tactile(reduced: reduced), value: selected))
    }
}
