import AppKit
import SwiftUI

let overviewExtrasQueue = DispatchQueue(label: "com.ticker.overview-extras", qos: .utility)

struct CoreGridCanvas: View, Equatable {
    let percents: [Int]
    let prefix: String
    @ViewState private var columns = 6
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.percents == rhs.percents && lhs.prefix == rhs.prefix }

    private var rowCount: Int { (percents.count + columns - 1) / columns }
    private var canvasHeight: CGFloat { CGFloat(rowCount) * 20 + CGFloat(max(0, rowCount - 1)) * 6 }

    var body: some View {
        Canvas { context, size in
            let cols = columns
            let colGap: CGFloat = 8
            let rowGap: CGFloat = 6
            let cellW = (size.width - colGap * CGFloat(cols - 1)) / CGFloat(cols)
            let cellH: CGFloat = 20
            let barH: CGFloat = 3.5

            for (idx, pct) in percents.enumerated() {
                let row = idx / cols
                let col = idx % cols
                let x = CGFloat(col) * (cellW + colGap)
                let y = CGFloat(row) * (cellH + rowGap)
                let clamped = min(max(pct, 0), 100)
                let tint = TickerMeta.loadColor(percent: Double(clamped), base: .blue)

                let labelText = Text("\(prefix)\(idx)")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                context.draw(labelText, at: CGPoint(x: x, y: y + 6), anchor: .leading)

                let valText = Text(pct < 0 ? "—" : "\(clamped)%")
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary)
                context.draw(valText, at: CGPoint(x: x + cellW, y: y + 6), anchor: .trailing)

                let barY = y + cellH - barH
                let track = Path(roundedRect: CGRect(x: x, y: barY, width: cellW, height: barH), cornerRadius: barH / 2)
                context.fill(track, with: .color(primaryInk(0.08)))
                let fillW = max(clamped > 0 ? 2 : 0, cellW * CGFloat(clamped) / 100)
                if fillW > 0 {
                    let fill = Path(roundedRect: CGRect(x: x, y: barY, width: fillW, height: barH), cornerRadius: barH / 2)
                    context.fill(fill, with: .color(tint))
                }
            }
        }
        .frame(height: canvasHeight)
        .onGeometryChange(for: Int.self) { geometry in
            let capacity = max(1, Int((geometry.size.width + 8) / 59))
            let rows = max(1, (percents.count + capacity - 1) / capacity)
            return max(1, (percents.count + rows - 1) / rows)
        } action: { columns = $0 }
        .padding(7)
        .cardSurface(radius: 7, fill: primaryInk(0.03), stroke: primaryInk(0.06), lineWidth: 0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            NSWorkspace.shared.isVoiceOverEnabled
                ? percents.enumerated().map { "\(prefix)\($0.offset) " + ($0.element < 0 ? "—" : "\($0.element)%") }.joined(separator: ", ")
                : ""
        )
    }
}

@inline(never)
func batteryStatusStrip(state: Int, minutes: Double?, adapterWatts: Double? = nil) -> AnyView {
    let info = TickerMeta.batteryStateInfo(state)
    return erasedHStack(spacing: 6) {
        StatusPill(text: info.label, color: info.color)
        if let minutes, minutes > 0 {
            let dur = L10n.duration(Int(minutes.rounded()) * 60)
            uiText(state == 1 ? L("预计 %@ 后充满", dur) : L("预计可用 %@", dur), size: 10.5, style: .secondary, monospacedDigit: true)
        }
        Spacer(minLength: 4)
        if let w = adapterWatts, w > 0 {
            StatusPill(text: MetricFormat.display("battery.adapter", w), color: .blue)
        }
    }
    .erasedPadding(.vertical, 1)
}

@inline(never)
private func legendDot(color: Color, text: String) -> AnyView {
    erasedHStack(spacing: 3.5) {
        uiDot(color, size: 5.5)
        uiText(text, size: 10, style: .secondary, monospacedDigit: true, lineLimit: 1)
    }
}

