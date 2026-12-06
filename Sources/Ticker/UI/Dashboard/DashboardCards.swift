import AppKit
import QuartzCore
import SwiftUI

// MARK: - Translucent Native Glass Background (Matches Status Bar Popover)

struct WindowGlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - Hover Inspector State (Isolated — Never Rebuilds Charts)

enum DashboardHoverTarget: Equatable {
    case perfCores
    case effCores
    case cpu
    case gpu
    case memory
    case systemPower
    case computePower
    case cpuPower
    case gpuPower
    case anePower
    case thermal
    case network
    case disk
    case storage
    case battery
}

@MainActor
final class DashboardHoverState: ObservableObject {
    @Published var target: DashboardHoverTarget?

    func set(_ next: DashboardHoverTarget, hovering: Bool) {
        if hovering {
            if target != next { target = next }
        } else if target == next {
            target = nil
        }
    }
}

// MARK: - Crisp High-Clarity Adaptive Palette (Translucent Luminous Glass)

enum DashboardPalette {
    static func canvasTint(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(white: 0.08).opacity(0.46)
            : Color.white.opacity(0.64)
    }

    static func chromeTint(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(white: 0.14).opacity(0.38)
            : Color.white.opacity(0.36)
    }

    static func perfBlue(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.45, green: 0.63, blue: 0.95)
            : Color(red: 0.25, green: 0.46, blue: 0.85)
    }

    static func effMint(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.42, green: 0.78, blue: 0.62)
            : Color(red: 0.21, green: 0.56, blue: 0.44)
    }

    static func gpuLavender(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.64, green: 0.54, blue: 0.90)
            : Color(red: 0.49, green: 0.37, blue: 0.80)
    }

    static func warmAmber(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.88, green: 0.68, blue: 0.36)
            : Color(red: 0.74, green: 0.52, blue: 0.20)
    }

    static func systemLine(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(white: 0.88)
            : Color(white: 0.22)
    }
}

private func niceChartCeiling(_ raw: Double, minimum: Double) -> Double {
    let target = max(minimum, raw * 1.15)
    let steps: [Double] = [1, 2, 5, 10, 15, 20, 30, 40, 50, 60, 80, 100, 150, 200,
                           500, 1000, 1500, 2000, 2500, 3000, 3500, 4000, 4500, 5000, 6000]
    for s in steps where s >= target { return s }
    return target >= 500 ? ceil(target / 500) * 500 : ceil(target / 50) * 50
}

private func formatAxisTick(_ value: Double, unit: String) -> String {
    if unit == "MHz" {
        if value >= 1000 {
            let ghz = value / 1000
            return abs(ghz.rounded() - ghz) < 0.05
                ? String(format: "%.0fG", ghz)
                : String(format: "%.1fG", ghz)
        }
        return "\(Int(value.rounded()))M"
    }
    let num: String
    if value >= 10 || abs(value.rounded() - value) < 0.05 {
        num = "\(Int(value.rounded()))"
    } else {
        num = String(format: "%.1f", value)
    }
    return unit.isEmpty ? num : "\(num)\(unit)"
}

private func formatRelativeAgo(_ secondsAgo: Double) -> String {
    let secs = max(0, Int(secondsAgo.rounded()))
    if secs <= 1 { return L("现在") }
    if secs < 60 { return "-\(secs)s" }
    let m = secs / 60, s = secs % 60
    return s == 0 ? "-\(m)m" : "-\(m)m\(s)s"
}

private func formatHoverReading(_ value: Double, unit: String) -> String {
    let trimmed = unit.trimmingCharacters(in: .whitespaces)
    if trimmed == "%" {
        return value < 9.95 ? String(format: "%.1f%%", value) : String(format: "%.0f%%", value)
    }
    if trimmed == "W" {
        return String(format: "%.2f W", value)
    }
    if trimmed == "MHz" {
        let rounded = Int(value.rounded())
        if rounded >= 1000 {
            return String(format: "%d,%03d MHz", rounded / 1000, rounded % 1000)
        }
        return "\(rounded) MHz"
    }
    return String(format: "%.2f%@", value, unit)
}

// MARK: - Zero-Bitmap GPU Vector Line Chart with 120Hz AppKit Hover Scrub

struct VectorSparkline: NSViewRepresentable {
    let points: [MetricPoint]
    let stroke: Color
    var valueScale: Double = 1.0
    var fixedMax: Double? = nil
    var minCeiling: Double = 1.0
    var showMidAxis: Bool = false
    var showBottomAxis: Bool = true
    var axisWidth: CGFloat = 34
    var axisUnit: String = ""
    var hoverUnit: String = ""
    var filled: Bool = true

    final class SparkView: NSView {
        private let gridLayer = CAShapeLayer()
        private let fillGrad = CAGradientLayer()
        private let fillMask = CAShapeLayer()
        private let strokeLayer = CAShapeLayer()
        private let topLabel = CATextLayer()
        private let midLabel = CATextLayer()
        private let bottomLabel = CATextLayer()

        private typealias HoverLayers = (line: CAShapeLayer, dot: CALayer, pill: CALayer, text: CATextLayer)
        private var hoverLayers: HoverLayers?
        private var hoverIndex: Int?
        private var tracking: NSTrackingArea?
        private var hoverX: CGFloat?

        private var lastSize: CGSize = .zero
        private var lastPoints: [MetricPoint] = []
        private var screenPoints: [CGPoint] = []
        private var lastScale: Double = 1
        private var lastFixedMax: Double?
        private var lastMinCeiling: Double = 1
        private var lastShowMid = false
        private var lastShowBottom = true
        private var lastAxisWidth: CGFloat = 34
        private var lastAxisUnit = ""
        private var lastHoverUnit = ""
        private var lastFilled = true
        private var lastColor: NSColor = .systemBlue
        private var currentCeiling: Double = 100
        private var currentPlotW: CGFloat = 0
        private var gridDirty = true

