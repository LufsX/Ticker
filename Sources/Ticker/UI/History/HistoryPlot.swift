import SwiftUI

struct HistoryPlot: View {
    let snapshot: HistorySnapshot
    private var key: String { snapshot.metric }
    private var seconds: Int { snapshot.window }
    let matchedFromOverview: Bool
    let metricNamespace: Namespace.ID
    var showTitle: Bool = true

    @State private var fitToData = false
    private var tint: Color { TickerMeta.metricColor(for: key) }

    struct ChartGeometry {
        let padTop: CGFloat = 10
        let padBottom: CGFloat = 20
        let padRight: CGFloat = 8
        let axisGap: CGFloat = 8
        let axisWidth: CGFloat

        var plotLeft: CGFloat { axisWidth + axisGap }
        func plotWidth(for totalWidth: CGFloat) -> CGFloat { max(1, totalWidth - plotLeft - padRight) }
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

    var body: some View {
        let samples = snapshot.points
        if let first = samples.first, let last = samples.last {
            let stats = computeStats(samples)
            let axis = AxisScale.make(key: key, low: stats.low, high: stats.high)
            let maxLabelWidth = axis.ticks.reduce(CGFloat(28)) { acc, tick in
                max(acc, HistoryTextMetrics.axisLabelWidth(tick.label))
            }
            let geom = ChartGeometry(axisWidth: min(max(maxLabelWidth, 30), 76))

            let spanSeconds = max(0, Int((last.timestamp - first.timestamp).rounded()))
            let isSparse = seconds > 60 && samples.count >= 2 && Double(spanSeconds) < Double(seconds) * 0.6
            let activeFit = isSparse && fitToData
            let effectiveSpan = activeFit
                ? max(10, (snapshot.timestamp - first.timestamp) * 1.05)
                : Double(max(1, seconds))

            InteractivePlot(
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
                fitToData: $fitToData,
                matchedFromOverview: matchedFromOverview,
                metricNamespace: metricNamespace,
                showTitle: showTitle
            )
            .onChange(of: seconds) { _, _ in fitToData = false }
            .onChange(of: key) { _, _ in fitToData = false }
        } else {
            EmptyStateView(
                icon: "clock.arrow.circlepath",
                title: L("当前窗口暂无采样数据"),
                detail: L("可切换更短窗口或等待新数据写入")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func computeStats(_ samples: [MetricPoint]) -> (low: Double, high: Double, average: Double, hasSpread: Bool) {
        var hasSpread = false
        var lo = samples[0].min
        var hi = samples[0].max
        var weightedSum = 0.0
        var totalWeight = 0.0
        let maxGapWeight = max(snapshot.bucketSeconds, 10)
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
                weight = min(snapshot.bucketSeconds, maxGapWeight)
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
        let geom: ChartGeometry
        let size: CGSize

        static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.size == rhs.size,
                  lhs.geom.axisWidth == rhs.geom.axisWidth,
                  lhs.axis.min == rhs.axis.min,
                  lhs.axis.max == rhs.axis.max,
                  lhs.axis.ticks.count == rhs.axis.ticks.count else { return false }
            for i in lhs.axis.ticks.indices {
                if lhs.axis.ticks[i].value != rhs.axis.ticks[i].value
                    || lhs.axis.ticks[i].label != rhs.axis.ticks[i].label {
                    return false
                }
            }
            return true
        }

        var body: some View {
            let plotLeft = geom.plotLeft
            let plotRight = plotLeft + geom.plotWidth(for: size.width)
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

        private var key: String { snapshot.metric }
        private var tint: Color { TickerMeta.metricColor(for: key) }

        static func == (lhs: Self, rhs: Self) -> Bool {
            let tsStep = lhs.snapshot.bucketSeconds >= 300 ? max(1.0, lhs.snapshot.bucketSeconds / 20.0) : 0.0
            let sameTime = tsStep > 0
                ? Int(lhs.snapshot.timestamp / tsStep) == Int(rhs.snapshot.timestamp / tsStep)
                : lhs.snapshot.timestamp == rhs.snapshot.timestamp
            return sameTime
                && lhs.snapshot.metric == rhs.snapshot.metric
                && lhs.snapshot.window == rhs.snapshot.window
                && lhs.snapshot.points.count == rhs.snapshot.points.count
                && lhs.snapshot.secondaryPoints.count == rhs.snapshot.secondaryPoints.count
                && lhs.snapshot.points.last == rhs.snapshot.points.last
                && lhs.effectiveSpan == rhs.effectiveSpan
                && lhs.averageValue == rhs.averageValue
                && lhs.showRecordingStart == rhs.showRecordingStart
                && lhs.size == rhs.size
                && lhs.geom.axisWidth == rhs.geom.axisWidth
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
            let renderSecondary = snapshot.secondaryPoints.isEmpty ? [] : Self.prepareRenderSeries(samples: snapshot.secondaryPoints, bucketSeconds: snapshot.bucketSeconds, plotWidth: plotWidth, span: effectiveSpan)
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
                guard let first = segMean.first, let last = segMean.last else { return }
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
                        strokePath.move(to: first)
                        areaPath.move(to: CGPoint(x: first.x, y: areaBaselineY))
                        areaPath.addLine(to: first)
                        for i in 1..<segMean.count {
                            let prev = segMean[i - 1]
                            let curr = segMean[i]
                            let corner = CGPoint(x: curr.x, y: prev.y)
                            strokePath.addLine(to: corner)
                            strokePath.addLine(to: curr)
                            areaPath.addLine(to: corner)
                            areaPath.addLine(to: curr)
                        }
                        areaPath.addLine(to: CGPoint(x: last.x, y: areaBaselineY))
                        areaPath.closeSubpath()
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
            let gradient = Gradient(colors: [tint.opacity(hasSecondary ? 0.16 : 0.20), tint.opacity(0.01)])
            context.fill(areaPath, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: geom.padTop), endPoint: CGPoint(x: 0, y: plotBottom)))
            if !envelopeFill.isEmpty {
                context.fill(envelopeFill, with: .color(tint.opacity(hasSecondary ? 0.09 : 0.15)))
                context.stroke(envelopeEdges, with: .color(tint.opacity(hasSecondary ? 0.17 : 0.24)), lineWidth: 0.5)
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
                var secStroke = Path()
                var secArea = Path()
                var secDots = Path()
                var secRun: [CGPoint] = []
                var secSeg: Int?
                func flushSecondary() {
                    guard let first = secRun.first else { return }
                    if secRun.count == 1 {
                        secDots.addEllipse(in: CGRect(x: first.x - 2, y: first.y - 2, width: 4, height: 4))
                    } else {
                        ChartCurve.append(secRun, baseline: areaBaselineY, stroke: &secStroke, area: &secArea)
                    }
                    secRun.removeAll(keepingCapacity: true)
                }
                for rp in renderSecondary {
                    let pt = CGPoint(
                        x: geom.x(rp.timestamp, width: size.width, end: snapshot.timestamp, span: effectiveSpan),
                        y: geom.y(rp.value, height: size.height, axis: axis)
                    )
                    if secSeg != nil && secSeg != rp.segment { flushSecondary() }
                    secRun.append(pt)
                    secSeg = rp.segment
                }
                flushSecondary()

                let secColor = Color.red
                let secGrad = Gradient(colors: [secColor.opacity(0.20), secColor.opacity(0.02)])
                context.fill(secArea, with: .linearGradient(secGrad, startPoint: CGPoint(x: 0, y: geom.padTop), endPoint: CGPoint(x: 0, y: plotBottom)))
                context.stroke(secStroke, with: .color(secColor), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                if !secDots.isEmpty { context.fill(secDots, with: .color(secColor)) }
                if let tail = renderSecondary.last {
                    let endPt = CGPoint(
                        x: geom.x(tail.timestamp, width: size.width, end: snapshot.timestamp, span: effectiveSpan),
                        y: geom.y(tail.value, height: size.height, axis: axis)
                    )
                    context.fill(Path(ellipseIn: CGRect(x: endPt.x - 3.5, y: endPt.y - 3.5, width: 7, height: 7)), with: .color(secColor.opacity(0.20)))
                    context.fill(Path(ellipseIn: CGRect(x: endPt.x - 2, y: endPt.y - 2, width: 4, height: 4)), with: .color(secColor))
                }
            }

            // 6. Crisp latest-point indicator
            if let tail = renderSamples.last {
                let endPt = CGPoint(
                    x: geom.x(tail.timestamp, width: size.width, end: snapshot.timestamp, span: effectiveSpan),
                    y: geom.y(tail.value, height: size.height, axis: axis)
                )
                context.fill(Path(ellipseIn: CGRect(x: endPt.x - 4.5, y: endPt.y - 4.5, width: 9, height: 9)), with: .color(tint.opacity(0.20)))
                context.fill(Path(ellipseIn: CGRect(x: endPt.x - 2.4, y: endPt.y - 2.4, width: 4.8, height: 4.8)), with: .color(tint))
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
