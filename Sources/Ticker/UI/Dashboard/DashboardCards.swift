import AppKit
import Combine
import QuartzCore
import SwiftUI

struct WindowGlassBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.usesPanelGlass) private var usesGlass

    var body: some View {
        #if compiler(>=6.2) && canImport(SwiftUICore, _version: 7.0)
        if #available(macOS 26, *), usesGlass {
            Color.clear.glassEffect(.regular, in: ConcentricRectangle())
                .overlay {
                    ConcentricRectangle().fill(Color(nsColor: .windowBackgroundColor)
                        .opacity(scheme == .light ? 0.72 : 0.78))
                }
        } else {
            LegacyWindowBackdrop()
        }
        #else
        LegacyWindowBackdrop()
        #endif
    }
}

private struct LegacyWindowBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - Hover Inspector State (Isolated — Never Rebuilds Charts)

enum DashboardHoverTarget: Hashable {
    case superCores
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

    // These rows share the same power breakdown. Moving between them keeps it visible.
    fileprivate var inspectorID: Self {
        switch self {
        case .cpuPower, .gpuPower, .anePower: .computePower
        default: self
        }
    }
}

@MainActor
final class DashboardHoverState: ObservableObject {
    @Published private(set) var target: DashboardHoverTarget?
    private var hovered: DashboardHoverTarget?
    private var isScrolling = false
    private var pending: DispatchWorkItem?

    func reset() {
        hovered = nil
        isScrolling = false
        cancelPending()
        if target != nil { target = nil }
    }

    func setScrolling(_ scrolling: Bool) {
        guard isScrolling != scrolling else { return }
        isScrolling = scrolling
        cancelPending()
        let next = scrolling ? nil : hovered
        if target != next { target = next }
    }

    func set(_ next: DashboardHoverTarget, hovering: Bool) {
        // Exits may arrive after the next row has already received its enter.
        guard hovering ? hovered != next : hovered == next else { return }
        hovered = hovering ? next : nil
        cancelPending()
        guard !isScrolling, target != hovered else { return }
        if target == nil {
            target = hovered
            return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending = nil
            self.target = self.hovered
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (hovering ? 0.2 : 1.3), execute: work)
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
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

    static func superCoral(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.94, green: 0.52, blue: 0.44)
            : Color(red: 0.82, green: 0.34, blue: 0.28)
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

private let bytesPerGiB = 1_073_741_824.0

private func formatGroupedInt(_ value: Double) -> String {
    let n = Int(value.rounded())
    guard n >= 1000 else { return String(n) }
    let remainder = n % 1000
    let separator = remainder < 10 ? ",00" : remainder < 100 ? ",0" : ","
    return String(n / 1000) + separator + String(remainder)
}

private func formatCompactFreq(_ mhz: Double, trimWholeGHz: Bool = false) -> String {
    guard mhz >= 1000 else { return "\(Int(mhz.rounded()))MHz" }
    let ghz = mhz / 1000
    return trimWholeGHz && abs(ghz.rounded() - ghz) < 0.05
        ? String(format: "%.0fGHz", ghz)
        : String(format: "%.1fGHz", ghz)
}

func formatPercent(_ value: Double, decimalBelowTen: Bool = false, zeroAsWhole: Bool = false) -> String {
    if decimalBelowTen && value < 9.95 && (!zeroAsWhole || value > 0.05) {
        return MetricFormat.decimal(value, digits: 1) + "%"
    }
    return "\(Int(value.rounded()))%"
}

private func formatAxisTick(_ value: Double, unit: String) -> String {
    if unit == "MHz" { return formatCompactFreq(value, trimWholeGHz: true) }
    if abs(value) >= 999.5, unit.isEmpty || unit == " W" {
        return MetricFormat.compactWatts(value)
    }
    let num = (value >= 10 || abs(value.rounded() - value) < 0.05)
        ? "\(Int(value.rounded()))"
        : String(format: "%.1f", value)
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
    switch unit.trimmingCharacters(in: .whitespaces) {
    case "%": return formatPercent(value, decimalBelowTen: true)
    case "W": return MetricFormat.compactWatts(value)
    case "MHz", "M": return "\(formatGroupedInt(value)) \(unit)"
    default: return String(format: "%.2f%@", value, unit)
    }
}

// MARK: - Zero-Bitmap GPU Vector Line Chart with 120Hz AppKit Hover Scrub

struct VectorSparkline: NSViewRepresentable {
    let telemetry: DashboardTelemetry
    let key: String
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
    var windowSeconds: Double? = nil

    final class SparkView: NonInteractiveLayerView {
        private typealias HoverLayers = (line: CAShapeLayer, dot: CALayer, pill: CALayer, text: CATextLayer)
        private var hoverLayers: HoverLayers?
        private var hoverIndex: Int?
        private var tracking: NSTrackingArea?
        private var hoverX: CGFloat?
        weak var scrollTracker: ScrollRowHoverTracker?

        private let gridLayer = CAShapeLayer()
        private let fillGradientLayer = CAGradientLayer()
        private let fillMaskLayer = CAShapeLayer()
        private let strokeLayer = CAShapeLayer()
        private let topLabelLayer = CATextLayer()
        private let midLabelLayer = CATextLayer()
        private let bottomLabelLayer = CATextLayer()

        private var lastSize: CGSize = .zero
        private weak var trends: DashboardTelemetry.Trends?
        private var trendKey = ""
        private var subscription: AnyCancellable?
        private var lastPoints: [MetricPoint] = []
        private var topLabelText = ""
        private var midLabelText = ""

        private var lastScale: Double = 1
        private var lastFixedMax: Double?
        private var lastMinCeiling: Double = 1
        private var lastShowMid = false
        private var lastShowBottom = true
        private var lastAxisWidth: CGFloat = 34
        private var lastAxisUnit = ""
        private var lastHoverUnit = ""
        private var lastFilled = true
        private var lastWindowSeconds: Double? = nil
        private var lastColor: NSColor = .systemBlue
        private var currentCeiling: Double = 100
        private var currentPlotW: CGFloat = 0

        private static let axisFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)

        override var isFlipped: Bool { true }

        func setupChartLayers() {
            layerContentsRedrawPolicy = .never
            guard let root = layer else { return }
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2

            gridLayer.fillColor = nil
            gridLayer.lineWidth = 0.5
            gridLayer.actions = disabledLayerActions
            root.addSublayer(gridLayer)

            fillMaskLayer.actions = disabledLayerActions
            fillGradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
            fillGradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
            fillGradientLayer.mask = fillMaskLayer
            fillGradientLayer.actions = disabledLayerActions
            root.addSublayer(fillGradientLayer)

            strokeLayer.fillColor = nil
            strokeLayer.lineWidth = 1.5
            strokeLayer.lineCap = .round
            strokeLayer.lineJoin = .round
            strokeLayer.actions = disabledLayerActions
            root.addSublayer(strokeLayer)

            for label in [topLabelLayer, midLabelLayer, bottomLabelLayer] {
                label.font = Self.axisFont
                label.fontSize = 9.5
                label.alignmentMode = .right
                label.contentsScale = scale
                label.actions = disabledLayerActions
                root.addSublayer(label)
            }
            bottomLabelLayer.string = "0"
            applyChartColors()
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
            hoverLine.zPosition = 8
            hoverLine.actions = disabledLayerActions
            root.addSublayer(hoverLine)

            hoverDot.bounds = CGRect(x: 0, y: 0, width: 6, height: 6)
            hoverDot.cornerRadius = 3
            hoverDot.borderWidth = 1.25
            hoverDot.isHidden = true
            hoverDot.zPosition = 9
            hoverDot.actions = disabledLayerActions
            root.addSublayer(hoverDot)

            hoverPill.cornerRadius = 4
            hoverPill.borderWidth = 0.5
            hoverPill.isHidden = true
            hoverPill.zPosition = 10
            hoverPill.actions = disabledLayerActions

            hoverText.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
            hoverText.fontSize = 9.5
            hoverText.alignmentMode = .center
            hoverText.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            hoverText.actions = disabledLayerActions
            hoverPill.addSublayer(hoverText)
            root.addSublayer(hoverPill)
            let layers = (hoverLine, hoverDot, hoverPill, hoverText)
            hoverLayers = layers
            applyHoverColors()
            return layers
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            // AppKit maintains an inVisibleRect area as the view scrolls or resizes.
            guard tracking == nil else { return }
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
            guard scrollTracker?.isScrolling != true else { return }
            hoverX = convert(event.locationInWindow, from: nil).x
            updateHoverOverlay()
        }

        override func mouseMoved(with event: NSEvent) {
            guard scrollTracker?.isScrolling != true else {
                if hoverX != nil {
                    hoverX = nil
                    hideHoverOverlay()
                }
                return
            }
            hoverX = convert(event.locationInWindow, from: nil).x
            updateHoverOverlay()
        }

        override func mouseExited(with event: NSEvent) {
            hoverX = nil
            hideHoverOverlay()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyChartColors()
            applyHoverColors()
        }

        override func layout() {
            super.layout()
            if let s = window?.backingScaleFactor {
                if topLabelLayer.contentsScale != s {
                    topLabelLayer.contentsScale = s
                    midLabelLayer.contentsScale = s
                    bottomLabelLayer.contentsScale = s
                }
                if let hoverLayers, hoverLayers.text.contentsScale != s {
                    hoverLayers.text.contentsScale = s
                }
            }
            if bounds.size != lastSize {
                rebuildPaths(axisChanged: true)
            }
        }

        func update(_ chart: VectorSparkline) {
            let color = NSColor(chart.stroke)
            let colorChanged = lastColor != color || lastFilled != chart.filled
            let axisChanged = lastShowMid != chart.showMidAxis || lastShowBottom != chart.showBottomAxis
                || lastAxisWidth != chart.axisWidth || lastAxisUnit != chart.axisUnit
            let hoverUnit = chart.hoverUnit.isEmpty ? chart.axisUnit : chart.hoverUnit
            let rebind = trends !== chart.telemetry.trends || trendKey != chart.key
            let curveChanged = axisChanged || lastScale != chart.valueScale || lastFixedMax != chart.fixedMax
                || lastMinCeiling != chart.minCeiling || lastFilled != chart.filled
                || lastHoverUnit != hoverUnit || lastWindowSeconds != chart.windowSeconds || rebind
            if colorChanged {
                lastColor = color
                lastFilled = chart.filled
                applyChartColors()
                applyHoverColors()
            }
            guard curveChanged else { return }

            let modeSwitched = !lastPoints.isEmpty && (
                trendKey != chart.key || lastAxisUnit != chart.axisUnit
                    || lastFixedMax != chart.fixedMax
                    || lastWindowSeconds != chart.windowSeconds
            )
            if modeSwitched, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let root = layer {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = PanelMotion.keyboardDuration
                fade.timingFunction = PanelMotion.caTimingFunction
                root.add(fade, forKey: "chartSwitch")
            }

            lastScale = chart.valueScale
            lastFixedMax = chart.fixedMax
            lastMinCeiling = chart.minCeiling
            lastShowMid = chart.showMidAxis
            lastShowBottom = chart.showBottomAxis
            lastAxisWidth = chart.axisWidth
            lastAxisUnit = chart.axisUnit
            lastHoverUnit = hoverUnit
            lastWindowSeconds = chart.windowSeconds
            if rebind {
                trends = chart.telemetry.trends
                trendKey = chart.key
                subscription = chart.telemetry.trends.dropFirst().sink { [weak self] series in
                    guard let self else { return }
                    let points = series[self.trendKey] ?? []
                    guard self.lastPoints.last != points.last || self.lastPoints != points else { return }
                    self.lastPoints = points
                    self.rebuildPaths(axisChanged: false)
                }
                lastPoints = chart.telemetry.trends.value[trendKey] ?? []
            }
            rebuildPaths(axisChanged: axisChanged)
        }

        func unbind() {
            subscription = nil
            trends = nil
        }

        private func applyChartColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.withoutActions {
                    gridLayer.strokeColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
                    strokeLayer.strokeColor = lastColor.cgColor
                    fillGradientLayer.colors = [
                        lastColor.withAlphaComponent(0.16).cgColor,
                        lastColor.withAlphaComponent(0.01).cgColor
                    ]
                    fillGradientLayer.isHidden = !lastFilled
                    let axisColor = NSColor.secondaryLabelColor.withAlphaComponent(0.75).cgColor
                    topLabelLayer.foregroundColor = axisColor
                    midLabelLayer.foregroundColor = axisColor
                    bottomLabelLayer.foregroundColor = axisColor
                }
            }
        }