        private static let layerActions: [String: any CAAction] = {
            let null = NSNull()
            return [
                "path": null, "bounds": null, "position": null, "frame": null,
                "colors": null, "strokeColor": null, "fillColor": null,
                "backgroundColor": null, "borderColor": null,
                "string": null, "hidden": null, "foregroundColor": null
            ]
        }()

        override var isFlipped: Bool { true }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            guard let root = layer else { return }

            gridLayer.fillColor = nil
            gridLayer.lineWidth = 0.5
            gridLayer.actions = Self.layerActions
            root.addSublayer(gridLayer)

            fillGrad.startPoint = CGPoint(x: 0.5, y: 0)
            fillGrad.endPoint = CGPoint(x: 0.5, y: 1)
            fillGrad.mask = fillMask
            fillGrad.actions = Self.layerActions
            fillMask.actions = Self.layerActions
            root.addSublayer(fillGrad)

            strokeLayer.fillColor = nil
            strokeLayer.lineWidth = 1.5
            strokeLayer.lineCap = .round
            strokeLayer.lineJoin = .round
            strokeLayer.actions = Self.layerActions
            root.addSublayer(strokeLayer)

            let font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            for label in [topLabel, midLabel, bottomLabel] {
                label.font = font
                label.fontSize = 9.5
                label.alignmentMode = .right
                label.contentsScale = scale
                label.actions = Self.layerActions
                root.addSublayer(label)
            }
        }

