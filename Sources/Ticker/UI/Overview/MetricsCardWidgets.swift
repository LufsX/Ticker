import AppKit
import SwiftUI

let overviewExtrasQueue = DispatchQueue(label: "com.ticker.overview-extras", qos: .utility)

struct CoreGridCanvas: View, Equatable {
    let percents: [Int]

    private var rowCount: Int { (percents.count + 3) / 4 }
    private var canvasHeight: CGFloat { CGFloat(rowCount) * 20 + CGFloat(max(0, rowCount - 1)) * 6 }

    var body: some View {
        Canvas { context, size in
            let cols = 4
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

                let labelText = Text("C\(idx)")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                context.draw(labelText, at: CGPoint(x: x, y: y + 6), anchor: .leading)

                let valText = Text("\(clamped)%")
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary)
                context.draw(valText, at: CGPoint(x: x + cellW, y: y + 6), anchor: .trailing)

                let barY = y + cellH - barH
                let track = Path(roundedRect: CGRect(x: x, y: barY, width: cellW, height: barH), cornerRadius: barH / 2)
                context.fill(track, with: .color(Color.primary.opacity(0.08)))
                let fillW = max(clamped > 0 ? 2 : 0, cellW * CGFloat(clamped) / 100)
                if fillW > 0 {
                    let fill = Path(roundedRect: CGRect(x: x, y: barY, width: fillW, height: barH), cornerRadius: barH / 2)
                    context.fill(fill, with: .color(tint))
                }
            }
        }
        .frame(height: canvasHeight)
        .padding(7)
        .cardSurface(radius: 7, fill: Color.primary.opacity(0.03), stroke: Color.primary.opacity(0.06), lineWidth: 0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            NSWorkspace.shared.isVoiceOverEnabled
                ? percents.enumerated().map { L("核心 %d %d%%", $0.offset, $0.element) }.joined(separator: ", ")
                : ""
        )
    }
}

@inline(never)
func batteryStatusStrip(state: Int, minutes: Double?, adapterWatts: Double? = nil) -> AnyView {
    let info: (text: String, color: Color) = {
        switch state {
        case 1: return (L("充电中"), .green)
        case 2: return (L("电源供电"), .blue)
        default: return (L("使用电池"), .orange)
        }
    }()
    return AnyView(HStack(spacing: 6) {
        StatusPill(text: info.text, color: info.color)
        if let minutes, minutes > 0 {
            let dur = L10n.duration(Int(minutes.rounded()) * 60)
            Text(state == 1 ? L("预计 %@ 后充满", dur) : L("预计可用 %@", dur))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        Spacer(minLength: 4)
        if let w = adapterWatts, w > 0 {
            StatusPill(text: "\(Int(w.rounded()))W", color: .blue)
        }
    }
    .padding(.vertical, 1))
}

@inline(never)
private func legendDot(color: Color, text: String) -> AnyView {
    AnyView(HStack(spacing: 3.5) {
        Circle()
            .fill(color)
            .frame(width: 5.5, height: 5.5)
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
    })
}

@inline(never)
func cpuSummaryStrip(system: Double, user: Double, uptimeSeconds: Int) -> AnyView {
    AnyView(HStack(spacing: 8) {
        legendDot(color: .red, text: "\(L("系统")) \(Int(system.rounded()))%")
        legendDot(color: .blue, text: "\(L("用户")) \(Int(user.rounded()))%")
        Spacer(minLength: 4)
        Text(L("运行 %@", L10n.duration(uptimeSeconds)))
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .monospacedDigit()
            .lineLimit(1)
    }
    .padding(.top, 1.5))
}

@inline(never)
func memoryLegendStrip() -> AnyView {
    AnyView(HStack(spacing: 8) {
        legendDot(color: .teal, text: L("应用"))
        legendDot(color: .orange, text: L("固定"))
        legendDot(color: .purple, text: L("压缩"))
        Spacer(minLength: 0)
    }
    .padding(.top, 1.5))
}

struct SummaryMetricRow: View {
    let title: String
    let trailingText: String
    var pillColor: Color? = nil
    let helpText: String
    let onTap: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        AnyView(Button(action: onTap) {
            AnyView(HStack(spacing: 6) {
                Text(title)
                    .foregroundStyle(.secondary)
                if hovered {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .transition(.opacity)
                }
                Spacer(minLength: 4)
                if let pillColor {
                    StatusPill(text: trailingText, color: pillColor)
                } else {
                    Text(trailingText)
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            })
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
            )
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
        })
        .buttonStyle(.plain)
        .onEnvironmentScrollHover(id: "summary:\(title)", isHovered: $hovered)
        .help(helpText)
    }
}

@inline(never)
func overviewDivider() -> AnyView {
    AnyView(Rectangle()
        .fill(Color.primary.opacity(0.06))
        .frame(height: 0.5)
        .padding(.horizontal, 6)
        .padding(.vertical, 2))
}

struct CardFooterActionRow: View {
    let title: String
    let icon: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(hovered ? Color.accentColor : .secondary)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(hovered ? Color.accentColor : .secondary)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(hovered ? Color.accentColor.opacity(0.9) : Color.secondary.opacity(0.55))
                    .offset(x: hovered && !reduced ? 1.5 : 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.accentColor.opacity(0.09) : Color.clear)
            )
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onEnvironmentScrollHover(id: "footer:\(title)", isHovered: $hovered)
    }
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