        private func applyHoverColors() {
            guard let hoverLayers else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.withoutActions {
                    hoverLayers.line.strokeColor = lastColor.withAlphaComponent(0.45).cgColor
                    hoverLayers.dot.backgroundColor = lastColor.cgColor
                    hoverLayers.dot.borderColor = NSColor.windowBackgroundColor.cgColor
                    hoverLayers.pill.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
                    hoverLayers.pill.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
                    hoverLayers.text.foregroundColor = NSColor.labelColor.cgColor
                }
            }
        }

        private func hideHoverOverlay() {
            guard let hoverLayers, !hoverLayers.line.isHidden else { return }
            hoverIndex = nil
            CATransaction.withoutActions {
                hoverLayers.line.isHidden = true
                hoverLayers.dot.isHidden = true
                hoverLayers.pill.isHidden = true
            }
        }

        private func timeRange() -> (start: Double, end: Double, span: Double)? {
            guard let firstT = lastPoints.first?.timestamp, let lastT = lastPoints.last?.timestamp else { return nil }
            let startT = lastWindowSeconds.map { min(firstT, lastT - $0) } ?? firstT
            return (startT, lastT, max(1, lastT - startT))
        }

        private func updateHoverOverlay() {
            guard let hx = hoverX, currentPlotW > 10, hx >= -2, hx <= currentPlotW + 2,
                  lastPoints.count >= 2,
                  let range = timeRange() else {
                hideHoverOverlay()
                return
            }
            let firstT = range.start
            let lastT = range.end
            let span = range.span
            let clampedX = min(max(hx, 0), currentPlotW)
            let targetT = firstT + Double(clampedX / currentPlotW) * span

            guard let best = lastPoints.nearestIndex(to: targetT), hoverIndex != best, let root = layer else { return }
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

            CATransaction.withoutActions {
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
            }
        }

        private func rebuildPaths(axisChanged: Bool) {
            let w = bounds.width
            let h = bounds.height
            let sizeChanged = bounds.size != lastSize
            lastSize = bounds.size
            guard w > lastAxisWidth + 10, h > 8 else {
                currentPlotW = 0
                CATransaction.withoutActions {
                    gridLayer.path = nil
                    strokeLayer.path = nil
                    fillMaskLayer.path = nil
                    topLabelLayer.isHidden = true
                    midLabelLayer.isHidden = true
                    bottomLabelLayer.isHidden = true
                }
                hideHoverOverlay()
                return
            }

            let plotW = w - lastAxisWidth - 6
            currentPlotW = plotW
            let padTop: CGFloat = 5
            let padBottom: CGFloat = 4
            let plotH = max(4, h - padTop - padBottom)
            let baseline = h - padBottom

            let scale = lastScale
            var maxScaled = 0.0
            if lastFixedMax == nil {
                for p in lastPoints {
                    let v = p.value * scale
                    if v > maxScaled { maxScaled = v }
                }
            }
            let ceiling = lastFixedMax ?? niceChartCeiling(maxScaled, minimum: lastMinCeiling)
            let labelsChanged = axisChanged || sizeChanged || ceiling != currentCeiling || topLabelText.isEmpty
            if labelsChanged {
                topLabelText = formatAxisTick(ceiling, unit: lastAxisUnit)
                midLabelText = lastShowMid ? formatAxisTick(ceiling * 0.5, unit: "") : ""
                currentCeiling = ceiling
            }

            let strokePath: CGPath?
            let areaPath: CGPath?
            if lastPoints.count >= 2, let range = timeRange() {
                let firstT = range.start, span = range.span, divisor = max(0.0001, ceiling)
                let combinedStroke = CGMutablePath()
                let combinedArea = lastFilled ? CGMutablePath() : nil
                var hasAnySegment = false
                ChartCurve.forEachSegment(in: lastPoints) { seg in
                    guard seg.count >= 2 else { return }
                    ChartCurve.append(seg, point: { i in
                        let p = lastPoints[i]
                        let x = CGFloat((p.timestamp - firstT) / span) * plotW
                        let frac = min(max(p.value * scale / divisor, 0), 1)
                        return CGPoint(x: x, y: baseline - CGFloat(frac) * plotH)
                    }, baseline: baseline, stroke: combinedStroke, area: combinedArea)
                    hasAnySegment = true
                }
                strokePath = hasAnySegment ? combinedStroke : nil
                areaPath = hasAnySegment ? combinedArea : nil
            } else {
                strokePath = nil
                areaPath = nil
            }

            CATransaction.withoutActions {
                if sizeChanged || axisChanged {
                    gridLayer.frame = bounds
                    strokeLayer.frame = bounds
                    fillGradientLayer.frame = CGRect(x: 0, y: padTop, width: plotW, height: plotH)
                    fillMaskLayer.frame = CGRect(x: 0, y: -padTop, width: plotW, height: h)

                    let gPath = CGMutablePath()
                    gPath.move(to: CGPoint(x: 0, y: padTop))
                    gPath.addLine(to: CGPoint(x: plotW, y: padTop))
                    if lastShowMid {
                        let midY = padTop + plotH * 0.5
                        gPath.move(to: CGPoint(x: 0, y: midY))
                        gPath.addLine(to: CGPoint(x: plotW, y: midY))
                    }
                    gPath.move(to: CGPoint(x: 0, y: baseline))
                    gPath.addLine(to: CGPoint(x: plotW, y: baseline))
                    gridLayer.path = gPath
                }
                strokeLayer.path = strokePath
                fillGradientLayer.isHidden = !lastFilled || areaPath == nil
                fillMaskLayer.path = areaPath

                if labelsChanged {
                    let axisX = plotW + 4
                    topLabelLayer.frame = CGRect(x: axisX, y: max(0, padTop - 6), width: lastAxisWidth, height: 12)
                    topLabelLayer.string = topLabelText
                    topLabelLayer.isHidden = topLabelText.isEmpty

                    midLabelLayer.frame = CGRect(x: axisX, y: padTop + plotH * 0.5 - 6, width: lastAxisWidth, height: 12)
                    midLabelLayer.string = midLabelText
                    midLabelLayer.isHidden = !lastShowMid || midLabelText.isEmpty

                    bottomLabelLayer.frame = CGRect(x: axisX, y: max(0, baseline - 7), width: lastAxisWidth, height: 12)
                    bottomLabelLayer.isHidden = !lastShowBottom
                }
            }

            hoverIndex = nil
            if hoverX != nil { updateHoverOverlay() }
        }
    }

    static func dismantleNSView(_ view: SparkView, coordinator: ()) {
        view.unbind()
    }

    func makeNSView(context: Context) -> SparkView {
        let v = SparkView(frame: .zero)
        v.scrollTracker = context.environment.scrollRowHoverTracker
        v.setupChartLayers()
        v.update(self)
        return v
    }

    func updateNSView(_ view: SparkView, context: Context) {
        view.scrollTracker = context.environment.scrollRowHoverTracker
        view.update(self)
    }
}

// MARK: - Zero-Redraw CALayer Per-Core Micro Bars

struct MicroCoreBarsView: NSViewRepresentable {
    let keys: [String]
    let values: [String: Double]
    let tint: Color

    final class StripView: NonInteractiveLayerView {
        private var tracks: [CALayer] = []
        private var fills: [CALayer] = []
        private var lastPercents: [Int] = []
        private var lastColor: NSColor = .systemBlue
        private var lastSize: CGSize = .zero

        override var isFlipped: Bool { true }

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