@inline(never)
func cpuSummaryStrip(system: Double, user: Double, uptimeSeconds: Int) -> AnyView {
    erasedHStack(spacing: 8) {
        legendDot(color: .red, text: "\(L("系统")) \(Int(system.rounded()))%")
        legendDot(color: .blue, text: "\(L("用户")) \(Int(user.rounded()))%")
        Spacer(minLength: 4)
        uiText(L("运行 %@", L10n.duration(uptimeSeconds)), size: 10, style: .tertiary, monospacedDigit: true, lineLimit: 1)
    }
    .erasedPadding(.top, 1.5)
}

@inline(never)
func memoryLegendStrip() -> AnyView {
    erasedHStack(spacing: 8) {
        legendDot(color: .teal, text: L("应用"))
        legendDot(color: .orange, text: L("固定"))
        legendDot(color: .purple, text: L("压缩"))
        Spacer(minLength: 0)
    }
    .erasedPadding(.top, 1.5)
}

struct ScrollHoverRowButton: View {
    let hoverID: String
    let hPad: CGFloat
    let vPad: CGFloat
    let radius: CGFloat
    let hoverFill: Color
    let action: () -> Void
    let label: (Bool) -> AnyView

    @ViewState private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    fileprivate init(
        erasedHoverID hoverID: String,
        hPad: CGFloat,
        vPad: CGFloat,
        radius: CGFloat,
        hoverFill: Color,
        action: @escaping () -> Void,
        label: @escaping (Bool) -> AnyView
    ) {
        self.hoverID = hoverID
        self.hPad = hPad
        self.vPad = vPad
        self.radius = radius
        self.hoverFill = hoverFill
        self.action = action
        self.label = label
    }

    init(
        hoverID: String,
        hPad: CGFloat = 6,
        vPad: CGFloat = 3.5,
        radius: CGFloat = 6,
        hoverFill: Color = primaryInk(0.055),
        action: @escaping () -> Void,
        @ErasedViewBuilder label: @escaping (Bool) -> AnyView
    ) {
        self.init(
            erasedHoverID: hoverID, hPad: hPad, vPad: vPad, radius: radius,
            hoverFill: hoverFill, action: action, label: label
        )
    }

    @inline(never)
    var body: AnyView {
        AnyView(erasedPlainButton(action: action) {
            label(hovered)
                .padding(horizontal: hPad, vertical: vPad)
                .erasedRoundedFill(hovered ? hoverFill : Color.clear, radius: radius)
                .erasedMotion(.micro, reduced: reduced, value: hovered)
                .erasedContentRect()
        }
        .onEnvironmentScrollHover(id: hoverID, isHovered: $hovered))
    }
}

@inline(never)
func summaryMetricRow(
    title: String,
    trailingText: String,
    pillColor: Color? = nil,
    secondaryPillText: String? = nil,
    helpText: String,
    onTap: @escaping () -> Void
) -> AnyView {
    ScrollHoverRowButton(hoverID: "summary:\(title)", action: onTap) { hovered in
        erasedHStack(spacing: 6) {
            Text(title)
                .foregroundStyle(.secondary)
            if hovered {
                uiIcon("chart.xyaxis.line", size: 9.5, style: .tertiary)
                    .erasedTransition()
            }
            Spacer(minLength: 4)
            if let pillColor {
                erasedHStack(spacing: 4) {
                    StatusPill(text: trailingText, color: pillColor)
                    if let secondaryPillText {
                        StatusPill(text: secondaryPillText, color: pillColor)
                    }
                }
            } else {
                uiText(trailingText, size: 11.5, style: .secondary, monospacedDigit: true, lineLimit: 1)
            }
        }
    }
    .erasedHelp(helpText)
}

@inline(never)
func overviewDivider() -> AnyView {
    Rectangle()
        .fill(primaryInk(0.06))
        .erasedFrame(height: 0.5)
        .padding(horizontal: 6, vertical: 2)
}

