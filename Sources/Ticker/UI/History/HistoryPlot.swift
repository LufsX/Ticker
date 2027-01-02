import SwiftUI

struct HistoryPlot: View {
    let snapshot: HistorySnapshot
    private var key: String { snapshot.metric }
    private var seconds: Int { snapshot.window }
    let matchedFromOverview: Bool
    let metricNamespace: Namespace.ID
    var showTitle: Bool = true
    var isPaused: Bool = false
    var overlayMetric: String? = nil
    var overlaySnapshot: HistorySnapshot? = nil
    var switchKind: HistoryChartTransition = .overlay

    private struct FitScope: Equatable {
        let metric: String
        let window: Int
    }

    @ViewState private var fitScope: FitScope?
    @ViewState private var fitGeneration = 0
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var tint: Color { TickerMeta.metricColor(for: key) }

    private enum ColorBucket {
        case warm, blue, purple, teal, indigo, green, neutral
    }

    private static func colorBucket(for key: String) -> ColorBucket {
        if key == "cpu.system" || key.hasPrefix("temp.") || key == "power.total" { return .warm }
        if key.hasPrefix("cpu.") || key == "net.up" { return .blue }
        if key.hasPrefix("gpu.") || key.hasPrefix("ane.") { return .purple }
        if key.hasPrefix("mem.") || key == "net.down" { return .teal }
        if key.hasPrefix("swap.") { return .indigo }
        if key.hasPrefix("battery.") || key.hasPrefix("fan.") { return .green }
        if key.hasPrefix("disk.") { return .neutral }
        return .blue
    }

    static func subSeriesColor(index: Int) -> Color {
        switch index {
        case 0: return .mint
        case 1: return .blue
        case 2: return .purple
        default: return .cyan
        }
    }

    static func subSeriesColor(for key: String, fallbackIndex: Int) -> Color {
        let slot = FanMetricKeys.parsePerFanKey(key)?.index ?? fallbackIndex
        return subSeriesColor(index: slot)
    }

    static func subSeriesLabel(for key: String, index: Int) -> String {
        if let fan = FanMetricKeys.parsePerFanKey(key) {
            return L("风扇 %d", fan.index + 1)
        }
        return MetricFormat.label(key).name
    }

    static func overlayColor(primaryKey: String, overlayKey: String, subSeriesKeys: [String] = []) -> Color {
        let primaryBucket = colorBucket(for: primaryKey)
        let overlayBucket = colorBucket(for: overlayKey)
        if primaryKey == "fan.rpm" || primaryKey == "fan.target" {
            let slots: [Int] = subSeriesKeys.isEmpty
                ? (HardwareCapabilities.fanCount > 1 ? Array(0..<min(HardwareCapabilities.fanCount, FanMetricKeys.maxFans)) : [])
                : subSeriesKeys.enumerated().map { idx, k in FanMetricKeys.parsePerFanKey(k)?.index ?? idx }
            if slots.count > 1 {
                let collides = slots.contains { slot in
                    switch slot {
                    case 0: return overlayBucket == .green
                    case 1: return overlayBucket == .blue
                    case 2: return overlayBucket == .purple
                    default: return overlayBucket == .teal
                    }
                }
                if collides { return .orange }
            }
        }
        if primaryBucket != overlayBucket {
            return TickerMeta.metricColor(for: overlayKey)
        }
        switch primaryBucket {
        case .warm: return .cyan
        case .purple: return .teal
        case .green: return .orange
        default: return .orange
        }
    }

    // A lazy projection shared by drawing and hit testing. No array allocation on pointer motion.
    struct Markers {
        let events: [TimelineEvent]
        let wallEnd: Double
        let span: Double
        let left: CGFloat
        let width: CGFloat

        func forEachVisible(_ body: (TimelineEvent, CGFloat) -> Void) {
            var lastX = -CGFloat.infinity
            for event in events {
                let x = left + width * (1 - (wallEnd - event.wallTime) / span)
                guard x >= left + 2, x <= left + width - 2, x - lastX >= 8 else { continue }
                lastX = x
                body(event, x)
            }
        }

        func hit(at pointerX: CGFloat) -> TimelineEvent? {
            var best: TimelineEvent?
            var distance: CGFloat = 5
            forEachVisible { event, x in
                let delta = abs(x - pointerX)
                if delta <= distance { best = event; distance = delta }
            }
            return best
        }
    }

    struct ChartGeometry {
        let padTop: CGFloat = 10
        let padBottom: CGFloat = 20
        let padRight: CGFloat = 8
        let axisGap: CGFloat = 8
        let axisWidth: CGFloat
        var rightAxisWidth: CGFloat = 0

        var plotLeft: CGFloat { axisWidth + axisGap }
        var rightReserve: CGFloat { rightAxisWidth > 0 ? rightAxisWidth + axisGap : padRight }
        func plotWidth(for totalWidth: CGFloat) -> CGFloat { max(1, totalWidth - plotLeft - rightReserve) }
        func plotHeight(for totalHeight: CGFloat) -> CGFloat { max(1, totalHeight - padTop - padBottom) }

        func x(_ timestamp: Double, width: CGFloat, end: Double, span: Double, clamped: Bool = true) -> CGFloat {
            let fraction = span > 0 ? 1 - (end - timestamp) / span : 1
            return plotLeft + (clamped ? min(max(fraction, 0), 1) : fraction) * plotWidth(for: width)
        }

        func y(_ value: Double, height: CGFloat, axis: AxisScale) -> CGFloat {
            let span = axis.max - axis.min
            let fraction = span > 0 ? (axis.max - value) / span : 0.5
            return padTop + min(max(fraction, 0), 1) * plotHeight(for: height)
        }