        func update(keys: [String], values: [String: Double], color: NSColor) {
            let countChanged = keys.count != tracks.count
            if countChanged {
                lastPercents.removeAll(keepingCapacity: true)
                for _ in keys { lastPercents.append(-1) }
                rebuildLayers(count: keys.count)
            }
            if countChanged || color != lastColor {
                lastColor = color
                applyColors()
            }
            // Start a transaction only when a rounded percentage actually changes.
            var updating = false
            for i in keys.indices {
                let pct = min(100, max(0, Int((values[keys[i]] ?? 0).rounded())))
                guard lastPercents[i] != pct else { continue }
                if !updating {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    updating = true
                }
                lastPercents[i] = pct
                let scale: CGFloat = pct > 0 ? max(0.08, CGFloat(pct) / 100) : 0
                fills[i].transform = CATransform3DMakeScale(scale, 1, 1)
            }
            if updating { CATransaction.commit() }
        }

        private func rebuildLayers(count: Int) {
            for t in tracks { t.removeFromSuperlayer() }
            tracks.removeAll(keepingCapacity: true)
            fills.removeAll(keepingCapacity: true)
            guard let root = layer else { return }
            for _ in 0..<count {
                let track = CALayer()
                track.cornerRadius = 1.5
                track.masksToBounds = true
                track.actions = disabledLayerActions
                let fill = CALayer()
                fill.anchorPoint = CGPoint(x: 0, y: 0.5)
                fill.cornerRadius = 1.5
                fill.actions = disabledLayerActions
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
            let gap = min(n > 8 ? 2 : 3, bounds.width / (3 * CGFloat(n)))
            let barW = (bounds.width - gap * CGFloat(n - 1)) / CGFloat(n)
            let h = bounds.height

            CATransaction.withoutActions {
                for i in 0..<n {
                    let x = CGFloat(i) * (barW + gap)
                    tracks[i].frame = CGRect(x: x, y: 0, width: barW, height: h)
                    fills[i].bounds = CGRect(x: 0, y: 0, width: barW, height: h)
                    fills[i].position = CGPoint(x: 0, y: h * 0.5)
                }
            }
        }

        private func applyColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.withoutActions {
                    let trackCG = NSColor.labelColor.withAlphaComponent(0.10).cgColor
                    let fillCG = lastColor.cgColor
                    for i in 0..<tracks.count {
                        tracks[i].backgroundColor = trackCG
                        fills[i].backgroundColor = fillCG
                    }
                }
            }
        }
    }

    func makeNSView(context: Context) -> StripView {
        let v = StripView(frame: .zero)
        v.update(keys: keys, values: values, color: NSColor(tint))
        return v
    }

    func updateNSView(_ view: StripView, context: Context) {
        view.update(keys: keys, values: values, color: NSColor(tint))
    }
}

// MARK: - Left Column Rows (Borderless Flat Style)

// Observe each live label/plot inside its button. The enclosing columns, glass
// and hover handlers only depend on the layout and user selections.
struct DashboardReadout: View {
    let telemetry: DashboardTelemetry
    let content: (PanelSnapshot?) -> AnyView

    var body: AnyView { content(telemetry.snapshot) }
}

private struct DashboardHoverButton: View {
    let vPad: CGFloat
    let hPad: CGFloat
    let radius: CGFloat
    let hoverAlpha: Double
    let pressScale: CGFloat?
    let onTap: () -> Void
    let onHover: (Bool) -> Void
    let content: AnyView

    @ViewState private var hovered = false
    @ViewState private var hoverID = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    fileprivate init(
        erasedVPad vPad: CGFloat,
        hPad: CGFloat,
        radius: CGFloat,
        hoverAlpha: Double,
        pressScale: CGFloat?,
        onTap: @escaping () -> Void,
        onHover: @escaping (Bool) -> Void,
        content: AnyView
    ) {
        self.vPad = vPad
        self.hPad = hPad
        self.radius = radius
        self.hoverAlpha = hoverAlpha
        self.pressScale = pressScale
        self.onTap = onTap
        self.onHover = onHover
        self.content = content
    }

    init(
        vPad: CGFloat,
        hPad: CGFloat = 4,
        radius: CGFloat = 6,
        hoverAlpha: Double = 0.036,
        pressScale: CGFloat? = nil,
        onTap: @escaping () -> Void,
        onHover: @escaping (Bool) -> Void,
        @ErasedViewBuilder content: () -> AnyView
    ) {
        self.init(
            erasedVPad: vPad, hPad: hPad, radius: radius, hoverAlpha: hoverAlpha,
            pressScale: pressScale, onTap: onTap, onHover: onHover, content: content()
        )
    }

    @inline(never)
    var body: AnyView {
        let label = content
            .padding(horizontal: hPad, vertical: vPad)
            .erasedRoundedFill(hovered ? primaryInk(hoverAlpha) : Color.clear, radius: radius)
            .erasedMotion(.micro, reduced: reduced, value: hovered)
            .erasedContentRect()
        let button = pressScale.map { _erasedTactileButton(scale: $0, label: label, action: onTap) }
            ?? _erasedPlainButton(label: label, action: onTap)
        return AnyView(button
            .onEnvironmentScrollHover(id: hoverID, isHovered: $hovered)
            .onChange(of: hovered) { _, over in onHover(over) })
    }
}

@inline(never)
func processorClusterRow(
    title: String,
    telemetry: DashboardTelemetry,
    usageKey: String,
    freqKey: String,
    peakKey: String?,
    mode: ProcessorDisplayMode,
    metricKey: String,
    freqMinCeiling: Double,
    coreKeys: [String],
    accent: Color,
    windowSeconds: Double = 60,
    reduced: Bool,
    onHoverChange: @escaping (Bool) -> Void,
    onTap: @escaping () -> Void
) -> AnyView {
    let showPercent = mode.isPercent
    return AnyView(DashboardHoverButton(vPad: 7, onTap: onTap, onHover: onHoverChange) {
        erasedHStack(alignment: .center, spacing: 14) {
            DashboardReadout(telemetry: telemetry) { snapshot in
                let values = snapshot?.values ?? [:]
                let pctStr = values[mode == .mPercent ? metricKey : usageKey].map { formatPercent($0, decimalBelowTen: true, zeroAsWhole: true) } ?? "—"
                let reading = values[metricKey]
                let subtitle: String
                switch mode {
                case .usage:
                    subtitle = values[freqKey].map { "\(formatGroupedInt($0)) MHz" } ?? "—"
                case .frequency:
                    subtitle = pctStr
                case .mPercent:
                    subtitle = peakKey.flatMap { values[$0] }.map { "\(L("最高")) \(formatGroupedInt($0)) MHz" } ?? "—"
                case .loadM:
                    if reading != nil, let frequency = values[freqKey] {
                        subtitle = "\(Int(frequency.rounded())) MHz × \(pctStr)"
                    } else {
                        subtitle = pctStr
                    }
                }
                return erasedVStack(alignment: .leading, spacing: 2.5) {
                    uiText(title, size: 11.5, weight: .medium, style: .secondary, lineLimit: 1, minScale: 0.82)

                    erasedGroup {
                        if !showPercent {
                            erasedHStack(alignment: .lastTextBaseline, spacing: 2.5) {
                                uiText(reading.map(formatGroupedInt) ?? "—", size: 19.5, weight: .semibold, style: .primary, monospacedDigit: true, lineLimit: 1, minScale: 0.85)
                                if reading != nil {
                                    uiText(mode.unit, size: 10.5, weight: .medium, style: .secondary, lineLimit: 1)
                                }
                            }
                            .erasedFrame(height: 26, alignment: .leading)
                            .erasedTransition()
                        } else {
                            uiText(pctStr, size: 22, weight: .semibold, style: .primary, monospacedDigit: true, lineLimit: 1)
                                .erasedFrame(height: 26, alignment: .leading)
                                .erasedTransition()
                        }
                    }

                    uiText(subtitle, size: mode == .loadM || mode == .mPercent ? 10.5 : 11.5, style: .secondary, monospacedDigit: true, lineLimit: 1, minScale: 0.85)
                        .contentTransition(reduced ? .identity : .numericText())

                    if !coreKeys.isEmpty {
                        MicroCoreBarsView(keys: coreKeys, values: values, tint: accent)
                            .erasedFrame(height: 3.5)
                            .erasedPadding(.top, 3)
                    }
                }
                .erasedMotion(.tactile, reduced: reduced, value: mode)
                .erasedFrame(width: 108, alignment: .leading)
            }
            VectorSparkline(
                telemetry: telemetry, key: metricKey,
                stroke: accent,
                fixedMax: showPercent ? 100 : nil,
                minCeiling: mode == .frequency ? freqMinCeiling : 100,
                showMidAxis: false,
                showBottomAxis: true,
                axisWidth: showPercent ? 32 : 42,
                axisUnit: mode.unit,
                windowSeconds: windowSeconds
            )
            .erasedFrame(height: 54)
        }
    })
}

// A change in the underlying byte count need not invalidate this entire card.
// Compare the rendered labels and the same fractions the progress bar draws.
private struct DashboardMemoryReadings: View, Equatable {
    let scheme: ColorScheme
    let usedText, percentText, appText, wiredText, compressedText, swapText: String
    let totalGB: Int
    let pressure: Double?
    let pressurePct: Int?
    let swapHigh: Bool
    let appFraction, wiredFraction, compressedFraction: Double

    init(_ values: [String: Double], scheme: ColorScheme) {
        self.scheme = scheme
        let used = values["mem.used"] ?? 0
        let total = max(1, values["mem.total"] ?? 1)
        let app = values["mem.app"] ?? 0
        let wired = values["mem.wired"] ?? 0
        let compressed = values["mem.compressed"] ?? 0
        let swap = values["swap.used"] ?? 0
        usedText = MetricFormat.decimal(used / bytesPerGiB, digits: 1)
        totalGB = Int((total / bytesPerGiB).rounded())
        percentText = formatPercent(values["mem.pct"] ?? (used / total * 100))
        appText = MetricFormat.display("mem.app", app)
        wiredText = MetricFormat.display("mem.wired", wired)
        compressedText = MetricFormat.display("mem.compressed", compressed)
        swapText = MetricFormat.display("swap.used", swap)
        pressure = values["mem.pressure"]
        pressurePct = values["mem.pressurePct"].map { Int($0.rounded()) }
        swapHigh = swap >= 1_000_000_000
        appFraction = SegmentedProgressBar.displayFraction(app / total)
        wiredFraction = SegmentedProgressBar.displayFraction(wired / total)
        compressedFraction = SegmentedProgressBar.displayFraction(compressed / total)
    }

