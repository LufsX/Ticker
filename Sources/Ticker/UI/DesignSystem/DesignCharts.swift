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
        private var fractions: [CGFloat] = []
        private var hasBaseline = false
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
            applyLayout(fractions)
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
            var total: CGFloat = 0
            var lastActive: Int?
            for idx in values.indices where values[idx] > 0.002 {
                total += values[idx]
                lastActive = idx
            }
            let scale: CGFloat = total > 1 ? 1 / total : 1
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

        func update(_ segments: [ProgressBarSegment], reduced: Bool) {
            let count = segments.count
            if layers.count != count {
                while layers.count < count {
                    let seg = CALayer()
                    layer?.addSublayer(seg)
                    layers.append(seg)
                }
                while layers.count > count {
                    layers.removeLast().removeFromSuperlayer()
                }
            }

            var colorsChanged = colors.count != count
            var fractionsChanged = !hasBaseline || fractions.count != count
            for i in 0..<count {
                let q = CGFloat((min(max(segments[i].fraction, 0), 1) * 200).rounded() / 200)
                if !fractionsChanged && fractions[i] != q { fractionsChanged = true }
                let nsColor = NSColor(segments[i].color)
                if !colorsChanged && colors[i] != nsColor { colorsChanged = true }
            }

            if colorsChanged {
                colors.removeAll(keepingCapacity: true)
                colors.reserveCapacity(count)
                for seg in segments { colors.append(NSColor(seg.color)) }
                updateColors()
            }

            if reduced {
                for seg in layers { seg.removeAllAnimations() }
            }

            guard fractionsChanged else { return }
            let animate = hasBaseline && window != nil && bounds.width > 0 && !reduced
            fractions.removeAll(keepingCapacity: true)
            fractions.reserveCapacity(count)
            for seg in segments {
                fractions.append(CGFloat((min(max(seg.fraction, 0), 1) * 200).rounded() / 200))
            }
            hasBaseline = true
            CATransaction.begin()
            CATransaction.setDisableActions(!animate)
            CATransaction.setAnimationDuration(PanelMotion.barDuration)
            CATransaction.setAnimationTimingFunction(PanelMotion.caTimingFunction)
            applyLayout(fractions)
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Track { Track(frame: .zero) }
    func updateNSView(_ view: Track, context: Context) {
        view.update(segments, reduced: context.environment.accessibilityReduceMotion)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Track, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 10, height: height)
    }
}

final class LazyPopUpButton: NSPopUpButton, NSMenuDelegate {
    var currentSelection = ""
    var schemaTag: AnyHashable?
    var populated = false
    var onSelect: ((String) -> Void)?
    var populate: ((NSMenu) -> Void)?

    static func makeConfigured() -> LazyPopUpButton {
        let button = LazyPopUpButton(frame: .zero, pullsDown: false)
        button.controlSize = .regular
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .regular))
        (button.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let menu = NSMenu()
        menu.delegate = button
        button.menu = menu
        button.target = button
        button.action = #selector(handlePick)
        return button
    }

    func updateClosedSelection(label: String, selection: String, title: String, tag: AnyHashable) {
        setAccessibilityLabel(label)
        let schemaChanged = schemaTag != tag
        schemaTag = tag
        currentSelection = selection
        if schemaChanged { populated = false }

        if populated, let menu, let existing = menu.items.first(where: { ($0.representedObject as? String) == selection }) {
            if selectedItem !== existing { select(existing) }
            return
        }
        populated = false
        guard let menu else { return }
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
            menu.removeAllItems()
            populate?(menu)
            populated = true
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

    @objc private func handlePick() {
        guard let key = selectedItem?.representedObject as? String, key != currentSelection else { return }
        currentSelection = key
        invalidateIntrinsicContentSize()
        onSelect?(key)
    }

    func dismantle() {
        onSelect = nil
        populate = nil
        target = nil
        menu?.delegate = nil
        menu?.removeAllItems()
    }

    func fittedSize(proposal: ProposedViewSize, minWidth: CGFloat, maxWidth: CGFloat) -> CGSize {
        let intrinsic = intrinsicContentSize
        let natural = min(maxWidth, max(minWidth, intrinsic.width))
        let width: CGFloat
        if let proposed = proposal.width, proposed.isFinite {
            width = min(natural, max(64, proposed))
        } else {
            width = natural
        }
        return CGSize(width: width, height: intrinsic.height)
    }
}

struct CategorizedMetricPicker: NSViewRepresentable, Equatable {
    let label: String
    @Binding var selection: String
    var includeCores: Bool = true
    var allowedKeys: Set<String>? = nil

    private struct Schema: Hashable {
        let includeCores: Bool
        let allowedKeys: Set<String>?
        let lang: AppLanguage.Resolved
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.label == rhs.label
            && lhs.selection == rhs.selection
            && lhs.includeCores == rhs.includeCores
            && lhs.allowedKeys == rhs.allowedKeys
    }

    @inline(never)
    private static func populateFullMenu(_ menu: NSMenu, includeCores: Bool, allowedKeys: Set<String>?, currentSelection: String) {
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
    }

    func makeNSView(context: Context) -> LazyPopUpButton {
        LazyPopUpButton.makeConfigured()
    }

