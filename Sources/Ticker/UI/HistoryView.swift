import AppKit
import SwiftUI

final class HistoryModel: ObservableObject {
    var onSelection: ((String, Int) -> Void)?
    @Published var metric = "cpu.usage" { didSet { if metric != oldValue { onSelection?(metric, window) } } }
    @Published var window = 60 { didSet { if window != oldValue { onSelection?(metric, window) } } }
    @Published private(set) var windows = HistoryWindows.defaults
    @Published private(set) var keys: [String] = []
    @Published var snapshot: HistorySnapshot?

    func configure(_ choices: [Int]) {
        guard choices != windows else { return }
        windows = choices
        if !choices.contains(window) { window = choices[0] }
    }

    func update(_ history: HistorySnapshot) {
        guard metric == history.requested, window == history.window else { return }
        if keys != history.keys { keys = history.keys }
        snapshot = history
        if metric != history.metric { metric = history.metric }
    }
}

private func chineseDuration(_ seconds: Int) -> String {
    let clamped = max(0, seconds)
    if clamped < 60 { return "\(clamped) 秒" }
    if clamped % 86400 == 0 { return "\(clamped / 86400) 天" }
    if clamped >= 86400 {
        let d = clamped / 86400
        let h = (clamped % 86400) / 3600
        return h > 0 ? "\(d) 天 \(h) 时" : "\(d) 天"
    }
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

            if let snapshot = model.snapshot, snapshot.metric == model.metric, snapshot.window == model.window {
                HistoryPlot(
                    snapshot: snapshot,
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
                .background(SegmentSurface(radius: 8))
                .fixedSize(horizontal: true, vertical: false)

        case .fullWidth:
            windowButtons(expand: true)
                .padding(2)
                .frame(maxWidth: .infinity)
                .background(SegmentSurface(radius: 8))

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
            .background(SegmentSurface(radius: 8))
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

private struct HistoryPlot: View {
    let snapshot: HistorySnapshot
    private var key: String { snapshot.metric }
    private var seconds: Int { snapshot.window }
    let matchedFromOverview: Bool
    let metricNamespace: Namespace.ID

    private var tint: Color { TickerMeta.metricColor(for: key) }

    private struct ChartGeometry {
        let padTop: CGFloat = 8
        let padBottom: CGFloat = 8
        let padRight: CGFloat = 4
        let axisGap: CGFloat = 8
        let axisWidth: CGFloat
        func y(_ value: Double, height: CGFloat, axis: AxisScale) -> CGFloat {
            let span = axis.max - axis.min
            let fraction = span > 0 ? (axis.max - value) / span : 0.5
            return padTop + min(max(fraction, 0), 1) * plotHeight(for: height)
        }

        func position(_ point: MetricPoint, size: CGSize, axis: AxisScale, snapshot: HistorySnapshot) -> CGPoint {
            let fraction = 1 - (snapshot.timestamp - point.timestamp) / Double(snapshot.window)
            return CGPoint(x: plotLeft + min(max(fraction, 0), 1) * plotWidth(for: size.width),
                           y: y(point.value, height: size.height, axis: axis))
        }

        var plotLeft: CGFloat { axisWidth + axisGap }
        func plotWidth(for totalWidth: CGFloat) -> CGFloat { max(1, totalWidth - plotLeft - padRight) }
        func plotHeight(for totalHeight: CGFloat) -> CGFloat { max(1, totalHeight - padTop - padBottom) }
    }

    var body: some View {
        let samples = snapshot.points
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
            InteractivePlot(snapshot: snapshot, last: last, geom: geom, axis: axis,
                            average: MetricFormat.display(key, avg), minimum: MetricFormat.display(key, low),
                            maximum: MetricFormat.display(key, high), spanSeconds: spanSeconds,
                            matchedFromOverview: matchedFromOverview, metricNamespace: metricNamespace,
                            chart: GeometryReader { geo in
                                chartCanvas(samples: samples, axis: axis, geom: geom, size: geo.size)
                            })
        } else {
            EmptyStateView(
                icon: "clock.arrow.circlepath",
                title: "当前窗口暂无采样数据",
                detail: "切换更短的时间窗口或等待新数据写入"
            )
        }
    }

    private func chartCanvas(samples: [MetricPoint], axis: AxisScale, geom: ChartGeometry, size: CGSize) -> some View {
        let plotLeft = geom.plotLeft
        let plotWidth = geom.plotWidth(for: size.width)
        let plotHeight = geom.plotHeight(for: size.height)
        let plotRight = plotLeft + plotWidth
        let plotBottom = geom.padTop + plotHeight
        let areaBaselineY = axis.min < 0 ? geom.y(0, height: size.height, axis: axis) : plotBottom
        let renderSamples = decimatedForRender(samples: samples, plotWidth: plotWidth)

        return Canvas { context, _ in
            // Dedicated left Y-axis gutter + horizontal gridlines
            for (index, tick) in axis.ticks.enumerated() {
                let y = geom.y(tick.value, height: size.height, axis: axis)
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

            var strokePath = Path(), area = Path(), starts = Path()
            var segment: Int?, previous = CGPoint.zero, hasLine = false
            for sample in renderSamples {
                let point = geom.position(sample, size: size, axis: axis, snapshot: snapshot)
                if segment == sample.segment {
                    if !hasLine {
                        area.move(to: CGPoint(x: previous.x, y: areaBaselineY))
                        area.addLine(to: previous)
                        strokePath.move(to: previous)
                        hasLine = true
                    }
                    area.addLine(to: point)
                    strokePath.addLine(to: point)
                } else {
                    if hasLine {
                        area.addLine(to: CGPoint(x: previous.x, y: areaBaselineY))
                        area.closeSubpath()
                    }
                    hasLine = false
                    starts.addEllipse(in: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4))
                    segment = sample.segment
                }
                previous = point
            }
            if hasLine {
                area.addLine(to: CGPoint(x: previous.x, y: areaBaselineY))
                area.closeSubpath()
            }
            let gradient = Gradient(colors: [tint.opacity(0.24), tint.opacity(0.01)])
            context.fill(area, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: geom.padTop), endPoint: CGPoint(x: 0, y: plotBottom)))
            context.fill(starts, with: .color(tint))
            context.stroke(strokePath, with: .color(tint), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))

        }
    }

    /// Min-max envelope decimation per horizontal pixel bucket when a series has more
    /// points than the canvas can resolve, keeping spikes, troughs, and segment breaks exact.
    private func decimatedForRender(samples: [MetricPoint], plotWidth: CGFloat) -> [MetricPoint] {
        let bucketCount = max(60, Int(plotWidth))
        guard samples.count > bucketCount * 2 else { return samples }

        let windowSpan = Double(max(1, seconds))
        var out: [MetricPoint] = []
        out.reserveCapacity(bucketCount * 2 + 8)

        var currentBucket = Int.min
        var currentSegment = Int.min
        var minPt: MetricPoint?
        var maxPt: MetricPoint?
        var lastPt: MetricPoint?

        func flushBucket() {
            guard let lo = minPt, let hi = maxPt else { return }
            if lo.timestamp == hi.timestamp {
                if out.last?.timestamp != lo.timestamp { out.append(lo) }
            } else if lo.timestamp < hi.timestamp {
                if out.last?.timestamp != lo.timestamp { out.append(lo) }
                out.append(hi)
            } else {
                if out.last?.timestamp != hi.timestamp { out.append(hi) }
                out.append(lo)
            }
            minPt = nil
            maxPt = nil
        }

        for p in samples {
            let xFrac = min(max(1 - (snapshot.timestamp - p.timestamp) / windowSpan, 0), 1)
            let bucket = Int(xFrac * Double(bucketCount))
            if p.segment != currentSegment {
                flushBucket()
                if let prev = lastPt, out.last?.timestamp != prev.timestamp {
                    out.append(prev)
                }
                currentSegment = p.segment
                currentBucket = bucket
                out.append(p) // Always preserve exact segment start
                minPt = p
                maxPt = p
            } else if bucket != currentBucket {
                flushBucket()
                currentBucket = bucket
                minPt = p
                maxPt = p
            } else {
                if let lo = minPt, p.value < lo.value { minPt = p }
                if let hi = maxPt, p.value > hi.value { maxPt = p }
            }
            lastPt = p
        }
        flushBucket()
        if let tail = samples.last, out.last?.timestamp != tail.timestamp {
            out.append(tail)
        }
        return out
    }

    private struct InteractivePlot<Chart: View>: View {
        let snapshot: HistorySnapshot
        let last: MetricPoint
        let geom: ChartGeometry
        let axis: AxisScale
        let average: String
        let minimum: String
        let maximum: String
        let spanSeconds: Int
        let matchedFromOverview: Bool
        let metricNamespace: Namespace.ID
        let chart: Chart

        @State private var hoverFraction: CGFloat?
        @Environment(\.accessibilityReduceMotion) private var reduced
        private var key: String { snapshot.metric }
        private var seconds: Int { snapshot.window }
        private var tint: Color { TickerMeta.metricColor(for: key) }

        var body: some View {
            let samples = snapshot.points
            let hoverPoint = hoverFraction.flatMap { nearestSample(at: $0, samples: samples) }
            let activeSample = hoverPoint ?? last
            let ageSeconds = max(0, Int((snapshot.timestamp - activeSample.timestamp).rounded()))

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    statTile(
                        title: hoverPoint == nil ? (snapshot.currentValue == nil ? "末点" : "当前") : (ageSeconds == 0 ? "最新" : "\(chineseDuration(ageSeconds))前"),
                        value: MetricFormat.display(key, hoverPoint?.value ?? snapshot.currentValue ?? last.value),
                        accent: hoverPoint != nil ? tint : .primary,
                        highlighted: hoverPoint != nil,
                        dotColor: tint
                    )
                    statTile(title: "平均", value: average)
                    statTile(title: "最低", value: minimum)
                    statTile(title: "最高", value: maximum)
                }

                SurfaceCard(padding: 10, cornerRadius: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(tint)
                                .frame(width: 7, height: 7)
                            Text(MetricFormat.label(key).name)
                                .font(.system(size: 12, weight: .semibold))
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
                            chart
                                .overlay {
                                    if let hoverPoint {
                                        Canvas { context, size in
                                            let pos = geom.position(hoverPoint, size: size, axis: axis, snapshot: snapshot)
                                            var guide = Path()
                                            guide.move(to: CGPoint(x: pos.x, y: geom.padTop))
                                            guide.addLine(to: CGPoint(x: pos.x, y: geom.padTop + geom.plotHeight(for: size.height)))
                                            context.stroke(guide, with: .color(tint.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                                            context.fill(Path(ellipseIn: CGRect(x: pos.x - 5.5, y: pos.y - 5.5, width: 11, height: 11)), with: .color(tint.opacity(0.22)))
                                            context.fill(Path(ellipseIn: CGRect(x: pos.x - 3, y: pos.y - 3, width: 6, height: 6)), with: .color(tint))
                                        }
                                        .allowsHitTesting(false)
                                    }
                                }
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let location):
                                        let fraction = min(max((location.x - geom.plotLeft) / geom.plotWidth(for: geo.size.width), 0), 1)
                                        if hoverFraction != fraction { hoverFraction = fraction }
                                    case .ended:
                                        if hoverFraction != nil { hoverFraction = nil }
                                    }
                                }
                                .onChange(of: key) { _, _ in hoverFraction = nil }
                                .onChange(of: seconds) { _, _ in hoverFraction = nil }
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
        }

        private func statTile(title: String, value: String, accent: Color = .primary, highlighted: Bool = false, dotColor: Color? = nil) -> some View {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 4) {
                    if let dotColor {
                        Circle().fill(dotColor).frame(width: 5, height: 5)
                    }
                    Text(title)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(highlighted ? tint : .secondary)
                        .lineLimit(1)
                }
                Text(value)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8.5)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(highlighted ? tint.opacity(0.11) : Color(nsColor: .controlBackgroundColor).opacity(0.72))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(highlighted ? tint.opacity(0.4) : Color.primary.opacity(0.09), lineWidth: 0.75)
            )
        }

        private func nearestSample(at fraction: CGFloat, samples: [MetricPoint]) -> MetricPoint? {
            guard !samples.isEmpty else { return nil }
            let target = snapshot.timestamp - (1 - fraction) * Double(seconds)

            // Binary search on monotonically ordered timestamps: O(log N)
            var lo = 0
            var hi = samples.count - 1
            while lo < hi {
                let mid = (lo + hi) >> 1
                if samples[mid].timestamp < target {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            if lo == 0 { return samples[0] }
            let right = samples[lo]
            let left = samples[lo - 1]
            return abs(left.timestamp - target) <= abs(right.timestamp - target) ? left : right
        }
    }
}