    var body: AnyView {
        let pressureDisplay: (text: String, color: Color) = {
            guard let pressure else { return (L("压力：%@", L("未知")), .secondary) }
            let info = TickerMeta.pressureInfo(pressure)
            return (L("压力：%@", info.label), info.color)
        }()
        return erasedVStack(alignment: .leading, spacing: 8) {
            erasedHStack(alignment: .center, spacing: 6) {
                uiText(L("统一内存"), size: 13, weight: .semibold, style: .primary)
                Spacer(minLength: 6)
                erasedHStack(spacing: 4) {
                    StatusPill(text: pressureDisplay.text, color: pressureDisplay.color)
                    if let pressurePct {
                        StatusPill(text: "\(pressurePct)%", color: pressureDisplay.color)
                    }
                }
            }
            erasedHStack(alignment: .lastTextBaseline, spacing: 5) {
                uiText(usedText, size: 24, weight: .semibold, style: .primary, monospacedDigit: true)
                uiText("/ \(totalGB) GB", size: 13, style: .secondary, monospacedDigit: true)
                Spacer(minLength: 6)
                uiText(percentText, size: 14, weight: .medium, style: .secondary, monospacedDigit: true)
            }
            SegmentedProgressBar(
                segments: [
                    ProgressBarSegment(fraction: appFraction, color: DashboardPalette.perfBlue(scheme)),
                    ProgressBarSegment(fraction: wiredFraction, color: DashboardPalette.gpuLavender(scheme)),
                    ProgressBarSegment(fraction: compressedFraction, color: DashboardPalette.warmAmber(scheme))
                ],
                height: 8.5
            )
            uiText(
                "\(L("应用")) \(appText)   \(L("固定")) \(wiredText)   \(L("压缩")) \(compressedText)",
                size: 11,
                style: .secondary,
                monospacedDigit: true,
                lineLimit: 1,
                truncation: .tail
            )
            erasedHStack(alignment: .firstTextBaseline) {
                uiText(L("交换空间"), size: 12, weight: .medium, style: .secondary)
                Spacer(minLength: 6)
                uiText(swapText, size: 14.5, weight: .semibold, color: swapHigh ? DashboardPalette.warmAmber(scheme) : .primary, monospacedDigit: true)
            }
            .erasedPadding(.top, 2)
        }
    }
}

@inline(never)
func dashboardMemorySection(
    telemetry: DashboardTelemetry,
    scheme: ColorScheme,
    onHoverChange: @escaping (Bool) -> Void,
    onInspect: @escaping (String) -> Void
) -> AnyView {
    AnyView(DashboardHoverButton(vPad: 4, hoverAlpha: 0.03, onTap: { onInspect("mem.used") }, onHover: onHoverChange) {
        DashboardReadout(telemetry: telemetry) { snapshot in
            AnyView(DashboardMemoryReadings(snapshot?.values ?? [:], scheme: scheme).equatable())
        }
    })
}

// MARK: - Right Column Rows (Borderless Flat Power Curves + Inline Lines)

@inline(never)
func powerChartRow(
    title: String,
    telemetry: DashboardTelemetry,
    key: String,
    valueColor: Color,
    stroke: Color,
    minCeiling: Double,
    windowSeconds: Double = 60,
    onHoverChange: @escaping (Bool) -> Void,
    onTap: @escaping () -> Void
) -> AnyView {
    AnyView(DashboardHoverButton(vPad: 7, onTap: onTap, onHover: onHoverChange) {
        erasedVStack(alignment: .leading, spacing: 6) {
            erasedHStack(alignment: .firstTextBaseline, spacing: 8) {
                uiText(title, size: 12, weight: .medium, style: .secondary)
                Spacer(minLength: 8)
                DashboardReadout(telemetry: telemetry) { snapshot in
                    let points = snapshot?.recent[key] ?? []
                    guard !points.isEmpty else { return AnyView(EmptyView()) }
                    var sum = 0.0, peak = -Double.infinity
                    for point in points {
                        sum += point.value
                        peak = max(peak, point.value)
                    }
                    let avg = MetricFormat.compactWatts(sum / Double(points.count))
                    return uiText(L("平均 %@   峰值 %@", avg, MetricFormat.compactWatts(peak)), size: 11, style: .secondary, monospacedDigit: true, lineLimit: 1)
                }
            }
            erasedHStack(alignment: .bottom, spacing: 14) {
                DashboardReadout(telemetry: telemetry) { snapshot in
                    let (number, unit) = MetricFormat.wattParts(snapshot?.values[key] ?? .nan)
                    return erasedHStack(alignment: .lastTextBaseline, spacing: 5) {
                        uiText(number, size: 32, weight: .bold, color: valueColor, monospacedDigit: true, lineLimit: 1, minScale: 0.8)
                        uiText(unit, size: 14, style: .secondary)
                    }
                    .erasedFrame(width: 118, alignment: .leading)
                    .erasedPadding(.bottom, 6)
                }
                VectorSparkline(
                    telemetry: telemetry, key: key,
                    stroke: stroke,
                    minCeiling: minCeiling,
                    showMidAxis: true,
                    showBottomAxis: true,
                    axisWidth: 30,
                    axisUnit: "",
                    hoverUnit: "W",
                    filled: true,
                    windowSeconds: windowSeconds
                )
                .erasedFrame(height: 70)
            }
        }
    })
}

@inline(never)
func inlinePowerRow(
    label: String,
    telemetry: DashboardTelemetry,
    key: String,
    tint: Color,
    minCeiling: Double,
    windowSeconds: Double = 60,
    onHoverChange: @escaping (Bool) -> Void,
    onTap: @escaping () -> Void
) -> AnyView {
    AnyView(DashboardHoverButton(vPad: 3, radius: 5, onTap: onTap, onHover: onHoverChange) {
        VectorSparkline(
            telemetry: telemetry, key: key,
            stroke: tint,
            valueScale: 0.001,
            minCeiling: minCeiling,
            showMidAxis: false,
            showBottomAxis: false,
            axisWidth: 30,
            axisUnit: " W",
            hoverUnit: "W",
            filled: false,
            windowSeconds: windowSeconds
        )
        .erasedFrame(height: 25)
        .erasedPadding(.leading, 128)
        .overlay(alignment: .leading) {
            erasedHStack(alignment: .center, spacing: 10) {
                uiText(label, size: 12, weight: .medium, style: .secondary)
                    .erasedFrame(width: 36, alignment: .leading)
                DashboardReadout(telemetry: telemetry) { snapshot in
                    let watts = (snapshot?.values[key] ?? 0) / 1000
                    return uiText(MetricFormat.compactWatts(watts), size: 14.5, weight: .semibold, color: tint, monospacedDigit: true)
                        .erasedFrame(width: 72, alignment: .trailing)
                }
            }
        }
    })
}

// MARK: - Bottom 5-Column Horizontal Telemetry Strip

struct DashboardBottomModules: View {
    let telemetry: DashboardTelemetry
    let hoverState: DashboardHoverState
    let onInspect: (String) -> Void

    @ViewState private var thermalHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    private func thermalModule(_ summary: DashboardTelemetry.Summary) -> AnyView {
        return AnyView(erasedVStack(alignment: .leading, spacing: 7) {
            erasedHStack(spacing: 6) {
                uiText(L("温度"), size: 12, weight: .semibold, style: .primary)
                if let fanText = summary.fanText {
                    uiText("\(L("风扇")) \(fanText)", size: 10.5, style: .secondary, monospacedDigit: true)
                    if summary.fanManual {
                        StatusPill(text: L("手动"), color: .orange)
                    }
                }
            }
            erasedHStack(spacing: 14) {
                DashboardThermalCell(label: "CPU", value: summary.cpu) { onInspect("temp.cpu") }
                DashboardThermalCell(label: "GPU", value: summary.gpu) { onInspect("temp.gpu") }
                DashboardThermalCell(label: "SoC", value: summary.soc) { onInspect("temp.soc") }
                DashboardThermalCell(label: "ANE", value: summary.ane) { onInspect("temp.ane") }
            }
        }
        .padding(horizontal: 6, vertical: 5)
        .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
        .erasedRoundedFill(thermalHovered ? primaryInk(0.036) : Color.clear, radius: 6)
        .erasedMotion(.micro, reduced: reduced, value: thermalHovered)
        .erasedContentRect()
        .onEnvironmentScrollHover(id: "dash:thermal", isHovered: $thermalHovered)
        .onChange(of: thermalHovered) { _, over in
            hoverState.set(.thermal, hovering: over)
        })
    }

    @inline(never)
    private func module(
        _ title: String, width: CGFloat, target: DashboardHoverTarget, metric: String,
        readings: () -> AnyView
    ) -> AnyView {
        return AnyView(DashboardHoverButton(vPad: 5, hPad: 6, pressScale: 0.985,
            onTap: { onInspect(metric) },
            onHover: { hoverState.set(target, hovering: $0) }
        ) {
            erasedVStack(alignment: .leading, spacing: 5) {
                uiText(title, size: 12, weight: .semibold, style: .primary)
                readings()
            }
            .erasedFlexFrame(maxWidth: .infinity, alignment: .leading)
        })
        .erasedFrame(width: width, alignment: .leading)
    }