        private func makeHoverLayers(in root: CALayer) -> HoverLayers {
            let hoverLine = CAShapeLayer()
            let hoverDot = CALayer()
            let hoverPill = CALayer()
            let hoverText = CATextLayer()
            hoverLine.fillColor = nil
            hoverLine.lineWidth = 0.75
            hoverLine.lineDashPattern = [2, 2]
            hoverLine.isHidden = true
            hoverLine.actions = Self.layerActions
            root.addSublayer(hoverLine)

            hoverDot.bounds = CGRect(x: 0, y: 0, width: 6, height: 6)
            hoverDot.cornerRadius = 3
            hoverDot.borderWidth = 1.25
            hoverDot.isHidden = true
            hoverDot.actions = Self.layerActions
            root.addSublayer(hoverDot)

            hoverPill.cornerRadius = 4
            hoverPill.borderWidth = 0.5
            hoverPill.isHidden = true
            hoverPill.zPosition = 10
            hoverPill.actions = Self.layerActions

            hoverText.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
            hoverText.fontSize = 9.5
            hoverText.alignmentMode = .center
            hoverText.contentsScale = topLabel.contentsScale
            hoverText.actions = Self.layerActions
            hoverPill.addSublayer(hoverText)
            root.addSublayer(hoverPill)
            let layers = (hoverLine, hoverDot, hoverPill, hoverText)
            hoverLayers = layers
            applyColors()
            return layers
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = tracking { removeTrackingArea(existing) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            hoverX = convert(event.locationInWindow, from: nil).x
            updateHoverOverlay()
        }

        override func mouseMoved(with event: NSEvent) {
            hoverX = convert(event.locationInWindow, from: nil).x
            updateHoverOverlay()
        }

        override func mouseExited(with event: NSEvent) {
            hoverX = nil
            hideHoverOverlay()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyColors()
        }

        override func layout() {
            super.layout()
            let s = window?.backingScaleFactor ?? 2
            if topLabel.contentsScale != s {
                topLabel.contentsScale = s
                midLabel.contentsScale = s
                bottomLabel.contentsScale = s
                hoverLayers?.text.contentsScale = s
            }
            if bounds.size != lastSize { redraw() }
        }

        func update(_ chart: VectorSparkline) {
            let color = NSColor(chart.stroke)
            let colorChanged = lastColor != color || lastFilled != chart.filled
            let gridChanged = lastShowMid != chart.showMidAxis || lastShowBottom != chart.showBottomAxis
                || lastAxisWidth != chart.axisWidth || lastAxisUnit != chart.axisUnit
            let hoverUnit = chart.hoverUnit.isEmpty ? chart.axisUnit : chart.hoverUnit
            let curveChanged = gridChanged || lastScale != chart.valueScale || lastFixedMax != chart.fixedMax
                || lastMinCeiling != chart.minCeiling || lastFilled != chart.filled
                || lastHoverUnit != hoverUnit || lastPoints != chart.points
            if colorChanged {
                lastColor = color
                lastFilled = chart.filled
                applyColors()
            }
            guard curveChanged else { return }

            lastPoints = chart.points
            lastScale = chart.valueScale
            lastFixedMax = chart.fixedMax
            lastMinCeiling = chart.minCeiling
            lastShowMid = chart.showMidAxis
            lastShowBottom = chart.showBottomAxis
            lastAxisWidth = chart.axisWidth
            lastAxisUnit = chart.axisUnit
            lastHoverUnit = hoverUnit
            gridDirty = gridDirty || gridChanged
            redraw()
        }

        private func applyColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                gridLayer.strokeColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
                strokeLayer.strokeColor = lastColor.cgColor
                fillGrad.isHidden = !lastFilled
                if lastFilled {
                    fillGrad.colors = [
                        lastColor.withAlphaComponent(0.16).cgColor,
                        lastColor.withAlphaComponent(0.01).cgColor
                    ]
                }
                let axisColor = NSColor.secondaryLabelColor.withAlphaComponent(0.75).cgColor
                topLabel.foregroundColor = axisColor
                midLabel.foregroundColor = axisColor
                bottomLabel.foregroundColor = axisColor

                if let hoverLayers {
                    hoverLayers.line.strokeColor = lastColor.withAlphaComponent(0.45).cgColor
                    hoverLayers.dot.backgroundColor = lastColor.cgColor
                    hoverLayers.dot.borderColor = NSColor.windowBackgroundColor.cgColor
                    hoverLayers.pill.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
                    hoverLayers.pill.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
                    hoverLayers.text.foregroundColor = NSColor.labelColor.cgColor
                }
                CATransaction.commit()
            }
        }

        private func hideHoverOverlay() {
            guard let hoverLayers, !hoverLayers.line.isHidden else { return }
            hoverIndex = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hoverLayers.line.isHidden = true
            hoverLayers.dot.isHidden = true
            hoverLayers.pill.isHidden = true
            CATransaction.commit()
        }

        private func updateHoverOverlay() {
            guard let hx = hoverX, currentPlotW > 10, hx >= -2, hx <= currentPlotW + 2,
                  lastPoints.count >= 2,
                  let firstT = lastPoints.first?.timestamp,
                  let lastT = lastPoints.last?.timestamp else {
                hideHoverOverlay()
                return
            }
            let span = max(1, lastT - firstT)
            let clampedX = min(max(hx, 0), currentPlotW)
            let targetT = firstT + Double(clampedX / currentPlotW) * span

            var best = 0
            var bestDist = abs(lastPoints[0].timestamp - targetT)
            for i in lastPoints.indices.dropFirst() {
                let distance = abs(lastPoints[i].timestamp - targetT)
                if distance < bestDist {
                    best = i
                    bestDist = distance
                }
            }
            guard hoverIndex != best, let root = layer else { return }
            hoverIndex = best
            let (hoverLine, hoverDot, hoverPill, hoverText) = hoverLayers ?? makeHoverLayers(in: root)
            let point = lastPoints[best]

            let h = bounds.height
            let padTop: CGFloat = 5
            let padBottom: CGFloat = 4
            let plotH = max(4, h - padTop - padBottom)
            let baseline = h - padBottom

            let px = CGFloat((point.timestamp - firstT) / span) * currentPlotW
            let val = point.value * lastScale
            let frac = min(max(val / max(0.0001, currentCeiling), 0), 1)
            let py = baseline - CGFloat(frac) * plotH

            let ago = formatRelativeAgo(lastT - point.timestamp)
            let labelStr = "\(formatHoverReading(val, unit: lastHoverUnit)) · \(ago)"
            let pillW = max(62, CGFloat(labelStr.count) * 5.6 + 12)
            let pillH: CGFloat = 15
            var pillX = px - pillW * 0.5
            pillX = min(max(0, pillX), max(0, currentPlotW - pillW))
            let pillY: CGFloat = (h < 32) ? max(0, (h - pillH) * 0.5) : max(0, min(py - pillH - 5, baseline - pillH))

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hoverLine.frame = bounds
            let vLine = CGMutablePath()
            vLine.move(to: CGPoint(x: px, y: padTop))
            vLine.addLine(to: CGPoint(x: px, y: baseline))
            hoverLine.path = vLine
            hoverLine.isHidden = false

            hoverDot.position = CGPoint(x: px, y: py)
            hoverDot.isHidden = false

            hoverPill.frame = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
            hoverText.frame = CGRect(x: 0, y: 1.5, width: pillW, height: pillH - 2)
            hoverText.string = labelStr
            hoverPill.isHidden = false
            CATransaction.commit()
        }

        private func redraw() {
            let w = bounds.width
            let h = bounds.height
            gridDirty = gridDirty || bounds.size != lastSize
            lastSize = bounds.size
            guard w > lastAxisWidth + 10, h > 8 else {
                currentPlotW = 0
                hideHoverOverlay()
                return
            }

            let plotW = w - lastAxisWidth - 6
            currentPlotW = plotW
            let padTop: CGFloat = 5
            let padBottom: CGFloat = 4
            let plotH = max(4, h - padTop - padBottom)
            let baseline = h - padBottom

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            if gridDirty {
                gridLayer.frame = bounds
                fillGrad.frame = bounds
                fillMask.frame = bounds
                strokeLayer.frame = bounds

                let grid = CGMutablePath()
                grid.move(to: CGPoint(x: 0, y: padTop))
                grid.addLine(to: CGPoint(x: plotW, y: padTop))
                if lastShowMid {
                    let midY = padTop + plotH * 0.5
                    grid.move(to: CGPoint(x: 0, y: midY))
                    grid.addLine(to: CGPoint(x: plotW, y: midY))
                }
                grid.move(to: CGPoint(x: 0, y: baseline))
                grid.addLine(to: CGPoint(x: plotW, y: baseline))
                gridLayer.path = grid

                let axisX = plotW + 4
                topLabel.frame = CGRect(x: axisX, y: max(0, padTop - 6), width: lastAxisWidth, height: 12)
                midLabel.frame = CGRect(x: axisX, y: padTop + plotH * 0.5 - 6, width: lastAxisWidth, height: 12)
                midLabel.isHidden = !lastShowMid
                bottomLabel.frame = CGRect(x: axisX, y: max(0, baseline - 7), width: lastAxisWidth, height: 12)
                bottomLabel.string = "0"
                bottomLabel.isHidden = !lastShowBottom
            }

            let scale = lastScale
            let ceiling = lastFixedMax ?? niceChartCeiling(
                lastPoints.lazy.map { $0.value * scale }.max() ?? 0,
                minimum: lastMinCeiling
            )
            if gridDirty || ceiling != currentCeiling {
                topLabel.string = formatAxisTick(ceiling, unit: lastAxisUnit)
                if lastShowMid { midLabel.string = formatAxisTick(ceiling * 0.5, unit: "") }
                currentCeiling = ceiling
            }
            gridDirty = false

            screenPoints.removeAll(keepingCapacity: true)
            if lastPoints.count >= 2, let firstT = lastPoints.first?.timestamp, let lastT = lastPoints.last?.timestamp {
                let span = max(1, lastT - firstT)
                screenPoints.reserveCapacity(lastPoints.count)
                let divisor = max(0.0001, ceiling)
                for p in lastPoints {
                    let x = CGFloat((p.timestamp - firstT) / span) * plotW
                    let frac = min(max(p.value * lastScale / divisor, 0), 1)
                    let y = baseline - CGFloat(frac) * plotH
                    screenPoints.append(CGPoint(x: x, y: y))
                }
                let paths = ChartCurve.makeCGPaths(screenPoints, baseline: baseline, filled: lastFilled)
                strokeLayer.path = paths.stroke
                fillMask.path = paths.area
            } else {
                strokeLayer.path = nil
                fillMask.path = nil
            }

            CATransaction.commit()
            hoverIndex = nil
            if hoverX != nil { updateHoverOverlay() }
        }
    }

    func makeNSView(context: Context) -> SparkView {
        let v = SparkView()
        v.update(self)
        return v
    }

    func updateNSView(_ view: SparkView, context: Context) {
        view.update(self)
    }
}