@inline(never)
func cardFooterActionRow(
    title: String,
    icon: String,
    reduced: Bool,
    action: @escaping () -> Void
) -> AnyView {
    AnyView(ScrollHoverRowButton(
        hoverID: "footer:\(title)",
        vPad: 4,
        hoverFill: accentInk(0.09),
        action: action
    ) { hovered in
        erasedHStack(spacing: 6) {
            let fg: Color = hovered ? .accentColor : .secondary
            uiIcon(icon, size: 10.5, weight: .medium, color: fg)
            uiText(title, size: 11.5, weight: .medium, color: fg)
            Spacer(minLength: 4)
            uiIcon("chevron.right", size: 9, weight: .semibold, color: hovered ? accentInk(0.9) : Color.secondary.opacity(0.55))
                .offset(x: hovered && !reduced ? 1.5 : 0)
        }
    })
}

struct ThermalThrottleBadge: Equatable {
    let text: String
    let color: Color
    let filled: Bool
}

func thermalThrottleBadgeInfo(_ stateValue: Double?) -> ThermalThrottleBadge? {
    guard let stateValue, stateValue.isFinite else { return nil }
    let level = Int(stateValue.rounded())
    guard level >= 1 else { return nil }
    let label = MetricFormat.display("thermal.state", Double(level))
    switch level {
    case 1: return ThermalThrottleBadge(text: L("热节流 · %@", label), color: .orange, filled: false)
    case 2: return ThermalThrottleBadge(text: L("热节流 · %@", label), color: .red, filled: false)
    default: return ThermalThrottleBadge(text: L("热节流 · %@", label), color: .red, filled: true)
    }
}

@inline(never)
func metricCardHeader(
    meta: CardMeta,
    hero: String?,
    heroColor: Color,
    collapsed: Bool,
    badge: ThermalThrottleBadge? = nil,
    trendKey: String? = nil,
    snapshot: PanelSnapshot? = nil,
    reduced: Bool,
    toggle: @escaping () -> Void
) -> AnyView {
    AnyView(ScrollHoverRowButton(hoverID: "card:\(meta.id)", vPad: 4, radius: 7, action: toggle) { hovered in
        erasedHStack(spacing: 7) {
            SectionIconBadge(icon: meta.icon, tint: meta.tint)
            uiText(meta.title, size: 12.5, weight: .semibold, style: .primary)
            if let badge {
                StatusPill(text: badge.text, color: badge.color, filled: badge.filled)
                    .erasedTransition(.badge, reduced: reduced)
            }
            Spacer(minLength: 4)
            if let key = trendKey, let points = snapshot?.recent[key], !points.isEmpty {
                AreaSparkline(metricKey: key, points: points, end: snapshot?.timestamp ?? 0,
                              percentage: MetricFormat.formatKind(for: key) == .percent,
                              banded: key.hasPrefix("temp.") || key == "disk.free", tint: heroColor)
                    .equatable().erasedFrame(width: 48, height: 15)
            }
            if let hero {
                uiText(hero, size: 13.5, weight: .semibold, design: .rounded, color: heroColor, monospacedDigit: true, lineLimit: 1, minScale: 0.75)
            }
            uiIcon("chevron.down", size: 9.5, weight: .semibold, style: hovered ? .secondary : .tertiary)
                .rotationEffect(.degrees(collapsed ? -90 : 0))
        }
        .erasedMotion(.micro, reduced: reduced, value: badge?.text)
    })
}

