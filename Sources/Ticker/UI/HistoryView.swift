import SwiftUI

final class HistoryModel: ObservableObject {
    var onSelection: ((String) -> Void)?
    @Published var metric = "cpu.usage" { didSet { if metric != oldValue { onSelection?(metric) } } }
    @Published var window = 60
    @Published private(set) var windows = HistoryWindows.defaults
    @Published private(set) var keys: [String] = []
    @Published var snapshot: PanelSnapshot?

    func configure(_ choices: [Int]) {
        guard choices != windows else { return }
        windows = choices
        if !choices.contains(window) { window = choices[0] }
    }

    func update(_ history: HistorySnapshot) {
        guard metric == history.requested else { return }
        if keys != history.keys { keys = history.keys }
        snapshot = history.frame
        if metric != history.metric { metric = history.metric }
    }
}

private func chineseDuration(_ seconds: Int) -> String {
    let clamped = max(0, seconds)
    if clamped < 60 { return "\(clamped) 秒" }
    if clamped % 3600 == 0 { return "\(clamped / 3600) 小时" }
    if clamped % 60 == 0 { return "\(clamped / 60) 分钟" }
    if clamped >= 3600 {
        let h = clamped / 3600
        let m = (clamped % 3600) / 60
        return m > 0 ? "\(h) 小时 \(m) 分" : "\(h) 小时"
    }
    let m = clamped / 60
    let s = clamped % 60
    return "\(m) 分 \(s) 秒"
}