// MARK: - Zero-Redraw CALayer Per-Core Micro Bars

struct MicroCoreBarsView: NSViewRepresentable {
    let percents: [Double]
    let tint: Color

    final class StripView: NSView {
        private var tracks: [CALayer] = []
        private var fills: [CALayer] = []
        private var lastPercents: [Int] = []
        private var lastColor: NSColor = .systemBlue
        private var lastSize: CGSize = .zero

        override var isFlipped: Bool { true }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyColors()
        }

        override func layout() {
            super.layout()
            if bounds.size != lastSize {
                lastSize = bounds.size
                layoutLayers()
            }
        }

        func update(percents: [Double], color: NSColor) {
            let rounded = percents.map { min(100, max(0, Int($0.rounded()))) }
            let countChanged = rounded.count != tracks.count
            let colorChanged = color != lastColor
            guard countChanged || colorChanged || rounded != lastPercents else { return }

            lastPercents = rounded
            lastColor = color
            if countChanged { rebuildLayers(count: rounded.count) }
            if countChanged || colorChanged { applyColors() }
            applyValues()
        }

        private func rebuildLayers(count: Int) {
            for t in tracks { t.removeFromSuperlayer() }
            tracks.removeAll(keepingCapacity: true)
            fills.removeAll(keepingCapacity: true)
            guard let root = layer else { return }
            let null = NSNull()
            let noAnim: [String: any CAAction] = [
                "bounds": null, "position": null, "frame": null,
                "backgroundColor": null, "transform": null
            ]
            for _ in 0..<count {
                let track = CALayer()
                track.cornerRadius = 1.5
                track.masksToBounds = true
                track.actions = noAnim
                let fill = CALayer()
                fill.anchorPoint = CGPoint(x: 0, y: 0.5)
                fill.cornerRadius = 1.5
                fill.actions = noAnim
                track.addSublayer(fill)
                root.addSublayer(track)
                tracks.append(track)
                fills.append(fill)
            }
            layoutLayers()
        }

        private func layoutLayers() {
            let n = tracks.count
            guard n > 0, bounds.width > 8 else { return }
            let gap: CGFloat = n > 8 ? 2 : 3
            let barW = max(3, (bounds.width - gap * CGFloat(n - 1)) / CGFloat(n))
            let h = bounds.height

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for i in 0..<n {
                let x = CGFloat(i) * (barW + gap)
                tracks[i].frame = CGRect(x: x, y: 0, width: barW, height: h)
                fills[i].bounds = CGRect(x: 0, y: 0, width: barW, height: h)
                fills[i].position = CGPoint(x: 0, y: h * 0.5)
            }
            CATransaction.commit()
        }

        private func applyColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                let trackCG = NSColor.labelColor.withAlphaComponent(0.10).cgColor
                let fillCG = lastColor.cgColor
                for i in 0..<tracks.count {
                    tracks[i].backgroundColor = trackCG
                    fills[i].backgroundColor = fillCG
                }
                CATransaction.commit()
            }
        }

        private func applyValues() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for i in 0..<min(fills.count, lastPercents.count) {
                let pct = lastPercents[i]
                let sx = pct > 0 ? max(0.08, CGFloat(pct) / 100.0) : 0.0
                fills[i].transform = CATransform3DMakeScale(sx, 1, 1)
            }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> StripView {
        let v = StripView()
        v.update(percents: percents, color: NSColor(tint))
        return v
    }

    func updateNSView(_ view: StripView, context: Context) {
        view.update(percents: percents, color: NSColor(tint))
    }
}

// MARK: - Left Column Rows (Borderless Flat Style)

struct ProcessorClusterRow: View {
    let title: String
    let percent: Double
    let freqMHz: Double?
    let showFrequency: Bool
    let freqMinCeiling: Double
    let corePercents: [Double]
    let points: [MetricPoint]
    let accent: Color
    let onHoverChange: (Bool) -> Void
    let onTap: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var freqNumberText: String {
        guard let freqMHz else { return "—" }
        let rounded = Int(freqMHz.rounded())
        if rounded >= 1000 {
            return String(format: "%d,%03d", rounded / 1000, rounded % 1000)
        }
        return "\(rounded)"
    }

