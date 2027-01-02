import AppKit
import SwiftUI

private struct ChartScaleXModifier: ViewModifier {
    let xScale: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(x: xScale, y: 1, anchor: .trailing)
            .opacity(opacity)
    }
}

extension HistoryPlot {
    struct InteractivePlot: View {
        private struct ChartTransitionKey: Hashable {
            let metric: String
            let window: Int
            let overlay: String?
            let fitGeneration: Int
        }

        let snapshot: HistorySnapshot
        let hasAnySpread: Bool
        let last: MetricPoint
        let geom: ChartGeometry
        let axis: AxisScale
        let averageValue: Double
        let average: String
        let minimum: String
        let maximum: String
        let spanSeconds: Int
        let effectiveSpan: Double
        let isSparse: Bool
        let showRecordingStart: Bool
        let fitGeneration: Int
        @Binding var fitToData: Bool
        let matchedFromOverview: Bool
        let metricNamespace: Namespace.ID
        var showTitle: Bool = true
        var isPaused: Bool = false
        var overlayMetric: String? = nil
        var overlaySnapshot: HistorySnapshot? = nil
        var overlayPoints: ArraySlice<MetricPoint> = []
        var overlayAxis: AxisScale? = nil
        var rightAxis: AxisScale? = nil
        var overlayColor: Color = .orange
        var timelineEvents: [TimelineEvent] = []
        var timelineEventsRev: Int = 0
        var switchKind: HistoryChartTransition = .overlay

        @ViewState private var hoverTimestamp: Double?
        @ViewState private var hoverEventX: CGFloat?
        @Environment(\.displayScale) private var displayScale
        @ViewState private var fitTransition: HistoryChartTransition?
        @Environment(\.accessibilityReduceMotion) private var reduced
        private var key: String { snapshot.metric }
        private var seconds: Int { snapshot.window }
        private var tint: Color { TickerMeta.metricColor(for: key) }

        private var chartTransition: AnyTransition {
            guard !reduced else { return .opacity }
            switch fitTransition ?? switchKind {
            case .metric(let direction):
                let lead = CGFloat(direction) * 8
                let trail = CGFloat(-direction) * 4
                return .asymmetric(
                    insertion: .opacity.combined(with: .offset(y: lead)),
                    removal: .opacity.combined(with: .offset(y: trail))
                )
            case .window(let zoomOut):
                let inScale: CGFloat = zoomOut ? 1.04 : 0.94
                let outScale: CGFloat = zoomOut ? 0.94 : 1.05
                return .asymmetric(
                    insertion: .modifier(
                        active: ChartScaleXModifier(xScale: inScale, opacity: 0),
                        identity: ChartScaleXModifier(xScale: 1, opacity: 1)
                    ),
                    removal: .modifier(
                        active: ChartScaleXModifier(xScale: outScale, opacity: 0),
                        identity: ChartScaleXModifier(xScale: 1, opacity: 1)
                    )
                )
            case .overlay:
                return .opacity
            }
        }

