import AppKit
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

private enum HistoryTextMetrics {
    private static let windowAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
    ]
    private static let axisAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
    ]

    static func windowPillWidth(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: windowAttrs).width) + 14
    }

    static func axisLabelWidth(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: axisAttrs).width)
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
        let widths = model.windows.map { HistoryTextMetrics.windowPillWidth(chineseDuration($0)) }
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
                                Text("概览")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.12), in: Capsule(style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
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
                        .frame(maxWidth: barLayout == .inline ? (onReturnToMetrics != nil ? 142 : 172) : 210)
                    }
                    Spacer(minLength: 4)
                    if barLayout == .inline {
                        windowBar(layout: .inline)
                    }
                }

                if barLayout != .inline {
                    windowBar(layout: barLayout)
                }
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

    @ViewBuilder
    private func windowBar(layout: WindowBarLayout) -> some View {
        switch layout {
        case .inline:
            windowButtons(expand: false)
                .padding(2)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .fixedSize(horizontal: true, vertical: false)

        case .fullWidth:
            windowButtons(expand: true)
                .padding(2)
                .frame(maxWidth: .infinity)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

        case .scrollable:
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    windowButtons(expand: false)
                        .padding(2)
                }
                .onChange(of: model.window) { _, next in
                    withAnimation(PanelMotion.quick(reduced: reduced)) {
                        proxy.scrollTo(next, anchor: .center)
                    }
                }
            }
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func windowButtons(expand: Bool) -> some View {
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
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: .black.opacity(0.06), radius: 1.5, y: 1)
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
}

private struct AxisScale {
    let min: Double
    let max: Double
    let ticks: [(value: Double, label: String)]

    static func make(key: String, low: Double, high: Double) -> AxisScale {
        if key == "mem.pressure" {
            return AxisScale(min: 1, max: 4, ticks: [(1, "正常"), (2, "警告"), (4, "严重")])
        }

        // Signed battery wattage: anchor to 0 when single-sided, keep 0 on an exact gridline when crossing.
        if key == "battery.watt" {
            if low >= 0 {
                return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "W", minTop: 0.5, hardMax: nil)
            }
            if high <= 0 {
                let mirrored = zeroAnchored(low: 0, high: -low, unitScale: 1, unit: "W", minTop: 0.5, hardMax: nil)
                let ticks = mirrored.ticks.reversed().map { tick in
                    let v = tick.value == 0 ? 0.0 : -tick.value
                    return (value: v, label: formatTick(v, step: mirrored.max / Double(Swift.max(1, mirrored.ticks.count - 1)), unit: "W"))
                }
                return AxisScale(min: -mirrored.max, max: 0, ticks: ticks)
            }
            return banded(low: low, high: high, unitScale: 1, unit: "W", minSpan: 2, hardMin: nil, hardMax: nil)
        }

