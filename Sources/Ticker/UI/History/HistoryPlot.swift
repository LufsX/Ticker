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

    @State private var fitScope: FitScope?
    @State private var fitGeneration = 0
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

    static func overlayColor(primaryKey: String, overlayKey: String) -> Color {
        let primaryBucket = colorBucket(for: primaryKey)
        let overlayBucket = colorBucket(for: overlayKey)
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

        func x(_ timestamp: Double, width: CGFloat, end: Double, span: Double) -> CGFloat {
            let fraction = span > 0 ? 1 - (end - timestamp) / span : 1
            return plotLeft + min(max(fraction, 0), 1) * plotWidth(for: width)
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
        return AnyView(ZStack {
            if let first = samples.first, let last = samples.last {
                makeInteractivePlot(samples: samples, first: first, last: last)
                    .transition(.opacity)
            } else {
                EmptyStateView(
                    icon: "clock.arrow.circlepath",
                    title: L("当前窗口暂无采样数据"),
                    detail: L("可切换更短窗口或等待新数据写入")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(PanelMotion.standard(reduced: reduced), value: isEmpty))
    }

    @inline(never)
    private func makeInteractivePlot(samples: [MetricPoint], first: MetricPoint, last: MetricPoint) -> InteractivePlot {
        let stats = computeStats(samples, bucketSeconds: snapshot.bucketSeconds)
        let validOverlay = overlaySnapshot.flatMap { ov in
            (ov.metric != key && ov.window == seconds && !ov.points.isEmpty) ? ov : nil
        }
        let activeOverlayKey = validOverlay?.metric ?? (overlayMetric != key ? overlayMetric : nil)
        let resolvedOverlayColor = activeOverlayKey.map { Self.overlayColor(primaryKey: key, overlayKey: $0) } ?? .orange

        let axis: AxisScale
        let overlayAxis: AxisScale?
        let rightAxis: AxisScale?
        if let ov = validOverlay {
            let ovStats = computeStats(ov.points, bucketSeconds: ov.bucketSeconds)
            if AxisScale.sharesAxis(primary: key, overlay: ov.metric) {
                axis = AxisScale.make(key: key, low: min(stats.low, ovStats.low), high: max(stats.high, ovStats.high))
                overlayAxis = axis
                rightAxis = nil
            } else {
                axis = AxisScale.make(key: key, low: stats.low, high: stats.high)
                let secondary = AxisScale.make(key: ov.metric, low: ovStats.low, high: ovStats.high)
                overlayAxis = secondary
                rightAxis = secondary
            }
        } else {
            axis = AxisScale.make(key: key, low: stats.low, high: stats.high)
            overlayAxis = nil
            rightAxis = nil
        }

        let geom = ChartGeometry(
            axisWidth: Self.measuredAxisWidth(axis),
            rightAxisWidth: rightAxis.map(Self.measuredAxisWidth) ?? 0
        )

        let spanSeconds = max(0, Int((last.timestamp - first.timestamp).rounded()))
        let isSparse = seconds > 60 && samples.count >= 2 && Double(spanSeconds) < Double(seconds) * 0.6
        let currentScope = FitScope(metric: key, window: seconds)
        let scopedFit = fitScope == currentScope
        let activeFit = isSparse && scopedFit
        let effectiveSpan = activeFit
            ? max(10, (snapshot.timestamp - first.timestamp) * 1.05)
            : Double(max(1, seconds))
        let fitBinding = Binding<Bool>(
            get: { fitScope == currentScope },
            set: { next in
                fitScope = next ? currentScope : nil
                fitGeneration &+= 1
            }
        )

        return InteractivePlot(
            snapshot: snapshot,
            hasAnySpread: stats.hasSpread,
            last: last,
            geom: geom,
            axis: axis,
            averageValue: stats.average,
            average: MetricFormat.display(key, stats.average),
            minimum: MetricFormat.display(key, stats.low),
            maximum: MetricFormat.display(key, stats.high),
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
            overlayAxis: overlayAxis,
            rightAxis: rightAxis,
            overlayColor: resolvedOverlayColor,
            switchKind: switchKind
        )
    }

    @inline(never)
    private func computeStats(_ samples: [MetricPoint], bucketSeconds: Double) -> (low: Double, high: Double, average: Double, hasSpread: Bool) {
        var hasSpread = false
        var lo = samples[0].min
        var hi = samples[0].max
        var weightedSum = 0.0
        var totalWeight = 0.0
        let maxGapWeight = max(bucketSeconds, 10)
        for i in samples.indices {
            let p = samples[i]
            if p.hasSpread { hasSpread = true }
            if p.min < lo { lo = p.min }
            if p.max > hi { hi = p.max }
            let weight: Double
            if i > 0 && samples[i - 1].segment == p.segment {
                let dt = p.timestamp - samples[i - 1].timestamp
                weight = dt > 0 ? min(dt, maxGapWeight * 2) : 1
            } else {
                weight = min(bucketSeconds, maxGapWeight)
            }
            weightedSum += p.value * weight
            totalWeight += weight
        }
        let avg = totalWeight > 0 ? weightedSum / totalWeight : samples[0].value
        return (lo, hi, avg, hasSpread)
    }

    /// Equatable static Y-axis grid + labels layer so live sample ticks skip
    /// horizontal gridline and Y-label rasterization whenever the Y-axis scale is unchanged.
    struct YAxisGridCanvas: View, Equatable {
        let axis: AxisScale
        var rightAxis: AxisScale? = nil
        var rightTint: Color = .secondary
        let geom: ChartGeometry
        let size: CGSize

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.size == rhs.size
                && lhs.geom.axisWidth == rhs.geom.axisWidth
                && lhs.geom.rightAxisWidth == rhs.geom.rightAxisWidth
                && lhs.axis == rhs.axis
                && lhs.rightAxis == rhs.rightAxis
                && (lhs.rightAxis == nil || lhs.rightTint == rhs.rightTint)
        }

        var body: some View {
            let plotLeft = geom.plotLeft
            let plotRight = plotLeft + geom.plotWidth(for: size.width)
            let plotBottom = geom.padTop + geom.plotHeight(for: size.height)
            Canvas { context, _ in
                for (index, tick) in axis.ticks.enumerated() {
                    let y = geom.y(tick.value, height: size.height, axis: axis)
                    let isZeroCrossing = axis.min < 0 && axis.max > 0 && abs(tick.value) < 1e-9
                    let isBaseline = index == 0 || isZeroCrossing

                    var grid = Path()
                    grid.move(to: CGPoint(x: plotLeft, y: y))
                    grid.addLine(to: CGPoint(x: plotRight, y: y))
                    if isBaseline {
                        context.stroke(grid, with: .color(.primary.opacity(0.15)), lineWidth: 0.75)
                    } else {
                        context.stroke(grid, with: .color(.primary.opacity(0.08)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                    }

                    let text = Text(tick.label)
                        .font(.system(size: 9.5).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.85))
                    context.draw(text, at: CGPoint(x: geom.axisWidth, y: y), anchor: .trailing)
                }

                if let rightAxis {
                    var spine = Path()
                    spine.move(to: CGPoint(x: plotRight, y: geom.padTop))
                    spine.addLine(to: CGPoint(x: plotRight, y: plotBottom))
                    context.stroke(spine, with: .color(rightTint.opacity(0.24)), lineWidth: 0.75)

                    var lastDrawnY: CGFloat = .infinity
                    for tick in rightAxis.ticks {
                        let y = geom.y(tick.value, height: size.height, axis: rightAxis)
                        guard abs(y - lastDrawnY) >= 13 else { continue }
                        lastDrawnY = y

                        var mark = Path()
                        mark.move(to: CGPoint(x: plotRight, y: y))
                        mark.addLine(to: CGPoint(x: plotRight + 3, y: y))
                        context.stroke(mark, with: .color(rightTint.opacity(0.45)), lineWidth: 0.75)

                        let text = Text(tick.label)
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(rightTint.opacity(0.88))
                        context.draw(text, at: CGPoint(x: plotRight + geom.axisGap, y: y), anchor: .leading)
                    }
                }
            }
        }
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
        var overlayColor: Color = .orange

        private var key: String { snapshot.metric }
        private var tint: Color { TickerMeta.metricColor(for: key) }

        private static func sameSnapshot(_ lhs: HistorySnapshot, _ rhs: HistorySnapshot, checkSecondary: Bool) -> Bool {
            let step = lhs.bucketSeconds >= 300 ? max(1.0, lhs.bucketSeconds / 20.0) : 0.0
            let sameTime = step > 0
                ? Int(lhs.timestamp / step) == Int(rhs.timestamp / step)
                : lhs.timestamp == rhs.timestamp
            return sameTime
                && lhs.metric == rhs.metric
                && lhs.window == rhs.window
                && lhs.points.count == rhs.points.count
                && (!checkSecondary || lhs.secondaryPoints.count == rhs.secondaryPoints.count)
                && lhs.points.last == rhs.points.last
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            guard sameSnapshot(lhs.snapshot, rhs.snapshot, checkSecondary: true)
                && lhs.axis == rhs.axis
                && lhs.effectiveSpan == rhs.effectiveSpan
                && lhs.averageValue == rhs.averageValue
                && lhs.showRecordingStart == rhs.showRecordingStart
                && lhs.size == rhs.size
                && lhs.geom.axisWidth == rhs.geom.axisWidth
                && lhs.geom.rightAxisWidth == rhs.geom.rightAxisWidth else { return false }

            switch (lhs.overlaySnapshot, rhs.overlaySnapshot) {
            case (nil, nil): return true
            case let (lOv?, rOv?):
                return sameSnapshot(lOv, rOv, checkSecondary: false)
                    && lhs.overlayAxis == rhs.overlayAxis
                    && lhs.overlayColor == rhs.overlayColor
            default: return false
            }
        }

        private static func drawTailDot(_ ctx: GraphicsContext, at pt: CGPoint, outer: CGFloat, inner: CGFloat, color: Color, alpha: Double = 0.20) {
            ctx.fill(Path(ellipseIn: CGRect(x: pt.x - outer, y: pt.y - outer, width: outer * 2, height: outer * 2)), with: .color(color.opacity(alpha)))
            ctx.fill(Path(ellipseIn: CGRect(x: pt.x - inner, y: pt.y - inner, width: inner * 2, height: inner * 2)), with: .color(color))
        }

        private static func appendStepped(_ pts: [CGPoint], to stroke: inout Path, area: inout Path?, baseline: CGFloat) {
            guard let first = pts.first, let last = pts.last else { return }
            stroke.move(to: first)
            area?.move(to: CGPoint(x: first.x, y: baseline))
            area?.addLine(to: first)
            for i in 1..<pts.count {
                let corner = CGPoint(x: pts[i].x, y: pts[i - 1].y)
                stroke.addLine(to: corner)
                stroke.addLine(to: pts[i])
                area?.addLine(to: corner)
                area?.addLine(to: pts[i])
            }
            area?.addLine(to: CGPoint(x: last.x, y: baseline))
            area?.closeSubpath()
        }

        @inline(never)
        private static func traceSegmented(
            _ points: [MetricPoint],
            discrete: Bool,
            baseline: CGFloat?,
            project: (MetricPoint) -> CGPoint
        ) -> (stroke: Path, area: Path, dots: Path) {
            var stroke = Path(), area = Path(), dots = Path()
            var run: [CGPoint] = []
            var seg: Int?
            func flush() {
                guard let first = run.first else { return }
                if run.count == 1 {
                    dots.addEllipse(in: CGRect(x: first.x - 2, y: first.y - 2, width: 4, height: 4))
                } else if discrete {
                    var optArea: Path? = baseline != nil ? area : nil
                    appendStepped(run, to: &stroke, area: &optArea, baseline: baseline ?? 0)
                    if let updated = optArea { area = updated }
                } else if let baseline {
                    ChartCurve.append(run, baseline: baseline, stroke: &stroke, area: &area)
                } else {
                    ChartCurve.appendStroke(run, to: &stroke)
                }
                run.removeAll(keepingCapacity: true)
            }
            for rp in points {
                if seg != nil && seg != rp.segment { flush() }
                run.append(project(rp))
                seg = rp.segment
            }
            flush()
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
            let renderSamples = Self.prepareRenderSeries(samples: samples, bucketSeconds: snapshot.bucketSeconds, plotWidth: plotWidth, span: effectiveSpan)
            let activeOverlay = (overlaySnapshot?.points.isEmpty == false) ? overlaySnapshot : nil
            let renderSecondary = (activeOverlay == nil && !snapshot.secondaryPoints.isEmpty)
                ? Self.prepareRenderSeries(samples: snapshot.secondaryPoints, bucketSeconds: snapshot.bucketSeconds, plotWidth: plotWidth, span: effectiveSpan)
                : []
            let renderOverlay: [MetricPoint] = activeOverlay.map { ov in
                Self.prepareRenderSeries(samples: ov.points, bucketSeconds: ov.bucketSeconds, plotWidth: plotWidth, span: effectiveSpan)
            } ?? []
            let xTicks = TimeAxisFormat.ticks(end: snapshot.timestamp, wallEnd: snapshot.wallTimestamp,
                                              span: effectiveSpan, plotWidth: plotWidth)
            let isDiscrete = AxisScale.isDiscreteMetric(key)

            Canvas { context, _ in
            // 1. Vertical time gridlines + X-axis labels
            var lastLabelRight: CGFloat = -1000
            for tick in xTicks {
                let x = geom.x(tick.timestamp, width: size.width, end: snapshot.timestamp, span: effectiveSpan)
                var vGrid = Path()
                vGrid.move(to: CGPoint(x: x, y: geom.padTop))
                vGrid.addLine(to: CGPoint(x: x, y: plotBottom))
                if tick.emphasized {
                    context.stroke(vGrid, with: .color(.primary.opacity(0.11)), style: StrokeStyle(lineWidth: 0.75, dash: [2, 2.5]))
                } else {
                    context.stroke(vGrid, with: .color(.primary.opacity(0.055)), style: StrokeStyle(lineWidth: 0.75, dash: [2, 3]))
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
                        .foregroundStyle(tick.emphasized ? Color.primary.opacity(0.68) : Color.secondary.opacity(0.82))
                    context.draw(label, at: CGPoint(x: labelX, y: plotBottom + 11), anchor: anchor)
                    lastLabelRight = leftEdge + w
                }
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

            // 4. Split rendered points by contiguous segment and draw envelope band, area fill, and trend curve
            var strokePath = Path()
            var areaPath = Path()
            var envelopeFill = Path()
            var envelopeEdges = Path()
            var isolatedDots = Path()
            var isolatedBars = Path()

            var segMean: [CGPoint] = []
            var segHigh: [CGPoint] = []
            var segLow: [CGPoint] = []
            var segHasSpread = false
            var currentSegment: Int?

            func flushSegment() {
                guard let first = segMean.first else { return }
                if segMean.count == 1 {
                    if segHasSpread, let hiPt = segHigh.first, let loPt = segLow.first {
                        isolatedBars.move(to: hiPt)
                        isolatedBars.addLine(to: loPt)
                    }
                    isolatedDots.addEllipse(in: CGRect(x: first.x - 2.25, y: first.y - 2.25, width: 4.5, height: 4.5))
                } else {
                    if segHasSpread && !isDiscrete {
                        envelopeFill.move(to: segHigh[0])
                        for pt in segHigh.dropFirst() { envelopeFill.addLine(to: pt) }
                        for pt in segLow.reversed() { envelopeFill.addLine(to: pt) }
                        envelopeFill.closeSubpath()

                        envelopeEdges.move(to: segHigh[0])
                        for pt in segHigh.dropFirst() { envelopeEdges.addLine(to: pt) }
                        envelopeEdges.move(to: segLow[0])
                        for pt in segLow.dropFirst() { envelopeEdges.addLine(to: pt) }
                    }

                    if isDiscrete {
                        var optArea: Path? = areaPath
                        Self.appendStepped(segMean, to: &strokePath, area: &optArea, baseline: areaBaselineY)
                        if let updated = optArea { areaPath = updated }
                    } else {
                        ChartCurve.append(segMean, baseline: areaBaselineY, stroke: &strokePath, area: &areaPath)
                    }
                }
                segMean.removeAll(keepingCapacity: true)
                segHigh.removeAll(keepingCapacity: true)
                segLow.removeAll(keepingCapacity: true)
                segHasSpread = false
            }

            for rp in renderSamples {
                let x = geom.x(rp.timestamp, width: size.width, end: snapshot.timestamp, span: effectiveSpan)
                let yVal = geom.y(rp.value, height: size.height, axis: axis)
                let yHi = geom.y(rp.max, height: size.height, axis: axis)
                let yLo = geom.y(rp.min, height: size.height, axis: axis)
                if currentSegment != nil && currentSegment != rp.segment {
                    flushSegment()
                }
                segMean.append(CGPoint(x: x, y: yVal))
                segHigh.append(CGPoint(x: x, y: yHi))
                segLow.append(CGPoint(x: x, y: yLo))
                if rp.hasSpread { segHasSpread = true }
                currentSegment = rp.segment
            }
            flushSegment()

            let hasSecondary = !renderSecondary.isEmpty
            let hasOverlay = !renderOverlay.isEmpty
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
            var avgLineY: CGFloat? = nil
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
                let sec = Self.traceSegmented(renderSecondary, discrete: false, baseline: areaBaselineY) {
                    geom.position($0, size: size, axis: axis, end: snapshot.timestamp, span: effectiveSpan)
                }
                let secColor = Color.red
                let secGrad = Gradient(colors: [secColor.opacity(0.20), secColor.opacity(0.02)])
                context.fill(sec.area, with: .linearGradient(secGrad, startPoint: CGPoint(x: 0, y: geom.padTop), endPoint: CGPoint(x: 0, y: plotBottom)))
                context.stroke(sec.stroke, with: .color(secColor), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                if !sec.dots.isEmpty { context.fill(sec.dots, with: .color(secColor)) }
                if let tail = renderSecondary.last {
                    Self.drawTailDot(context, at: geom.position(tail, size: size, axis: axis, end: snapshot.timestamp, span: effectiveSpan), outer: 3.5, inner: 2, color: secColor)
                }
            }

            // 5c. Comparison overlay curve (independent or shared axis)
            if hasOverlay, let ovSnap = activeOverlay {
                let ovAxis = overlayAxis ?? axis
                let windowStart = snapshot.timestamp - effectiveSpan
                let visibleOv = renderOverlay.filter { $0.timestamp >= windowStart - ovSnap.bucketSeconds }
                let ov = Self.traceSegmented(visibleOv, discrete: AxisScale.isDiscreteMetric(ovSnap.metric), baseline: nil) { rp in
                    let rawFraction = effectiveSpan > 0 ? 1 - (snapshot.timestamp - rp.timestamp) / effectiveSpan : 1
                    return CGPoint(x: plotLeft + CGFloat(rawFraction) * plotWidth, y: geom.y(rp.value, height: size.height, axis: ovAxis))
                }
                var clipped = context
                clipped.clip(to: Path(CGRect(x: plotLeft - 2, y: geom.padTop - 4, width: plotWidth + 4, height: plotHeight + 8)))
                clipped.stroke(ov.stroke, with: .color(overlayColor), style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round, dash: [5, 3]))
                if !ov.dots.isEmpty { clipped.fill(ov.dots, with: .color(overlayColor)) }
                if let tail = renderOverlay.last, tail.timestamp >= windowStart {
                    Self.drawTailDot(clipped, at: geom.position(tail, size: size, axis: ovAxis, end: snapshot.timestamp, span: effectiveSpan), outer: 4, inner: 2.2, color: overlayColor, alpha: 0.22)
                }
            }

            // 6. Crisp latest-point indicator
            if let tail = renderSamples.last {
                Self.drawTailDot(context, at: geom.position(tail, size: size, axis: axis, end: snapshot.timestamp, span: effectiveSpan), outer: 4.5, inner: 2.4, color: tint)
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
        guard samples.count >= 2 else { return samples }
        let targetBuckets = max(48, Int((plotWidth / 3.0).rounded()))
        let windowSpan = max(1, span)
        let bucketSpan = stableBucketSpan(max(bucketSeconds, windowSpan / Double(targetBuckets)))
        if bucketSpan <= bucketSeconds && samples.count <= targetBuckets {
            return samples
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