    func updateNSView(_ button: LazyPopUpButton, context: Context) {
        let binding = $selection
        let inc = includeCores
        let allowed = allowedKeys
        let sel = selection
        button.onSelect = { next in binding.wrappedValue = next }
        button.populate = { menu in
            Self.populateFullMenu(menu, includeCores: inc, allowedKeys: allowed, currentSelection: sel)
        }
        button.updateClosedSelection(
            label: label,
            selection: selection,
            title: MetricFormat.label(selection).name,
            tag: Schema(includeCores: inc, allowedKeys: allowed, lang: L10n.resolved)
        )
    }

    static func dismantleNSView(_ button: LazyPopUpButton, coordinator: ()) {
        button.dismantle()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LazyPopUpButton, context: Context) -> CGSize {
        nsView.fittedSize(proposal: proposal, minWidth: 82, maxWidth: 220)
    }
}

enum ChartCurve {
    private static func edge(_ a: CGPoint, _ b: CGPoint) -> (width: CGFloat, slope: CGFloat) {
        let width = b.x - a.x
        return (width, width > 0.0001 ? (b.y - a.y) / width : 0)
    }

    // Weighted harmonic tangent at an interior point of the monotone cubic spline.
    private static func tangent(
        left: (width: CGFloat, slope: CGFloat), right: (width: CGFloat, slope: CGFloat)
    ) -> CGFloat {
        guard left.slope * right.slope > 0, left.width > 0.0001, right.width > 0.0001 else { return 0 }
        let w0 = 2 * right.width + left.width
        let w1 = right.width + 2 * left.width
        return (w0 + w1) / (w0 / left.slope + w1 / right.slope)
    }

    @inline(never)
    private static func traceSpline(
        _ range: Range<Int>, point: (Int) -> CGPoint,
        move: (CGPoint) -> Void,
        line: (CGPoint) -> Void,
        curve: (CGPoint, CGPoint, CGPoint) -> Void
    ) {
        guard range.count >= 2 else { return }
        let start = range.lowerBound, end = range.upperBound
        var a = point(start), b = point(start + 1)
        move(a)
        if range.count == 2 { line(b); return }
        var c = point(start + 2)
        var left = edge(a, b)
        var right = edge(b, c)
        var startSlope = left.slope * right.slope <= 0 ? 0 : left.slope
        for i in start..<(end - 1) {
            var following = c
            let dx = left.width
            let endSlope: CGFloat
            if i < end - 2 {
                endSlope = tangent(left: left, right: right)
                let previousSlope = left.slope
                left = right
                if i + 3 < end {
                    following = point(i + 3)
                    right = edge(c, following)
                }
                else if previousSlope * right.slope <= 0 { right.slope = 0 }
            } else {
                endSlope = right.slope
            }
            defer {
                startSlope = endSlope
                a = b
                b = c
                c = following
            }
            if dx < 0.5 {
                line(b)
                continue
            }
            let step = dx / 3
            let loY = min(a.y, b.y)
            let hiY = max(a.y, b.y)
            let c1y = min(max(a.y + step * startSlope, loY), hiY)
            let c2y = min(max(b.y - step * endSlope, loY), hiY)
            curve(b, CGPoint(x: a.x + step, y: c1y), CGPoint(x: b.x - step, y: c2y))
        }
    }

    /// Builds smooth monotone cubic Hermite curves directly into SwiftUI `Path`s,
    /// avoiding CGMutablePath -> Path -> addPath double copies on every sparkline tick.
    static func append(_ points: [CGPoint], baseline: CGFloat, stroke: inout Path, area: inout Path) {
        append(points.indices, point: { points[$0] }, baseline: baseline, stroke: &stroke, area: &area)
    }

    @inline(never)
    static func append(_ range: Range<Int>, point: (Int) -> CGPoint, baseline: CGFloat, stroke: inout Path, area: inout Path) {
        guard range.count >= 2 else { return }
        let first = point(range.lowerBound), last = point(range.upperBound - 1)
        traceSpline(
            range, point: point,
            move: { stroke.move(to: $0); area.move(to: $0) },
            line: { stroke.addLine(to: $0); area.addLine(to: $0) },
            curve: { to, c1, c2 in
                stroke.addCurve(to: to, control1: c1, control2: c2)
                area.addCurve(to: to, control1: c1, control2: c2)
            }
        )
        area.addLine(to: CGPoint(x: last.x, y: baseline))
        area.addLine(to: CGPoint(x: first.x, y: baseline))
        area.closeSubpath()
    }

    @inline(never)
    static func appendStroke(_ points: [CGPoint], to path: inout Path) {
        traceSpline(
            points.indices, point: { points[$0] },
            move: { path.move(to: $0) },
            line: { path.addLine(to: $0) },
            curve: { to, c1, c2 in path.addCurve(to: to, control1: c1, control2: c2) }
        )
    }

    static func makeCGPaths(_ points: [CGPoint], baseline: CGFloat, filled: Bool) -> (stroke: CGPath, area: CGPath?) {
        let stroke = CGMutablePath()
        guard points.count >= 2, let first = points.first, let last = points.last else { return (stroke, nil) }
        traceSpline(
            points.indices, point: { points[$0] },
            move: { stroke.move(to: $0) },
            line: { stroke.addLine(to: $0) },
            curve: { to, c1, c2 in stroke.addCurve(to: to, control1: c1, control2: c2) }
        )
        guard filled else { return (stroke, nil) }
        let area = CGMutablePath()
        area.addPath(stroke)
        area.addLine(to: CGPoint(x: last.x, y: baseline))
        area.addLine(to: CGPoint(x: first.x, y: baseline))
        area.closeSubpath()
        return (stroke, area)
    }
}