        func position(_ point: MetricPoint, size: CGSize, axis: AxisScale, end: Double, span: Double) -> CGPoint {
            CGPoint(x: x(point.timestamp, width: size.width, end: end, span: span),
                    y: y(point.value, height: size.height, axis: axis))
        }
    }

    @MainActor
    private static func measuredAxisWidth(_ axis: AxisScale) -> CGFloat {
        let maxW = axis.ticks.reduce(CGFloat(28)) { max($0, HistoryTextMetrics.axisLabelWidth($1.label)) }
        return min(max(maxW, 30), 76)
    }

    @inline(never)
    var body: AnyView {
        let samples = snapshot.points
        let isEmpty = samples.isEmpty
        return erasedZStack {
            if let first = samples.first, let last = samples.last {
                makeInteractivePlot(samples: samples, first: first, last: last)
                    .erasedTransition()
            } else {
                EmptyStateView(
                    icon: "clock.arrow.circlepath",
                    title: L("暂无历史数据"),
                    detail: L("可切换较短时间范围或稍候")
                )
                .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
                .erasedTransition()
            }
        }
        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
        .erasedMotion(.standard, reduced: reduced, value: isEmpty)
    }

    @inline(never)
    private func makeInteractivePlot(samples: [MetricPoint], first: MetricPoint, last: MetricPoint) -> InteractivePlot {
        let spanSeconds = max(0, Int((last.timestamp - first.timestamp).rounded()))
        let isSparse = seconds > 60 && samples.count >= 2 && Double(spanSeconds) < Double(seconds) * 0.6
        let currentScope = FitScope(metric: key, window: seconds)
        let scopedFit = fitScope == currentScope
        let activeFit = isSparse && scopedFit
        let effectiveSpan = activeFit
            ? max(10, (snapshot.timestamp - first.timestamp) * 1.05)
            : Double(max(1, seconds))

        let stats = computeStats(samples[...], bucketSeconds: snapshot.bucketSeconds)
        var plotLow = stats.low
        var plotHigh = stats.high
        let effectiveAverage: Double
        if snapshot.subSeries.count > 1 {
            let earliestSubTs = snapshot.subSeries.compactMap { $0.points.first?.timestamp }.min()
            var weightedSum = 0.0
            var totalWeight = 0.0
            if let earliestSubTs {
                let legacyEnd = samples.prefix { $0.timestamp < earliestSubTs }.count
                if legacyEnd > 0 {
                    let leg = computeWeightedSum(samples[..<legacyEnd], bucketSeconds: snapshot.bucketSeconds)
                    weightedSum += leg.sum
                    totalWeight += leg.weight
                }
            }
            for sub in snapshot.subSeries {
                for p in sub.points {
                    if p.min < plotLow { plotLow = p.min }
                    if p.max > plotHigh { plotHigh = p.max }
                }
                let part = computeWeightedSum(sub.points[...], bucketSeconds: sub.bucketSeconds)
                weightedSum += part.sum
                totalWeight += part.weight
            }
            effectiveAverage = totalWeight > 0 ? weightedSum / totalWeight : stats.average
        } else {
            effectiveAverage = stats.average
        }

        let windowStart = snapshot.timestamp - effectiveSpan
        let overlayMatch: (snap: HistorySnapshot, clipped: ArraySlice<MetricPoint>)? = overlaySnapshot.flatMap { ov in
            guard ov.metric != key && ov.window == seconds && !ov.points.isEmpty else { return nil }
            let pad = max(snapshot.bucketSeconds, ov.bucketSeconds)
            let lo = windowStart - pad, hi = snapshot.timestamp + pad
            func bound(_ time: Double, upper: Bool) -> Int {
                var low = 0, high = ov.points.count
                while low < high {
                    let mid = (low + high) / 2
                    let t = ov.points[mid].timestamp
                    if t < time || (upper && t == time) { low = mid + 1 } else { high = mid }
                }
                return low
            }
            let clipped = ov.points[bound(lo, upper: false)..<bound(hi, upper: true)]
            return clipped.isEmpty ? nil : (ov, clipped)
        }
        let validOverlay = overlayMatch?.snap
        let activeOverlayKey = validOverlay?.metric ?? (overlayMetric != key ? overlayMetric : nil)
        let resolvedOverlayColor = activeOverlayKey.map {
            Self.overlayColor(primaryKey: key, overlayKey: $0, subSeriesKeys: snapshot.subSeries.map(\.key))
        } ?? .orange

        let axis: AxisScale
        let overlayAxis: AxisScale?
        let rightAxis: AxisScale?
        if let match = overlayMatch {
            let ov = match.snap
            let ovStats = computeStats(match.clipped, bucketSeconds: ov.bucketSeconds)
            if AxisScale.sharesAxis(primary: key, overlay: ov.metric) {
                axis = AxisScale.make(key: key, low: min(plotLow, ovStats.low), high: max(plotHigh, ovStats.high))
                overlayAxis = axis
                rightAxis = nil
            } else {
                axis = AxisScale.make(key: key, low: plotLow, high: plotHigh)
                let secondary = AxisScale.make(key: ov.metric, low: ovStats.low, high: ovStats.high)
                overlayAxis = secondary
                rightAxis = secondary
            }
        } else {
            axis = AxisScale.make(key: key, low: plotLow, high: plotHigh)
            overlayAxis = nil
            rightAxis = nil
        }

        let geom = ChartGeometry(
            axisWidth: Self.measuredAxisWidth(axis),
            rightAxisWidth: rightAxis.map(Self.measuredAxisWidth) ?? 0
        )

        let fitBinding = Binding<Bool>(
            get: { fitScope == currentScope },
            set: { next in
                fitScope = next ? currentScope : nil
                fitGeneration &+= 1
            }
        )

        let (timelineEvents, eventsRev) = TimelineTracker.shared.snapshot()

        return InteractivePlot(
            snapshot: snapshot,
            hasAnySpread: stats.hasSpread,
            last: last,
            geom: geom,
            axis: axis,
            averageValue: effectiveAverage,
            average: MetricFormat.display(key, effectiveAverage),
            minimum: MetricFormat.display(key, plotLow),
            maximum: MetricFormat.display(key, plotHigh),
            spanSeconds: spanSeconds,
            effectiveSpan: effectiveSpan,
            isSparse: isSparse,
            showRecordingStart: !activeFit,
            fitGeneration: fitGeneration,
            fitToData: fitBinding,
            matchedFromOverview: matchedFromOverview,
            metricNamespace: metricNamespace,
            showTitle: showTitle,
            isPaused: isPaused,
            overlayMetric: activeOverlayKey,
            overlaySnapshot: validOverlay,
            overlayPoints: overlayMatch?.clipped ?? [],
            overlayAxis: overlayAxis,
            rightAxis: rightAxis,
            overlayColor: resolvedOverlayColor,
            timelineEvents: timelineEvents,
            timelineEventsRev: eventsRev,
            switchKind: switchKind
        )
    }