struct HistoryView: View {
    @ObservedObject var model: HistoryModel
    let originMetric: String?
    let metricNamespace: Namespace.ID
    let onReturnToMetrics: (() -> Void)?
    @Namespace private var windowNamespace
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let onReturnToMetrics {
                    Button(action: onReturnToMetrics) {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .semibold))
                            Text("概览")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.12), in: Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("返回概览 (⌘[)")
                    .keyboardShortcut("[", modifiers: .command)
                }
                if !model.keys.isEmpty {
                    CategorizedMetricPicker(
                        label: "指标",
                        selection: $model.metric,
                        includeCores: true,
                        allowedKeys: Set(model.keys)
                    )
                    .labelsHidden()
                    .frame(maxWidth: onReturnToMetrics != nil ? 132 : 165)
                }
                Spacer(minLength: 4)
                windowBar
            }

            if let snapshot = model.snapshot {
                HistoryPlot(
                    snapshot: snapshot,
                    key: model.metric,
                    seconds: model.window,
                    matchedFromOverview: originMetric == model.metric,
                    metricNamespace: metricNamespace
                )
            } else {
                EmptyStateView(
                    icon: "chart.xyaxis.line",
                    title: "正在加载历史采样…",
                    detail: "请稍候片刻以收集足够的数据点"
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var windowBar: some View {
        HStack(spacing: 2) {
            ForEach(model.windows, id: \.self) { seconds in
                let active = model.window == seconds
                Button {
                    withAnimation(PanelMotion.snappy(reduced: reduced)) {
                        model.window = seconds
                    }
                } label: {
                    Text(chineseDuration(seconds))
                        .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 4)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: .black.opacity(0.06), radius: 1.5, y: 1)
                                    .matchedGeometryEffect(id: "history-window-pill", in: windowNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct HistoryPlot: View {
    let snapshot: PanelSnapshot
    let key: String
    let seconds: Int
    let matchedFromOverview: Bool
    let metricNamespace: Namespace.ID

    @State private var hoverPoint: MetricPoint?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var tint: Color { TickerMeta.metricColor(for: key) }

    var points: [MetricPoint] {
        let start = snapshot.timestamp - Double(seconds)
        let recent = snapshot.recent[key] ?? []
        let boundary = recent.first?.timestamp ?? .infinity
        let older = (snapshot.history[key] ?? []).filter { $0.timestamp >= start && $0.timestamp < boundary }
        return older + recent.filter { $0.timestamp >= start }
    }

    var body: some View {
        let samples = points
        if let first = samples.first, let last = samples.last {
            let low = samples.lazy.map(\.value).min() ?? first.value
            let high = samples.lazy.map(\.value).max() ?? last.value
            let avg = samples.reduce(0.0) { $0 + $1.value } / Double(samples.count)
            let spanSeconds = max(0, Int((last.timestamp - first.timestamp).rounded()))
            let activeSample = hoverPoint ?? last
            let ageSeconds = max(0, Int((snapshot.timestamp - activeSample.timestamp).rounded()))

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    statTile(
                        title: hoverPoint == nil ? "当前" : (ageSeconds == 0 ? "最新" : "\(chineseDuration(ageSeconds))前"),
                        value: MetricFormat.display(key, activeSample.value),
                        accent: hoverPoint != nil ? tint : .primary,
                        highlighted: hoverPoint != nil
                    )
                    statTile(title: "平均", value: MetricFormat.display(key, avg))
                    statTile(title: "最低", value: MetricFormat.display(key, low))
                    statTile(title: "最高", value: MetricFormat.display(key, high))
                }

                SurfaceCard(padding: 10, cornerRadius: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(MetricFormat.label(key).name)
                                .font(.system(size: 11.5, weight: .semibold))
                                .matchedGeometryEffect(
                                    id: matchedFromOverview && !reduced ? "metric-label-\(key)" : "history-title-\(key)",
                                    in: metricNamespace,
                                    isSource: matchedFromOverview && !reduced
                                )
                            Spacer()
                            Text("已保留 \(chineseDuration(spanSeconds)) · \(samples.count) 个点")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }

                        GeometryReader { geo in
                            chartCanvas(samples: samples, low: low, high: high, size: geo.size)
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let location):
                                        hoverPoint = nearestSample(at: location.x, width: geo.size.width, samples: samples)
                                    case .ended:
                                        hoverPoint = nil
                                    }
                                }
                                .onChange(of: key) { _, _ in hoverPoint = nil }
                                .onChange(of: seconds) { _, _ in hoverPoint = nil }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .frame(minHeight: 190)
                        .matchedGeometryEffect(
                            id: matchedFromOverview && !reduced ? "metric-plot-\(key)" : "history-plot-\(key)",
                            in: metricNamespace,
                            isSource: matchedFromOverview && !reduced
                        )

                        HStack {
                            Text("−\(chineseDuration(seconds))")
                            Spacer()
                            if hoverPoint == nil {
                                Text("悬停图表查看任意时间点")
                                    .foregroundStyle(.tertiary)
                                Spacer()
                            }
                            Text("现在")
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .monospacedDigit()
        } else {
            EmptyStateView(
                icon: "clock.arrow.circlepath",
                title: "当前窗口暂无采样数据",
                detail: "切换更短的时间窗口或等待新数据写入"
            )
        }
    }

    private func statTile(title: String, value: String, accent: Color = .primary, highlighted: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(highlighted ? tint : .secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(highlighted ? tint.opacity(0.10) : Color(nsColor: .controlBackgroundColor).opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(highlighted ? tint.opacity(0.35) : Color.primary.opacity(0.07), lineWidth: 0.75)
        )
    }

    private func chartCanvas(samples: [MetricPoint], low: Double, high: Double, size: CGSize) -> some View {
        let padTop: CGFloat = 10
        let padBottom: CGFloat = 10
        let padX: CGFloat = 4
        let plotHeight = max(1, size.height - padTop - padBottom)
        let plotWidth = max(1, size.width - padX * 2)

        func pointPos(_ p: MetricPoint) -> CGPoint {
            let xFrac = 1 - (snapshot.timestamp - p.timestamp) / Double(seconds)
            let yFrac = high > low ? (high - p.value) / (high - low) : 0.5
            return CGPoint(
                x: padX + min(max(xFrac, 0), 1) * plotWidth,
                y: padTop + min(max(yFrac, 0), 1) * plotHeight
            )
        }

        return Canvas { context, canvasSize in
            // Reference horizontal grid lines (high / mid / low)
            let levels: [(CGFloat, String)] = [
                (padTop, MetricFormat.display(key, high)),
                (padTop + plotHeight * 0.5, MetricFormat.display(key, (high + low) * 0.5)),
                (padTop + plotHeight, MetricFormat.display(key, low)),
            ]
            for (y, label) in levels {
                var grid = Path()
                grid.move(to: CGPoint(x: padX, y: y))
                grid.addLine(to: CGPoint(x: canvasSize.width - padX, y: y))
                context.stroke(grid, with: .color(.primary.opacity(0.08)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                let text = Text(label).font(.system(size: 9.5).monospacedDigit()).foregroundStyle(.tertiary)
                context.draw(text, at: CGPoint(x: padX + 2, y: y - 1), anchor: .bottomLeading)
            }

            // Area fill & line stroke per contiguous segment
            var strokePath = Path()
            var segmentCoords: [CGPoint] = []
            var segment: Int?

            func flushArea() {
                guard segmentCoords.count >= 2, let first = segmentCoords.first, let last = segmentCoords.last else { return }
                var area = Path()
                area.move(to: CGPoint(x: first.x, y: padTop + plotHeight))
                for pt in segmentCoords { area.addLine(to: pt) }
                area.addLine(to: CGPoint(x: last.x, y: padTop + plotHeight))
                area.closeSubpath()
                let gradient = Gradient(colors: [tint.opacity(0.24), tint.opacity(0.01)])
                context.fill(area, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: padTop), endPoint: CGPoint(x: 0, y: padTop + plotHeight)))
            }

            for p in samples {
                let pos = pointPos(p)
                if segment == p.segment {
                    strokePath.addLine(to: pos)
                    segmentCoords.append(pos)
                } else {
                    flushArea()
                    segmentCoords = [pos]
                    strokePath.move(to: pos)
                    context.fill(Path(ellipseIn: CGRect(x: pos.x - 2, y: pos.y - 2, width: 4, height: 4)), with: .color(tint))
                }
                segment = p.segment
            }
            flushArea()
            context.stroke(strokePath, with: .color(tint), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))

            // Interactive crosshair on hover
            if let hovered = hoverPoint {
                let pos = pointPos(hovered)
                var guide = Path()
                guide.move(to: CGPoint(x: pos.x, y: 2))
                guide.addLine(to: CGPoint(x: pos.x, y: canvasSize.height - 2))
                context.stroke(guide, with: .color(tint.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                context.fill(Path(ellipseIn: CGRect(x: pos.x - 5.5, y: pos.y - 5.5, width: 11, height: 11)), with: .color(tint.opacity(0.22)))
                context.fill(Path(ellipseIn: CGRect(x: pos.x - 3, y: pos.y - 3, width: 6, height: 6)), with: .color(tint))
            }
        }
    }

    private func nearestSample(at x: CGFloat, width: CGFloat, samples: [MetricPoint]) -> MetricPoint? {
        guard !samples.isEmpty else { return nil }
        let padX: CGFloat = 4
        let plotWidth = max(1, width - padX * 2)
        let frac = min(max(Double((x - padX) / plotWidth), 0), 1)
        let targetTimestamp = snapshot.timestamp - (1 - frac) * Double(seconds)
        return samples.min { abs($0.timestamp - targetTimestamp) < abs($1.timestamp - targetTimestamp) }
    }
}