    var body: some View {
        let pctStr = percent < 9.95 && percent > 0.05
            ? String(format: "%.1f%%", percent)
            : "\(Int(percent.rounded()))%"
        let fullFreqStr = freqMHz != nil ? "\(freqNumberText) MHz" : "—"

        Button(action: onTap) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Group {
                        if showFrequency {
                            HStack(alignment: .lastTextBaseline, spacing: 2.5) {
                                Text(freqNumberText)
                                    .font(.system(size: 19.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                if freqMHz != nil {
                                    Text("MHz")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(height: 26, alignment: .leading)
                        } else {
                            Text(pctStr)
                                .font(.system(size: 22, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .frame(height: 26, alignment: .leading)
                        }
                    }
                    .contentTransition(.numericText())

                    Text(showFrequency ? pctStr : fullFreqStr)
                        .font(.system(size: 11.5, weight: .regular).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(.numericText())

                    if !corePercents.isEmpty {
                        MicroCoreBarsView(percents: corePercents, tint: accent)
                            .frame(height: 3.5)
                            .padding(.top, 3)
                    }
                }
                .animation(PanelMotion.tactile(reduced: reduced), value: showFrequency)
                .frame(width: 96, alignment: .leading)

                VectorSparkline(
                    points: points,
                    stroke: accent,
                    fixedMax: showFrequency ? nil : 100,
                    minCeiling: showFrequency ? freqMinCeiling : 100,
                    showMidAxis: false,
                    showBottomAxis: true,
                    axisWidth: 32,
                    axisUnit: showFrequency ? "MHz" : "%",
                    hoverUnit: showFrequency ? "MHz" : "%"
                )
                .frame(height: 54)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.036) : Color.clear)
            )
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in
            hovered = over
            onHoverChange(over)
        }
    }
}

struct DashboardMemorySection: View {
    let snapshot: PanelSnapshot?
    let onHoverChange: (Bool) -> Void
    let onInspect: (String) -> Void

    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: some View {
        let vals = snapshot?.values ?? [:]
        let used = vals["mem.used"] ?? 0
        let total = max(1, vals["mem.total"] ?? 1)
        let pct = vals["mem.pct"] ?? (used / total * 100)
        let app = vals["mem.app"] ?? 0
        let wired = vals["mem.wired"] ?? 0
        let compressed = vals["mem.compressed"] ?? 0
        let swapUsed = vals["swap.used"] ?? 0
        let pressure = vals["mem.pressure"]

        let gib = 1_073_741_824.0
        let usedGB = used / gib
        let totalGB = Int((total / gib).rounded())

        let pressureDisplay: (text: String, color: Color) = {
            guard let pressure else { return (L("内存压力：正常"), .green) }
            let info = TickerMeta.pressureInfo(pressure)
            return (L("内存压力：%@", info.label), info.color)
        }()

        let swapHigh = swapUsed >= 1_000_000_000

        Button { onInspect("mem.used") } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 6) {
                    Text(L("统一内存"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 6)
                    Circle()
                        .fill(pressureDisplay.color)
                        .frame(width: 6, height: 6)
                    Text(pressureDisplay.text)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(pressureDisplay.color)
                }

                HStack(alignment: .lastTextBaseline, spacing: 5) {
                    Text(String(format: "%.1f", usedGB))
                        .font(.system(size: 24, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text("/ \(totalGB) GB")
                        .font(.system(size: 13, weight: .regular).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Text("\(Int(pct.rounded()))%")
                        .font(.system(size: 14, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                SegmentedProgressBar(
                    segments: [
                        ProgressBarSegment(fraction: app / total, color: DashboardPalette.perfBlue(scheme)),
                        ProgressBarSegment(fraction: wired / total, color: DashboardPalette.gpuLavender(scheme)),
                        ProgressBarSegment(fraction: compressed / total, color: DashboardPalette.warmAmber(scheme))
                    ],
                    height: 8.5
                )

                Text("\(L("应用")) \(MetricFormat.display("mem.app", app))   \(L("固定")) \(MetricFormat.display("mem.wired", wired))   \(L("压缩")) \(MetricFormat.display("mem.compressed", compressed))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(alignment: .firstTextBaseline) {
                    Text(L("交换空间"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Text(MetricFormat.display("swap.used", swapUsed))
                        .font(.system(size: 14.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(swapHigh ? DashboardPalette.warmAmber(scheme) : .primary)
                }
                .padding(.top, 2)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.03) : Color.clear)
            )
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in
            hovered = over
            onHoverChange(over)
        }
    }
}

// MARK: - Right Column Rows (Borderless Flat Power Curves + Inline Lines)

struct PowerChartRow: View {
    let title: String
    let currentWatts: Double?
    let points: [MetricPoint]
    let valueColor: Color
    let stroke: Color
    let minCeiling: Double
    let onHoverChange: (Bool) -> Void
    let onTap: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let stats: (avg: Double, max: Double)? = {
            guard !points.isEmpty else { return nil }
            var sum = 0.0, hi = -Double.infinity
            for p in points {
                sum += p.value
                if p.value > hi { hi = p.value }
            }
            return (sum / Double(points.count), hi)
        }()

        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if let stats {
                        Text(L("平均 %.2f W   峰值 %.2f W", stats.avg, stats.max))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                HStack(alignment: .bottom, spacing: 14) {
                    HStack(alignment: .lastTextBaseline, spacing: 5) {
                        Text(currentWatts.map { String(format: "%.2f", $0) } ?? "—")
                            .font(.system(size: 32, weight: .bold).monospacedDigit())
                            .foregroundStyle(valueColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text("W")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 118, alignment: .leading)
                    .padding(.bottom, 6)

                    VectorSparkline(
                        points: points,
                        stroke: stroke,
                        minCeiling: minCeiling,
                        showMidAxis: true,
                        showBottomAxis: true,
                        axisWidth: 30,
                        axisUnit: "",
                        hoverUnit: "W",
                        filled: true
                    )
                    .frame(height: 70)
                }
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.036) : Color.clear)
            )
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in
            hovered = over
            onHoverChange(over)
        }
    }
}

struct InlinePowerRow: View {
    let label: String
    let watts: Double
    let points: [MetricPoint]
    let tint: Color
    let minCeiling: Double
    let onHoverChange: (Bool) -> Void
    let onTap: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 10) {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .leading)

                Text(String(format: "%.2f W", watts))
                    .font(.system(size: 14.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(tint)
                    .frame(width: 72, alignment: .trailing)

                VectorSparkline(
                    points: points,
                    stroke: tint,
                    valueScale: 0.001,
                    minCeiling: minCeiling,
                    showMidAxis: false,
                    showBottomAxis: false,
                    axisWidth: 30,
                    axisUnit: " W",
                    hoverUnit: "W",
                    filled: false
                )
                .frame(height: 25)
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.036) : Color.clear)
            )
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in
            hovered = over
            onHoverChange(over)
        }
    }
}

// MARK: - Bottom 5-Column Horizontal Telemetry Strip

struct DashboardBottomModules: View {
    let snapshot: PanelSnapshot?
    let hoverState: DashboardHoverState
    let onInspect: (String) -> Void

