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
    private static let windowFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
    private static let axisFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
    @MainActor private static var windowWidths: [String: CGFloat] = [:]
    @MainActor private static var axisWidths: [String: CGFloat] = [:]

    @MainActor static func clearCache() {
        windowWidths.removeAll()
        axisWidths.removeAll()
    }

    private static func measure(_ text: String, font: NSFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    @MainActor static func windowPillWidth(_ text: String) -> CGFloat {
        if let cached = windowWidths[text] { return cached }
        let w = measure(text, font: windowFont) + 14
        if windowWidths.count >= 64 { windowWidths.removeAll(keepingCapacity: true) }
        windowWidths[text] = w
        return w
    }

    @MainActor static func axisLabelWidth(_ text: String) -> CGFloat {
        if let cached = axisWidths[text] { return cached }
        let w = measure(text, font: axisFont)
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
    @Namespace private var windowNamespace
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
        let barLayout = windowBarLayout
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if let onReturnToMetrics {
                        Button(action: onReturnToMetrics) {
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
                        .keyboardShortcut("[", modifiers: .command)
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
                    if let snapshot = model.snapshot, !snapshot.points.isEmpty {
                        Button {
                            exportCSV(snapshot)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(TickerButtonStyle())
                        .help(L("导出当前历史数据为 CSV"))
                    }
                    if barLayout == .inline {
                        windowBar(layout: .inline)
                    }
                }

                if barLayout != .inline {
                    windowBar(layout: barLayout)
                }
            }

            if let snapshot = model.snapshot, snapshot.metric == model.metric, snapshot.window == model.window {
                HistoryPlot(
                    snapshot: snapshot,
                    matchedFromOverview: originMetric == model.metric,
                    metricNamespace: metricNamespace
                )
            } else {
                EmptyStateView(
                    icon: "chart.xyaxis.line",
                    title: L("正在加载历史采样…"),
                    detail: L("正在收集数据点，请稍候")
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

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
    private func windowButtonsStrip(expand: Bool) -> some View {
        HStack(spacing: 2) {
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