    @inline(never)
    private func readings(_ value: String, _ detail: String, size: CGFloat = 15,
                          rate: Bool = false, monospaced: Bool = true) -> AnyView {
        erasedVStack(alignment: .leading, spacing: 3) {
            uiText(value, size: rate ? 12.5 : size, weight: rate ? .medium : .semibold,
                   style: .primary, monospacedDigit: true, lineLimit: 1)
            uiText(detail, size: rate ? 12 : 11, style: .secondary, monospacedDigit: monospaced, lineLimit: 1)
        }
    }

    private var divider: AnyView { uiDivider(0.38).erasedPadding(.vertical, 4) }

    @inline(never)
    var body: AnyView {
        let summary = telemetry.summary
        return erasedHStack(alignment: .top, spacing: 10) {
            thermalModule(summary)
            divider
            module(L("网络"), width: 122, target: .network, metric: "net.down") {
                AnyView(DashboardReadout(telemetry: telemetry) { snapshot in
                    let values = snapshot?.values ?? [:]
                    return readings("↓ \(MetricFormat.display("net.down", values["net.down"] ?? 0))",
                                    "↑ \(MetricFormat.display("net.up", values["net.up"] ?? 0))", rate: true)
                })
            }
            divider
            module(L("磁盘读写"), width: 126, target: .disk, metric: "disk.read") {
                AnyView(DashboardReadout(telemetry: telemetry) { snapshot in
                    let values = snapshot?.values ?? [:]
                    return readings("\(L("读")) \(MetricFormat.display("disk.read", values["disk.read"] ?? 0))",
                                    "\(L("写")) \(MetricFormat.display("disk.write", values["disk.write"] ?? 0))", rate: true)
                })
            }
            divider
            module(L("存储空间"), width: 104, target: .storage, metric: "disk.free") {
                readings(summary.free.map { MetricFormat.display("disk.free", $0) } ?? "—", L("可用"), monospaced: false)
            }
            divider
            if let battery = summary.battery {
                module(L("电池"), width: 90, target: .battery, metric: "battery.pct") {
                    readings("\(battery)%", summary.health.map { "\(L("健康度")) \($0)%" } ?? "—")
                }
            } else {
                module(L("运行时间"), width: 90, target: .cpu, metric: "cpu.usage") {
                    AnyView(DashboardReadout(telemetry: telemetry) { _ in
                        readings(L10n.duration(OverviewExtras.systemUptimeSeconds()), L("自开机"), size: 14, monospaced: false)
                    })
                }
            }
        }
        .erasedPadding(.horizontal, -6)
        .erasedFixedSize(horizontal: false, vertical: true)
    }
}

private struct DashboardThermalCell: View {
    let label: String
    let value: Int?
    let onTap: () -> Void

    @ViewState private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        erasedTactileButton(scale: 0.96, action: onTap) {
            erasedVStack(alignment: .leading, spacing: 2) {
                uiText(label, size: 10.5, weight: .medium, color: hovered ? .accentColor : .secondary)
                uiText(value.map { "\($0)°" } ?? "—", size: 19, weight: .semibold, style: .primary, monospacedDigit: true)
            }
            .padding(horizontal: 4, vertical: 2)
            .erasedRoundedFill(hovered ? primaryInk(0.055) : Color.clear, radius: 5)
            .erasedMotion(.micro, reduced: reduced, value: hovered)
            .erasedContentRect()
        }
        .onEnvironmentScrollHover(id: "dash:thermal:\(label)", isHovered: $hovered)
    }
}

// MARK: - Floating Hover Detail Inspector Pill (Zero Layout Shift, Zero Idle Telemetry Subscription)

struct DashboardFloatingInspectorPill: View {
    @ObservedObject var hover: DashboardHoverState
    let telemetry: DashboardTelemetry
    let scheme: ColorScheme

    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: some View {
        let target = hover.target
        ZStack(alignment: .bottom) {
            Color.clear
            if let target {
                GeometryReader { proxy in
                    inspector(target, availableWidth: max(1, proxy.size.width - 68))
                        .padding(.horizontal, 22)
                        .padding(.bottom, 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
                .id(reduced ? target.inspectorID : nil)
                .transition(reduced ? .opacity : .opacity.combined(with: .offset(y: 10)))
            }
        }
        .animation(PanelMotion.standard(reduced: reduced), value: target != nil)
        .animation(PanelMotion.micro(reduced: reduced), value: reduced ? target?.inspectorID : nil)
        .allowsHitTesting(false)
    }

    private func inspector(_ target: DashboardHoverTarget, availableWidth: CGFloat) -> some View {
        let fade = PanelMotion.micro(reduced: reduced)
        // Only the content changes identity. Keep one bottom-anchored surface across sizes.
        return ZStack(alignment: .bottom) {
            ActiveInspectorPillBody(target: target, telemetry: telemetry, scheme: scheme, availableWidth: availableWidth)
                .id(target.inspectorID)
                // Stagger the fades so the two sets of digits don't compete.
                .transition(.asymmetric(
                    insertion: .opacity.animation(fade.delay(PanelMotion.microDuration / 2)),
                    removal: .opacity.animation(fade)
                ))
        }
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .background {
            AnyView(Color.clear)
                .controlSurface(radius: 13, fill: Color(nsColor: .windowBackgroundColor),
                                stroke: primaryInk(0.12), lineWidth: 0.6,
                                tint: Color(nsColor: .windowBackgroundColor).opacity(0.65), interactive: false)
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.34 : 0.12), radius: 10, y: 3)
        }
        .animation(PanelMotion.tactile(reduced: reduced), value: target)
    }
}

private struct ActiveInspectorPillBody: View {
    let target: DashboardHoverTarget
    let telemetry: DashboardTelemetry
    let scheme: ColorScheme
    let availableWidth: CGFloat

    @inline(never)
    var body: AnyView {
        switch target {
        case .superCores:
            return coreCard(L("超级核"), "S", telemetry.superCoreKeys, DashboardPalette.superCoral(scheme))
        case .perfCores:
            return coreCard(L("性能核"), "P", telemetry.perfCoreKeys, DashboardPalette.perfBlue(scheme))
        case .effCores:
            return coreCard(L("能效核"), "E", telemetry.effCoreKeys, DashboardPalette.effMint(scheme))
        case .cpu:
            return coreCard("CPU", "C", telemetry.coreKeys, DashboardPalette.perfBlue(scheme))
        case .computePower, .cpuPower, .gpuPower, .anePower:
            guard let values = telemetry.snapshot?.values else { return AnyView(EmptyView()) }
            return powerBreakdown(values)
        default: break
        }
        guard let line = Self.detailText(for: target, telemetry: telemetry), !line.isEmpty else {
            return AnyView(EmptyView())
        }
        return uiText(line, size: 11, weight: .medium, color: primaryInk(0.92), monospacedDigit: true, lineLimit: 1, truncation: .tail)
            .padding(horizontal: 12, vertical: 5)
    }

    private func powerBreakdown(_ values: [String: Double]) -> AnyView {
        let cpu = (values["cpu.power"] ?? 0) / 1000
        let gpu = (values["gpu.power"] ?? 0) / 1000
        let ane = (values["ane.power"] ?? 0) / 1000
        let total = values["power.total"] ?? (cpu + gpu + ane)
        func reading(_ label: String, _ watts: Double, _ row: DashboardHoverTarget, _ tint: Color) -> AnyView {
            uiText(label + " " + MetricFormat.compactWatts(watts), size: 11, weight: .medium,
                   color: target == row ? tint : primaryInk(0.92), monospacedDigit: true, lineLimit: 1)
        }
        return erasedHStack(spacing: 8) {
            reading(L("计算功耗"), total, .computePower, DashboardPalette.perfBlue(scheme))
            uiDivider(0.5).erasedFrame(width: 1, height: 11)
            reading("CPU", cpu, .cpuPower, DashboardPalette.perfBlue(scheme))
            reading("GPU", gpu, .gpuPower, DashboardPalette.gpuLavender(scheme))
            reading("ANE", ane, .anePower, DashboardPalette.effMint(scheme))
        }
        .padding(horizontal: 12, vertical: 5)
    }

    @inline(never)
    private static func fmtFixed(_ v: Double, decimals: Int) -> String {
        let factor = decimals == 1 ? 10.0 : 100.0
        let scaled = Int((abs(v) * factor).rounded())
        let sign = v < 0 && scaled != 0 ? "−" : ""
        let whole = scaled / Int(factor)
        let frac = scaled % Int(factor)
        return decimals == 1
            ? "\(sign)\(whole).\(frac)"
            : "\(sign)\(whole).\(frac < 10 ? "0" : "")\(frac)"
    }