    @State private var thermalHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: some View {
        let vals = snapshot?.values ?? [:]
        let cpuT = vals["temp.cpu"]
        let gpuT = vals["temp.gpu"]
        let socT = vals["temp.soc"]
        let aneT = vals["temp.ane"]
        let fanRPM = vals["fan.rpm"]

        let down = vals["net.down"] ?? 0
        let up = vals["net.up"] ?? 0
        let read = vals["disk.read"] ?? 0
        let write = vals["disk.write"] ?? 0
        let free = vals["disk.free"]
        let battPct = vals["battery.pct"]
        let battHealth = vals["battery.health"]

        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(L("温度"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                    if let fanRPM {
                        Text("\(L("风扇")) \(Int(fanRPM.rounded())) RPM")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 14) {
                    DashboardThermalCell(label: "CPU", value: cpuT) { onInspect("temp.cpu") }
                    DashboardThermalCell(label: "GPU", value: gpuT) { onInspect("temp.gpu") }
                    DashboardThermalCell(label: "SoC", value: socT) { onInspect("temp.soc") }
                    DashboardThermalCell(label: "ANE", value: aneT) { onInspect("temp.ane") }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(thermalHovered ? Color.primary.opacity(0.036) : Color.clear)
            )
            .animation(PanelMotion.micro(reduced: reduced), value: thermalHovered)
            .contentShape(Rectangle())
            .onHover { over in
                thermalHovered = over
                hoverState.set(.thermal, hovering: over)
            }

            Divider().opacity(0.38).padding(.vertical, 4)

            DashboardCompactModule(
                title: L("网络"),
                value: Text("↓ \(MetricFormat.display("net.down", down))")
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit()),
                detail: Text("↑ \(MetricFormat.display("net.up", up))")
                    .font(.system(size: 12, weight: .regular).monospacedDigit()),
                onHoverChange: { hoverState.set(.network, hovering: $0) },
                onTap: { onInspect("net.down") }
            )
            .frame(width: 122, alignment: .leading)

            Divider().opacity(0.38).padding(.vertical, 4)

            DashboardCompactModule(
                title: L("磁盘"),
                value: Text("\(L("读")) \(MetricFormat.display("disk.read", read))")
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit()),
                detail: Text("\(L("写")) \(MetricFormat.display("disk.write", write))")
                    .font(.system(size: 12, weight: .regular).monospacedDigit()),
                onHoverChange: { hoverState.set(.disk, hovering: $0) },
                onTap: { onInspect("disk.read") }
            )
            .frame(width: 126, alignment: .leading)

            Divider().opacity(0.38).padding(.vertical, 4)

            DashboardCompactModule(
                title: L("存储"),
                value: Text(free.map { MetricFormat.display("disk.free", $0) } ?? "—")
                    .font(.system(size: 15, weight: .semibold).monospacedDigit()),
                detail: Text(L("可用空间")).font(.system(size: 11)),
                onHoverChange: { hoverState.set(.storage, hovering: $0) },
                onTap: { onInspect("disk.free") }
            )
            .frame(width: 104, alignment: .leading)

            Divider().opacity(0.38).padding(.vertical, 4)

            if let battPct {
                DashboardCompactModule(
                    title: L("电池"),
                    value: Text("\(Int(battPct.rounded()))%")
                        .font(.system(size: 15, weight: .semibold).monospacedDigit()),
                    detail: Text(battHealth.map { "\(L("健康度")) \(Int($0.rounded()))%" } ?? "—")
                        .font(.system(size: 11).monospacedDigit()),
                    onHoverChange: { hoverState.set(.battery, hovering: $0) },
                    onTap: { onInspect("battery.pct") }
                )
                .frame(width: 90, alignment: .leading)
            } else {
                DashboardCompactModule(
                    title: L("运行时间"),
                    value: Text(L10n.duration(OverviewExtras.systemUptimeSeconds()))
                        .font(.system(size: 14, weight: .semibold).monospacedDigit()),
                    detail: Text(L("已运行")).font(.system(size: 11)),
                    onHoverChange: { hoverState.set(.cpu, hovering: $0) },
                    onTap: { onInspect("cpu.usage") }
                )
                .frame(width: 90, alignment: .leading)
            }
        }
        .padding(.horizontal, -6)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct DashboardThermalCell: View {
    let label: String
    let value: Double?
    let onTap: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(hovered ? Color.accentColor : .secondary)
                Text(value.map { "\(Int($0.rounded()))°" } ?? "—")
                    .font(.system(size: 19, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
            )
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.96))
        .onHover { hovered = $0 }
    }
}