struct InteractiveMetricRow: View, Equatable {
    let metricKey: String
    let label: String
    let value: String?
    let points: [MetricPoint]?
    var overlayPoints: [MetricPoint]? = nil
    var overlayTint: Color = .red
    let end: Double
    let percent: Bool
    let tint: Color
    let isMatched: Bool
    let metricNamespace: Namespace.ID
    var subtle: Bool = false
    var expectsSparkline: Bool = false
    let onTap: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.metricKey == rhs.metricKey,
              lhs.label == rhs.label,
              lhs.value == rhs.value,
              lhs.percent == rhs.percent,
              lhs.tint == rhs.tint,
              lhs.overlayTint == rhs.overlayTint,
              lhs.isMatched == rhs.isMatched,
              lhs.subtle == rhs.subtle,
              lhs.expectsSparkline == rhs.expectsSparkline else { return false }
        let lhsHasPoints = !(lhs.points?.isEmpty ?? true)
        let rhsHasPoints = !(rhs.points?.isEmpty ?? true)
        guard lhsHasPoints == rhsHasPoints else { return false }
        guard lhsHasPoints else { return true }
        return Int(lhs.end) == Int(rhs.end)
            && lhs.points?.count == rhs.points?.count
            && lhs.points?.last?.timestamp == rhs.points?.last?.timestamp
            && lhs.points?.last?.value == rhs.points?.last?.value
            && lhs.overlayPoints?.count == rhs.overlayPoints?.count
            && lhs.overlayPoints?.last?.timestamp == rhs.overlayPoints?.last?.timestamp
            && lhs.overlayPoints?.last?.value == rhs.overlayPoints?.last?.value
    }

    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let matchActive = isMatched && !reduced
        return ScrollHoverRowButton(hoverID: "metric:\(metricKey)", action: onTap) { hovered in
            erasedHStack(spacing: 6) {
                Text(label)
                    .foregroundStyle(subtle ? .secondary : .primary)
                    .lineLimit(1)
                    .optionalMatchedGeometry(id: "metric-label-\(metricKey)", in: metricNamespace, active: matchActive)
                if hovered {
                    uiIcon("chart.xyaxis.line", size: 9.5, style: .tertiary)
                        .erasedTransition()
                }
                Spacer(minLength: 4)
                let hasPoints = points?.isEmpty == false
                if expectsSparkline || hasPoints {
                    erasedZStack {
                        if let points, !points.isEmpty {
                            let banded = metricKey.hasPrefix("temp.") || metricKey == "mem.used" || metricKey == "disk.free"
                            AreaSparkline(metricKey: metricKey, points: points, overlayPoints: overlayPoints, overlayTint: overlayTint,
                                          end: end, percentage: percent, banded: banded, tint: tint)
                                .equatable()
                                .optionalMatchedGeometry(id: "metric-plot-\(metricKey)", in: metricNamespace, active: matchActive)
                                .erasedTransition()
                        }
                    }
                    .erasedFrame(width: 60, height: 17)
                    .erasedMotion(.quick, reduced: reduced, value: hasPoints)
                    .accessibilityHidden(true)
                }
                if let value {
                    uiText(value, size: subtle ? 11.5 : 12, weight: subtle ? .regular : .medium, style: subtle ? .secondary : .primary, monospacedDigit: true, lineLimit: 1, minScale: 0.8)
                        .erasedFrame(width: 78, alignment: .trailing)
                } else {
                    Text("—")
                        .foregroundStyle(.tertiary)
                        .erasedFrame(width: 78, alignment: .trailing)
                }
            }
        }
        .erasedHelp(L("点击查看「%@」历史曲线", label))
    }
}

private extension View {
    @ViewBuilder
    func optionalMatchedGeometry(id: String, in namespace: Namespace.ID, active: Bool) -> some View {
        if active {
            self.matchedGeometryEffect(id: id, in: namespace)
        } else {
            self
        }
    }
}

struct AreaSparkline: View, Equatable {
    var metricKey: String? = nil
    let points: [MetricPoint]
    var overlayPoints: [MetricPoint]? = nil
    var overlayTint: Color = .red
    let end: Double
    let percentage: Bool
    let banded: Bool
    let tint: Color

