import AppKit
import SwiftUI

extension HistoryPlot {
    struct InteractivePlot: View {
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
        @Binding var fitToData: Bool
        let matchedFromOverview: Bool
        let metricNamespace: Namespace.ID
        var showTitle: Bool = true

        @State private var hoverTimestamp: Double?
        @Environment(\.accessibilityReduceMotion) private var reduced
        private var key: String { snapshot.metric }
        private var seconds: Int { snapshot.window }
        private var tint: Color { TickerMeta.metricColor(for: key) }

        var body: some View {
            let samples = snapshot.points
            let hoverPoint = hoverTimestamp.flatMap { sample(nearTimestamp: $0, in: samples) }
            let hoverSecondary = hoverPoint.flatMap { sample(nearTimestamp: $0.timestamp, in: snapshot.secondaryPoints) }
            let activeSample = hoverPoint ?? last
            let ageSeconds = max(0, Int((snapshot.timestamp - activeSample.timestamp).rounded()))

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    statTile(
                        title: hoverPoint == nil ? (snapshot.currentValue == nil ? L("末点") : L("当前")) : (ageSeconds == 0 ? L("最新") : L10n.ago(ageSeconds)),
                        value: MetricFormat.display(key, hoverPoint?.value ?? snapshot.currentValue ?? last.value),
                        accent: hoverPoint != nil ? tint : .primary,
                        highlighted: hoverPoint != nil,
                        dotColor: tint
                    )
                    statTile(title: L("平均"), value: average)
                    statTile(title: L("最低"), value: minimum)
                    statTile(title: L("最高"), value: maximum)
                }

