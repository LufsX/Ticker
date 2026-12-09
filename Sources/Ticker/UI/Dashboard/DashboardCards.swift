import AppKit
import QuartzCore
import SwiftUI

// MARK: - Translucent Native Glass Background (Matches Status Bar Popover)

struct WindowGlassBackground: NSViewRepresentable {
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

enum DashboardHoverTarget: Equatable {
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
}

@MainActor
final class DashboardHoverState: ObservableObject {
    @Published var target: DashboardHoverTarget?
    private var isScrolling = false
    private var pendingTarget: DashboardHoverTarget?

    func setScrolling(_ scrolling: Bool) {
        guard isScrolling != scrolling else { return }
        isScrolling = scrolling
        if scrolling {
            pendingTarget = target
            if target != nil { target = nil }
        } else if target != pendingTarget {
            target = pendingTarget
            pendingTarget = nil
        }
    }

    func set(_ next: DashboardHoverTarget, hovering: Bool) {
        if isScrolling {
            if hovering { pendingTarget = next }
            else if pendingTarget == next { pendingTarget = nil }
            return
        }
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
    var windowSeconds: Double? = nil

    final class SparkView: NSView {
        private typealias HoverLayers = (line: CAShapeLayer, dot: CALayer, pill: CALayer, text: CATextLayer)
        private var hoverLayers: HoverLayers?
        private var hoverIndex: Int?
        private var tracking: NSTrackingArea?
        private var hoverX: CGFloat?

        private let gridLayer = CAShapeLayer()
        private let fillGradientLayer = CAGradientLayer()
        private let fillMaskLayer = CAShapeLayer()
        private let strokeLayer = CAShapeLayer()
        private let topLabelLayer = CATextLayer()
        private let midLabelLayer = CATextLayer()
        private let bottomLabelLayer = CATextLayer()

        private var lastSize: CGSize = .zero
        private var lastPoints: [MetricPoint] = []
        private var screenPoints: [CGPoint] = []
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

        private static let layerActions: [String: any CAAction] = {
            let null = NSNull()
            return [
                "path": null, "bounds": null, "position": null, "frame": null,
                "strokeColor": null, "backgroundColor": null, "borderColor": null,
                "string": null, "hidden": null, "foregroundColor": null,
                "colors": null, "contentsScale": null
            ]
        }()

        override var isFlipped: Bool { true }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layerContentsRedrawPolicy = .never
            setupChartLayers()
        }

        private func setupChartLayers() {
            guard let root = layer else { return }
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2

            gridLayer.fillColor = nil
            gridLayer.lineWidth = 0.5
            gridLayer.actions = Self.layerActions
            root.addSublayer(gridLayer)

            fillMaskLayer.actions = Self.layerActions
            fillGradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
            fillGradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
            fillGradientLayer.mask = fillMaskLayer
            fillGradientLayer.actions = Self.layerActions
            root.addSublayer(fillGradientLayer)

            strokeLayer.fillColor = nil
            strokeLayer.lineWidth = 1.5
            strokeLayer.lineCap = .round
            strokeLayer.lineJoin = .round
            strokeLayer.actions = Self.layerActions
            root.addSublayer(strokeLayer)

            for label in [topLabelLayer, midLabelLayer, bottomLabelLayer] {
                label.font = Self.axisFont
                label.fontSize = 9.5
                label.alignmentMode = .right
                label.contentsScale = scale
                label.actions = Self.layerActions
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
            hoverLine.actions = Self.layerActions
            root.addSublayer(hoverLine)

            hoverDot.bounds = CGRect(x: 0, y: 0, width: 6, height: 6)
            hoverDot.cornerRadius = 3
            hoverDot.borderWidth = 1.25
            hoverDot.isHidden = true
            hoverDot.zPosition = 9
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
            hoverText.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            hoverText.actions = Self.layerActions
            hoverPill.addSublayer(hoverText)
            root.addSublayer(hoverPill)
            let layers = (hoverLine, hoverDot, hoverPill, hoverText)
            hoverLayers = layers
            applyHoverColors()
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
            let sameSeries = lastPoints.count == chart.points.count
                && lastPoints.first == chart.points.first
                && lastPoints.last == chart.points.last
            let curveChanged = axisChanged || lastScale != chart.valueScale || lastFixedMax != chart.fixedMax
                || lastMinCeiling != chart.minCeiling || lastFilled != chart.filled
                || lastHoverUnit != hoverUnit || lastWindowSeconds != chart.windowSeconds || !sameSeries
            if colorChanged {
                lastColor = color
                lastFilled = chart.filled
                applyChartColors()
                applyHoverColors()
            }
            guard curveChanged else { return }

            let modeSwitched = !lastPoints.isEmpty && (
                lastAxisUnit != chart.axisUnit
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

            lastPoints = chart.points
            lastScale = chart.valueScale
            lastFixedMax = chart.fixedMax
            lastMinCeiling = chart.minCeiling
            lastShowMid = chart.showMidAxis
            lastShowBottom = chart.showBottomAxis
            lastAxisWidth = chart.axisWidth
            lastAxisUnit = chart.axisUnit
            lastHoverUnit = hoverUnit
            lastWindowSeconds = chart.windowSeconds
            rebuildPaths(axisChanged: axisChanged)
        }

        private func applyChartColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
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
                CATransaction.commit()
            }
        }

        private func applyHoverColors() {
            guard let hoverLayers else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                hoverLayers.line.strokeColor = lastColor.withAlphaComponent(0.45).cgColor
                hoverLayers.dot.backgroundColor = lastColor.cgColor
                hoverLayers.dot.borderColor = NSColor.windowBackgroundColor.cgColor
                hoverLayers.pill.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
                hoverLayers.pill.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
                hoverLayers.text.foregroundColor = NSColor.labelColor.cgColor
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

        private func nearestPointIndex(to targetT: Double) -> Int {
            var lo = 0, hi = lastPoints.count
            while lo < hi {
                let mid = (lo + hi) >> 1
                if lastPoints[mid].timestamp < targetT { lo = mid + 1 }
                else { hi = mid }
            }
            if lo <= 0 { return 0 }
            if lo >= lastPoints.count { return lastPoints.count - 1 }
            let dPrev = abs(lastPoints[lo - 1].timestamp - targetT)
            let dCurr = abs(lastPoints[lo].timestamp - targetT)
            return dPrev <= dCurr ? (lo - 1) : lo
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

            let best = nearestPointIndex(to: targetT)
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

        private func rebuildPaths(axisChanged: Bool) {
            let w = bounds.width
            let h = bounds.height
            let sizeChanged = bounds.size != lastSize
            lastSize = bounds.size
            guard w > lastAxisWidth + 10, h > 8 else {
                currentPlotW = 0
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                gridLayer.path = nil
                strokeLayer.path = nil
                fillMaskLayer.path = nil
                topLabelLayer.isHidden = true
                midLabelLayer.isHidden = true
                bottomLabelLayer.isHidden = true
                CATransaction.commit()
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

            screenPoints.removeAll(keepingCapacity: true)
            let strokePath: CGPath?
            let areaPath: CGPath?
            if lastPoints.count >= 2, let range = timeRange() {
                let firstT = range.start
                let span = range.span
                let divisor = max(0.0001, ceiling)
                let combinedStroke = CGMutablePath()
                let combinedArea = lastFilled ? CGMutablePath() : nil
                var hasAnySegment = false

                var segStart = 0
                while segStart < lastPoints.count {
                    let segID = lastPoints[segStart].segment
                    var segEnd = segStart + 1
                    while segEnd < lastPoints.count && lastPoints[segEnd].segment == segID {
                        segEnd += 1
                    }
                    if segEnd - segStart >= 2 {
                        screenPoints.removeAll(keepingCapacity: true)
                        screenPoints.reserveCapacity(segEnd - segStart)
                        for i in segStart..<segEnd {
                            let p = lastPoints[i]
                            let x = CGFloat((p.timestamp - firstT) / span) * plotW
                            let frac = min(max(p.value * lastScale / divisor, 0), 1)
                            let y = baseline - CGFloat(frac) * plotH
                            screenPoints.append(CGPoint(x: x, y: y))
                        }
                        let paths = ChartCurve.makeCGPaths(screenPoints, baseline: baseline, filled: lastFilled)
                        combinedStroke.addPath(paths.stroke)
                        if let area = paths.area { combinedArea?.addPath(area) }
                        hasAnySegment = true
                    }
                    segStart = segEnd
                }
                strokePath = hasAnySegment ? combinedStroke : nil
                areaPath = hasAnySegment ? combinedArea : nil
            } else {
                strokePath = nil
                areaPath = nil
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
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
    let keys: [String]
    let values: [String: Double]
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

    }

    func makeNSView(context: Context) -> StripView {
        let v = StripView()
        v.update(keys: keys, values: values, color: NSColor(tint))
        return v
    }

    func updateNSView(_ view: StripView, context: Context) {
        view.update(keys: keys, values: values, color: NSColor(tint))
    }
}

// MARK: - Left Column Rows (Borderless Flat Style)

@inline(never)
private func dashboardHoverButton(
    vPad: CGFloat,
    hPad: CGFloat,
    radius: CGFloat,
    hoverAlpha: Double,
    hovered: Bool,
    reduced: Bool,
    onTap: @escaping () -> Void,
    onHover: @escaping (Bool) -> Void,
    content: AnyView
) -> AnyView {
    AnyView(Button(action: onTap) {
        content
            .padding(.vertical, vPad)
            .padding(.horizontal, hPad)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(hoverAlpha) : Color.clear)
            )
            .animation(PanelMotion.micro(reduced: reduced), value: hovered)
            .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover(perform: onHover))
}

struct ProcessorClusterRow: View {
    let title: String
    let percent: Double?
    let freqMHz: Double?
    let showFrequency: Bool
    let freqMinCeiling: Double
    let coreKeys: [String]
    let values: [String: Double]
    let points: [MetricPoint]
    let accent: Color
    var windowSeconds: Double = 60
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

    @inline(never)
    var body: AnyView {
        let pctStr = percent.map {
            $0 < 9.95 && $0 > 0.05 ? String(format: "%.1f%%", $0) : "\(Int($0.rounded()))%"
        } ?? "—"
        let freqText = freqNumberText

        return dashboardHoverButton(
            vPad: 7,
            hPad: 4,
            radius: 6,
            hoverAlpha: 0.036,
            hovered: hovered,
            reduced: reduced,
            onTap: onTap,
            onHover: { over in
                hovered = over
                onHoverChange(over)
            },
            content: AnyView(HStack(alignment: .center, spacing: 14) {
                AnyView(VStack(alignment: .leading, spacing: 2.5) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Group {
                        if showFrequency {
                            HStack(alignment: .lastTextBaseline, spacing: 2.5) {
                                Text(freqText)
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
                            .transition(.opacity)
                        } else {
                            Text(pctStr)
                                .font(.system(size: 22, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .frame(height: 26, alignment: .leading)
                                .transition(.opacity)
                        }
                    }

                    Text(showFrequency ? pctStr : (freqMHz == nil ? freqText : "\(freqText) MHz"))
                        .font(.system(size: 11.5, weight: .regular).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(reduced ? .identity : .numericText())

                    if !coreKeys.isEmpty {
                        MicroCoreBarsView(keys: coreKeys, values: values, tint: accent)
                            .frame(height: 3.5)
                            .padding(.top, 3)
                    }
                })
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
                    hoverUnit: showFrequency ? "MHz" : "%",
                    windowSeconds: windowSeconds
                )
                .frame(height: 54)
            })
        )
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
    private func headerRow(pressure: Double?) -> AnyView {
        let pressureDisplay: (text: String, color: Color) = {
            guard let pressure else { return (L("内存压力：正常"), .green) }
            let info = TickerMeta.pressureInfo(pressure)
            return (L("内存压力：%@", info.label), info.color)
        }()
        return AnyView(HStack(alignment: .center, spacing: 6) {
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
        })
    }

    @inline(never)
    private func usageRow(usedGB: Double, totalGB: Int, pct: Double) -> AnyView {
        AnyView(HStack(alignment: .lastTextBaseline, spacing: 5) {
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
        })
    }

    @inline(never)
    private func swapRow(swapUsed: Double) -> AnyView {
        let swapHigh = swapUsed >= 1_000_000_000
        return AnyView(HStack(alignment: .firstTextBaseline) {
            Text(L("交换空间"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Text(MetricFormat.display("swap.used", swapUsed))
                .font(.system(size: 14.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(swapHigh ? DashboardPalette.warmAmber(scheme) : .primary)
        }
        .padding(.top, 2))
    }

    @inline(never)
    var body: AnyView {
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

        return dashboardHoverButton(
            vPad: 4,
            hPad: 4,
            radius: 6,
            hoverAlpha: 0.03,
            hovered: hovered,
            reduced: reduced,
            onTap: { onInspect("mem.used") },
            onHover: { over in
                hovered = over
                onHoverChange(over)
            },
            content: AnyView(VStack(alignment: .leading, spacing: 8) {
                headerRow(pressure: pressure)
                usageRow(usedGB: usedGB, totalGB: totalGB, pct: pct)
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
                swapRow(swapUsed: swapUsed)
            })
        )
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
    var windowSeconds: Double = 60
    let onHoverChange: (Bool) -> Void
    let onTap: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    private func headerRow(stats: (avg: Double, max: Double)?) -> AnyView {
        AnyView(HStack(alignment: .firstTextBaseline, spacing: 8) {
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
        })
    }

    @inline(never)
    private func chartRow() -> AnyView {
        AnyView(HStack(alignment: .bottom, spacing: 14) {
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
                filled: true,
                windowSeconds: windowSeconds
            )
            .frame(height: 70)
        })
    }

    @inline(never)
    var body: AnyView {
        let stats: (avg: Double, max: Double)? = {
            guard !points.isEmpty else { return nil }
            var sum = 0.0, hi = -Double.infinity
            for p in points {
                sum += p.value
                if p.value > hi { hi = p.value }
            }
            return (sum / Double(points.count), hi)
        }()

        return dashboardHoverButton(
            vPad: 7,
            hPad: 4,
            radius: 6,
            hoverAlpha: 0.036,
            hovered: hovered,
            reduced: reduced,
            onTap: onTap,
            onHover: { over in
                hovered = over
                onHoverChange(over)
            },
            content: AnyView(VStack(alignment: .leading, spacing: 6) {
                headerRow(stats: stats)
                chartRow()
            })
        )
    }
}

struct InlinePowerRow: View {
    let label: String
    let watts: Double
    let points: [MetricPoint]
    let tint: Color
    let minCeiling: Double
    var windowSeconds: Double = 60
    let onHoverChange: (Bool) -> Void
    let onTap: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        dashboardHoverButton(
            vPad: 3,
            hPad: 4,
            radius: 5,
            hoverAlpha: 0.036,
            hovered: hovered,
            reduced: reduced,
            onTap: onTap,
            onHover: { over in
                hovered = over
                onHoverChange(over)
            },
            content: AnyView(HStack(alignment: .center, spacing: 10) {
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
                    filled: false,
                    windowSeconds: windowSeconds
                )
                .frame(height: 25)
            })
        )
    }
}

// MARK: - Bottom 5-Column Horizontal Telemetry Strip

struct DashboardBottomModules: View {
    let snapshot: PanelSnapshot?
    let hoverState: DashboardHoverState
    let onInspect: (String) -> Void

    @State private var thermalHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private struct CompactModuleSpec: Identifiable {
        let id: String
        let title: String
        let value: String
        let valueSize: CGFloat
        let valueWeight: Font.Weight
        let detail: String
        let detailSize: CGFloat
        let detailMonospaced: Bool
        let hoverTarget: DashboardHoverTarget
        let metricKey: String
        let width: CGFloat
    }

    @inline(never)
    private func thermalModule(vals: [String: Double]) -> AnyView {
        let fanRPM = vals["fan.rpm"]
        return AnyView(VStack(alignment: .leading, spacing: 7) {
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
                DashboardThermalCell(label: "CPU", value: vals["temp.cpu"]) { onInspect("temp.cpu") }
                DashboardThermalCell(label: "GPU", value: vals["temp.gpu"]) { onInspect("temp.gpu") }
                DashboardThermalCell(label: "SoC", value: vals["temp.soc"]) { onInspect("temp.soc") }
                DashboardThermalCell(label: "ANE", value: vals["temp.ane"]) { onInspect("temp.ane") }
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
        })
    }

    @inline(never)
    private func compactModules(vals: [String: Double]) -> [CompactModuleSpec] {
        let down = vals["net.down"] ?? 0
        let up = vals["net.up"] ?? 0
        let read = vals["disk.read"] ?? 0
        let write = vals["disk.write"] ?? 0
        let free = vals["disk.free"]
        let battPct = vals["battery.pct"]
        let battHealth = vals["battery.health"]

        let lastModule: CompactModuleSpec
        if let battPct {
            lastModule = CompactModuleSpec(
                id: "battery",
                title: L("电池"),
                value: "\(Int(battPct.rounded()))%",
                valueSize: 15,
                valueWeight: .semibold,
                detail: battHealth.map { "\(L("健康度")) \(Int($0.rounded()))%" } ?? "—",
                detailSize: 11,
                detailMonospaced: true,
                hoverTarget: .battery,
                metricKey: "battery.pct",
                width: 90
            )
        } else {
            lastModule = CompactModuleSpec(
                id: "uptime",
                title: L("运行时间"),
                value: L10n.duration(OverviewExtras.systemUptimeSeconds()),
                valueSize: 14,
                valueWeight: .semibold,
                detail: L("已运行"),
                detailSize: 11,
                detailMonospaced: false,
                hoverTarget: .cpu,
                metricKey: "cpu.usage",
                width: 90
            )
        }

        return [
            CompactModuleSpec(
                id: "net",
                title: L("网络"),
                value: "↓ \(MetricFormat.display("net.down", down))",
                valueSize: 12.5,
                valueWeight: .medium,
                detail: "↑ \(MetricFormat.display("net.up", up))",
                detailSize: 12,
                detailMonospaced: true,
                hoverTarget: .network,
                metricKey: "net.down",
                width: 122
            ),
            CompactModuleSpec(
                id: "disk",
                title: L("磁盘"),
                value: "\(L("读")) \(MetricFormat.display("disk.read", read))",
                valueSize: 12.5,
                valueWeight: .medium,
                detail: "\(L("写")) \(MetricFormat.display("disk.write", write))",
                detailSize: 12,
                detailMonospaced: true,
                hoverTarget: .disk,
                metricKey: "disk.read",
                width: 126
            ),
            CompactModuleSpec(
                id: "storage",
                title: L("存储"),
                value: free.map { MetricFormat.display("disk.free", $0) } ?? "—",
                valueSize: 15,
                valueWeight: .semibold,
                detail: L("可用空间"),
                detailSize: 11,
                detailMonospaced: false,
                hoverTarget: .storage,
                metricKey: "disk.free",
                width: 104
            ),
            lastModule
        ]
    }

    @inline(never)
    var body: AnyView {
        let vals = snapshot?.values ?? [:]
        let modules = compactModules(vals: vals)
        return AnyView(HStack(alignment: .top, spacing: 10) {
            thermalModule(vals: vals)
            ForEach(modules) { mod in
                Divider().opacity(0.38).padding(.vertical, 4)
                DashboardCompactModule(
                    title: mod.title,
                    value: mod.value,
                    valueSize: mod.valueSize,
                    valueWeight: mod.valueWeight,
                    detail: mod.detail,
                    detailSize: mod.detailSize,
                    detailMonospaced: mod.detailMonospaced,
                    onHoverChange: { hoverState.set(mod.hoverTarget, hovering: $0) },
                    onTap: { onInspect(mod.metricKey) }
                )
                .frame(width: mod.width, alignment: .leading)
            }
        }
        .padding(.horizontal, -6)
        .fixedSize(horizontal: false, vertical: true))
    }
}

private struct DashboardThermalCell: View {
    let label: String
    let value: Double?
    let onTap: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(Button(action: onTap) {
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
        .onHover { hovered = $0 })
    }
}

private struct DashboardCompactModule: View {
    let title: String
    let value: String
    let valueSize: CGFloat
    let valueWeight: Font.Weight
    let detail: String
    let detailSize: CGFloat
    let detailMonospaced: Bool
    let onHoverChange: (Bool) -> Void
    let onTap: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(Button(action: onTap) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(value)
                        .font(.system(size: valueSize, weight: valueWeight).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(detail)
                        .font(detailMonospaced ? .system(size: detailSize).monospacedDigit() : .system(size: detailSize))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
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
        })
    }
}

// MARK: - Floating Hover Detail Inspector Pill (Zero Layout Shift, Zero Idle Telemetry Subscription)

struct DashboardFloatingInspectorPill: View {
    @ObservedObject var hover: DashboardHoverState
    let telemetry: DashboardTelemetry
    let scheme: ColorScheme

    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(Group {
            if let target = hover.target {
                ActiveInspectorPillBody(target: target, telemetry: telemetry, scheme: scheme)
                    .transition(
                        reduced
                            ? .opacity
                            : .opacity.combined(with: .offset(y: 4))
                    )
            }
        }
        .animation(PanelMotion.micro(reduced: reduced), value: hover.target != nil)
        .allowsHitTesting(false))
    }
}

private struct ActiveInspectorPillBody: View {
    let target: DashboardHoverTarget
    @ObservedObject var telemetry: DashboardTelemetry
    let scheme: ColorScheme

    @inline(never)
    var body: AnyView {
        guard let line = Self.detailText(for: target, telemetry: telemetry), !line.isEmpty else {
            return AnyView(EmptyView())
        }
        return AnyView(Text(line)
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
            .padding(.bottom, 10))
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
    private static func coreSummary(_ prefix: String, _ keys: ArraySlice<String>, vals: [String: Double]) -> String {
        keys.enumerated().map { "\(prefix)\($0.offset) \(Int((vals[$0.element] ?? 0).rounded()))%" }.joined(separator: "  ")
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
        let base = L("输入") + " " + fmtFixed(inp, decimals: compact ? 1 : 2) + (compact ? "W" : " W")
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
        case .superCores, .perfCores, .effCores:
            let keys: ArraySlice<String>
            let prefix: String
            let title: String
            let showLoad: Bool
            switch target {
            case .superCores:
                keys = telemetry.superCoreKeys[...]
                prefix = "S"
                title = L("超级核")
                showLoad = true
            case .perfCores:
                keys = telemetry.perfCoreKeys[...]
                prefix = "P"
                title = L("性能核")
                showLoad = telemetry.superCoreKeys.isEmpty
            default:
                keys = telemetry.effCoreKeys[...]
                prefix = "E"
                title = L("能效核")
                showLoad = false
            }
            let cores = coreSummary(prefix, keys, vals: vals)
            if !cores.isEmpty { parts.append(title + "：" + cores) }
            if let u = vals["cpu.user"], let s = vals["cpu.system"] {
                parts.append("\(L("用户")) \(Int(u.rounded()))% · \(L("系统")) \(Int(s.rounded()))%")
            }
            if showLoad, let l1 = vals["cpu.load1"], let l5 = vals["cpu.load5"], let l15 = vals["cpu.load15"] {
                parts.append("Load \(fmtFixed(l1, decimals: 2)) / \(fmtFixed(l5, decimals: 2)) / \(fmtFixed(l15, decimals: 2))")
            }
            return parts.joined(separator: "   |   ")

        case .cpu:
            let cores = coreSummary("C", telemetry.coreKeys.prefix(8), vals: vals)
            return cores.isEmpty ? nil : "CPU：" + cores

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
            if let w = vals["gpu.power"] { parts.append(fmtFixed(w / 1000, decimals: 2) + " W") }
            appendTemps(&parts, vals, [("", "temp.gpu")])

        case .memory:
            if let phys = vals["mem.physicalUsed"] { parts.append(L("物理已用") + " " + MetricFormat.display("mem.used", phys)) }
            appendMetrics(&parts, vals, [(L("应用"), "mem.app"), (L("固定"), "mem.wired"), (L("压缩"), "mem.compressed")])
            if let su = vals["swap.used"], let st = vals["swap.total"], st > 0 {
                parts.append("Swap \(MetricFormat.display("swap.used", su)) / \(MetricFormat.display("swap.total", st))")
            }

        case .systemPower:
            if let load = vals["battery.systemLoad"] { parts.append(L("整机功耗") + " " + fmtFixed(load, decimals: 2) + " W") }
            appendMetrics(&parts, vals, [(L("电池功率"), "battery.watt")])
            if let input = formatInputPower(vals, compact: false) { parts.append(input) }

        case .computePower, .cpuPower, .gpuPower, .anePower:
            let cw = (vals["cpu.power"] ?? 0) / 1000
            let gw = (vals["gpu.power"] ?? 0) / 1000
            let aw = (vals["ane.power"] ?? 0) / 1000
            let tot = vals["power.total"] ?? (cw + gw + aw)
            return "\(L("计算功耗")) \(fmtFixed(tot, decimals: 2)) W   |   CPU \(fmtFixed(cw, decimals: 2)) W  ·  GPU \(fmtFixed(gw, decimals: 2)) W  ·  ANE \(fmtFixed(aw, decimals: 2)) W"

        case .thermal:
            appendTemps(&parts, vals, [("CPU", "temp.cpu"), ("GPU", "temp.gpu"), ("SoC", "temp.soc"), ("ANE", "temp.ane"), (L("电池"), "battery.temp")])
            if let rpm = vals["fan.rpm"] {
                let targetStr = vals["fan.target"].map { " / \(L("目标")) \(Int($0.rounded()))" } ?? ""
                parts.append("\(L("风扇")) \(Int(rpm.rounded()))\(targetStr) RPM")
            }

        case .network:
            appendMetrics(&parts, vals, [("↓", "net.down"), ("↑", "net.up"), (L("累计下行"), "net.sessionDown"), (L("累计上行"), "net.sessionUp")])

        case .disk:
            appendMetrics(&parts, vals, [(L("读"), "disk.read"), (L("写"), "disk.write"), (L("总吞吐"), "disk.io")])

        case .storage:
            appendMetrics(&parts, vals, [(L("可用空间"), "disk.free"), (L("直接剩余"), "disk.physicalFree")])
            if let p = vals["disk.purgeable"], p > 1_000_000 { parts.append(L("可释放") + " " + MetricFormat.display("disk.purgeable", p)) }
            appendMetrics(&parts, vals, [(L("总容量"), "disk.total")])

        case .battery:
            appendMetrics(&parts, vals, [(L("电池功率"), "battery.watt")])
            if (vals["battery.state"] ?? 0) > 0, let input = formatInputPower(vals, compact: true) {
                parts.append(input)
            }
            if let mins = vals["battery.time"], mins > 0 {
                let prefix = Int(vals["battery.state"] ?? 0) == 1 ? L("预计充满") : L("预计可用")
                parts.append(prefix + " " + L10n.duration(Int(mins.rounded()) * 60))
            }
            if let cyc = vals["battery.cycles"] { parts.append("\(L("循环")) \(Int(cyc.rounded())) \(L("次"))") }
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
        AnyView(HStack {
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
        })
    }

    @inline(never)
    private func processButton(_ item: ProcessDisplayItem) -> AnyView {
        AnyView(Button {
            onSelectProcess(item.primary)
        } label: {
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
        .frame(maxWidth: .infinity))
    }

    @inline(never)
    var body: AnyView {
        let top = processes.topCPUItems
        return AnyView(VStack(alignment: .leading, spacing: 6) {
            headerRow()
            if top.isEmpty {
                Text(L("正在采集进程数据…"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 12) {
                    ForEach(top) { item in
                        processButton(item)
                    }
                }
            }
        })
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
    let chip: ChipProfile
    @ObservedObject var telemetry: DashboardTelemetry
    let isPaused: Bool
    let onTogglePause: () -> Void
    let onExitHUD: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    private func progressMetricsRow(vals: [String: Double]) -> AnyView {
        let cpu = vals["cpu.usage"]
        let gpu = vals["gpu.usage"]
        let memPct = vals["mem.pct"]
        return AnyView(HStack(spacing: 10) {
            HUDProgressMetricCell(
                title: "CPU",
                value: cpu.map { "\(Int($0.rounded()))%" } ?? "—",
                subtitle: Self.cpuSubtitle(powerMW: vals["cpu.power"], freqMHz: vals["cpu.freq"]),
                fraction: (cpu ?? 0) / 100,
                tint: TickerMeta.loadColor(percent: cpu ?? 0, base: DashboardPalette.perfBlue(scheme))
            )

            HUDProgressMetricCell(
                title: "GPU",
                value: gpu.map { "\(Int($0.rounded()))%" } ?? "—",
                subtitle: Self.gpuSubtitle(powerMW: vals["gpu.power"], memInUse: vals["gpu.mem.inUse"], freqMHz: vals["gpu.freq"]),
                fraction: (gpu ?? 0) / 100,
                tint: TickerMeta.loadColor(percent: gpu ?? 0, base: DashboardPalette.gpuLavender(scheme))
            )

            HUDProgressMetricCell(
                title: L("内存"),
                value: memPct.map { "\(Int($0.rounded()))%" } ?? "—",
                subtitle: Self.memorySubtitle(used: vals["mem.used"], total: vals["mem.total"]),
                fraction: (memPct ?? 0) / 100,
                tint: TickerMeta.loadColor(percent: memPct ?? 0, base: .teal)
            )
        })
    }

    @inline(never)
    private func valueMetricsRow(vals: [String: Double]) -> AnyView {
        let cpuTemp = vals["temp.cpu"]
        let sysPower = vals["battery.systemLoad"]
        let computePower = vals["power.total"]
        let netDown = vals["net.down"] ?? 0
        let netUp = vals["net.up"] ?? 0
        return AnyView(HStack(spacing: 10) {
            HUDCompactValueCell(
                title: L("温度"),
                value: cpuTemp.map { "\(Int($0.rounded()))°C" } ?? "—",
                valueColor: cpuTemp.map(TickerMeta.temperatureColor) ?? .primary,
                subtitle: Self.thermalSubtitle(gpuTemp: vals["temp.gpu"], fanRPM: vals["fan.rpm"])
            )

            HUDCompactValueCell(
                title: L("功耗"),
                value: (sysPower ?? computePower).map { String(format: "%.1f W", $0) } ?? "—",
                valueColor: .primary,
                subtitle: Self.powerSubtitle(system: sysPower, compute: computePower, cpuMW: vals["cpu.power"], gpuMW: vals["gpu.power"])
            )

            HUDCompactValueCell(
                title: L("网络"),
                value: "↓ \(MetricFormat.display("net.down", netDown))",
                valueSize: 12,
                valueColor: .primary,
                subtitle: "↑ \(MetricFormat.display("net.up", netUp))"
            )
        })
    }

    @inline(never)
    var body: AnyView {
        let vals = telemetry.snapshot?.values ?? [:]
        let throttle = thermalThrottleBadgeInfo(vals["thermal.state"])

        return AnyView(VStack(spacing: 0) {
            hudTopBar(throttle: throttle)
            Divider().opacity(0.32)

            VStack(alignment: .leading, spacing: 5.5) {
                progressMetricsRow(vals: vals)
                Divider().opacity(0.28)
                valueMetricsRow(vals: vals)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .background(DashboardPalette.canvasTint(scheme))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
    }

    @inline(never)
    private func hudTitleArea(throttle: ThermalThrottleBadge?) -> AnyView {
        let dotColor: Color = throttle?.color ?? (isPaused ? .orange : .green)
        return AnyView(ZStack(alignment: .leading) {
            WindowDragArea(onDoubleClick: onExitHUD)
            HStack(spacing: 5.5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(chip.shortBrand)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let throttle {
                    StatusPill(text: throttle.text, color: throttle.color, filled: throttle.filled)
                        .transition(PanelMotion.badge(reduced: reduced))
                } else if isPaused {
                    StatusPill(text: L("已暂停"), color: .orange)
                        .transition(PanelMotion.badge(reduced: reduced))
                }
            }
            .padding(.leading, 10)
            .allowsHitTesting(false)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .animation(PanelMotion.micro(reduced: reduced), value: throttle)
        .animation(PanelMotion.micro(reduced: reduced), value: isPaused))
    }

    @inline(never)
    private func hudActionButtons() -> AnyView {
        AnyView(HStack(spacing: 3) {
            HUDIconButton(
                icon: isPaused ? "play.fill" : "pause.fill",
                tint: isPaused ? .orange : nil,
                help: L("暂停或恢复实时数据刷新"),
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
        .padding(.trailing, 7))
    }

    @inline(never)
    private func hudTopBar(throttle: ThermalThrottleBadge?) -> AnyView {
        AnyView(HStack(spacing: 6) {
            hudTitleArea(throttle: throttle)
            hudActionButtons()
        }
        .frame(height: 26)
        .background(DashboardPalette.chromeTint(scheme)))
    }

    @inline(never)
    private static func compactFreq(_ mhz: Double) -> String {
        mhz >= 1000 ? String(format: "%.1fG", mhz / 1000) : "\(Int(mhz.rounded()))M"
    }

    @inline(never)
    private static func cpuSubtitle(powerMW: Double?, freqMHz: Double?) -> String? {
        if let powerMW {
            let w = String(format: "%.1f W", powerMW / 1000)
            if let freqMHz { return "\(w) · \(compactFreq(freqMHz))" }
            return w
        }
        return freqMHz.map { MetricFormat.display("cpu.freq", $0) }
    }

    @inline(never)
    private static func gpuSubtitle(powerMW: Double?, memInUse: Double?, freqMHz: Double?) -> String? {
        if let powerMW {
            let w = String(format: "%.1f W", powerMW / 1000)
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
        let gib = 1_073_741_824.0
        return String(format: "%.1f / %d GB", used / gib, Int((total / gib).rounded()))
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
            return "\(L("计算")) \(String(format: "%.1f W", compute))"
        }
        if let cpuMW, let gpuMW {
            return String(format: "C %.1f · G %.1f W", cpuMW / 1000, gpuMW / 1000)
        }
        if system != nil { return L("整机") }
        if compute != nil { return L("计算") }
        return nil
    }
}

private struct HUDProgressMetricCell: View {
    let title: String
    let value: String
    let subtitle: String?
    let fraction: Double
    let tint: Color

    @inline(never)
    var body: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 3.5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(value)
                    .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            MiniProgressBar(fraction: fraction, tint: tint, height: 3.5)
            Text(subtitle ?? " ")
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .truncationMode(.tail)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading))
    }
}

private struct HUDCompactValueCell: View {
    let title: String
    let value: String
    var valueSize: CGFloat = 14
    let valueColor: Color
    let subtitle: String?

    @inline(never)
    var body: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 1.5) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: valueSize, weight: .semibold).monospacedDigit())
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(height: 17, alignment: .leading)
            Text(subtitle ?? " ")
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .truncationMode(.tail)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading))
    }
}

private struct HUDIconButton: View {
    let icon: String
    let tint: Color?
    let help: String
    let action: () -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(tint ?? (hovered ? .primary : .secondary))
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(hovered ? Color.primary.opacity(0.09) : Color.clear)
                )
                .animation(PanelMotion.micro(reduced: reduced), value: hovered)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.92))
        .onHover { hovered = $0 }
        .help(help))
    }
}