    static func == (lhs: AreaSparkline, rhs: AreaSparkline) -> Bool {
        lhs.metricKey == rhs.metricKey && Int(lhs.end) == Int(rhs.end)
            && lhs.percentage == rhs.percentage
            && lhs.banded == rhs.banded
            && lhs.tint == rhs.tint
            && lhs.overlayTint == rhs.overlayTint
            && lhs.points.count == rhs.points.count
            && lhs.points.last?.timestamp == rhs.points.last?.timestamp
            && lhs.points.last?.value == rhs.points.last?.value
            && lhs.overlayPoints?.count == rhs.overlayPoints?.count
            && lhs.overlayPoints?.last?.timestamp == rhs.overlayPoints?.last?.timestamp
            && lhs.overlayPoints?.last?.value == rhs.overlayPoints?.last?.value
    }

    var body: some View {
        Canvas { context, size in
            let loBound: Double
            let hiBound: Double
            if percentage {
                loBound = 0
                hiBound = 100
            } else if banded, let first = points.first {
                var lo = first.value
                var hi = first.value
                for p in points where p.value.isFinite {
                    if p.value < lo { lo = p.value }
                    if p.value > hi { hi = p.value }
                }
                if let overlayPoints {
                    for p in overlayPoints where p.value.isFinite {
                        if p.value < lo { lo = p.value }
                        if p.value > hi { hi = p.value }
                    }
                }
                let ref = max(abs(lo), abs(hi))
                let minSpan = ref >= 1e6 ? max(50e6, ref * 0.015) : 3.0
                let span = hi - lo
                if span < minSpan {
                    let mid = (lo + hi) * 0.5
                    loBound = max(0, mid - minSpan * 0.5)
                    hiBound = loBound + minSpan
                } else {
                    loBound = max(0, lo - span * 0.15)
                    hiBound = hi + span * 0.15
                }
            } else {
                loBound = 0
                var peak = 1.0
                for p in points where p.value.isFinite && p.value > peak { peak = p.value }
                if let overlayPoints {
                    for p in overlayPoints where p.value.isFinite && p.value > peak { peak = p.value }
                }
                hiBound = peak
            }
            let span = max(1e-9, hiBound - loBound)
            let pad: CGFloat = 1.5
            let usableH = max(1, size.height - pad * 2)
            let usableW = max(1, size.width - pad * 2)

            func drawSeries(_ series: [MetricPoint], color: Color, lineWidth: CGFloat, fillAlpha: Double, showHalo: Bool) {
                var strokePath = Path()
                var area = Path()
                func point(at index: Int) -> CGPoint {
                    let sample = series[index]
                    let xFrac = min(max(1 - (end - sample.timestamp) / 60, 0), 1)
                    let yFrac = min(max((sample.value - loBound) / span, 0), 1)
                    return CGPoint(x: xFrac * usableW + pad, y: pad + (1 - yFrac) * usableH)
                }
                ChartCurve.forEachSegment(in: series) { range in
                    ChartCurve.append(range, point: point, baseline: size.height, stroke: &strokePath, area: &area)
                }

                let gradient = Gradient(colors: [color.opacity(fillAlpha), color.opacity(0.01)])
                context.fill(area, with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                context.stroke(strokePath, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                if !series.isEmpty {
                    context.drawHaloDot(
                        at: point(at: series.count - 1),
                        outer: showHalo ? 3 : 0,
                        inner: showHalo ? 1.75 : 1.35,
                        color: color
                    )
                }
            }

            drawSeries(points, color: tint, lineWidth: 1.4, fillAlpha: 0.24, showHalo: true)
            if let overlayPoints, !overlayPoints.isEmpty {
                drawSeries(overlayPoints, color: overlayTint, lineWidth: 1.15, fillAlpha: 0.26, showHalo: false)
            }
        }
        .overlay {
            if let metricKey {
                OverviewPlotCursor(key: metricKey, points: points, end: end, overlayPoints: overlayPoints)
            }
        }
    }
}

/// A cursor for one-minute plots. Never interpolate over a sampling break.
struct OverviewPlotCursor: View {
    let key: String
    let points: [MetricPoint]
    let end: Double
    var lower: [MetricPoint]? = nil
    var overlayPoints: [MetricPoint]? = nil
    @ViewState private var pointer: CGPoint?
    @Environment(\.scrollRowHoverTracker) private var tracker
    @Environment(\.accessibilityReduceMotion) private var reduced

    static func nearest(in series: [MetricPoint], at time: Double) -> MetricPoint? {
        guard let first = series.first, let last = series.last,
              time >= first.timestamp - 0.6, time <= last.timestamp + 0.6 else { return nil }
        var lo = 0, hi = series.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if series[mid].timestamp < time { lo = mid + 1 } else { hi = mid }
        }
        if lo == 0 { return first }
        let a = series[lo - 1], b = series[lo]
        let nearest = time - a.timestamp < b.timestamp - time ? a : b
        return a.segment == b.segment || abs(nearest.timestamp - time) <= 0.6 ? nearest : nil
    }

    private func labelText(sample: MetricPoint, age: Double, up: Bool, compact: Bool) -> String {
        let ageTag = "−\(max(0, Int(age.rounded())))s"
        if lower != nil {
            let value = ProcessorReading.display(up ? "net.up" : key, sample.value)
            let arrow = key == "net.down" ? (up ? "↑ " : "↓ ") : ""
            return arrow + value + " · " + ageTag
        }
        if !compact, let overlayPoints, !overlayPoints.isEmpty,
           let ov = Self.nearest(in: overlayPoints, at: sample.timestamp) {
            switch key {
            case "fan.0.rpm":
                return "F1 \(Int(sample.value.rounded())) · F2 \(Int(ov.value.rounded())) RPM · \(ageTag)"
            case "cpu.usage":
                return "\(ProcessorReading.display(key, sample.value)) (\(L("系统")) \(Int(ov.value.rounded()))%) · \(ageTag)"
            case "net.down":
                return "↓ \(ProcessorReading.display(key, sample.value)) · ↑ \(ProcessorReading.display("net.up", ov.value)) · \(ageTag)"
            case "battery.systemLoad":
                return "\(ProcessorReading.display(key, sample.value)) (\(L("计算")) \(ProcessorReading.display("power.total", ov.value))) · \(ageTag)"
            default:
                break
            }
        }
        let value = ProcessorReading.display(key, sample.value)
        let arrow = key == "net.down" ? "↓ " : ""
        return arrow + value + " · " + ageTag
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 3)
            Color.clear.contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p): pointer = tracker?.isScrolling == true ? nil : p
                    case .ended: pointer = nil
                    }
                }
            if let pointer {
                let up = lower != nil && pointer.y > proxy.size.height / 2
                let fraction: CGFloat = min(1, max(0, (pointer.x - 1.5) / width))
                let time = end - 60 * (1 - Double(fraction))
                if let sample = Self.nearest(in: up ? lower ?? [] : points, at: time) {
                    let age = end - sample.timestamp
                    let x = 1.5 + width * CGFloat(1 - age / 60)
                    let text = labelText(sample: sample, age: age, up: up, compact: width < 105)
                    let measured = HistoryTextMetrics.axisLabelWidth(text) * 1.08 + 14
                    let halfPill = min(width * 0.5, max(28, measured * 0.5))
                    Group {
                        Rectangle().fill(primaryInk(0.55)).frame(width: 1).offset(x: x)
                        Text(text)
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .fixedSize()
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(primaryInk(0.15), lineWidth: 0.5))
                            .position(x: min(max(x, halfPill), max(halfPill, width - halfPill)), y: -9)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
        }
        .animation(PanelMotion.micro(reduced: reduced), value: pointer != nil)
        .onDisappear { pointer = nil }
    }
}