    @inline(never)
    private func coreCard(_ title: String, _ prefix: String, _ keys: [String], _ tint: Color) -> AnyView {
        guard !keys.isEmpty, let values = telemetry.snapshot?.values else { return AnyView(EmptyView()) }
        var summary = ""
        if let user = values["cpu.user"], let system = values["cpu.system"] {
            summary = "CPU  \(L("用户")) \(formatPercent(user)) · \(L("系统")) \(formatPercent(system))"
        }
        if target == .superCores || (target == .perfCores && telemetry.superCoreKeys.isEmpty) || target == .cpu,
           let one = values["cpu.load1"], let five = values["cpu.load5"], let fifteen = values["cpu.load15"] {
            summary += "    \(L("平均负载")) \(Self.fmtFixed(one, decimals: 2)) / \(Self.fmtFixed(five, decimals: 2)) / \(Self.fmtFixed(fifteen, decimals: 2))"
        }
        let header = erasedHStack(spacing: 7) {
            uiText(title, size: 11.5, weight: .semibold, color: tint)
            uiText(L("%d 个核心", keys.count), size: 10.5, style: .secondary)
            Spacer(minLength: 6)
            uiText(summary, size: 10.5, style: .secondary, monospacedDigit: true, lineLimit: 1, minScale: 0.8)
        }
        // Balance rows instead of leaving only a few cores on the final line.
        let capacity = max(1, Int(availableWidth / 86))
        let rows = (keys.count + capacity - 1) / capacity
        let columns = (keys.count + rows - 1) / rows
        let width = min(availableWidth, max(440, CGFloat(columns) * 80))
        return erasedVStack(spacing: 7) {
            header
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 6) {
                ForEach(keys.indices, id: \.self) { i in
                    coreReading(prefix + String(i), usage: values[keys[i]], tint: tint)
                }
            }
        }
        .erasedFrame(width: width)
        .padding(horizontal: 12, vertical: 9)
    }

    private func coreReading(_ label: String, usage: Double?, tint: Color) -> AnyView {
        erasedVStack(spacing: 3) {
            erasedHStack(spacing: 2) {
                uiText(label, size: 10.5, weight: .medium, style: .secondary, monospacedDigit: true)
                Spacer(minLength: 0)
                uiText(usage.map { formatPercent($0) } ?? "—", size: 11, weight: .semibold, style: .primary, monospacedDigit: true)
            }
            MiniProgressBar(fraction: (usage ?? 0) / 100, tint: tint, height: 3)
        }
    }

    @inline(never)
    private static func appendMetrics(_ parts: inout [String], _ vals: [String: Double], _ items: [(String, String)]) {
        for (title, key) in items {
            if let v = vals[key] {
                parts.append(title + " " + MetricFormat.display(key, v))
            }
        }
    }

    @inline(never)
    private static func appendTemps(_ parts: inout [String], _ vals: [String: Double], _ items: [(String, String)]) {
        for (title, key) in items {
            if let v = vals[key] {
                let text = fmtFixed(v, decimals: 1) + "°C"
                parts.append(title.isEmpty ? text : title + " " + text)
            }
        }
    }

    @inline(never)
    private static func formatInputPower(_ vals: [String: Double], compact: Bool) -> String? {
        guard let inp = vals["battery.inputPower"] else { return nil }
        let base = L("输入") + " " + MetricFormat.compactWatts(inp)
        if let v = vals["battery.inputVoltage"], let a = vals["battery.inputCurrent"] {
            return "\(base) (\(fmtFixed(v, decimals: 1))V\(compact ? "×" : " × ")\(fmtFixed(a, decimals: 2))A)"
        }
        return base
    }

    @inline(never)
    private static func detailText(for target: DashboardHoverTarget, telemetry: DashboardTelemetry) -> String? {
        guard let vals = telemetry.snapshot?.values else { return nil }
        var parts: [String] = []
        switch target {
        case .superCores, .perfCores, .effCores, .cpu, .computePower, .cpuPower, .gpuPower, .anePower:
            return nil

        case .gpu:
            if let u = vals["gpu.usage"] { parts.append("GPU \(fmtFixed(u, decimals: 1))%") }
            if let rnd = vals["gpu.renderer"] { parts.append("\(L("渲染")) \(Int(rnd.rounded()))%") }
            if let til = vals["gpu.tiler"] { parts.append("\(L("分块")) \(Int(til.rounded()))%") }
            if let inUse = vals["gpu.mem.inUse"] {
                var vram = "VRAM " + MetricFormat.display("gpu.mem.inUse", inUse)
                if let alloc = vals["gpu.mem.alloc"], alloc > 0 {
                    vram += " / " + MetricFormat.display("gpu.mem.alloc", alloc)
                }
                parts.append(vram)
            }
            if let f = vals["gpu.freq"] { parts.append(MetricFormat.display("gpu.freq", f)) }
            if let w = vals["gpu.power"] { parts.append(MetricFormat.compactWatts(w / 1000)) }
            appendTemps(&parts, vals, [("", "temp.gpu")])

        case .memory:
            if let phys = vals["mem.physicalUsed"] { parts.append(L("物理已用") + " " + MetricFormat.display("mem.used", phys)) }
            appendMetrics(&parts, vals, [(L("应用"), "mem.app"), (L("固定"), "mem.wired"), (L("压缩"), "mem.compressed")])
            if let su = vals["swap.used"], let st = vals["swap.total"], st > 0 {
                parts.append("Swap \(MetricFormat.display("swap.used", su)) / \(MetricFormat.display("swap.total", st))")
            }

        case .systemPower:
            if let load = vals["battery.systemLoad"] { parts.append(L("整机功耗") + " " + MetricFormat.compactWatts(load)) }
            appendMetrics(&parts, vals, [(L("电池功率"), "battery.watt")])
            if let input = formatInputPower(vals, compact: false) { parts.append(input) }

        case .thermal:
            appendTemps(&parts, vals, [("CPU", "temp.cpu"), ("GPU", "temp.gpu"), ("SoC", "temp.soc"), ("ANE", "temp.ane"), (L("电池"), "battery.temp")])
            let fanCount = Int((vals["fan.count"] ?? 1).rounded())
            if fanCount > 1 {
                for idx in 0..<min(fanCount, FanMetricKeys.maxFans) {
                    let keys = FanMetricKeys.slots[idx]
                    if let rpm = vals[keys.rpm] {
                        let targetStr = vals[keys.target].map { " / \(L("目标")) \(Int($0.rounded()))" } ?? ""
                        let manualStr = (vals[keys.manual] ?? 0) > 0.5 ? " [\(L("手动"))]" : ""
                        parts.append("\(L("风扇 %d", idx + 1)) \(Int(rpm.rounded()))\(targetStr) RPM\(manualStr)")
                    }
                }
            } else if let rpm = vals["fan.rpm"] {
                let targetStr = vals["fan.target"].map { " / \(L("目标")) \(Int($0.rounded()))" } ?? ""
                let manualStr = (vals["fan.manual"] ?? 0) > 0.5 ? " [\(L("手动"))]" : ""
                parts.append("\(L("风扇")) \(Int(rpm.rounded()))\(targetStr) RPM\(manualStr)")
            }

        case .network:
            appendMetrics(&parts, vals, [("↓", "net.down"), ("↑", "net.up"), (L("本次下载"), "net.sessionDown"), (L("本次上传"), "net.sessionUp")])
            if let rate = vals["wifi.rate"], let rssi = vals["wifi.rssi"] {
                parts.append("Wi-Fi \(Int(rate.rounded())) Mbps · \(Int(rssi.rounded())) dBm")
            }

        case .disk:
            appendMetrics(&parts, vals, [(L("读"), "disk.read"), (L("写"), "disk.write"), (L("合计"), "disk.io")])

        case .storage:
            appendMetrics(&parts, vals, [(L("可用空间"), "disk.free"), (L("直接剩余"), "disk.physicalFree")])
            if let p = vals["disk.purgeable"], p > 1_000_000 { parts.append(L("可释放") + " " + MetricFormat.display("disk.purgeable", p)) }
            appendMetrics(&parts, vals, [(L("总容量"), "disk.total")])
            if vals["disk.smart.warning"] == 1 { parts.append(L("SSD 存在 SMART 警告")) }
            if let h = vals["disk.smart.health"], let tbw = vals["disk.smart.tbw"] {
                parts.append(L("SSD 健康 %d%% · TBW %@", Int(h.rounded()), MetricFormat.display("disk.smart.tbw", tbw)))
            }

        case .battery:
            let reason = BatteryChargeReason(rawValue: Int((vals["battery.chargeReason"] ?? 0).rounded())) ?? .normal
            if let rLabel = reason.shortLabel { parts.append(rLabel) }
            appendMetrics(&parts, vals, [(L("电池功率"), "battery.watt")])
            if (vals["battery.state"] ?? 0) > 0, let input = formatInputPower(vals, compact: true) {
                parts.append(input)
            }
            if let mins = vals["battery.time"], mins > 0 {
                let prefix = Int(vals["battery.state"] ?? 0) == 1 ? L("预计充满") : L("预计可用")
                parts.append(prefix + " " + L10n.duration(Int(mins.rounded()) * 60))
            }
            if let cyc = vals["battery.cycles"] { parts.append(L("循环 %d 次", Int(cyc.rounded()))) }
            if let sleepText = TimelineTracker.shared.latestSleepDrain?.summaryText { parts.append(sleepText) }
            appendTemps(&parts, vals, [("", "battery.temp")])
        }
        return parts.joined(separator: "  ·  ")
    }
}

// MARK: - Optional Collapsible Top Processes Strip (Hidden by Default)

struct DashboardOptionalProcessesStrip: View {
    let processes: ProcessesModel
    let onViewAll: () -> Void
    let onSelectProcess: (ProcessRow) -> Void

    @inline(never)
    private func headerRow() -> AnyView {
        erasedHStack {
            uiText(L("高占用进程"), size: 12, weight: .semibold, style: .primary)
            Spacer(minLength: 4)
            erasedPlainButton(action: onViewAll) {
                erasedHStack(spacing: 2) {
                    uiText(L("查看全部"), size: 11, weight: .medium, style: .secondary)
                    uiIcon("chevron.right", size: 9, weight: .semibold, style: .secondary)
                }
            }
        }
    }

    @inline(never)
    private func processButton(_ item: ProcessDisplayItem) -> AnyView {
        erasedPlainButton {
            onSelectProcess(item.primary)
        } label: {
            erasedHStack(spacing: 6) {
                uiText(item.name, size: 11.5, weight: .medium, style: .primary, lineLimit: 1, truncation: .tail)
                Spacer(minLength: 4)
                uiText(String(format: "%.1f%%", item.cpuPercent), size: 11.5, weight: .semibold, color: primaryInk(0.88), monospacedDigit: true)
                uiText(MetricFormat.display("mem.used", Double(item.memoryBytes)), size: 11, style: .secondary, monospacedDigit: true)
            }
            .padding(horizontal: 8, vertical: 5)
            .erasedRoundedFill(primaryInk(0.035), radius: 6)
        }
        .erasedFlexFrame(maxWidth: .infinity)
    }

    @inline(never)
    var body: AnyView {
        let top = processes.topCPUItems
        return erasedVStack(alignment: .leading, spacing: 6) {
            headerRow()
            if top.isEmpty {
                uiText(L("正在采集进程数据…"), size: 11.5, style: .secondary)
            } else {
                erasedHStack(spacing: 12) {
                    ForEach(top) { item in
                        processButton(item)
                    }
                }
            }
        }
    }
}