    @inline(never)
    private func computeWeightedSum(_ samples: ArraySlice<MetricPoint>, bucketSeconds: Double) -> (sum: Double, weight: Double) {
        guard !samples.isEmpty else { return (0, 0) }
        var weightedSum = 0.0
        var totalWeight = 0.0
        let maxGapWeight = max(bucketSeconds, 10)
        var prev: MetricPoint?
        for p in samples {
            let weight: Double
            if let prev, prev.segment == p.segment {
                let dt = p.timestamp - prev.timestamp
                weight = dt > 0 ? min(dt, maxGapWeight * 2) : 1
            } else {
                weight = min(bucketSeconds, maxGapWeight)
            }
            weightedSum += p.value * weight
            totalWeight += weight
            prev = p
        }
        return (weightedSum, totalWeight)
    }

    @inline(never)
    private func computeStats(_ samples: ArraySlice<MetricPoint>, bucketSeconds: Double) -> (low: Double, high: Double, average: Double, hasSpread: Bool) {
        var hasSpread = false
        var lo = samples[samples.startIndex].min
        var hi = samples[samples.startIndex].max
        var weightedSum = 0.0
        var totalWeight = 0.0
        let maxGapWeight = max(bucketSeconds, 10)
        for i in samples.indices {
            let p = samples[i]
            if p.hasSpread { hasSpread = true }
            if p.min < lo { lo = p.min }
            if p.max > hi { hi = p.max }
            let weight: Double
            if i > samples.startIndex && samples[i - 1].segment == p.segment {
                let dt = p.timestamp - samples[i - 1].timestamp
                weight = dt > 0 ? min(dt, maxGapWeight * 2) : 1
            } else {
                weight = min(bucketSeconds, maxGapWeight)
            }
            weightedSum += p.value * weight
            totalWeight += weight
        }
        let avg = totalWeight > 0 ? weightedSum / totalWeight : samples[samples.startIndex].value
        return (lo, hi, avg, hasSpread)
    }

    /// Equatable static chart layer so 60–120 Hz hover scrubbing never recomputes
    /// `prepareRenderSeries`, X-axis ticks, spline paths, or redraws the base Canvas.
    struct ChartCanvas: View, Equatable {
        let snapshot: HistorySnapshot
        let axis: AxisScale
        let geom: ChartGeometry
        let size: CGSize
        let effectiveSpan: Double
        let averageValue: Double
        let showRecordingStart: Bool
        var overlaySnapshot: HistorySnapshot? = nil
        var overlayAxis: AxisScale? = nil
        var rightAxis: AxisScale? = nil
        var overlayColor: Color = .orange
        let markers: Markers
        let displayScale: CGFloat
        let overlayPoints: ArraySlice<MetricPoint>
        var timelineEventsRev: Int = 0

        private var key: String { snapshot.metric }
        private var tint: Color { TickerMeta.metricColor(for: key) }

        private static func equalBin(_ a: Double, _ b: Double, _ step: Double) -> Bool {
            step > 0 ? (a / step).rounded() == (b / step).rounded() : a == b
        }

        private static func sameTailPoint(
            _ a: MetricPoint?,
            _ b: MetricPoint?,
            timeStep: Double,
            valueEps: Double
        ) -> Bool {
            switch (a, b) {
            case (nil, nil): return true
            case let (l?, r?):
                if timeStep <= 0 { return l == r }
                return l.segment == r.segment
                    && equalBin(l.timestamp, r.timestamp, timeStep)
                    && equalBin(l.value, r.value, valueEps)
                    && equalBin(l.min, r.min, valueEps)
                    && equalBin(l.max, r.max, valueEps)
            default: return false
            }
        }

        private static func sameSubSeries(
            _ lhs: [HistorySubSeries],
            _ rhs: [HistorySubSeries],
            timeStep: Double,
            valueEps: Double
        ) -> Bool {
            guard lhs.count == rhs.count else { return false }
            for i in lhs.indices {
                if lhs[i].key != rhs[i].key
                    || lhs[i].bucketSeconds != rhs[i].bucketSeconds
                    || lhs[i].points.count != rhs[i].points.count
                    || !sameTailPoint(lhs[i].points.last, rhs[i].points.last, timeStep: timeStep, valueEps: valueEps) {
                    return false
                }
            }
            return true
        }