                SurfaceCard(padding: 10, cornerRadius: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        plotHeader()

                        GeometryReader { geo in
                            let plotWidth = geom.plotWidth(for: geo.size.width)
                            let plotHeight = geom.plotHeight(for: geo.size.height)
                            let plotBottom = geom.padTop + plotHeight

                            ZStack {
                                HistoryPlot.YAxisGridCanvas(
                                    axis: axis,
                                    geom: geom,
                                    size: geo.size
                                )
                                .equatable()

                                ChartCanvas(
                                    snapshot: snapshot,
                                    axis: axis,
                                    geom: geom,
                                    size: geo.size,
                                    effectiveSpan: effectiveSpan,
                                    averageValue: averageValue,
                                    showRecordingStart: showRecordingStart
                                )
                                .equatable()
                            }
                            .overlay {
                                    if let hoverPoint {
                                        let pos = geom.position(hoverPoint, size: geo.size, axis: axis, end: snapshot.timestamp, span: effectiveSpan)
                                        ZStack(alignment: .topLeading) {
                                            Canvas { context, size in
                                                // Vertical crosshair
                                                var vGuide = Path()
                                                vGuide.move(to: CGPoint(x: pos.x, y: geom.padTop))
                                                vGuide.addLine(to: CGPoint(x: pos.x, y: plotBottom))
                                                context.stroke(vGuide, with: .color(tint.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))

                                                // Horizontal crosshair
                                                var hGuide = Path()
                                                hGuide.move(to: CGPoint(x: geom.plotLeft, y: pos.y))
                                                hGuide.addLine(to: CGPoint(x: geom.plotLeft + plotWidth, y: pos.y))
                                                context.stroke(hGuide, with: .color(tint.opacity(0.24)), style: StrokeStyle(lineWidth: 0.85, dash: [2.5, 2.5]))

                                                // Bucket min–max vertical range highlight
                                                if hoverPoint.hasSpread && !AxisScale.isDiscreteMetric(key) {
                                                    let hiY = geom.y(hoverPoint.max, height: size.height, axis: axis)
                                                    let loY = geom.y(hoverPoint.min, height: size.height, axis: axis)
                                                    var rangeBar = Path()
                                                    rangeBar.move(to: CGPoint(x: pos.x, y: hiY))
                                                    rangeBar.addLine(to: CGPoint(x: pos.x, y: loY))
                                                    context.stroke(rangeBar, with: .color(tint.opacity(0.55)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                                                }

                                                // Point ring + core
                                                context.fill(Path(ellipseIn: CGRect(x: pos.x - 6, y: pos.y - 6, width: 12, height: 12)), with: .color(tint.opacity(0.22)))
                                                context.fill(Path(ellipseIn: CGRect(x: pos.x - 3.2, y: pos.y - 3.2, width: 6.4, height: 6.4)), with: .color(tint))

                                                if let secPt = hoverSecondary {
                                                    let secPos = geom.position(secPt, size: size, axis: axis, end: snapshot.timestamp, span: effectiveSpan)
                                                    context.fill(Path(ellipseIn: CGRect(x: secPos.x - 4.5, y: secPos.y - 4.5, width: 9, height: 9)), with: .color(Color.red.opacity(0.22)))
                                                    context.fill(Path(ellipseIn: CGRect(x: secPos.x - 2.4, y: secPos.y - 2.4, width: 4.8, height: 4.8)), with: .color(Color.red))
                                                }
                                            }
                                            .allowsHitTesting(false)

                                            let showSpread = hoverPoint.hasSpread && !AxisScale.isDiscreteMetric(key)
                                            let showSecondary = key == "cpu.usage" && hoverSecondary != nil
                                            hoverCallout(for: hoverPoint, secondary: hoverSecondary)
                                                .fixedSize()
                                                .position(calloutPosition(for: pos, plotLeft: geom.plotLeft, plotWidth: plotWidth,
                                                                          plotTop: geom.padTop, plotBottom: plotBottom,
                                                                          hasSpread: showSpread, hasSecondary: showSecondary))
                                                .allowsHitTesting(false)
                                        }
                                    }
                                }
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let location):
                                        guard location.x >= geom.plotLeft - 6, location.x <= geom.plotLeft + plotWidth + 6,
                                              location.y >= 0, location.y <= plotBottom + 6 else {
                                            if hoverTimestamp != nil { hoverTimestamp = nil }
                                            return
                                        }
                                        let fraction = min(max((location.x - geom.plotLeft) / plotWidth, 0), 1)
                                        let nextTs = nearestSample(at: fraction, samples: samples)?.timestamp
                                        if hoverTimestamp != nextTs { hoverTimestamp = nextTs }
                                    case .ended:
                                        if hoverTimestamp != nil { hoverTimestamp = nil }
                                    }
                                }
                                .onChange(of: key) { _, _ in hoverTimestamp = nil }
                                .onChange(of: seconds) { _, _ in hoverTimestamp = nil }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .frame(minHeight: 196)
                        .matchedGeometryEffect(
                            id: matchedFromOverview && !reduced ? "metric-plot-\(key)" : "history-plot-\(key)",
                            in: metricNamespace,
                            isSource: matchedFromOverview && !reduced
                        )

                        HStack(spacing: 8) {
                            if key == "cpu.usage" && !snapshot.secondaryPoints.isEmpty {
                                HStack(spacing: 7) {
                                    HStack(spacing: 3) {
                                        Circle().fill(Color.red).frame(width: 5.5, height: 5.5)
                                        Text(L("系统"))
                                    }
                                    HStack(spacing: 3) {
                                        Circle().fill(tint).frame(width: 5.5, height: 5.5)
                                        Text(L("用户"))
                                    }
                                    if hasAnySpread {
                                        HStack(spacing: 3) {
                                            RoundedRectangle(cornerRadius: 1.5)
                                                .fill(tint.opacity(0.24))
                                                .frame(width: 9, height: 5.5)
                                            Text(L("峰谷"))
                                        }
                                    }
                                }
                                .foregroundStyle(.secondary)
                            } else if hasAnySpread && !AxisScale.isDiscreteMetric(key) {
                                HStack(spacing: 4) {
                                    RoundedRectangle(cornerRadius: 1.5)
                                        .fill(tint.opacity(0.28))
                                        .frame(width: 10, height: 6)
                                    Text(L("阴影为时段峰谷"))
                                }
                            }
                            Spacer(minLength: 4)
                            Text(hoverPoint == nil ? L("悬停图表查看各时段均值与峰谷") : TimeAxisFormat.hoverTime(pointTimestamp: activeSample.timestamp, snapshot: snapshot, effectiveSpan: effectiveSpan))
                                .foregroundStyle(hoverPoint == nil ? .tertiary : .secondary)
                                .lineLimit(1)
                        }
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, geom.plotLeft)
                        .padding(.trailing, geom.padRight)
                    }
                }
            }
            .monospacedDigit()
        }

        private func hoverCallout(for point: MetricPoint, secondary: MetricPoint?) -> some View {
            let discrete = AxisScale.isDiscreteMetric(key)
            let showSpread = point.hasSpread && !discrete
            let timeText = TimeAxisFormat.hoverTime(pointTimestamp: point.timestamp, snapshot: snapshot, effectiveSpan: effectiveSpan)
            return VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(MetricFormat.display(key, point.value))
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                    if !discrete && averageValue.isFinite {
                        let diff = point.value - averageValue
                        if abs(diff) > max(1e-6, abs(averageValue) * 0.015) {
                            Text(diff > 0 ? L("高于均值") : L("低于均值"))
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(diff > 0 ? tint : .secondary)
                        }
                    }
                }
                if key == "cpu.usage", let secondary {
                    let sys = min(point.value, max(0, secondary.value))
                    let usr = max(0, point.value - sys)
                    HStack(spacing: 6) {
                        HStack(spacing: 3) {
                            Circle().fill(Color.red).frame(width: 5, height: 5)
                            Text("\(L("系统")) \(Int(sys.rounded()))%")
                        }
                        HStack(spacing: 3) {
                            Circle().fill(tint).frame(width: 5, height: 5)
                            Text("\(L("用户")) \(Int(usr.rounded()))%")
                        }
                    }
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                }
                if showSpread {
                    Text(L("范围 %@ – %@", MetricFormat.display(key, point.min), MetricFormat.display(key, point.max)))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
                Text(timeText)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.94))
                    .shadow(color: .black.opacity(0.14), radius: 4, y: 1.5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(tint.opacity(0.32), lineWidth: 0.75)
            )
        }

        private func calloutPosition(for pos: CGPoint, plotLeft: CGFloat, plotWidth: CGFloat,
                                     plotTop: CGFloat, plotBottom: CGFloat,
                                     hasSpread: Bool, hasSecondary: Bool) -> CGPoint {
            let extraLines = (hasSpread ? 1 : 0) + (hasSecondary ? 1 : 0)
            let estWidth: CGFloat = (hasSpread || hasSecondary) ? 148 : 114
            let estHeight: CGFloat = 36 + CGFloat(extraLines) * 14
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

        private func sample(nearTimestamp target: Double, in samples: [MetricPoint]) -> MetricPoint? {
            guard !samples.isEmpty else { return nil }
            let maxSnapSeconds = max(snapshot.bucketSeconds * 1.5, effectiveSpan * 0.06)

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
            let candidate: MetricPoint
            if lo == 0 {
                candidate = samples[0]
            } else {
                let right = samples[lo]
                let left = samples[lo - 1]
                // Inside a continuous segment, always snap smoothly to the closer neighbor.
                if left.segment == right.segment && target >= left.timestamp && target <= right.timestamp {
                    return abs(left.timestamp - target) <= abs(right.timestamp - target) ? left : right
                }
                candidate = abs(left.timestamp - target) <= abs(right.timestamp - target) ? left : right
            }
            // Do not falsely snap across wide empty recording gaps.
            return abs(candidate.timestamp - target) <= maxSnapSeconds ? candidate : nil
        }

        @inline(never)
        private func statTile(title: String, value: String, accent: Color = .primary,
                              highlighted: Bool = false, dotColor: Color? = nil) -> some View {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 4) {
                    if let dotColor {
                        Circle().fill(dotColor).frame(width: 5, height: 5)
                    }
                    Text(title)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(highlighted ? accent : .secondary)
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
            .cardSurface(
                radius: 8.5,
                fill: highlighted ? accent.opacity(0.11) : Color(nsColor: .controlBackgroundColor).opacity(0.72),
                stroke: highlighted ? accent.opacity(0.4) : Color.primary.opacity(0.09)
            )
            .animation(PanelMotion.quick(reduced: reduced), value: highlighted)
        }

        @inline(never)
        private func plotHeader() -> some View {
            HStack(spacing: 6) {
                if showTitle {
                    Circle()
                        .fill(tint)
                        .frame(width: 7, height: 7)
                    Text(MetricFormat.label(key).name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .matchedGeometryEffect(
                            id: matchedFromOverview && !reduced ? "metric-label-\(key)" : "history-title-\(key)",
                            in: metricNamespace,
                            isSource: matchedFromOverview && !reduced
                        )
                } else {
                    Text(L("历史趋势"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if snapshot.bucketSeconds >= 10 {
                    StatusPill(text: TimeAxisFormat.resolutionBadge(bucketSeconds: snapshot.bucketSeconds), color: .secondary)
                }
                Spacer(minLength: 4)
                if isSparse {
                    Button {
                        withAnimation(PanelMotion.quick(reduced: reduced)) {
                            fitToData.toggle()
                            hoverTimestamp = nil
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: fitToData ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text(fitToData ? L("完整窗口") : L("适配已有"))
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(fitToData ? Color.accentColor : .secondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(fitToData ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                        )
                    }
                    .buttonStyle(.plain)
                    .help(fitToData ? L("切回完整 %@ 时间轴", formattedDuration(seconds)) : L("缩放时间轴以铺满已记录的 %@", formattedDuration(spanSeconds)))
                } else {
                    Text(L("已记录 %@", formattedDuration(spanSeconds)))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}