private struct DashboardCompactModule: View {
    let title: String
    let value: Text
    let detail: Text
    let onHoverChange: (Bool) -> Void
    let onTap: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                VStack(alignment: .leading, spacing: 3) {
                    value.foregroundStyle(.primary).lineLimit(1)
                    detail.foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.036) : Color.clear)
            )
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.985))
        .onHover { over in
            hovered = over
            onHoverChange(over)
        }
    }
}

// MARK: - Floating Hover Detail Inspector Pill (Zero Layout Shift, Never Sinks Content)

struct DashboardFloatingInspectorPill: View {
    @ObservedObject var hover: DashboardHoverState
    @ObservedObject var telemetry: DashboardTelemetry
    let scheme: ColorScheme

    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let target = hover.target
        let line = target.flatMap { detailText(for: $0) }

        Group {
            if let line {
                Text(line)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        CapsuleSurface(
                            fill: scheme == .dark
                                ? Color(white: 0.16).opacity(0.92)
                                : Color.white.opacity(0.92),
                            stroke: Color.primary.opacity(scheme == .dark ? 0.16 : 0.12),
                            lineWidth: 0.6
                        )
                    )
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.34 : 0.10), radius: 10, x: 0, y: 4)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 10)
                    .transition(
                        reduced
                            ? .opacity
                            : .opacity.combined(with: .offset(y: 4))
                    )
            }
        }
        .animation(PanelMotion.micro(reduced: reduced), value: line != nil)
        .allowsHitTesting(false)
    }

    private func detailText(for target: DashboardHoverTarget) -> String? {
        guard let vals = telemetry.snapshot?.values else { return nil }
        switch target {
        case .perfCores:
            let cores = telemetry.perfCoreKeys.enumerated().map { idx, k in
                "P\(idx) \(Int((vals[k] ?? 0).rounded()))%"
            }.joined(separator: "  ")
            var parts: [String] = []
            if !cores.isEmpty { parts.append("\(L("性能核"))：\(cores)") }
            if let u = vals["cpu.user"], let s = vals["cpu.system"] {
                parts.append("\(L("用户")) \(Int(u.rounded()))% · \(L("系统")) \(Int(s.rounded()))%")
            }
            if let l1 = vals["cpu.load1"], let l5 = vals["cpu.load5"], let l15 = vals["cpu.load15"] {
                parts.append(String(format: "Load %.2f / %.2f / %.2f", l1, l5, l15))
            }
            return parts.joined(separator: "   |   ")

        case .effCores:
            let cores = telemetry.effCoreKeys.enumerated().map { idx, k in
                "E\(idx) \(Int((vals[k] ?? 0).rounded()))%"
            }.joined(separator: "  ")
            var parts: [String] = []
            if !cores.isEmpty { parts.append("\(L("能效核"))：\(cores)") }
            if let u = vals["cpu.user"], let s = vals["cpu.system"] {
                parts.append("\(L("用户")) \(Int(u.rounded()))% · \(L("系统")) \(Int(s.rounded()))%")
            }
            return parts.joined(separator: "   |   ")

        case .cpu:
            let cores = telemetry.coreKeys.prefix(8).enumerated().map { idx, k in
                "C\(idx) \(Int((vals[k] ?? 0).rounded()))%"
            }.joined(separator: "  ")
            return cores.isEmpty ? nil : "CPU：\(cores)"

        case .gpu:
            var parts: [String] = []
            if let u = vals["gpu.usage"] { parts.append(String(format: "GPU %.1f%%", u)) }
            if let f = vals["gpu.freq"] { parts.append(MetricFormat.display("gpu.freq", f)) }
            if let w = vals["gpu.power"] { parts.append(String(format: "%.2f W", w / 1000)) }
            if let t = vals["temp.gpu"] { parts.append(String(format: "%.1f°C", t)) }
            return parts.joined(separator: "  ·  ")

        case .memory:
            var parts: [String] = []
            if let phys = vals["mem.physicalUsed"] { parts.append("\(L("物理已用")) \(MetricFormat.display("mem.used", phys))") }
            if let app = vals["mem.app"] { parts.append("\(L("应用")) \(MetricFormat.display("mem.app", app))") }
            if let wired = vals["mem.wired"] { parts.append("\(L("固定")) \(MetricFormat.display("mem.wired", wired))") }
            if let comp = vals["mem.compressed"] { parts.append("\(L("压缩")) \(MetricFormat.display("mem.compressed", comp))") }
            if let su = vals["swap.used"], let st = vals["swap.total"], st > 0 {
                parts.append("Swap \(MetricFormat.display("swap.used", su)) / \(MetricFormat.display("swap.total", st))")
            }
            return parts.joined(separator: "  ·  ")

        case .systemPower:
            var parts: [String] = []
            if let load = vals["battery.systemLoad"] { parts.append("\(L("整机功耗")) \(String(format: "%.2f W", load))") }
            if let bw = vals["battery.watt"] { parts.append("\(L("电池功率")) \(MetricFormat.display("battery.watt", bw))") }
            if let inp = vals["battery.inputPower"] {
                if let v = vals["battery.inputVoltage"], let a = vals["battery.inputCurrent"] {
                    parts.append(String(format: "%@ %.2f W (%.1fV × %.2fA)", L("输入"), inp, v, a))
                } else {
                    parts.append(String(format: "%@ %.2f W", L("输入"), inp))
                }
            }
            return parts.joined(separator: "  ·  ")

        case .computePower, .cpuPower, .gpuPower, .anePower:
            let cw = (vals["cpu.power"] ?? 0) / 1000
            let gw = (vals["gpu.power"] ?? 0) / 1000
            let aw = (vals["ane.power"] ?? 0) / 1000
            let tot = vals["power.total"] ?? (cw + gw + aw)
            return String(format: "%@ %.2f W   |   CPU %.2f W  ·  GPU %.2f W  ·  ANE %.2f W", L("计算功耗"), tot, cw, gw, aw)

        case .thermal:
            var parts: [String] = []
            if let c = vals["temp.cpu"] { parts.append(String(format: "CPU %.1f°C", c)) }
            if let g = vals["temp.gpu"] { parts.append(String(format: "GPU %.1f°C", g)) }
            if let s = vals["temp.soc"] { parts.append(String(format: "SoC %.1f°C", s)) }
            if let a = vals["temp.ane"] { parts.append(String(format: "ANE %.1f°C", a)) }
            if let b = vals["battery.temp"] { parts.append(String(format: "%@ %.1f°C", L("电池"), b)) }
            if let rpm = vals["fan.rpm"] {
                let target = vals["fan.target"].map { " / \(L("目标")) \(Int($0.rounded()))" } ?? ""
                parts.append("\(L("风扇")) \(Int(rpm.rounded()))\(target) RPM")
            }
            return parts.joined(separator: "  ·  ")

        case .network:
            var parts: [String] = []
            if let d = vals["net.down"] { parts.append("↓ \(MetricFormat.display("net.down", d))") }
            if let u = vals["net.up"] { parts.append("↑ \(MetricFormat.display("net.up", u))") }
            if let sd = vals["net.sessionDown"] { parts.append("\(L("累计下行")) \(MetricFormat.display("net.sessionDown", sd))") }
            if let su = vals["net.sessionUp"] { parts.append("\(L("累计上行")) \(MetricFormat.display("net.sessionUp", su))") }
            return parts.joined(separator: "  ·  ")

        case .disk:
            var parts: [String] = []
            if let r = vals["disk.read"] { parts.append("\(L("读")) \(MetricFormat.display("disk.read", r))") }
            if let w = vals["disk.write"] { parts.append("\(L("写")) \(MetricFormat.display("disk.write", w))") }
            if let io = vals["disk.io"] { parts.append("\(L("总吞吐")) \(MetricFormat.display("disk.io", io))") }
            return parts.joined(separator: "  ·  ")

        case .storage:
            var parts: [String] = []
            if let f = vals["disk.free"] { parts.append("\(L("可用空间")) \(MetricFormat.display("disk.free", f))") }
            if let pf = vals["disk.physicalFree"] { parts.append("\(L("直接剩余")) \(MetricFormat.display("disk.physicalFree", pf))") }
            if let p = vals["disk.purgeable"], p > 1_000_000 { parts.append("\(L("可释放")) \(MetricFormat.display("disk.purgeable", p))") }
            if let t = vals["disk.total"] { parts.append("\(L("总容量")) \(MetricFormat.display("disk.total", t))") }
            return parts.joined(separator: "  ·  ")

        case .battery:
            var parts: [String] = []
            if let w = vals["battery.watt"] { parts.append("\(L("电池功率")) \(MetricFormat.display("battery.watt", w))") }
            if let inp = vals["battery.inputPower"], (vals["battery.state"] ?? 0) > 0 {
                if let v = vals["battery.inputVoltage"], let a = vals["battery.inputCurrent"] {
                    parts.append(String(format: "%@ %.1fW (%.1fV×%.2fA)", L("输入"), inp, v, a))
                } else {
                    parts.append(String(format: "%@ %.1fW", L("输入"), inp))
                }
            }
            if let mins = vals["battery.time"], mins > 0 {
                let prefix = Int(vals["battery.state"] ?? 0) == 1 ? L("预计充满") : L("预计可用")
                parts.append("\(prefix) \(L10n.duration(Int(mins.rounded()) * 60))")
            }
            if let cyc = vals["battery.cycles"] { parts.append("\(L("循环")) \(Int(cyc.rounded())) \(L("次"))") }
            if let bt = vals["battery.temp"] { parts.append(String(format: "%.1f°C", bt)) }
            return parts.joined(separator: "  ·  ")
        }
    }
}

// MARK: - Optional Collapsible Top Processes Strip (Hidden by Default)

struct DashboardOptionalProcessesStrip: View {
    let processes: ProcessesModel
    let onViewAll: () -> Void

    var body: some View {
        let top = processes.items.prefix(3)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("Top 进程"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                Button(action: onViewAll) {
                    HStack(spacing: 2) {
                        Text(L("查看全部"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if top.isEmpty {
                Text(L("正在采集进程数据…"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 12) {
                    ForEach(top) { item in
                        Button(action: onViewAll) {
                            HStack(spacing: 6) {
                                Text(item.name)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 4)
                                Text(String(format: "%.1f%%", item.cpuPercent))
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.primary.opacity(0.88))
                                Text(MetricFormat.display("mem.used", Double(item.memoryBytes)))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }
}