        private static func sameSnapshot(
            _ lhs: HistorySnapshot,
            _ rhs: HistorySnapshot,
            axis: AxisScale,
            height: Double,
            timeResolution: Double
        ) -> Bool {
            guard lhs.bucketSeconds == rhs.bucketSeconds else { return false }
            let step = lhs.bucketSeconds >= 60 ? min(lhs.bucketSeconds / 20, timeResolution) : 0
            let valueEps = step > 0 ? (axis.max - axis.min) / height : 0
            return equalBin(lhs.timestamp, rhs.timestamp, step)
                && equalBin(lhs.wallTimestamp, rhs.wallTimestamp, step)
                && lhs.metric == rhs.metric
                && lhs.window == rhs.window
                && lhs.points.count == rhs.points.count
                && lhs.secondaryPoints.count == rhs.secondaryPoints.count
                && sameTailPoint(lhs.secondaryPoints.last, rhs.secondaryPoints.last, timeStep: step, valueEps: valueEps)
                && sameSubSeries(lhs.subSeries, rhs.subSeries, timeStep: step, valueEps: valueEps)
                && sameTailPoint(lhs.points.last, rhs.points.last, timeStep: step, valueEps: valueEps)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.displayScale == rhs.displayScale, lhs.size == rhs.size,
                  lhs.effectiveSpan == rhs.effectiveSpan else { return false }
            let height = max(1, lhs.geom.plotHeight(for: lhs.size.height) * lhs.displayScale)
            let width = max(1, lhs.geom.plotWidth(for: lhs.size.width) * lhs.displayScale)
            let timeResolution = lhs.effectiveSpan / width
            let avgStep = lhs.snapshot.bucketSeconds >= 60 ? (lhs.axis.max - lhs.axis.min) / height : 0
            let sameAvg = equalBin(lhs.averageValue, rhs.averageValue, avgStep)
            guard lhs.axis == rhs.axis
                && lhs.timelineEventsRev == rhs.timelineEventsRev
                && sameSnapshot(lhs.snapshot, rhs.snapshot, axis: lhs.axis, height: height, timeResolution: timeResolution)
                && sameAvg
                && lhs.showRecordingStart == rhs.showRecordingStart
                && lhs.geom.axisWidth == rhs.geom.axisWidth
                && lhs.geom.rightAxisWidth == rhs.geom.rightAxisWidth else { return false }

            switch (lhs.overlaySnapshot, rhs.overlaySnapshot) {
            case (nil, nil): return true
            case let (lOv?, rOv?):
                let ovAxis = lhs.overlayAxis ?? lhs.axis
                return lhs.overlayAxis == rhs.overlayAxis
                    && lhs.overlayPoints.indices == rhs.overlayPoints.indices
                    && (lhs.overlayPoints.endIndex == lOv.points.endIndex || lhs.overlayPoints.last == rhs.overlayPoints.last)
                    && sameSnapshot(lOv, rOv, axis: ovAxis, height: height, timeResolution: timeResolution)
                    && lhs.rightAxis == rhs.rightAxis
                    && lhs.overlayColor == rhs.overlayColor
            default: return false
            }
        }