// MARK: - Window Drag Area (Shared by Full Top Bar & Compact HUD Bar)

struct WindowDragArea: NSViewRepresentable {
    var onDoubleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> DragView {
        let v = DragView()
        v.onDoubleClick = onDoubleClick
        return v
    }

    func updateNSView(_ nsView: DragView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }

    final class DragView: NSView {
        var onDoubleClick: (() -> Void)?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            if event.clickCount == 2 {
                if let onDoubleClick {
                    onDoubleClick()
                    return
                }
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize":
                    window.performMiniaturize(nil)
                case "None":
                    break
                default:
                    window.performZoom(nil)
                }
                return
            }
            window.performDrag(with: event)
        }
    }
}

// MARK: - Compact Always-On-Top Floating HUD Mode

struct DashboardCompactHUDView: View {
    @Environment(\.usesPanelGlass) private var usesGlass
    let chip: ChipProfile
    let telemetry: DashboardTelemetry
    @ObservedObject var model: DashboardModel
    let onTogglePause: () -> Void
    let onExitHUD: () -> Void
    let onClose: () -> Void

    private let awake = AwakeController.shared
    @ViewState private var showCustomize = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var isPaused: Bool { model.isPaused }

    private struct SlotReading {
        let title: String
        let value: String
        let compactValue: String
        let subtitle: String?
        let fraction: Double?
        let tint: Color
        let valueColor: Color
    }

    @inline(never)
    private func reading(for slot: HUDMetricSlot, vals: [String: Double], compact: Bool = false) -> SlotReading {
        switch slot {
        case .cpu:
            let cpu = vals["cpu.usage"]
            let text = cpu.map { formatPercent($0) } ?? "—"
            let tint = TickerMeta.loadColor(percent: cpu ?? 0, base: DashboardPalette.perfBlue(scheme))
            return SlotReading(title: "CPU", value: text, compactValue: text,
                               subtitle: compact ? nil : Self.cpuSubtitle(powerMW: vals["cpu.power"], freqMHz: vals["cpu.freq"]),
                               fraction: (cpu ?? 0) / 100, tint: tint, valueColor: .primary)
        case .gpu:
            let gpu = vals["gpu.usage"]
            let text = gpu.map { formatPercent($0) } ?? "—"
            let tint = TickerMeta.loadColor(percent: gpu ?? 0, base: DashboardPalette.gpuLavender(scheme))
            return SlotReading(title: "GPU", value: text, compactValue: text,
                               subtitle: compact ? nil : Self.gpuSubtitle(powerMW: vals["gpu.power"], memInUse: vals["gpu.mem.inUse"], freqMHz: vals["gpu.freq"]),
                               fraction: (gpu ?? 0) / 100, tint: tint, valueColor: .primary)
        case .memory:
            let pct = vals["mem.pct"]
            let text = pct.map { formatPercent($0) } ?? "—"
            let tint = TickerMeta.loadColor(percent: pct ?? 0, base: .teal)
            return SlotReading(title: L("内存"), value: text, compactValue: text,
                               subtitle: compact ? nil : Self.memorySubtitle(used: vals["mem.used"], total: vals["mem.total"]),
                               fraction: (pct ?? 0) / 100, tint: tint, valueColor: .primary)
        case .thermal:
            let t = vals["temp.cpu"]
            let text = t.map { "\(Int($0.rounded()))°C" } ?? "—"
            let color = t.map(TickerMeta.temperatureColor) ?? .primary
            return SlotReading(title: L("温度"), value: text, compactValue: text,
                               subtitle: compact ? nil : Self.thermalSubtitle(gpuTemp: vals["temp.gpu"], fanRPM: vals["fan.rpm"]),
                               fraction: nil, tint: color, valueColor: color)
        case .power:
            let sys = vals["battery.systemLoad"], comp = vals["power.total"]
            let text = (sys ?? comp).map(MetricFormat.compactWatts) ?? "—"
            return SlotReading(title: L("功耗"), value: text, compactValue: text,
                               subtitle: compact ? nil : Self.powerSubtitle(system: sys, compute: comp, cpuMW: vals["cpu.power"], gpuMW: vals["gpu.power"]),
                               fraction: nil, tint: .yellow, valueColor: .primary)
        case .network:
            let down = vals["net.down"] ?? 0, up = vals["net.up"] ?? 0
            let text = "↓ \(MetricFormat.display("net.down", down))"
            return SlotReading(title: L("网络"), value: text, compactValue: text,
                               subtitle: compact ? nil : "↑ \(MetricFormat.display("net.up", up))",
                               fraction: nil, tint: .cyan, valueColor: .primary)
        case .battery:
            let pct = vals["battery.pct"]
            let text = pct.map { "\(Int($0.rounded()))%" } ?? "—"
            let tint = TickerMeta.batteryColor(percent: pct ?? 0)
            let state = Int((vals["battery.state"] ?? 0).rounded())
            let sub: String? = compact ? nil : vals["battery.watt"].map { ($0 > 0 ? "+" : "−") + MetricFormat.compactWatts(abs($0)) }
                ?? TickerMeta.batteryStateInfo(state).label
            return SlotReading(title: L("电池"), value: text, compactValue: text,
                               subtitle: sub, fraction: (pct ?? 0) / 100, tint: tint, valueColor: .primary)
        case .fan:
            let rpm = vals["fan.rpm"]
            let text = rpm.map { "\(Int($0.rounded()))" } ?? "—"
            let maxRpm = max(vals["fan.max"] ?? 5000, 1)
            return SlotReading(title: L("风扇"), value: rpm != nil ? "\(text) RPM" : "—", compactValue: "\(text)R",
                               subtitle: compact ? nil : vals["fan.target"].map { "\(L("目标")) \(Int($0.rounded()))" },
                               fraction: rpm.map { min(1, $0 / maxRpm) }, tint: .mint, valueColor: .primary)
        case .disk:
            let text = vals["disk.io"].map { $0 < 1000 ? "<1 KB/s" : MetricFormat.display("disk.read", $0) } ?? "—"
            let free = compact ? nil : vals["disk.free"].map { L("余 %@", MetricFormat.display("disk.free", $0)) }
            return SlotReading(title: L("磁盘"), value: text, compactValue: text,
                               subtitle: free, fraction: nil, tint: .gray, valueColor: .primary)
        case .wifi:
            let rssi = vals["wifi.rssi"]
            let rate = vals["wifi.rate"]
            let text = rate.map { "\(Int($0.rounded()))M" } ?? (rssi.map { "\(Int($0.rounded()))dBm" } ?? "—")
            let sub = compact ? nil : rssi.map { "\(Int($0.rounded())) dBm" }
            let color: Color = (rssi ?? -60) >= -65 ? .green : ((rssi ?? -60) >= -75 ? .orange : .red)
            return SlotReading(title: "Wi-Fi", value: text, compactValue: text,
                               subtitle: sub, fraction: nil, tint: color, valueColor: color)
        }
    }

    @inline(never)
    private func renderGridCell(_ slot: HUDMetricSlot, vals: [String: Double]) -> AnyView {
        let r = reading(for: slot, vals: vals)
        if let frac = r.fraction {
            return hudProgressMetricCell(title: r.title, value: r.value, subtitle: r.subtitle, fraction: frac, tint: r.tint)
        }
        return hudCompactValueCell(
            title: r.title,
            value: r.value,
            valueSize: slot == .network || slot == .disk ? 12 : 14,
            valueColor: r.valueColor,
            subtitle: r.subtitle
        )
    }