struct MetricCardHeader: View {
    let meta: CardMeta
    let hero: String?
    let heroColor: Color
    let collapsed: Bool
    var badge: ThermalThrottleBadge? = nil
    let toggle: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 7) {
                SectionIconBadge(icon: meta.icon, tint: meta.tint)
                Text(meta.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                if let badge {
                    StatusPill(text: badge.text, color: badge.color, filled: badge.filled)
                        .transition(PanelMotion.badge(reduced: reduced))
                }
                Spacer(minLength: 4)
                if let hero {
                    Text(hero)
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(heroColor)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(hovered ? .secondary : .tertiary)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
            }
            .animation(PanelMotion.micro(reduced: reduced), value: badge)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
            )
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onEnvironmentScrollHover(id: "card:\(meta.id)", isHovered: $hovered)
    }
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

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let matchActive = isMatched && !reduced
        AnyView(Button(action: onTap) {
            AnyView(HStack(spacing: 6) {
                Text(label)
                    .foregroundStyle(subtle ? .secondary : .primary)
                    .lineLimit(1)
                    .optionalMatchedGeometry(id: "metric-label-\(metricKey)", in: metricNamespace, active: matchActive)
                if hovered {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .transition(.opacity)
                }
                Spacer(minLength: 4)
                let hasPoints = points?.isEmpty == false
                if expectsSparkline || hasPoints {
                    ZStack {
                        if let points, !points.isEmpty {
                            let banded = metricKey.hasPrefix("temp.") || metricKey == "mem.used" || metricKey == "disk.free"
                            AreaSparkline(points: points, overlayPoints: overlayPoints, overlayTint: overlayTint,
                                          end: end, percentage: percent, banded: banded, tint: tint)
                                .equatable()
                                .optionalMatchedGeometry(id: "metric-plot-\(metricKey)", in: metricNamespace, active: matchActive)
                                .transition(.opacity)
                        }
                    }
                    .frame(width: 60, height: 17)
                    .animation(PanelMotion.quick(reduced: reduced), value: hasPoints)
                    .accessibilityHidden(true)
                }
                if let value {
                    Text(value)
                        .font(.system(size: subtle ? 11.5 : 12, weight: subtle ? .regular : .medium))
                        .monospacedDigit()
                        .foregroundStyle(subtle ? .secondary : .primary)
                        .lineLimit(1)
                        .frame(width: 78, alignment: .trailing)
                } else {
                    Text("—")
                        .foregroundStyle(.tertiary)
                        .frame(width: 78, alignment: .trailing)
                }
            })
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
            )
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
        })
        .buttonStyle(.plain)
        .onEnvironmentScrollHover(id: "metric:\(metricKey)", isHovered: $hovered)
        .help(L("点击查看「%@」历史曲线", label))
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
    let points: [MetricPoint]
    var overlayPoints: [MetricPoint]? = nil
    var overlayTint: Color = .red
    let end: Double
    let percentage: Bool
    let banded: Bool
    let tint: Color

    static func == (lhs: AreaSparkline, rhs: AreaSparkline) -> Bool {
        Int(lhs.end) == Int(rhs.end)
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
                for p in points {
                    if p.value < lo { lo = p.value }
                    if p.value > hi { hi = p.value }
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
                hiBound = max(1, points.lazy.map(\.value).max() ?? 0)
            }
            let span = max(1e-9, hiBound - loBound)
            let pad: CGFloat = 1.5
            let usableH = max(1, size.height - pad * 2)
            let usableW = max(1, size.width - pad * 2)

            func drawSeries(_ series: [MetricPoint], color: Color, lineWidth: CGFloat, fillAlpha: Double, showHalo: Bool) {
                var strokePath = Path()
                var area = Path()
                var run: [CGPoint] = []
                run.reserveCapacity(series.count)
                var previousSegment: Int?
                var latestPoint: CGPoint?

                func flushRun() {
                    ChartCurve.append(run, baseline: size.height, stroke: &strokePath, area: &area)
                    run.removeAll(keepingCapacity: true)
                }

                for sample in series {
                    let xFrac = min(max(1 - (end - sample.timestamp) / 60, 0), 1)
                    let yFrac = min(max((sample.value - loBound) / span, 0), 1)
                    let point = CGPoint(x: xFrac * usableW + pad, y: pad + (1 - yFrac) * usableH)
                    if previousSegment != nil && previousSegment != sample.segment {
                        flushRun()
                    }
                    run.append(point)
                    previousSegment = sample.segment
                    latestPoint = point
                }
                flushRun()

                let gradient = Gradient(colors: [color.opacity(fillAlpha), color.opacity(0.01)])
                context.fill(area, with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                context.stroke(strokePath, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                if let last = latestPoint {
                    if showHalo {
                        context.fill(Path(ellipseIn: CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6)), with: .color(color.opacity(0.22)))
                    }
                    let r: CGFloat = showHalo ? 1.75 : 1.35
                    context.fill(Path(ellipseIn: CGRect(x: last.x - r, y: last.y - r, width: r * 2, height: r * 2)), with: .color(color))
                }
            }

            drawSeries(points, color: tint, lineWidth: 1.4, fillAlpha: 0.24, showHalo: true)
            if let overlayPoints, !overlayPoints.isEmpty {
                drawSeries(overlayPoints, color: overlayTint, lineWidth: 1.15, fillAlpha: 0.26, showHalo: false)
            }
        }
    }
}