        @inline(never)
        private func drawYGrid(_ context: GraphicsContext, left plotLeft: CGFloat, right plotRight: CGFloat, bottom plotBottom: CGFloat) {
            var baseGrid = Path()
            var dashedGrid = Path()
            for (index, tick) in axis.ticks.enumerated() {
                let y = geom.y(tick.value, height: size.height, axis: axis)
                let isZeroCrossing = axis.min < 0 && axis.max > 0 && abs(tick.value) < 1e-9
                let isBaseline = index == 0 || isZeroCrossing

                if isBaseline {
                    baseGrid.move(to: CGPoint(x: plotLeft, y: y))
                    baseGrid.addLine(to: CGPoint(x: plotRight, y: y))
                } else {
                    dashedGrid.move(to: CGPoint(x: plotLeft, y: y))
                    dashedGrid.addLine(to: CGPoint(x: plotRight, y: y))
                }

                let text = Text(tick.label)
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.85))
                context.draw(text, at: CGPoint(x: geom.axisWidth, y: y), anchor: .trailing)
            }
            if !baseGrid.isEmpty {
                context.stroke(baseGrid, with: .color(primaryInk(0.15)), lineWidth: 0.75)
            }
            if !dashedGrid.isEmpty {
                context.stroke(dashedGrid, with: .color(primaryInk(0.08)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
            }

            if let rightAxis {
                var spine = Path()
                spine.move(to: CGPoint(x: plotRight, y: geom.padTop))
                spine.addLine(to: CGPoint(x: plotRight, y: plotBottom))
                context.stroke(spine, with: .color(overlayColor.opacity(0.24)), lineWidth: 0.75)

                var lastDrawnY: CGFloat = .infinity
                for tick in rightAxis.ticks {
                    let y = geom.y(tick.value, height: size.height, axis: rightAxis)
                    guard abs(y - lastDrawnY) >= 13 else { continue }
                    lastDrawnY = y

                    var mark = Path()
                    mark.move(to: CGPoint(x: plotRight, y: y))
                    mark.addLine(to: CGPoint(x: plotRight + 3, y: y))
                    context.stroke(mark, with: .color(overlayColor.opacity(0.45)), lineWidth: 0.75)

                    let text = Text(tick.label)
                        .font(.system(size: 9.5).monospacedDigit())
                        .foregroundStyle(overlayColor.opacity(0.88))
                    context.draw(text, at: CGPoint(x: plotRight + geom.axisGap, y: y), anchor: .leading)
                }
            }
        }

        private static func appendStepped(
            _ range: Range<Int>,
            point: (Int) -> CGPoint,
            to stroke: inout Path,
            area: inout Path?,
            baseline: CGFloat
        ) {
            guard range.count >= 2 else { return }
            let first = point(range.lowerBound)
            var prev = first
            stroke.move(to: first)
            area?.move(to: CGPoint(x: first.x, y: baseline))
            area?.addLine(to: first)
            for i in (range.lowerBound + 1)..<range.upperBound {
                let curr = point(i)
                let corner = CGPoint(x: curr.x, y: prev.y)
                stroke.addLine(to: corner)
                stroke.addLine(to: curr)
                area?.addLine(to: corner)
                area?.addLine(to: curr)
                prev = curr
            }
            area?.addLine(to: CGPoint(x: prev.x, y: baseline))
            area?.closeSubpath()
        }

        @inline(never)
        private func traceSegmented(
            _ points: ArraySlice<MetricPoint>,
            discrete: Bool,
            baseline: CGFloat?,
            axis: AxisScale,
            clampX: Bool
        ) -> (stroke: Path, area: Path, dots: Path) {
            var stroke = Path(), area = Path(), dots = Path()
            func pointAt(_ index: Int) -> CGPoint {
                let point = points[index]
                // An overlay may start outside the visible window. Clip it after tracing.
                let x = geom.x(point.timestamp, width: size.width, end: snapshot.timestamp, span: effectiveSpan, clamped: clampX)
                return CGPoint(x: x, y: geom.y(point.value, height: size.height, axis: axis))
            }
            ChartCurve.forEachSegment(in: points) { range in
                if range.count == 1 {
                    let pt = pointAt(range.lowerBound)
                    dots.addEllipse(in: CGRect(x: pt.x - 2, y: pt.y - 2, width: 4, height: 4))
                } else if discrete {
                    var optArea: Path? = baseline != nil ? area : nil
                    Self.appendStepped(range, point: pointAt, to: &stroke, area: &optArea, baseline: baseline ?? 0)
                    if let updated = optArea { area = updated }
                } else if let baseline {
                    ChartCurve.append(range, point: pointAt, baseline: baseline, stroke: &stroke, area: &area)
                } else {
                    ChartCurve.appendStroke(range, point: pointAt, to: &stroke)
                }
            }
            return (stroke, area, dots)
        }

        var body: some View {
            let samples = snapshot.points
            let plotLeft = geom.plotLeft
            let plotWidth = geom.plotWidth(for: size.width)
            let plotHeight = geom.plotHeight(for: size.height)
            let plotRight = plotLeft + plotWidth
            let plotBottom = geom.padTop + plotHeight
            let areaBaselineY = axis.min < 0 ? geom.y(0, height: size.height, axis: axis) : plotBottom
            let hasMultiSeries = snapshot.subSeries.count > 1
            let rawEarliestSubTs: Double? = hasMultiSeries
                ? snapshot.subSeries.compactMap { $0.points.first?.timestamp }.min()
                : nil
            let renderLegacyPrefix: [MetricPoint] = {
                guard let cutoff = rawEarliestSubTs else { return [] }
                let count = samples.prefix { $0.timestamp < cutoff }.count
                guard count > 0 else { return [] }
                return Self.prepareRenderSeries(samples: samples[..<count], bucketSeconds: snapshot.bucketSeconds, plotWidth: plotWidth, span: effectiveSpan)
            }()
            let renderSamples = hasMultiSeries
                ? []
                : Self.prepareRenderSeries(samples: samples, bucketSeconds: snapshot.bucketSeconds, plotWidth: plotWidth, span: effectiveSpan)
            let activeOverlay = (overlaySnapshot?.points.isEmpty == false) ? overlaySnapshot : nil
            let renderSubSeries: [(key: String, points: [MetricPoint])] = hasMultiSeries
                ? snapshot.subSeries.map { ($0.key, Self.prepareRenderSeries(samples: $0.points, bucketSeconds: $0.bucketSeconds, plotWidth: plotWidth, span: effectiveSpan)) }
                : []
            let renderSecondary = (!hasMultiSeries && activeOverlay == nil && !snapshot.secondaryPoints.isEmpty)
                ? Self.prepareRenderSeries(samples: snapshot.secondaryPoints, bucketSeconds: snapshot.bucketSeconds, plotWidth: plotWidth, span: effectiveSpan)
                : []
            let renderOverlay: [MetricPoint] = activeOverlay.map { ov in
                Self.prepareRenderSeries(samples: overlayPoints, bucketSeconds: ov.bucketSeconds, plotWidth: plotWidth, span: effectiveSpan)
            } ?? []
            let xTicks = TimeAxisFormat.ticks(end: snapshot.timestamp, wallEnd: snapshot.wallTimestamp,
                                              span: effectiveSpan, plotWidth: plotWidth)
            let isDiscrete = AxisScale.isDiscreteMetric(key)

            Canvas { context, _ in
            // Keep both axes and the series in a single backing surface, including during transitions.
            drawYGrid(context, left: plotLeft, right: plotRight, bottom: plotBottom)
            // 1. Vertical time gridlines + X-axis labels
            var emphVGrid = Path()
            var regularVGrid = Path()
            var lastLabelRight: CGFloat = -1000
            for tick in xTicks {
                let x = geom.x(tick.timestamp, width: size.width, end: snapshot.timestamp, span: effectiveSpan)
                if tick.emphasized {
                    emphVGrid.move(to: CGPoint(x: x, y: geom.padTop))
                    emphVGrid.addLine(to: CGPoint(x: x, y: plotBottom))
                } else {
                    regularVGrid.move(to: CGPoint(x: x, y: geom.padTop))
                    regularVGrid.addLine(to: CGPoint(x: x, y: plotBottom))
                }

                let w = HistoryTextMetrics.axisLabelWidth(tick.label)
                let labelX: CGFloat
                let anchor: UnitPoint
                if x - w * 0.5 < plotLeft {
                    labelX = plotLeft
                    anchor = .leading
                } else if x + w * 0.5 > plotRight {
                    labelX = plotRight
                    anchor = .trailing
                } else {
                    labelX = x
                    anchor = .center
                }
                let leftEdge = anchor == .leading ? labelX : (anchor == .trailing ? labelX - w : labelX - w * 0.5)
                if leftEdge >= lastLabelRight + 8 {
                    let label = Text(tick.label)
                        .font(.system(size: 9.5, weight: tick.emphasized ? .medium : .regular).monospacedDigit())
                        .foregroundStyle(tick.emphasized ? primaryInk(0.68) : Color.secondary.opacity(0.82))
                    context.draw(label, at: CGPoint(x: labelX, y: plotBottom + 11), anchor: anchor)
                    lastLabelRight = leftEdge + w
                }
            }
            if !regularVGrid.isEmpty {
                context.stroke(regularVGrid, with: .color(primaryInk(0.055)), style: StrokeStyle(lineWidth: 0.75, dash: [2, 3]))
            }
            if !emphVGrid.isEmpty {
                context.stroke(emphVGrid, with: .color(primaryInk(0.11)), style: StrokeStyle(lineWidth: 0.75, dash: [2, 2.5]))
            }

            // 2. Subtle recording-start boundary marker when data covers only a small tail of a long window
            if showRecordingStart, let firstSample = samples.first {
                let startFrac = 1 - (snapshot.timestamp - firstSample.timestamp) / effectiveSpan
                if startFrac > 0.08 && startFrac < 0.96 {
                    let startX = plotLeft + startFrac * plotWidth
                    var marker = Path()
                    marker.move(to: CGPoint(x: startX, y: geom.padTop))
                    marker.addLine(to: CGPoint(x: startX, y: plotBottom))
                    context.stroke(marker, with: .color(tint.opacity(0.24)), style: StrokeStyle(lineWidth: 0.85, dash: [2, 2.5]))
                }
            }

            // 2b. System event timeline markers (sleep/wake, AC switch, thermal throttle, alerts, keep-awake)
            if !markers.events.isEmpty {
                markers.forEachVisible { event, x in
                    let color = event.kind.color
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: geom.padTop + 5))
                    line.addLine(to: CGPoint(x: x, y: plotBottom))
                    context.stroke(line, with: .color(color.opacity(0.32)), style: StrokeStyle(lineWidth: 0.9, dash: [2, 2.5]))

                    var diamond = Path()
                    let cy = geom.padTop + 2.5
                    diamond.move(to: CGPoint(x: x, y: cy - 3))
                    diamond.addLine(to: CGPoint(x: x + 3, y: cy))
                    diamond.addLine(to: CGPoint(x: x, y: cy + 3))
                    diamond.addLine(to: CGPoint(x: x - 3, y: cy))
                    diamond.closeSubpath()
                    context.fill(diamond, with: .color(color.opacity(0.85)))
                }
            }

            // 4. Split rendered points by contiguous segment and draw envelope band, area fill, and trend curve
            let hasSecondary = !renderSecondary.isEmpty
            let hasOverlay = !renderOverlay.isEmpty
            var avgLineY: CGFloat? = nil

            if hasMultiSeries {
                if !renderLegacyPrefix.isEmpty {
                    let legacy = traceSegmented(renderLegacyPrefix[...], discrete: isDiscrete, baseline: areaBaselineY, axis: axis, clampX: true)
                    let legacyGrad = Gradient(colors: [tint.opacity(0.10), tint.opacity(0.01)])
                    context.fill(legacy.area, with: .linearGradient(legacyGrad, startPoint: CGPoint(x: 0, y: geom.padTop), endPoint: CGPoint(x: 0, y: plotBottom)))
                    context.stroke(legacy.stroke, with: .color(tint.opacity(0.62)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    if !legacy.dots.isEmpty { context.fill(legacy.dots, with: .color(tint.opacity(0.68))) }
                }

                if !isDiscrete && axis.max > axis.min && averageValue.isFinite {
                    let avgY = geom.y(averageValue, height: size.height, axis: axis)
                    if avgY > geom.padTop + 6 && avgY < plotBottom - 6 {
                        var avgLine = Path()
                        avgLine.move(to: CGPoint(x: plotLeft, y: avgY))
                        avgLine.addLine(to: CGPoint(x: plotRight, y: avgY))
                        context.stroke(avgLine, with: .color(tint.opacity(0.30)), style: StrokeStyle(lineWidth: 0.9, dash: [4, 3]))
                        avgLineY = avgY
                    }
                }

                for (idx, sub) in renderSubSeries.enumerated() {
                    let subColor = HistoryPlot.subSeriesColor(for: sub.key, fallbackIndex: idx)
                    let traced = traceSegmented(sub.points[...], discrete: isDiscrete, baseline: areaBaselineY, axis: axis, clampX: true)
                    let subGrad = Gradient(colors: [subColor.opacity(hasOverlay ? 0.08 : 0.11), subColor.opacity(0.01)])
                    context.fill(traced.area, with: .linearGradient(subGrad, startPoint: CGPoint(x: 0, y: geom.padTop), endPoint: CGPoint(x: 0, y: plotBottom)))
                    context.stroke(traced.stroke, with: .color(subColor), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                    if !traced.dots.isEmpty { context.fill(traced.dots, with: .color(subColor)) }
                    if let tail = sub.points.last {
                        context.drawHaloDot(at: geom.position(tail, size: size, axis: axis, end: snapshot.timestamp, span: effectiveSpan), outer: 4.2, inner: 2.3, color: subColor, haloAlpha: 0.20)
                    }
                }
            } else {
                var strokePath = Path()
                var areaPath = Path()
                var envelopeFill = Path()
                var envelopeEdges = Path()
                var isolatedDots = Path()
                var isolatedBars = Path()

                func sampleX(_ index: Int) -> CGFloat {
                    geom.x(renderSamples[index].timestamp, width: size.width, end: snapshot.timestamp, span: effectiveSpan)
                }
                func meanPoint(_ index: Int) -> CGPoint {
                    CGPoint(x: sampleX(index), y: geom.y(renderSamples[index].value, height: size.height, axis: axis))
                }
                func boundPoint(_ index: Int, upper: Bool) -> CGPoint {
                    let reading = renderSamples[index]
                    return CGPoint(x: sampleX(index), y: geom.y(upper ? reading.max : reading.min, height: size.height, axis: axis))
                }

                ChartCurve.forEachSegment(in: renderSamples) { range in
                    let segHasSpread = range.contains { renderSamples[$0].hasSpread }
                    if range.count == 1 {
                        let i = range.lowerBound
                        let pt = meanPoint(i)
                        if segHasSpread {
                            let reading = renderSamples[i]
                            isolatedBars.move(to: CGPoint(x: pt.x, y: geom.y(reading.max, height: size.height, axis: axis)))
                            isolatedBars.addLine(to: CGPoint(x: pt.x, y: geom.y(reading.min, height: size.height, axis: axis)))
                        }
                        isolatedDots.addEllipse(in: CGRect(x: pt.x - 2.25, y: pt.y - 2.25, width: 4.5, height: 4.5))
                    } else {
                        if segHasSpread && !isDiscrete {
                            let high = boundPoint(range.lowerBound, upper: true)
                            envelopeFill.move(to: high)
                            envelopeEdges.move(to: high)
                            for index in (range.lowerBound + 1)..<range.upperBound {
                                let pt = boundPoint(index, upper: true)
                                envelopeFill.addLine(to: pt)
                                envelopeEdges.addLine(to: pt)
                            }
                            let lastIdx = range.upperBound - 1
                            let low = boundPoint(lastIdx, upper: false)
                            envelopeFill.addLine(to: low)
                            envelopeEdges.move(to: low)
                            for index in stride(from: lastIdx - 1, through: range.lowerBound, by: -1) {
                                let pt = boundPoint(index, upper: false)
                                envelopeFill.addLine(to: pt)
                                envelopeEdges.addLine(to: pt)
                            }
                            envelopeFill.closeSubpath()
                        }
                        if isDiscrete {
                            var optArea: Path? = areaPath
                            Self.appendStepped(range, point: meanPoint, to: &strokePath, area: &optArea, baseline: areaBaselineY)
                            if let updated = optArea { areaPath = updated }
                        } else {
                            ChartCurve.append(range, point: meanPoint, baseline: areaBaselineY, stroke: &strokePath, area: &areaPath)
                        }
                    }
                }

                let gradient = Gradient(colors: [tint.opacity((hasSecondary || hasOverlay) ? 0.14 : 0.20), tint.opacity(0.01)])
                context.fill(areaPath, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: geom.padTop), endPoint: CGPoint(x: 0, y: plotBottom)))
                if !envelopeFill.isEmpty {
                    context.fill(envelopeFill, with: .color(tint.opacity((hasSecondary || hasOverlay) ? 0.08 : 0.15)))
                    context.stroke(envelopeEdges, with: .color(tint.opacity((hasSecondary || hasOverlay) ? 0.16 : 0.24)), lineWidth: 0.5)
                }
                if !isolatedBars.isEmpty {
                    context.stroke(isolatedBars, with: .color(tint.opacity(0.45)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }

                // 5. Subtle average reference line (pill label drawn on top after curves so it never collides)
                if !isDiscrete && axis.max > axis.min && averageValue.isFinite {
                    let avgY = geom.y(averageValue, height: size.height, axis: axis)
                    if avgY > geom.padTop + 6 && avgY < plotBottom - 6 {
                        var avgLine = Path()
                        avgLine.move(to: CGPoint(x: plotLeft, y: avgY))
                        avgLine.addLine(to: CGPoint(x: plotRight, y: avgY))
                        context.stroke(avgLine, with: .color(tint.opacity(0.34)), style: StrokeStyle(lineWidth: 0.9, dash: [4, 3]))
                        avgLineY = avgY
                    }
                }

                context.stroke(strokePath, with: .color(tint), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                if !isolatedDots.isEmpty {
                    context.fill(isolatedDots, with: .color(tint))
                }

                // 5b. Combined secondary series (e.g. cpu.system overlaid on cpu.usage)
                if hasSecondary {
                    let sec = traceSegmented(renderSecondary[...], discrete: false, baseline: areaBaselineY,
                                             axis: axis, clampX: true)
                    let secColor = Color.red
                    let secGrad = Gradient(colors: [secColor.opacity(0.20), secColor.opacity(0.02)])
                    context.fill(sec.area, with: .linearGradient(secGrad, startPoint: CGPoint(x: 0, y: geom.padTop), endPoint: CGPoint(x: 0, y: plotBottom)))
                    context.stroke(sec.stroke, with: .color(secColor), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                    if !sec.dots.isEmpty { context.fill(sec.dots, with: .color(secColor)) }
                    if let tail = renderSecondary.last {
                        context.drawHaloDot(at: geom.position(tail, size: size, axis: axis, end: snapshot.timestamp, span: effectiveSpan), outer: 3.5, inner: 2, color: secColor, haloAlpha: 0.20)
                    }
                }
            }

            // 5c. Comparison overlay curve (independent or shared axis)
            if hasOverlay, let ovSnap = activeOverlay {
                let ovAxis = overlayAxis ?? axis
                let windowStart = snapshot.timestamp - effectiveSpan
                let upperCut = snapshot.timestamp + max(snapshot.bucketSeconds, ovSnap.bucketSeconds)
                let trimmedStart = renderOverlay.drop { $0.timestamp < windowStart - ovSnap.bucketSeconds }
                let endIdx = trimmedStart.prefix { $0.timestamp <= upperCut }.endIndex
                let visibleOv = trimmedStart[..<endIdx]
                let ov = traceSegmented(visibleOv, discrete: AxisScale.isDiscreteMetric(ovSnap.metric),
                                        baseline: nil, axis: ovAxis, clampX: false)
                var clipped = context
                clipped.clip(to: Path(CGRect(x: plotLeft - 2, y: geom.padTop - 4, width: plotWidth + 4, height: plotHeight + 8)))
                clipped.stroke(ov.stroke, with: .color(overlayColor), style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round, dash: [5, 3]))
                if !ov.dots.isEmpty { clipped.fill(ov.dots, with: .color(overlayColor)) }
                if let tail = visibleOv.last, tail.timestamp >= windowStart, tail.timestamp <= upperCut {
                    clipped.drawHaloDot(at: geom.position(tail, size: size, axis: ovAxis, end: snapshot.timestamp, span: effectiveSpan), outer: 4, inner: 2.2, color: overlayColor, haloAlpha: 0.22)
                }
            }

            // 6. Crisp latest-point indicator
            if !hasMultiSeries, let tail = renderSamples.last {
                context.drawHaloDot(at: geom.position(tail, size: size, axis: axis, end: snapshot.timestamp, span: effectiveSpan), outer: 4.5, inner: 2.4, color: tint, haloAlpha: 0.20)
            }

            // 7. Frosted pill tag for the average reference line (anchored left, clear of the live tail)
            if let avgY = avgLineY {
                let avgText = context.resolve(
                    Text(L("均值"))
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(tint.opacity(0.92))
                )
                let textSize = avgText.measure(in: CGSize(width: 80, height: 16))
                let pillW = textSize.width + 8
                let pillH = textSize.height + 3
                let pillY = avgY > geom.padTop + pillH + 3 ? avgY - pillH - 2 : avgY + 2
                let pillRect = CGRect(x: plotLeft + 3, y: pillY, width: pillW, height: pillH)
                let pillPath = Path(roundedRect: pillRect, cornerRadius: pillH / 2)
                context.fill(pillPath, with: .color(Color(nsColor: .controlBackgroundColor).opacity(0.9)))
                context.stroke(pillPath, with: .color(tint.opacity(0.28)), lineWidth: 0.6)
                context.draw(avgText, at: CGPoint(x: pillRect.midX, y: pillRect.midY), anchor: .center)
            }
        }
    }

    /// Rounds visual bucket widths to fixed time grid steps so historical buckets stay anchored
    /// as `snapshot.timestamp` advances every second, eliminating curve jitter on long windows.
    private static func stableBucketSpan(_ raw: Double) -> Double {
        let steps: [Double] = [
            1, 2, 5, 10, 15, 20, 30,
            60, 120, 180, 300, 600, 900, 1200, 1800,
            3600, 7200, 10800, 14400, 21600, 28800, 43200, 86400
        ]
        for step in steps where step >= raw { return step }
        return ceil(raw / 86400) * 86400
    }

    /// Aggregates series into fixed time-aligned visual buckets (~3 pt each), emitting the
    /// bucket mean for the primary trend curve alongside exact min–max envelope bounds.
    @inline(never)
    private static func prepareRenderSeries(samples: [MetricPoint], bucketSeconds: Double, plotWidth: CGFloat, span: Double) -> [MetricPoint] {
        prepareRenderSeries(samples: samples[...], bucketSeconds: bucketSeconds, plotWidth: plotWidth, span: span, original: samples)
    }

    private static func prepareRenderSeries(samples: ArraySlice<MetricPoint>, bucketSeconds: Double, plotWidth: CGFloat,
                                            span: Double, original: [MetricPoint]? = nil) -> [MetricPoint] {
        guard samples.count >= 2 else { return original ?? Array(samples) }
        let targetBuckets = max(48, Int((plotWidth / 3.0).rounded()))
        let windowSpan = max(1, span)
        let bucketSpan = stableBucketSpan(max(bucketSeconds, windowSpan / Double(targetBuckets)))
        if bucketSpan <= bucketSeconds && samples.count <= targetBuckets {
            return original ?? Array(samples)
        }

        var out: [MetricPoint] = []
        out.reserveCapacity(min(samples.count, targetBuckets + 16))

        var currentBucket: Int64 = Int64.min
        var currentSegment = Int.min
        var sumVal = 0.0
        var sumTs = 0.0
        var count = 0
        var minVal = Double.infinity
        var maxVal = -Double.infinity

        func flushBucket() {
            guard count > 0 else { return }
            let meanVal = sumVal / Double(count)
            let meanTs = sumTs / Double(count)
            out.append(MetricPoint(
                timestamp: meanTs,
                value: meanVal,
                min: min(minVal, meanVal),
                max: max(maxVal, meanVal),
                segment: currentSegment
            ))
            sumVal = 0
            sumTs = 0
            count = 0
            minVal = .infinity
            maxVal = -.infinity
        }

        for p in samples {
            let bucket = Int64(floor(p.timestamp / bucketSpan))
            if p.segment != currentSegment || bucket != currentBucket {
                flushBucket()
                currentSegment = p.segment
                currentBucket = bucket
            }
            sumVal += p.value
            sumTs += p.timestamp
            count += 1
            if p.min < minVal { minVal = p.min }
            if p.max > maxVal { maxVal = p.max }
        }
        flushBucket()
        return out
    }
    }
}