    @inline(never)
    private func gridBody(vals: [String: Double], throttle: ThermalThrottleBadge?) -> AnyView {
        let row1 = model.hudFirstRow
        let row2 = model.hudSecondRow
        return erasedVStack(spacing: 0) {
            hudTopBar(throttle: throttle)
            uiDivider(0.32)

            erasedVStack(alignment: .leading, spacing: 5.5) {
                erasedHStack(spacing: 10) {
                    ForEach(row1) { slot in renderGridCell(slot, vals: vals) }
                }
                if !row2.isEmpty {
                    uiDivider(0.28)
                    erasedHStack(spacing: 10) {
                        ForEach(row2) { slot in renderGridCell(slot, vals: vals) }
                    }
                }
            }
            .padding(horizontal: 12, vertical: 6)
            .erasedFlexFrame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .erasedBackground(usesGlass ? .clear : DashboardPalette.canvasTint(scheme))
        }
        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @inline(never)
    private func pillBody(vals: [String: Double], throttle: ThermalThrottleBadge?) -> AnyView {
        let dotColor: Color = throttle?.color ?? (isPaused ? .orange : (awake.isActive ? .mint : .green))
        return erasedHStack(spacing: 7) {
            erasedZStack(alignment: .leading) {
                WindowDragArea(onDoubleClick: onExitHUD)
                erasedHStack(spacing: 7) {
                    uiDot(dotColor, size: 6)
                    ForEach(model.hudSlots) { slot in
                        if slot != model.hudSlots.first {
                            Rectangle().fill(primaryInk(0.14)).erasedFrame(width: 0.75, height: 12)
                        }
                        let r = reading(for: slot, vals: vals, compact: true)
                        erasedHStack(spacing: 3) {
                            uiText(r.title, size: 10, weight: .medium, style: .secondary, lineLimit: 1)
                            uiText(r.compactValue, size: 11.5, weight: .semibold, color: r.valueColor, monospacedDigit: true, lineLimit: 1)
                        }
                    }
                }
                .erasedPadding(.leading, 10)
                .erasedAllowsHitTesting(false)
            }
            .erasedFlexFrame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            hudActionButtons()
        }
        .erasedFlexFrame(maxWidth: .infinity, maxHeight: .infinity)
        .erasedBackground(usesGlass ? .clear : DashboardPalette.chromeTint(scheme))
    }

    @inline(never)
    var body: AnyView {
        let vals = telemetry.snapshot?.values ?? [:]
        let throttle = thermalThrottleBadgeInfo(vals["thermal.state"])
        return model.hudLayout == .pill
            ? pillBody(vals: vals, throttle: throttle)
            : gridBody(vals: vals, throttle: throttle)
    }

    @inline(never)
    private func hudTitleArea(throttle: ThermalThrottleBadge?) -> AnyView {
        let dotColor: Color = throttle?.color ?? (isPaused ? .orange : .green)
        return erasedZStack(alignment: .leading) {
            WindowDragArea(onDoubleClick: onExitHUD)
            erasedHStack(spacing: 5.5) {
                uiDot(dotColor, size: 6)
                uiText(chip.shortBrand, size: 11.5, weight: .semibold, style: .primary, lineLimit: 1)
                if let throttle {
                    StatusPill(text: throttle.text, color: throttle.color, filled: throttle.filled)
                        .erasedTransition(.badge, reduced: reduced)
                } else if isPaused {
                    StatusPill(text: L("已暂停"), color: .orange)
                        .erasedTransition(.badge, reduced: reduced)
                } else if awake.isActive {
                    StatusPill(text: L("防休眠"), color: .mint)
                        .erasedTransition(.badge, reduced: reduced)
                }
            }
            .erasedPadding(.leading, 10)
            .erasedAllowsHitTesting(false)
        }
        .erasedFlexFrame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .erasedMotion(.micro, reduced: reduced, value: throttle?.text)
        .erasedMotion(.micro, reduced: reduced, value: isPaused)
        .erasedMotion(.micro, reduced: reduced, value: awake.isActive)
    }

    @inline(never)
    private func hudCustomizePopover() -> AnyView {
        let layoutBinding = Binding<String>(
            get: { model.hudLayout.rawValue },
            set: { if let m = HUDLayoutMode(rawValue: $0) { model.hudLayout = m } }
        )
        return erasedVStack(alignment: .leading, spacing: 10) {
            erasedHStack(spacing: 8) {
                uiText(L("悬浮窗布局"), size: 11, weight: .semibold, style: .secondary)
                Spacer(minLength: 4)
                ChoiceChipStrip(
                    choices: HUDLayoutMode.allCases.map { ($0.rawValue, $0.title) },
                    selection: layoutBinding
                )
            }

            erasedVStack(alignment: .leading, spacing: 5) {
                uiText(L("显示指标（2–6 项）"), size: 11, weight: .semibold, style: .secondary)
                FlowChipRow(spacing: 5) {
                    ForEach(HUDMetricSlot.allCases.filter(\.isSupported)) { slot in
                        let selected = model.hudSlots.contains(slot)
                        erasedPlainButton {
                            withAnimation(PanelMotion.tactile(reduced: reduced)) {
                                model.toggleHUDSlot(slot)
                            }
                        } label: {
                            uiText(slot.title, size: 10.5, weight: selected ? .semibold : .regular, color: selected ? .accentColor : .secondary)
                                .padding(horizontal: 8, vertical: 3.5)
                                .erasedRoundedFill(selected ? accentInk(0.18) : primaryInk(0.06), radius: 5.5)
                        }
                    }
                }
            }

            erasedHStack(spacing: 8) {
                uiText(L("不透明度"), size: 11, weight: .semibold, style: .secondary)
                SmoothSlider(value: $model.hudOpacity, range: 0.55...1.0, step: 0.05)
                uiText("\(Int((model.hudOpacity * 100).rounded()))%", size: 10.5, style: .secondary, monospacedDigit: true)
                    .erasedFrame(width: 34, alignment: .trailing)
            }

            SwitchRow(title: L("鼠标点击穿透"), detail: L("开启后按住 ⌥ Option 键可临时拖动或操作"),
                      isOn: $model.hudClickThrough, mini: true)
        }
        .erasedPadding(12)
        .erasedFrame(width: 248)
    }

    @inline(never)
    private func hudActionButtons() -> AnyView {
        erasedHStack(spacing: 3) {
            HUDIconButton(
                icon: awake.isActive ? "cup.and.saucer.fill" : "cup.and.saucer",
                tint: awake.isActive ? .mint : nil,
                help: awake.isActive ? L("取消保持唤醒") : L("保持唤醒"),
                action: { awake.toggleDefault() }
            )
            AnyView(HUDIconButton(
                icon: "slider.horizontal.3",
                tint: showCustomize ? .accentColor : nil,
                help: L("自定义悬浮窗"),
                action: { showCustomize.toggle() }
            )
            .popover(isPresented: $showCustomize, arrowEdge: .bottom) {
                hudCustomizePopover()
            })
            HUDIconButton(
                icon: isPaused ? "play.fill" : "pause.fill",
                tint: isPaused ? .orange : nil,
                help: L("暂停或恢复刷新"),
                action: onTogglePause
            )
            HUDIconButton(
                icon: "pip.exit",
                tint: nil,
                help: L("退出迷你悬浮窗"),
                action: onExitHUD
            )
            HUDIconButton(
                icon: "xmark",
                tint: nil,
                help: L("关闭窗口"),
                action: onClose
            )
        }
        .erasedPadding(usesGlass ? 2 : 0)
        .glassControlGroup()
        .erasedPadding(.trailing, 7)
    }

    @inline(never)
    private func hudTopBar(throttle: ThermalThrottleBadge?) -> AnyView {
        erasedHStack(spacing: 6) {
            hudTitleArea(throttle: throttle)
            hudActionButtons()
        }
        .erasedFrame(height: 26)
        .erasedBackground(usesGlass ? .clear : DashboardPalette.chromeTint(scheme))
    }

    @inline(never)
    private static func cpuSubtitle(powerMW: Double?, freqMHz: Double?) -> String? {
        if let powerMW {
            let w = MetricFormat.compactWatts(powerMW / 1000)
            if let freqMHz { return "\(w) · \(formatCompactFreq(freqMHz))" }
            return w
        }
        return freqMHz.map { MetricFormat.display("cpu.freq", $0) }
    }

    @inline(never)
    private static func gpuSubtitle(powerMW: Double?, memInUse: Double?, freqMHz: Double?) -> String? {
        if let powerMW {
            let w = MetricFormat.compactWatts(powerMW / 1000)
            if let memInUse, memInUse > 0 {
                return "\(w) · \(MetricFormat.display("gpu.mem.inUse", memInUse))"
            }
            return w
        }
        return memInUse.map { "VRAM \(MetricFormat.display("gpu.mem.inUse", $0))" }
            ?? freqMHz.map { MetricFormat.display("gpu.freq", $0) }
    }

    @inline(never)
    private static func memorySubtitle(used: Double?, total: Double?) -> String? {
        guard let used, let total, total > 0 else { return nil }
        return String(format: "%.1f / %d GB", used / bytesPerGiB, Int((total / bytesPerGiB).rounded()))
    }

    @inline(never)
    private static func thermalSubtitle(gpuTemp: Double?, fanRPM: Double?) -> String? {
        if let fanRPM, fanRPM > 0 {
            return "\(Int(fanRPM.rounded())) RPM"
        }
        if let gpuTemp {
            return "GPU \(Int(gpuTemp.rounded()))°"
        }
        if let fanRPM {
            return "\(Int(fanRPM.rounded())) RPM"
        }
        return "CPU"
    }

    @inline(never)
    private static func powerSubtitle(system: Double?, compute: Double?, cpuMW: Double?, gpuMW: Double?) -> String? {
        if system != nil, let compute {
            return "\(L("计算")) \(MetricFormat.compactWatts(compute))"
        }
        if let cpuMW, let gpuMW {
            let cpu = MetricFormat.wattParts(cpuMW / 1000)
            let gpu = MetricFormat.wattParts(gpuMW / 1000)
            return "C \(cpu.0)\(cpu.1 == gpu.1 ? "" : cpu.1) · G \(gpu.0)\(gpu.1)"
        }
        if system != nil { return L("整机") }
        if compute != nil { return L("计算") }
        return nil
    }
}

@inline(never)
private func hudSubtitleText(_ subtitle: String?) -> AnyView {
    uiText(subtitle ?? " ", size: 9.5, style: .secondary, monospacedDigit: true, lineLimit: 1, minScale: 0.85, truncation: .tail)
}

@inline(never)
private func hudProgressMetricCell(
    title: String,
    value: String,
    subtitle: String?,
    fraction: Double,
    tint: Color
) -> AnyView {
    erasedVStack(alignment: .leading, spacing: 3.5) {
        erasedHStack(alignment: .firstTextBaseline, spacing: 4) {
            uiText(title, size: 10.5, weight: .medium, style: .secondary, lineLimit: 1)
            Spacer(minLength: 2)
            uiText(value, size: 13.5, weight: .semibold, style: .primary, monospacedDigit: true, lineLimit: 1)
        }
        MiniProgressBar(fraction: fraction, tint: tint, height: 3.5)
        hudSubtitleText(subtitle)
    }
    .erasedFlexFrame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
}

@inline(never)
private func hudCompactValueCell(
    title: String,
    value: String,
    valueSize: CGFloat = 14,
    valueColor: Color,
    subtitle: String?
) -> AnyView {
    erasedVStack(alignment: .leading, spacing: 1.5) {
        uiText(title, size: 10, weight: .medium, style: .secondary, lineLimit: 1)
        uiText(value, size: valueSize, weight: .semibold, color: valueColor, monospacedDigit: true, lineLimit: 1, minScale: 0.85)
            .erasedFrame(height: 17, alignment: .leading)
        hudSubtitleText(subtitle)
    }
    .erasedFlexFrame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
}

private struct HUDIconButton: View {
    let icon: String
    let tint: Color?
    let help: String
    let action: () -> Void

    @ViewState private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        erasedTactileButton(scale: 0.92, action: action) {
            uiIcon(icon, size: 9.5, weight: .semibold, color: tint ?? (hovered ? .primary : .secondary))
                .erasedFrame(width: 20, height: 20)
                .controlSurface(radius: 5, fill: hovered ? primaryInk(0.09) : .clear, tint: tint?.opacity(0.18))
                .erasedMotion(.micro, reduced: reduced, value: hovered)
                .erasedContentRect()
        }
        .erasedOnHover { hovered = $0 }
        .erasedHelp(help)
    }
}