        // Percentage metrics (0% .. 100%)
        if key == "cpu.usage" || key == "gpu.usage" || key == "mem.pct" || key == "battery.pct" || key.hasPrefix("cpu.core.") {
            if high > 75 {
                let values = [0.0, 25.0, 50.0, 75.0, 100.0]
                return AxisScale(min: 0, max: 100, ticks: values.map { ($0, "\(Int($0))%") })
            }
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "%", minTop: 20, hardMax: 100)
        }

        // Non-negative compute power metrics
        if key == "power.total" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "W", minTop: 0.2, hardMax: nil)
        }
        if key == "cpu.power" || key == "gpu.power" || key == "ane.power" {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "mW", minTop: 100, hardMax: nil)
        }

        // Network throughput (base-1000 starting at K/s)
        if key == "net.up" || key == "net.down" {
            let (scale, unit) = networkUnit(for: Swift.max(high * 1.06, 1000))
            return zeroAnchored(low: 0, high: high, unitScale: scale, unit: unit, minTop: 1, hardMax: nil)
        }

        // Disk throughput (base-1000 starting at B/s)
        if key == "disk.io" || key == "disk.read" || key == "disk.write" {
            let (scale, unit) = byteUnit(for: Swift.max(high * 1.06, 1000), suffix: "/s")
            return zeroAnchored(low: 0, high: high, unitScale: scale, unit: unit, minTop: 1, hardMax: nil)
        }

        // Fan speed (RPM)
        if key.hasPrefix("fan.") {
            return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "RPM", minTop: 1000, hardMax: nil)
        }

        // Temperature (°C): narrow band around observed readings
        if key.hasPrefix("temp.") {
            return banded(low: low, high: high, unitScale: 1, unit: "°C", minSpan: 4, hardMin: 0, hardMax: nil)
        }

        // CPU frequency (MHz)
        if key.hasPrefix("cpu.freq") {
            if low <= high * 0.25 {
                return zeroAnchored(low: 0, high: high, unitScale: 1, unit: "MHz", minTop: 500, hardMax: nil)
            }
            return banded(low: low, high: high, unitScale: 1, unit: "MHz", minSpan: 200, hardMin: 0, hardMax: nil)
        }

        // Byte capacities (memory, swap, disk.free)
        let peak = Swift.max(abs(low), abs(high))
        let (scale, unit) = byteUnit(for: Swift.max(peak, 1000), suffix: "")
        if key == "swap.used" && low <= high * 0.2 {
            return zeroAnchored(low: 0, high: high, unitScale: scale, unit: unit, minTop: 1, hardMax: nil)
        }
        let minSpan = Swift.max(0.4, (peak / scale) * 0.002)
        return banded(low: low, high: high, unitScale: scale, unit: unit, minSpan: minSpan, hardMin: 0, hardMax: nil)
    }

    private static func networkUnit(for bytesPerSec: Double) -> (Double, String) {
        let units = ["K/s", "M/s", "G/s", "T/s", "P/s", "E/s"]
        var divisor = 1000.0
        var index = 0
        while bytesPerSec >= 999.5 * divisor, index < units.count - 1 {
            divisor *= 1000
            index += 1
        }
        return (divisor, units[index])
    }

    private static func byteUnit(for bytes: Double, suffix: String) -> (Double, String) {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var divisor = 1.0
        var index = 0
        while bytes >= 1000 * divisor, index + 1 < units.count {
            divisor *= 1000
            index += 1
        }
        return (divisor, units[index] + suffix)
    }

    private static func candidateNiceSteps(around target: Double) -> [Double] {
        guard target > 0, target.isFinite else { return [1] }
        let baseExp = floor(log10(target))
        let bases = [1.0, 2.0, 2.5, 5.0]
        var result: [Double] = []
        result.reserveCapacity(12)
        for offset in -1...1 {
            let mag = pow(10.0, baseExp + Double(offset))
            for b in bases { result.append(b * mag) }
        }
        return result
    }

    private static func zeroAnchored(low: Double, high: Double, unitScale: Double, unit: String,
                                     minTop: Double, hardMax: Double?) -> AxisScale {
        let scaledHigh = Swift.max(0, high / unitScale)
        var rawTop = Swift.max(scaledHigh * 1.06, minTop)
        if let hardMax { rawTop = Swift.min(rawTop, hardMax / unitScale) }

        let candidates = candidateNiceSteps(around: rawTop / 4)
        var chosenStep = candidates.first { $0 >= rawTop / 4 } ?? 1
        var chosenCount = Swift.max(2, Int(ceil((rawTop - 1e-12) / chosenStep)))
        for step in candidates {
            let count = Swift.max(2, Int(ceil((rawTop - 1e-12) / step)))
            let top = step * Double(count)
            if let hardMax, top > (hardMax / unitScale) + 1e-9 { continue }
            if (3...5).contains(count) {
                chosenStep = step
                chosenCount = count
                break
            }
        }

        let ticks = (0...chosenCount).map { i -> (Double, String) in
            let displayValue = Double(i) * chosenStep
            return (displayValue * unitScale, formatTick(displayValue, step: chosenStep, unit: unit))
        }
        return AxisScale(min: 0, max: Double(chosenCount) * chosenStep * unitScale, ticks: ticks)
    }

    private static func banded(low: Double, high: Double, unitScale: Double, unit: String,
                               minSpan: Double, hardMin: Double?, hardMax: Double?) -> AxisScale {
        var sLow = low / unitScale
        var sHigh = high / unitScale
        let span = sHigh - sLow
        if span < minSpan {
            let mid = (sLow + sHigh) * 0.5
            sLow = mid - minSpan * 0.5
            sHigh = mid + minSpan * 0.5
        } else {
            sLow -= span * 0.08
            sHigh += span * 0.08
        }
        if let hardMin { sLow = Swift.max(hardMin / unitScale, sLow) }
        if let hardMax { sHigh = Swift.min(hardMax / unitScale, sHigh) }

        let rawSpan = Swift.max(sHigh - sLow, minSpan)
        let candidates = candidateNiceSteps(around: rawSpan / 4)
        var chosenStep = candidates.first { $0 >= rawSpan / 4 } ?? 1
        var axisLow = floor((sLow + 1e-12) / chosenStep) * chosenStep
        var axisHigh = ceil((sHigh - 1e-12) / chosenStep) * chosenStep
        if let hardMin { axisLow = Swift.max(hardMin / unitScale, axisLow) }
        if let hardMax { axisHigh = Swift.min(hardMax / unitScale, axisHigh) }
        var chosenCount = Swift.max(2, Int(((axisHigh - axisLow) / chosenStep).rounded()))

        for step in candidates {
            var lo = floor((sLow + 1e-12) / step) * step
            var hi = ceil((sHigh - 1e-12) / step) * step
            if let hardMin { lo = Swift.max(hardMin / unitScale, lo) }
            if let hardMax { hi = Swift.min(hardMax / unitScale, hi) }
            let count = Int(((hi - lo) / step).rounded())
            if (3...5).contains(count) {
                chosenStep = step
                axisLow = lo
                axisHigh = hi
                chosenCount = count
                break
            }
        }

        let ticks = (0...chosenCount).map { i -> (Double, String) in
            let displayValue = axisLow + Double(i) * chosenStep
            return (displayValue * unitScale, formatTick(displayValue, step: chosenStep, unit: unit))
        }
        return AxisScale(min: axisLow * unitScale, max: axisHigh * unitScale, ticks: ticks)
    }

    private static func formatTick(_ value: Double, step: Double, unit: String) -> String {
        let cleaned = abs(value) < 1e-9 ? 0.0 : value
        let digits: Int
        let s = abs(step)
        if abs(s - s.rounded()) < 1e-6 { digits = 0 }
        else if abs(s * 10 - (s * 10).rounded()) < 1e-6 { digits = 1 }
        else { digits = 2 }

        let factor = digits == 0 ? 1 : digits == 1 ? 10 : 100
        let magnitude = (abs(cleaned) * Double(factor)).rounded()
        guard magnitude < Double(Int.max) else {
            return unit.isEmpty ? String(cleaned) : "\(cleaned) \(unit)"
        }
        let scaled = Int(magnitude)
        var text = (cleaned < 0 && scaled != 0 ? "−" : "") + String(scaled / factor)
        if digits > 0 {
            let rem = scaled % factor
            text += (digits == 2 && rem < 10 ? ".0" : ".") + String(rem)
        }
        if unit == "%" || unit == "°C" { return text + unit }
        return unit.isEmpty ? text : text + " " + unit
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

    private struct ChartGeometry {
        let padTop: CGFloat = 8
        let padBottom: CGFloat = 8
        let padRight: CGFloat = 4
        let axisGap: CGFloat = 8
        let axisWidth: CGFloat
        var plotLeft: CGFloat { axisWidth + axisGap }
        func plotWidth(for totalWidth: CGFloat) -> CGFloat { max(1, totalWidth - plotLeft - padRight) }
        func plotHeight(for totalHeight: CGFloat) -> CGFloat { max(1, totalHeight - padTop - padBottom) }
    }

    var body: some View {
        let samples = points
        if let first = samples.first, let last = samples.last {
            let stats: (low: Double, high: Double, sum: Double) = {
                var lo = first.value
                var hi = first.value
                var sum = 0.0
                for p in samples {
                    if p.value < lo { lo = p.value }
                    if p.value > hi { hi = p.value }
                    sum += p.value
                }
                return (lo, hi, sum)
            }()
            let low = stats.low
            let high = stats.high
            let avg = stats.sum / Double(samples.count)
            let axis = AxisScale.make(key: key, low: low, high: high)
            let maxLabelWidth = axis.ticks.reduce(CGFloat(28)) { acc, tick in
                max(acc, HistoryTextMetrics.axisLabelWidth(tick.label))
            }
            let geom = ChartGeometry(axisWidth: min(max(maxLabelWidth, 30), 68))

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
                            chartCanvas(samples: samples, axis: axis, geom: geom, size: geo.size)
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let location):
                                        hoverPoint = nearestSample(at: location.x, width: geo.size.width, geom: geom, samples: samples)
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
                                .lineLimit(1)
                            Spacer()
                            if hoverPoint == nil {
                                Text("悬停图表查看任意时间点")
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                Spacer()
                            }
                            Text("现在")
                                .lineLimit(1)
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .padding(.leading, geom.plotLeft)
                        .padding(.trailing, geom.padRight)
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

    private func chartCanvas(samples: [MetricPoint], axis: AxisScale, geom: ChartGeometry, size: CGSize) -> some View {
        let plotLeft = geom.plotLeft
        let plotWidth = geom.plotWidth(for: size.width)
        let plotHeight = geom.plotHeight(for: size.height)
        let plotRight = plotLeft + plotWidth
        let plotBottom = geom.padTop + plotHeight
        let span = axis.max - axis.min

        func yFor(_ value: Double) -> CGFloat {
            let frac = span > 0 ? (axis.max - value) / span : 0.5
            return geom.padTop + min(max(frac, 0), 1) * plotHeight
        }

        func pointPos(_ p: MetricPoint) -> CGPoint {
            let xFrac = 1 - (snapshot.timestamp - p.timestamp) / Double(seconds)
            return CGPoint(
                x: plotLeft + min(max(xFrac, 0), 1) * plotWidth,
                y: yFor(p.value)
            )
        }

        let areaBaselineY = (axis.min < 0 && axis.max > 0) ? yFor(0) : plotBottom

        return Canvas { context, _ in
            // Dedicated left Y-axis gutter + horizontal gridlines
            for (index, tick) in axis.ticks.enumerated() {
                let y = yFor(tick.value)
                let isZeroCrossing = axis.min < 0 && axis.max > 0 && abs(tick.value) < 1e-9
                let isBaseline = index == 0 || isZeroCrossing

                var grid = Path()
                grid.move(to: CGPoint(x: plotLeft, y: y))
                grid.addLine(to: CGPoint(x: plotRight, y: y))
                if isBaseline {
                    context.stroke(grid, with: .color(.primary.opacity(0.14)), lineWidth: 0.75)
                } else {
                    context.stroke(grid, with: .color(.primary.opacity(0.08)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                }

                let text = Text(tick.label)
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.85))
                context.draw(text, at: CGPoint(x: geom.axisWidth, y: y), anchor: .trailing)
            }

            // Area fill & line stroke per contiguous segment
            var strokePath = Path()
            var segmentCoords: [CGPoint] = []
            var segment: Int?

            func flushArea() {
                guard segmentCoords.count >= 2, let first = segmentCoords.first, let last = segmentCoords.last else { return }
                var area = Path()
                area.move(to: CGPoint(x: first.x, y: areaBaselineY))
                for pt in segmentCoords { area.addLine(to: pt) }
                area.addLine(to: CGPoint(x: last.x, y: areaBaselineY))
                area.closeSubpath()
                let gradient = Gradient(colors: [tint.opacity(0.24), tint.opacity(0.01)])
                context.fill(area, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: geom.padTop), endPoint: CGPoint(x: 0, y: plotBottom)))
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
                guide.move(to: CGPoint(x: pos.x, y: geom.padTop))
                guide.addLine(to: CGPoint(x: pos.x, y: plotBottom))
                context.stroke(guide, with: .color(tint.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                context.fill(Path(ellipseIn: CGRect(x: pos.x - 5.5, y: pos.y - 5.5, width: 11, height: 11)), with: .color(tint.opacity(0.22)))
                context.fill(Path(ellipseIn: CGRect(x: pos.x - 3, y: pos.y - 3, width: 6, height: 6)), with: .color(tint))
            }
        }
    }

    private func nearestSample(at x: CGFloat, width: CGFloat, geom: ChartGeometry, samples: [MetricPoint]) -> MetricPoint? {
        guard !samples.isEmpty else { return nil }
        let plotWidth = geom.plotWidth(for: width)
        let frac = min(max(Double((x - geom.plotLeft) / plotWidth), 0), 1)
        let targetTimestamp = snapshot.timestamp - (1 - frac) * Double(seconds)
        return samples.min { abs($0.timestamp - targetTimestamp) < abs($1.timestamp - targetTimestamp) }
    }
}
