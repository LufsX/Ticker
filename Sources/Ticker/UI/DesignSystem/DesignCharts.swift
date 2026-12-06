import AppKit
import SwiftUI

struct MiniProgressBar: NSViewRepresentable {
    let fraction: Double
    let tint: Color
    var height: CGFloat = 4

    final class Track: NSView {
        private let fill = CALayer()
        private var fraction: CGFloat?
        private var tint: NSColor = .clear

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            fill.anchorPoint = CGPoint(x: 0, y: 0.5)
            layer?.addSublayer(fill)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.cornerRadius = bounds.height / 2
            fill.bounds = CGRect(origin: .zero, size: bounds.size)
            fill.position = CGPoint(x: bounds.minX, y: bounds.midY)
            fill.cornerRadius = bounds.height / 2
            CATransaction.commit()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColors()
        }

        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
                fill.backgroundColor = tint.cgColor
                CATransaction.commit()
            }
        }

        func update(_ next: CGFloat, color: NSColor, reduced: Bool) {
            if tint != color { tint = color; updateColors() }
            if reduced { fill.removeAllAnimations() }
            guard next != fraction else { return }
            let scale = max(0.001, next)
            let opacity: Float = next > 0.005 ? 1 : 0
            let animate = fraction != nil && window != nil && !reduced
            CATransaction.begin()
            CATransaction.setDisableActions(!animate)
            CATransaction.setAnimationDuration(PanelMotion.barDuration)
            CATransaction.setAnimationTimingFunction(PanelMotion.caTimingFunction)
            fill.transform = CATransform3DMakeScale(scale, 1, 1)
            fill.opacity = opacity
            fraction = next
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Track { Track(frame: .zero) }
    func updateNSView(_ view: Track, context: Context) {
        let clamped = CGFloat((min(max(fraction, 0), 1) * 100).rounded() / 100)
        view.update(clamped, color: NSColor(tint), reduced: context.environment.accessibilityReduceMotion)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Track, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 10, height: height)
    }
}

struct ProgressBarSegment {
    let fraction: Double
    let color: Color
}

/// Core Animation multi-segment track matching `MiniProgressBar`'s render-server interpolation.
struct SegmentedProgressBar: NSViewRepresentable {
    let segments: [ProgressBarSegment]
    var height: CGFloat = 4.5

    final class Track: NSView {
        private var layers: [CALayer] = []
        private var fractions: [CGFloat]?
        private var colors: [NSColor] = []

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.cornerRadius = bounds.height / 2
            applyLayout(fractions ?? [])
            CATransaction.commit()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColors()
        }

        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
                for (idx, segLayer) in layers.enumerated() where idx < colors.count {
                    segLayer.backgroundColor = colors[idx].cgColor
                }
                CATransaction.commit()
            }
        }

        private func applyLayout(_ values: [CGFloat]) {
            let width = bounds.width
            let height = bounds.height
            guard width > 0, height > 0 else { return }
            let gap: CGFloat = 1
            let activeIndices = values.indices.filter { values[$0] > 0.002 }
            let total = activeIndices.reduce(CGFloat(0)) { $0 + max(0, values[$1]) }
            let scale: CGFloat = total > 1 ? 1 / total : 1
            let lastActive = activeIndices.last
            var x: CGFloat = 0

            for (idx, segLayer) in layers.enumerated() {
                let frac = idx < values.count ? values[idx] : 0
                if frac > 0.002, x < width {
                    let isLast = idx == lastActive
                    let remaining = max(0, width - x)
                    let rawW = width * frac * scale
                    let drawW = min(remaining, max(1.5, rawW - (isLast ? 0 : gap)))
                    segLayer.frame = CGRect(x: x, y: 0, width: drawW, height: height)
                    segLayer.opacity = 1
                    x += drawW + (isLast ? 0 : gap)
                } else {
                    segLayer.frame = CGRect(x: x, y: 0, width: 0, height: height)
                    segLayer.opacity = 0
                }
            }
        }

        func update(_ next: [(CGFloat, NSColor)], reduced: Bool) {
            let nextFractions = next.map(\.0)
            let nextColors = next.map(\.1)

            if layers.count != next.count {
                while layers.count < next.count {
                    let seg = CALayer()
                    layer?.addSublayer(seg)
                    layers.append(seg)
                }
                while layers.count > next.count {
                    layers.removeLast().removeFromSuperlayer()
                }
            }

            let colorsChanged = colors.count != nextColors.count || zip(colors, nextColors).contains { $0 != $1 }
            if colorsChanged {
                colors = nextColors
                updateColors()
            }

            if reduced {
                for seg in layers { seg.removeAllAnimations() }
            }

            guard fractions != nextFractions else { return }
            let animate = fractions != nil && window != nil && bounds.width > 0 && !reduced
            CATransaction.begin()
            CATransaction.setDisableActions(!animate)
            CATransaction.setAnimationDuration(PanelMotion.barDuration)
            CATransaction.setAnimationTimingFunction(PanelMotion.caTimingFunction)
            applyLayout(nextFractions)
            fractions = nextFractions
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Track { Track(frame: .zero) }
    func updateNSView(_ view: Track, context: Context) {
        let mapped = segments.map {
            (CGFloat((min(max($0.fraction, 0), 1) * 200).rounded() / 200), NSColor($0.color))
        }
        view.update(mapped, reduced: context.environment.accessibilityReduceMotion)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Track, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 10, height: height)
    }
}