        var body: some View {
            let samples = snapshot.points
            let hasOverlay = overlaySnapshot != nil
            let hasMultiSeries = snapshot.subSeries.count > 1
            let hoverPoint = hoverTimestamp.flatMap { sample(nearTimestamp: $0, in: samples) }
            let hoverSubs: [MetricPoint?] = {
                guard hasMultiSeries, let pt = hoverPoint else { return [] }
                return snapshot.subSeries.map { sub in
                    alignedSample(at: pt.timestamp, in: sub.points, bucketSeconds: sub.bucketSeconds)
                }
            }()
            let hoverSecondary = (hasOverlay || hasMultiSeries) ? nil : hoverPoint.flatMap {
                alignedSample(at: $0.timestamp, in: snapshot.secondaryPoints, bucketSeconds: snapshot.bucketSeconds)
            }
            let hoverOverlay: MetricPoint? = hoverPoint.flatMap { pt in
                overlaySnapshot.flatMap { alignedSample(at: pt.timestamp, in: $0.points, bucketSeconds: $0.bucketSeconds) }
            }
            let activeSample = hoverPoint ?? last
            let ageSeconds = max(0, Int((snapshot.timestamp - activeSample.timestamp).rounded()))
            let statSwitchKey = "\(key)-\(seconds)"
            let chartKey = ChartTransitionKey(
                metric: key,
                window: seconds,
                overlay: overlaySnapshot?.metric,
                fitGeneration: fitGeneration
            )

            erasedVStack(alignment: .leading, spacing: 10) {
                erasedHStack(spacing: 6) {
                    HistoryStatTile(
                        title: hoverPoint == nil
                            ? (hasMultiSeries ? L("当前最高") : (snapshot.currentValue == nil ? L("最新") : L("当前")))
                            : (ageSeconds == 0 ? L("最新") : L10n.ago(ageSeconds)),
                        value: MetricFormat.display(key, hoverPoint?.value ?? snapshot.currentValue ?? last.value),
                        accent: hoverPoint != nil ? tint : .primary,
                        highlighted: hoverPoint != nil,
                        dotColor: tint,
                        reduced: reduced
                    )
                    .equatable()
                    HistoryStatTile(title: L("平均"), value: average, reduced: reduced).equatable()
                    HistoryStatTile(title: L("最低"), value: minimum, reduced: reduced).equatable()
                    HistoryStatTile(title: L("最高"), value: maximum, reduced: reduced).equatable()
                }
                .erasedMotion(.standard, reduced: reduced, value: statSwitchKey)

                SurfaceCard(padding: 10, cornerRadius: 10) {
                    erasedVStack(alignment: .leading, spacing: 6) {
                        plotHeader()

                        AnyView(GeometryReader { geo in
                            let plotWidth = geom.plotWidth(for: geo.size.width)
                            let plotHeight = geom.plotHeight(for: geo.size.height)
                            let plotBottom = geom.padTop + plotHeight
                            let markers = Markers(events: timelineEvents, wallEnd: snapshot.wallTimestamp,
                                                  span: effectiveSpan, left: geom.plotLeft, width: plotWidth)

                            let hoverEvent = hoverEventX.flatMap { markers.hit(at: $0) }
                            ZStack {
                                ChartCanvas(
                                    snapshot: snapshot,
                                    axis: axis,
                                    geom: geom,
                                    size: geo.size,
                                    effectiveSpan: effectiveSpan,
                                    averageValue: averageValue,
                                    showRecordingStart: showRecordingStart,
                                    overlaySnapshot: overlaySnapshot,
                                    overlayAxis: overlayAxis,
                                    rightAxis: rightAxis,
                                    overlayColor: overlayColor,
                                    markers: markers,
                                    displayScale: displayScale,
                                    overlayPoints: overlayPoints,
                                    timelineEventsRev: timelineEventsRev
                                )
                                .equatable()
                                .id(chartKey)
                                .erasedTransition(chartTransition)
                            }
                            .erasedClipped()
                            .erasedMotion(.standard, reduced: reduced, value: chartKey)
                            .overlay {
                                if let hoverPoint {
                                    hoverOverlayView(
                                        hoverPoint: hoverPoint,
                                        hoverSubs: hoverSubs,
                                        hoverSecondary: hoverSecondary,
                                        hoverOverlay: hoverOverlay,
                                        hoverEvent: hoverEvent,
                                        size: geo.size,
                                        plotWidth: plotWidth,
                                        plotBottom: plotBottom,
                                        hasOverlay: hasOverlay
                                    )
                                } else if let hoverEvent {
                                    StatusPill(text: hoverEvent.label, color: hoverEvent.kind.color)
                                }
                            }
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    guard location.x >= geom.plotLeft - 6, location.x <= geom.plotLeft + plotWidth + 6,
                                          location.y >= 0, location.y <= plotBottom + 6 else {
                                        if hoverTimestamp != nil || hoverEventX != nil { hoverTimestamp = nil; hoverEventX = nil }
                                        return
                                    }
                                    let eventX = markers.hit(at: location.x) == nil ? nil : location.x
                                    if hoverEventX != eventX { hoverEventX = eventX }
                                    let fraction = min(max((location.x - geom.plotLeft) / plotWidth, 0), 1)
                                    let nextTs = nearestSample(at: fraction, samples: samples)?.timestamp
                                    if hoverTimestamp != nextTs { hoverTimestamp = nextTs }
                                case .ended:
                                    if hoverTimestamp != nil || hoverEventX != nil { hoverTimestamp = nil; hoverEventX = nil }
                                }
                            }
                            .onChange(of: key) { _, _ in hoverTimestamp = nil; hoverEventX = nil; fitTransition = nil }
                            .onChange(of: seconds) { _, _ in hoverTimestamp = nil; hoverEventX = nil; fitTransition = nil }
                            .onChange(of: overlaySnapshot?.metric) { _, _ in fitTransition = nil }
                        })
                        .erasedFlexFrame(maxWidth: .infinity, minHeight: 196, maxHeight: .infinity)
                        .matchedGeometryEffect(
                            id: matchedFromOverview && !reduced ? "metric-plot-\(key)" : "history-plot-\(key)",
                            in: metricNamespace,
                            isSource: matchedFromOverview && !reduced
                        )

                        plotLegend(hoverPoint: hoverPoint, hoverSubs: hoverSubs, hoverOverlay: hoverOverlay, activeSample: activeSample)
                    }
                }
            }
            .monospacedDigit()
        }

        @inline(never)
        private func hoverOverlayView(
            hoverPoint: MetricPoint,
            hoverSubs: [MetricPoint?],
            hoverSecondary: MetricPoint?,
            hoverOverlay: MetricPoint?,
            hoverEvent: TimelineEvent?,
            size: CGSize,
            plotWidth: CGFloat,
            plotBottom: CGFloat,
            hasOverlay: Bool
        ) -> AnyView {
            let pos = geom.position(hoverPoint, size: size, axis: axis, end: snapshot.timestamp, span: effectiveSpan)
            let activeSubCount = hoverSubs.reduce(0) { $0 + ($1 != nil ? 1 : 0) }
            let hasSubPoints = activeSubCount > 0
            let showSpread = !hasSubPoints && hoverPoint.hasSpread && !AxisScale.isDiscreteMetric(key)
            let showSecondary = !hasOverlay && !hasSubPoints && key == "cpu.usage" && hoverSecondary != nil
            let showOverlayRow = overlaySnapshot != nil && hoverOverlay != nil
            return AnyView(ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    var vGuide = Path()
                    vGuide.move(to: CGPoint(x: pos.x, y: geom.padTop))
                    vGuide.addLine(to: CGPoint(x: pos.x, y: plotBottom))
                    context.stroke(vGuide, with: .color(tint.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))

                    if hasSubPoints {
                        for idx in snapshot.subSeries.indices where idx < hoverSubs.count {
                            guard let subPt = hoverSubs[idx] else { continue }
                            let subPos = geom.position(subPt, size: size, axis: axis, end: snapshot.timestamp, span: effectiveSpan)
                            let color = HistoryPlot.subSeriesColor(for: snapshot.subSeries[idx].key, fallbackIndex: idx)
                            context.drawHaloDot(at: subPos, outer: 5.5, inner: 3, color: color)
                        }
                    } else {
                        var hGuide = Path()
                        hGuide.move(to: CGPoint(x: geom.plotLeft, y: pos.y))
                        hGuide.addLine(to: CGPoint(x: geom.plotLeft + plotWidth, y: pos.y))
                        context.stroke(hGuide, with: .color(tint.opacity(0.24)), style: StrokeStyle(lineWidth: 0.85, dash: [2.5, 2.5]))

                        if showSpread {
                            var rangeBar = Path()
                            rangeBar.move(to: CGPoint(x: pos.x, y: geom.y(hoverPoint.max, height: size.height, axis: axis)))
                            rangeBar.addLine(to: CGPoint(x: pos.x, y: geom.y(hoverPoint.min, height: size.height, axis: axis)))
                            context.stroke(rangeBar, with: .color(tint.opacity(0.55)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                        }

                        context.drawHaloDot(at: pos, outer: 6, inner: 3.2, color: tint)

                        if let secPt = hoverSecondary {
                            let secPos = geom.position(secPt, size: size, axis: axis, end: snapshot.timestamp, span: effectiveSpan)
                            context.drawHaloDot(at: secPos, outer: 4.5, inner: 2.4, color: .red)
                        }
                    }

                    if let ovPt = hoverOverlay {
                        let ovPos = geom.position(ovPt, size: size, axis: overlayAxis ?? axis, end: snapshot.timestamp, span: effectiveSpan)
                        if rightAxis != nil {
                            var ovGuide = Path()
                            ovGuide.move(to: ovPos)
                            ovGuide.addLine(to: CGPoint(x: geom.plotLeft + plotWidth, y: ovPos.y))
                            context.stroke(ovGuide, with: .color(overlayColor.opacity(0.28)), style: StrokeStyle(lineWidth: 0.85, dash: [2.5, 2.5]))
                        }
                        context.drawHaloDot(at: ovPos, outer: 5, inner: 2.8, color: overlayColor, haloAlpha: 0.24)
                    }
                }
                .erasedAllowsHitTesting(false)

                hoverCallout(for: hoverPoint, subs: hoverSubs, hasSubPoints: hasSubPoints, secondary: hoverSecondary, overlay: hoverOverlay, event: hoverEvent)
                    .erasedFixedSize()
                    .position(calloutPosition(for: pos, plotLeft: geom.plotLeft, plotWidth: plotWidth,
                                              plotTop: geom.padTop, plotBottom: plotBottom,
                                              hasSpread: showSpread, hasSecondary: showSecondary,
                                              hasOverlay: showOverlayRow, hasEvent: hoverEvent != nil, subCount: activeSubCount))
                    .erasedAllowsHitTesting(false)
            })
        }

        @inline(never)
        private func legendSpreadChip(width: CGFloat, height: CGFloat, alpha: Double, title: String) -> AnyView {
            erasedHStack(spacing: width > 9.5 ? 4 : 3) {
                RoundedRectangle(cornerRadius: 1.5).fill(tint.opacity(alpha)).erasedFrame(width: width, height: height)
                uiText(title, size: 10, style: .secondary)
            }
        }

        @inline(never)
        private func overlayLegendChip(ovKey: String, hoverOverlay: MetricPoint?) -> AnyView {
            erasedHStack(spacing: 4) {
                erasedHStack(spacing: 2) {
                    Capsule(style: .continuous).fill(overlayColor).erasedFrame(width: 4.5, height: 2)
                    Capsule(style: .continuous).fill(overlayColor).erasedFrame(width: 4.5, height: 2)
                }
                uiText(MetricFormat.label(ovKey).name, size: 10, style: .secondary, lineLimit: 1)
                if let ovSnap = overlaySnapshot,
                   let ovVal = hoverOverlay?.value ?? ovSnap.currentValue ?? ovSnap.points.last?.value {
                    uiText(MetricFormat.display(ovSnap.metric, ovVal), size: 10, weight: .semibold, color: overlayColor, monospacedDigit: true, lineLimit: 1)
                } else {
                    uiText(L("暂无数据"), size: 10, style: .tertiary, lineLimit: 1)
                }
            }
        }

        @inline(never)
        private func plotLegend(
            hoverPoint: MetricPoint?,
            hoverSubs: [MetricPoint?],
            hoverOverlay: MetricPoint?,
            activeSample: MetricPoint
        ) -> AnyView {
            let badge = PanelMotion.badge(reduced: reduced)
            let hasMultiSeries = snapshot.subSeries.count > 1
            return erasedHStack(spacing: 8) {
                if hasMultiSeries {
                    erasedHStack(spacing: 8) {
                        ForEach(snapshot.subSeries.indices, id: \.self) { idx in
                            let sub = snapshot.subSeries[idx]
                            let subColor = HistoryPlot.subSeriesColor(for: sub.key, fallbackIndex: idx)
                            let val: Double? = hoverPoint != nil
                                ? (idx < hoverSubs.count ? hoverSubs[idx]?.value : nil)
                                : (sub.currentValue ?? sub.points.last?.value)
                            erasedHStack(spacing: 4) {
                                Capsule(style: .continuous).fill(subColor).erasedFrame(width: 9, height: 2)
                                uiText(HistoryPlot.subSeriesLabel(for: sub.key, index: idx), size: 10, style: .secondary, lineLimit: 1)
                                if let val {
                                    uiText(MetricFormat.display(key, val), size: 10, weight: .semibold, color: subColor, monospacedDigit: true, lineLimit: 1)
                                }
                            }
                        }
                        if let ovKey = overlayMetric {
                            overlayLegendChip(ovKey: ovKey, hoverOverlay: hoverOverlay)
                        }
                    }
                    .erasedTransition(badge)
                } else if let ovKey = overlayMetric {
                    erasedHStack(spacing: 8) {
                        erasedHStack(spacing: 4) {
                            Capsule(style: .continuous).fill(tint).erasedFrame(width: 10, height: 2)
                            uiText(MetricFormat.label(key).name, size: 10, style: .secondary, lineLimit: 1)
                        }
                        overlayLegendChip(ovKey: ovKey, hoverOverlay: hoverOverlay)
                        if hasAnySpread && !AxisScale.isDiscreteMetric(key) {
                            legendSpreadChip(width: 9, height: 5.5, alpha: 0.24, title: L("波动范围"))
                        }
                    }
                    .erasedTransition(badge)
                } else if key == "cpu.usage" && !snapshot.secondaryPoints.isEmpty {
                    erasedHStack(spacing: 7) {
                        erasedHStack(spacing: 3) {
                            uiDot(.red, size: 5.5)
                            uiText(L("系统"), size: 10, style: .secondary)
                        }
                        erasedHStack(spacing: 3) {
                            uiDot(tint, size: 5.5)
                            uiText(L("用户"), size: 10, style: .secondary)
                        }
                        if hasAnySpread {
                            legendSpreadChip(width: 9, height: 5.5, alpha: 0.24, title: L("波动范围"))
                        }
                    }
                    .erasedTransition(badge)
                } else if hasAnySpread && !AxisScale.isDiscreteMetric(key) {
                    legendSpreadChip(width: 10, height: 6, alpha: 0.28, title: L("阴影为波动范围"))
                        .erasedTransition(badge)
                }
                Spacer(minLength: 4)
                uiText(
                    hoverPoint == nil ? L("悬停图表查看详情") : TimeAxisFormat.hoverTime(pointTimestamp: activeSample.timestamp, snapshot: snapshot, effectiveSpan: effectiveSpan),
                    size: 10,
                    style: hoverPoint == nil ? .tertiary : .secondary,
                    lineLimit: 1
                )
            }
            .erasedMotion(.tactile, reduced: reduced, value: overlayMetric)
            .erasedMotion(.standard, reduced: reduced, value: "\(key)-\(seconds)-\(overlaySnapshot?.metric ?? "")")
            .erasedPadding(leading: geom.plotLeft, trailing: geom.rightReserve)
        }

        @inline(never)
        private func hoverCallout(
            for point: MetricPoint,
            subs: [MetricPoint?],
            hasSubPoints: Bool,
            secondary: MetricPoint?,
            overlay: MetricPoint?,
            event: TimelineEvent? = nil
        ) -> AnyView {
            let discrete = AxisScale.isDiscreteMetric(key)
            let showSpread = !hasSubPoints && point.hasSpread && !discrete
            let timeText = TimeAxisFormat.hoverTime(pointTimestamp: point.timestamp, snapshot: snapshot, effectiveSpan: effectiveSpan)
            let showOverlay = overlaySnapshot != nil && overlay != nil
            return erasedVStack(alignment: .leading, spacing: 2.5) {
                if hasSubPoints {
                    ForEach(snapshot.subSeries.indices, id: \.self) { idx in
                        if idx < subs.count, let subPt = subs[idx] {
                            let sub = snapshot.subSeries[idx]
                            let subColor = HistoryPlot.subSeriesColor(for: sub.key, fallbackIndex: idx)
                            erasedHStack(spacing: 5) {
                                uiDot(subColor, size: 5.5)
                                uiText(HistoryPlot.subSeriesLabel(for: sub.key, index: idx), size: 9.5, weight: .medium, style: .secondary, lineLimit: 1)
                                uiText(MetricFormat.display(key, subPt.value), size: 11, weight: .semibold, design: .rounded, style: .primary)
                            }
                        }
                    }
                } else {
                    erasedHStack(spacing: 5) {
                        if showOverlay {
                            uiDot(tint, size: 5.5)
                            uiText(MetricFormat.label(key).name, size: 9.5, weight: .medium, style: .secondary, lineLimit: 1)
                        }
                        uiText(MetricFormat.display(key, point.value), size: 11.5, weight: .semibold, design: .rounded, style: .primary)
                        if !showOverlay && !discrete && averageValue.isFinite {
                            let diff = point.value - averageValue
                            if abs(diff) > max(1e-6, abs(averageValue) * 0.015) {
                                uiText(diff > 0 ? L("高于均值") : L("低于均值"), size: 9, weight: .medium, color: diff > 0 ? tint : .secondary)
                            }
                        }
                    }
                }
                if let ovSnap = overlaySnapshot, let ovPt = overlay {
                    erasedHStack(spacing: 5) {
                        uiDot(overlayColor, size: 5.5)
                        uiText(MetricFormat.label(ovSnap.metric).name, size: 9.5, weight: .medium, style: .secondary, lineLimit: 1)
                        uiText(MetricFormat.display(ovSnap.metric, ovPt.value), size: 11, weight: .semibold, design: .rounded, color: overlayColor)
                    }
                }
                if !hasSubPoints, overlaySnapshot == nil, key == "cpu.usage", let secondary {
                    let sys = min(point.value, max(0, secondary.value))
                    let usr = max(0, point.value - sys)
                    erasedHStack(spacing: 6) {
                        erasedHStack(spacing: 3) {
                            uiDot(.red, size: 5)
                            uiText("\(L("系统")) \(Int(sys.rounded()))%", size: 9.5, style: .secondary)
                        }
                        erasedHStack(spacing: 3) {
                            uiDot(tint, size: 5)
                            uiText("\(L("用户")) \(Int(usr.rounded()))%", size: 9.5, style: .secondary)
                        }
                    }
                }
                if showSpread {
                    uiText(L("范围 %@ – %@", MetricFormat.display(key, point.min), MetricFormat.display(key, point.max)), size: 9.5, style: .secondary)
                }
                if let event {
                    erasedHStack(spacing: 4) {
                        uiIcon(event.kind.icon, size: 8.5, weight: .semibold, color: event.kind.color)
                        uiText(event.label, size: 9.5, weight: .medium, color: event.kind.color, lineLimit: 1)
                    }
                    .padding(horizontal: 5, vertical: 1.5)
                    .erasedRoundedFill(event.kind.color.opacity(0.12), radius: 4)
                }
                uiText(timeText, size: 9.5, style: .tertiary)
            }
            .padding(horizontal: 7.5, vertical: 5)
            .cardSurface(radius: 7, fill: Color(nsColor: .windowBackgroundColor).opacity(0.96), stroke: tint.opacity(0.38), lineWidth: 0.9)
        }

        private func calloutPosition(for pos: CGPoint, plotLeft: CGFloat, plotWidth: CGFloat,
                                     plotTop: CGFloat, plotBottom: CGFloat,
                                     hasSpread: Bool, hasSecondary: Bool, hasOverlay: Bool, hasEvent: Bool = false, subCount: Int = 0) -> CGPoint {
            let subExtra = max(0, subCount - 1)
            let extraLines = subExtra + (hasSpread ? 1 : 0) + (hasSecondary ? 1 : 0) + (hasOverlay ? 1 : 0) + (hasEvent ? 1 : 0)
            let estWidth: CGFloat = (hasOverlay || hasEvent) ? 182 : ((hasSpread || hasSecondary || subCount > 1) ? 148 : 114)
            let estHeight: CGFloat = 36 + CGFloat(extraLines) * 15
            let onLeft = pos.x > plotLeft + plotWidth * 0.54
            let rawX = onLeft ? pos.x - estWidth * 0.5 - 12 : pos.x + estWidth * 0.5 + 12
            let clampedX = min(max(rawX, plotLeft + estWidth * 0.5 + 3), plotLeft + plotWidth - estWidth * 0.5 - 3)
            let rawY = pos.y < plotTop + estHeight + 12 ? pos.y + estHeight * 0.5 + 12 : pos.y - estHeight * 0.5 - 10
            let clampedY = min(max(rawY, plotTop + estHeight * 0.5 + 3), plotBottom - estHeight * 0.5 - 3)
            return CGPoint(x: clampedX, y: clampedY)
        }

        private func nearestSample(at fraction: CGFloat, samples: [MetricPoint]) -> MetricPoint? {
            let target = snapshot.timestamp - (1 - Double(fraction)) * effectiveSpan
            return sample(nearTimestamp: target, in: samples)
        }

        private func sample(nearTimestamp target: Double, in samples: [MetricPoint], bucketSeconds: Double? = nil) -> MetricPoint? {
            let bucket = bucketSeconds ?? snapshot.bucketSeconds
            return samples.nearestSample(to: target, maxGap: max(bucket * 1.5, effectiveSpan * 0.06))
        }

        /// Strict cross-series time alignment: respects sub-series coverage bounds and actual bucket width
        /// so hovering pre-upgrade legacy history or gaps never snaps forward to an unrelated timestamp.
        private func alignedSample(at target: Double, in samples: [MetricPoint], bucketSeconds: Double) -> MetricPoint? {
            guard let first = samples.first, let last = samples.last else { return nil }
            let tolerance = max(snapshot.bucketSeconds, bucketSeconds) * 1.5
            guard target >= first.timestamp - tolerance && target <= last.timestamp + tolerance else { return nil }
            guard let idx = samples.nearestIndex(to: target) else { return nil }
            let candidate = samples[idx]
            return abs(candidate.timestamp - target) <= tolerance ? candidate : nil
        }

        private struct HistoryStatTile: View, Equatable {
            let title: String
            let value: String
            var accent: Color = .primary
            var highlighted: Bool = false
            var dotColor: Color? = nil
            let reduced: Bool

            @inline(never)
            var body: AnyView {
                erasedVStack(alignment: .leading, spacing: 2.5) {
                    erasedHStack(spacing: 4) {
                        if let dotColor {
                            uiDot(dotColor, size: 5)
                        }
                        uiText(title, size: 10, weight: .medium, color: highlighted ? accent : .secondary, lineLimit: 1)
                    }
                    uiText(value, size: 13, weight: .semibold, design: .rounded, color: accent, lineLimit: 1, minScale: 0.8)
                        .contentTransition(reduced ? .identity : .numericText())
                }
                .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
                .padding(horizontal: 8.5, vertical: 6.5)
                .controlSurface(
                    radius: 8.5,
                    fill: highlighted ? accent.opacity(0.11) : Color(nsColor: .controlBackgroundColor).opacity(0.72),
                    stroke: highlighted ? accent.opacity(0.4) : primaryInk(0.09),
                    tint: highlighted ? accent.opacity(0.14) : nil, interactive: false
                )
                .erasedMotion(.quick, reduced: reduced, value: highlighted)
            }
        }

        @inline(never)
        private func plotHeader() -> AnyView {
            erasedHStack(spacing: 6) {
                if showTitle {
                    erasedHStack(spacing: 6) {
                        uiDot(tint, size: 7)
                        uiText(MetricFormat.label(key).name, size: 12, weight: .semibold, lineLimit: 1)
                            .matchedGeometryEffect(
                                id: matchedFromOverview && !reduced ? "metric-label-\(key)" : "history-title-\(key)",
                                in: metricNamespace,
                                isSource: matchedFromOverview && !reduced
                            )
                    }
                    .id(key)
                    .erasedTransition()
                }
                if snapshot.bucketSeconds >= 10 {
                    StatusPill(text: L10n.resolutionBadge(bucketSeconds: snapshot.bucketSeconds), color: .secondary)
                        .erasedTransition(.badge, reduced: reduced)
                }
                if isPaused {
                    StatusPill(text: L("已暂停"), color: .orange)
                        .erasedTransition(.badge, reduced: reduced)
                }
                Spacer(minLength: 4)
                if isSparse {
                    erasedPlainButton {
                        fitTransition = .window(zoomOut: fitToData)
                        withAnimation(PanelMotion.standard(reduced: reduced)) {
                            fitToData.toggle()
                            hoverTimestamp = nil
                        }
                    } label: {
                        let fg: Color = fitToData ? .accentColor : .secondary
                        erasedHStack(spacing: 3) {
                            uiIcon(fitToData ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", size: 8.5, weight: .semibold, color: fg)
                            uiText(fitToData ? L("全部时间") : L("缩放至已有"), size: 10, weight: .medium, color: fg)
                        }
                        .padding(horizontal: 6.5, vertical: 2)
                        .controlSurface(fill: fitToData ? accentInk(0.14) : primaryInk(0.06),
                                        tint: fitToData ? accentInk(0.16) : nil)
                    }
                    .erasedTransition()
                    .erasedHelp(fitToData ? L("显示完整 %@", L10n.duration(seconds)) : L("缩放至已记录的 %@", L10n.duration(spanSeconds)))
                } else {
                    uiText(L("已记录 %@", L10n.duration(spanSeconds)), size: 10.5, style: .secondary, lineLimit: 1)
                        .erasedTransition()
                }
            }
            .erasedFrame(height: 20)
            .erasedMotion(.tactile, reduced: reduced, value: isPaused)
            .erasedMotion(.standard, reduced: reduced, value: "\(key)-\(snapshot.bucketSeconds >= 10)-\(isSparse)")
        }
    }
}