struct CategorizedMetricPicker: NSViewRepresentable, Equatable {
    let label: String
    @Binding var selection: String
    var includeCores: Bool = true
    var allowedKeys: Set<String>? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.label == rhs.label
            && lhs.selection == rhs.selection
            && lhs.includeCores == rhs.includeCores
            && lhs.allowedKeys == rhs.allowedKeys
    }

    final class PopUpControl: NSPopUpButton, NSMenuDelegate {
        var currentSelection = ""
        var includeCores = true
        var allowedKeys: Set<String>?
        var renderedLang: AppLanguage.Resolved?
        var populated = false
        var onSelect: ((String) -> Void)?

        func configure(label: String, selection: String, includeCores: Bool, allowedKeys: Set<String>?) {
            setAccessibilityLabel(label)
            let lang = L10n.resolved
            let schemaChanged = self.includeCores != includeCores || self.allowedKeys != allowedKeys || self.renderedLang != lang
            self.includeCores = includeCores
            self.allowedKeys = allowedKeys
            self.renderedLang = lang
            self.currentSelection = selection
            if schemaChanged { populated = false }

            if populated, let menu, let existing = menu.items.first(where: { ($0.representedObject as? String) == selection }) {
                if selectedItem !== existing { select(existing) }
                return
            }
            populated = false
            guard let menu else { return }
            let title = MetricFormat.label(selection).name
            if menu.numberOfItems == 1, let only = menu.item(at: 0) {
                if only.title != title { only.title = title }
                only.representedObject = selection
                select(only)
            } else {
                menu.removeAllItems()
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.representedObject = selection
                menu.addItem(item)
                select(item)
            }
            invalidateIntrinsicContentSize()
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            if !populated {
                populateFullMenu(menu)
            }
            for item in menu.items {
                if let key = item.representedObject as? String {
                    item.state = (key == currentSelection) ? .on : .off
                }
            }
            if let match = menu.items.first(where: { ($0.representedObject as? String) == currentSelection }) {
                select(match)
            }
        }

        private func populateFullMenu(_ menu: NSMenu) {
            menu.removeAllItems()
            let baseGroups = TickerMeta.metricGroups(includeCores: includeCores)
            var groups: [MetricGroup] = []
            for g in baseGroups {
                let keys = allowedKeys.map { allowed in g.keys.filter { allowed.contains($0) } } ?? g.keys
                if !keys.isEmpty {
                    groups.append(MetricGroup(id: g.id, title: g.title, icon: g.icon, keys: keys))
                }
            }
            for i in 0..<groups.count {
                if i > 0 { menu.addItem(.separator()) }
                menu.addItem(.sectionHeader(title: groups[i].title))
                for key in groups[i].keys {
                    let item = NSMenuItem(title: MetricFormat.label(key).name, action: nil, keyEquivalent: "")
                    item.representedObject = key
                    menu.addItem(item)
                }
            }
            func inGroups(_ key: String) -> Bool {
                groups.contains { $0.keys.contains(key) }
            }
            var extras: [String] = []
            if let allowedKeys {
                for k in allowedKeys.sorted() where !inGroups(k) { extras.append(k) }
            }
            if !currentSelection.isEmpty && !inGroups(currentSelection) && !extras.contains(currentSelection) {
                extras.append(currentSelection)
            }
            if !extras.isEmpty {
                if !groups.isEmpty { menu.addItem(.separator()) }
                menu.addItem(.sectionHeader(title: L("其他")))
                for key in extras {
                    let item = NSMenuItem(title: MetricFormat.label(key).name, action: nil, keyEquivalent: "")
                    item.representedObject = key
                    menu.addItem(item)
                }
            }
            populated = true
        }

        @objc func handlePick() {
            guard let key = selectedItem?.representedObject as? String, key != currentSelection else { return }
            currentSelection = key
            invalidateIntrinsicContentSize()
            onSelect?(key)
        }
    }

    func makeNSView(context: Context) -> PopUpControl {
        let button = PopUpControl(frame: .zero, pullsDown: false)
        button.controlSize = .regular
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .regular))
        (button.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let menu = NSMenu()
        menu.delegate = button
        button.menu = menu
        button.target = button
        button.action = #selector(PopUpControl.handlePick)
        return button
    }

    func updateNSView(_ button: PopUpControl, context: Context) {
        let binding = $selection
        button.onSelect = { next in binding.wrappedValue = next }
        button.configure(label: label, selection: selection, includeCores: includeCores, allowedKeys: allowedKeys)
    }

    static func dismantleNSView(_ button: PopUpControl, coordinator: ()) {
        button.onSelect = nil
        button.target = nil
        button.menu?.delegate = nil
        button.menu?.removeAllItems()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PopUpControl, context: Context) -> CGSize {
        let intrinsic = nsView.intrinsicContentSize
        let natural = min(220, max(82, intrinsic.width))
        let width: CGFloat
        if let proposed = proposal.width, proposed.isFinite {
            width = min(natural, max(64, proposed))
        } else {
            width = natural
        }
        return CGSize(width: width, height: intrinsic.height)
    }
}

enum ChartCurve {
    /// Monotone cubic Hermite spline (Fritsch–Carlson PCHIP) with weighted harmonic tangents
    /// and strict endpoint clamping, keeping curves smooth without overshoot or jitter on uneven spacing.
    private static func computeTangents(_ points: [CGPoint], dxs: inout [CGFloat]) -> [CGFloat] {
        let n = points.count
        var secants = [CGFloat](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let dx = points[i + 1].x - points[i].x
            dxs[i] = dx
            secants[i] = dx > 0.0001 ? (points[i + 1].y - points[i].y) / dx : 0
        }

        var tangents = [CGFloat](repeating: 0, count: n)
        // Clamped one-sided endpoint slopes
        tangents[0] = secants[0]
        tangents[n - 1] = secants[n - 2]
        if secants[0] * secants[1] <= 0 {
            tangents[0] = 0
        } else {
            let limit = 2 * abs(secants[0])
            if abs(tangents[0]) > limit { tangents[0] = copysign(limit, secants[0]) }
        }
        if secants[n - 2] * secants[n - 3] <= 0 {
            tangents[n - 1] = 0
        } else {
            let limit = 2 * abs(secants[n - 2])
            if abs(tangents[n - 1]) > limit { tangents[n - 1] = copysign(limit, secants[n - 2]) }
        }

        // Weighted harmonic mean at interior points (guarantees C¹ smoothness & monotonicity)
        for i in 1..<(n - 1) {
            let s0 = secants[i - 1], s1 = secants[i]
            if s0 * s1 <= 0 || dxs[i - 1] <= 0.0001 || dxs[i] <= 0.0001 {
                tangents[i] = 0
            } else {
                let w0 = 2 * dxs[i] + dxs[i - 1]
                let w1 = dxs[i] + 2 * dxs[i - 1]
                tangents[i] = (w0 + w1) / (w0 / s0 + w1 / s1)
            }
        }
        return tangents
    }

    static func append(_ points: [CGPoint], baseline: CGFloat, stroke: inout Path, area: inout Path) {
        guard points.count >= 2 else { return }
        let paths = makeCGPaths(points, baseline: baseline, filled: true)
        stroke.addPath(Path(paths.stroke))
        if let fill = paths.area { area.addPath(Path(fill)) }
    }

    static func makeCGPaths(_ points: [CGPoint], baseline: CGFloat, filled: Bool) -> (stroke: CGPath, area: CGPath?) {
        let n = points.count
        let stroke = CGMutablePath()
        guard n >= 2, let first = points.first, let last = points.last else { return (stroke, nil) }
        stroke.move(to: first)

        if n == 2 {
            stroke.addLine(to: last)
        } else {
            var dxs = [CGFloat](repeating: 0, count: n - 1)
            let tangents = computeTangents(points, dxs: &dxs)
            for i in 0..<(n - 1) {
                let a = points[i], b = points[i + 1]
                let dx = dxs[i]
                if dx < 0.5 {
                    stroke.addLine(to: b)
                    continue
                }
                let step = dx / 3
                let loY = min(a.y, b.y)
                let hiY = max(a.y, b.y)
                let c1y = min(max(a.y + step * tangents[i], loY), hiY)
                let c2y = min(max(b.y - step * tangents[i + 1], loY), hiY)
                stroke.addCurve(
                    to: b,
                    control1: CGPoint(x: a.x + step, y: c1y),
                    control2: CGPoint(x: b.x - step, y: c2y)
                )
            }
        }

        guard filled else { return (stroke, nil) }
        let area = stroke.mutableCopy() ?? CGMutablePath()
        area.addLine(to: CGPoint(x: last.x, y: baseline))
        area.addLine(to: CGPoint(x: first.x, y: baseline))
        area.closeSubpath()
        return (stroke, area)
    }
}
