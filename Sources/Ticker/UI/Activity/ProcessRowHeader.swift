import AppKit
import SwiftUI

// The live row uses one native control for drawing, keyboard activation, and accessibility.
struct ProcessRowHeader: NSViewRepresentable {
    let item: ProcessDisplayItem
    let model: ProcessesModel
    let expanded: Bool
    let sort: ProcessSort
    let barPercent: Int
    let cpuTenths: Int
    let cpuBand: Int
    let memoryKey: Int
    let iconRevision: Int
    let reduced: Bool
    let onPress: () -> Void

    func makeNSView(context: Context) -> ProcessHeaderButton {
        ProcessHeaderButton(frame: .zero)
    }

    func updateNSView(_ button: ProcessHeaderButton, context: Context) {
        button.update(from: self)
    }

    static func dismantleNSView(_ button: ProcessHeaderButton, coordinator: ()) {
        button.teardown()
    }
}

final class ProcessHeaderButton: NSButton {
    private static let titleFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    private static let metaFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private static let primaryMetricFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    private static let secondaryMetricFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
    private static let badgeFont = NSFont.systemFont(ofSize: 8.5, weight: .bold)
    private static let countBadgeFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
    private static let nameStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()
    private static let titleMeasureAttrs: [NSAttributedString.Key: Any] = [.font: titleFont]
    private static let primaryMeasureAttrs: [NSAttributedString.Key: Any] = [.font: primaryMetricFont]
    private static let secondaryMeasureAttrs: [NSAttributedString.Key: Any] = [.font: secondaryMetricFont]
    private static let titleDrawAttrs: [NSAttributedString.Key: Any] = [
        .font: titleFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: nameStyle
    ]
    private static let metaDrawAttrs: [NSAttributedString.Key: Any] = [
        .font: metaFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: nameStyle
    ]
    private static let countBadgeAttrs: [NSAttributedString.Key: Any] = [
        .font: countBadgeFont, .foregroundColor: NSColor.controlAccentColor
    ]
    private static let chevronPath: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -1.9, y: -3.5))
        p.addLine(to: CGPoint(x: 1.8, y: 0))
        p.addLine(to: CGPoint(x: -1.9, y: 3.5))
        return p
    }()
    private static let chevronTiming = PanelMotion.caTimingFunction
    private static let barTiming = PanelMotion.caTimingFunction

    private struct RenderSignature: Equatable {
        let primaryID: ProcessRow.ID
        let name: String
        let membersCount: Int
        let threads: Int
        let cpuTenths: Int
        let cpuBand: Int
        let memoryKey: Int
        let sort: ProcessSort
        let barPercent: Int
        let expanded: Bool
        let iconRevision: Int
    }

    private let hoverLayer = CALayer()
    private let barLayer = CALayer()
    private let chevronLayer = CAShapeLayer()
    private var presentation: ProcessRowHeader?
    private var lastSignature: RenderSignature?
    private var lastExpanded: Bool?
    private var lastLayoutSize: CGSize = .zero
    private var lastBarPercent = -1
    private var lastBarStyleKey = -1
    private var icon: ProcessIcon?
    private var symbolImage: NSImage?
    private var name = ""
    private var nameWidth: CGFloat = 0
    private var groupBadge: String?
    private var badgeWidth: CGFloat = 0
    private var meta = ""
    private var cpu = ""
    private var memory = ""
    private var primaryText = ""
    private var secondaryText = ""
    private var primaryWidth: CGFloat = 0
    private var secondaryWidth: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isBordered = false
        target = self
        action = #selector(press)
        focusRingType = .default
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        ))

        layer?.masksToBounds = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous

        hoverLayer.cornerRadius = 9
        hoverLayer.cornerCurve = .continuous
        hoverLayer.opacity = 0
        hoverLayer.zPosition = -1
        layer?.addSublayer(hoverLayer)

        barLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
        barLayer.opacity = 0
        layer?.addSublayer(barLayer)

        chevronLayer.path = Self.chevronPath
        chevronLayer.fillColor = nil
        chevronLayer.lineWidth = 1.45
        chevronLayer.lineCap = .round
        chevronLayer.lineJoin = .round
        chevronLayer.bounds = CGRect(x: -5, y: -5, width: 10, height: 10)
        chevronLayer.opacity = 0.55
        layer?.addSublayer(chevronLayer)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { updateColors() }
    }

    override func layout() {
        super.layout()
        guard bounds.size != lastLayoutSize else { return }
        lastLayoutSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.frame = bounds
        barLayer.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: 2)
        barLayer.position = CGPoint(x: 0, y: bounds.height - 1)
        chevronLayer.position = CGPoint(x: bounds.width - 13, y: bounds.midY)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors(barOnly: Bool = false) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if !barOnly {
                hoverLayer.backgroundColor = NSColor.labelColor.cgColor
                chevronLayer.strokeColor = NSColor.labelColor.cgColor
            }
            if let header = presentation {
                let color: NSColor = header.sort != .cpu
                    ? NSColor.systemTeal.withAlphaComponent(0.32)
                    : (header.cpuBand == 2 ? NSColor.systemRed.withAlphaComponent(0.55)
                        : header.cpuBand == 1 ? NSColor.systemOrange.withAlphaComponent(0.5)
                        : NSColor.controlAccentColor.withAlphaComponent(0.28))
                barLayer.backgroundColor = color.cgColor
            }
            CATransaction.commit()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard presentation?.model.isScrolling != true else { return }
        let reduced = presentation?.reduced ?? false
        CATransaction.begin()
        CATransaction.setDisableActions(reduced)
        CATransaction.setAnimationDuration(PanelMotion.microDuration)
        CATransaction.setAnimationTimingFunction(PanelMotion.caMicroTiming)
        hoverLayer.opacity = 0.04
        chevronLayer.opacity = 0.85
        CATransaction.commit()
    }

    override func mouseExited(with event: NSEvent) {
        let scrolling = presentation?.model.isScrolling == true
        let reduced = scrolling || (presentation?.reduced ?? false)
        CATransaction.begin()
        CATransaction.setDisableActions(reduced)
        CATransaction.setAnimationDuration(PanelMotion.microDuration)
        CATransaction.setAnimationTimingFunction(PanelMotion.caMicroTiming)
        hoverLayer.opacity = 0
        chevronLayer.opacity = 0.55
        CATransaction.commit()
    }

    func update(from header: ProcessRowHeader) {
        let item = header.item
        let signature = RenderSignature(
            primaryID: item.primary.id,
            name: item.name,
            membersCount: item.memberCount,
            threads: item.threads,
            cpuTenths: header.cpuTenths,
            cpuBand: header.cpuBand,
            memoryKey: header.memoryKey,
            sort: header.sort,
            barPercent: header.barPercent,
            expanded: header.expanded,
            iconRevision: header.iconRevision
        )
        let prev = lastSignature
        let identityChanged = prev?.primaryID != signature.primaryID || prev?.name != signature.name
        let iconRefresh = identityChanged || prev?.iconRevision != signature.iconRevision
        presentation = header
        guard signature != prev else { return }
        lastSignature = signature

        if iconRefresh {
            icon = header.model.icon(for: item.primary)
            if case .symbol(let sName, let tint)? = icon {
                symbolImage = ProcessIconCache.shared.symbolImage(name: sName, tint: tint)
            } else {
                symbolImage = nil
            }
        }

        let barStyleKey = header.sort == .cpu ? header.cpuBand : 3
        if barStyleKey != lastBarStyleKey {
            lastBarStyleKey = barStyleKey
            updateColors(barOnly: true)
        }
        let visibleBarPercent = header.barPercent >= 3 ? header.barPercent : 0
        if lastBarPercent != visibleBarPercent || identityChanged {
            if header.reduced { barLayer.removeAllAnimations() }
            let animateBar = lastBarPercent >= 0 && !identityChanged && window != nil && bounds.width > 0 && !header.reduced
            let showBar = visibleBarPercent > 0
            let scale = showBar ? CGFloat(visibleBarPercent) / 100 : 0.001
            CATransaction.begin()
            CATransaction.setDisableActions(!animateBar)
            CATransaction.setAnimationDuration(PanelMotion.standardDuration)
            CATransaction.setAnimationTimingFunction(Self.barTiming)
            barLayer.transform = CATransform3DMakeScale(scale, 1, 1)
            barLayer.opacity = showBar ? 1 : 0
            CATransaction.commit()
            lastBarPercent = visibleBarPercent
        }

        let targetTransform = header.expanded ? CATransform3DMakeRotation(.pi / 2, 0, 0, 1) : CATransform3DIdentity
        if lastExpanded != header.expanded || identityChanged {
            let animate = lastExpanded != nil && !identityChanged && window != nil && !header.reduced
            CATransaction.begin()
            CATransaction.setDisableActions(!animate)
            CATransaction.setAnimationDuration(PanelMotion.standardDuration)
            CATransaction.setAnimationTimingFunction(Self.chevronTiming)
            chevronLayer.transform = targetTransform
            CATransaction.commit()
            lastExpanded = header.expanded
            setAccessibilityExpanded(header.expanded)
        }

        let metaChanged = identityChanged || prev?.membersCount != signature.membersCount || prev?.threads != signature.threads
        let cpuChanged = prev == nil || prev?.cpuTenths != signature.cpuTenths
        let memChanged = prev == nil || prev?.memoryKey != signature.memoryKey
        let textChanged = identityChanged || metaChanged || cpuChanged || memChanged || prev?.sort != signature.sort || prev?.cpuBand != signature.cpuBand

        if identityChanged || prev?.membersCount != signature.membersCount {
            name = item.name
            groupBadge = item.isGroup ? "×\(item.memberCount)" : nil
            if let groupBadge {
                nameWidth = (name as NSString).size(withAttributes: Self.titleMeasureAttrs).width
                badgeWidth = ceil((groupBadge as NSString).size(withAttributes: Self.countBadgeAttrs).width) + 10
            }
            setAccessibilityLabel(groupBadge.map { "\(name) \($0)" } ?? name)
        }
        if metaChanged {
            meta = item.isGroup ? L("%d 个实例 · %d 线程", item.memberCount, item.threads)
                : L("PID %d · %d 线程", Int(item.primary.pid), item.threads)
        }
        if cpuChanged {
            let value = header.cpuTenths
            cpu = value >= 1000 ? "\(value / 10)%" : "\(value / 10).\(value % 10)%"
        }
        if memChanged {
            memory = MetricFormat.display("mem.used", Double(item.memoryBytes))
        }
        if cpuChanged || memChanged || prev?.sort != signature.sort {
            let memoryFirst = header.sort == .memory
            let primary = memoryFirst ? memory : cpu
            let secondary = memoryFirst ? "\(cpu) CPU" : memory
            if primaryText != primary {
                primaryText = primary
                primaryWidth = (primary as NSString).size(withAttributes: Self.primaryMeasureAttrs).width
            }
            if secondaryText != secondary {
                secondaryText = secondary
                secondaryWidth = (secondary as NSString).size(withAttributes: Self.secondaryMeasureAttrs).width
            }
        }
        if metaChanged || cpuChanged || memChanged {
            setAccessibilityValue("\(meta), CPU \(cpu), \(L("内存")) \(memory)")
        }
        if textChanged { needsDisplay = true }
    }

    @objc private func press() { presentation?.onPress() }

    func teardown() {
        presentation = nil
        target = nil
        icon = nil
        symbolImage = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let header = presentation else { return }
        let leading: CGFloat = 9
        let trailing = bounds.width - 9
        let labelX = leading + 26
        let metricRight = trailing - 18
        let memoryFirst = header.sort == .memory
        let metricColW = max(primaryWidth, secondaryWidth)
        let titleMaxWidth = max(0, metricRight - metricColW - 12 - labelX)

        if isHighlighted {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        }

        if let icon { drawIcon(icon, in: NSRect(x: leading, y: 13, width: 18, height: 18)) }

        if let badge = groupBadge {
            let nameSpace = max(0, titleMaxWidth - badgeWidth - 5)
            let drawnNameW = min(nameWidth, nameSpace)
            (name as NSString).draw(in: NSRect(x: labelX, y: 6.5, width: nameSpace, height: 16), withAttributes: Self.titleDrawAttrs)
            if nameSpace > 0 {
                let pillRect = NSRect(x: labelX + drawnNameW + 5, y: 7.5, width: badgeWidth, height: 14)
                NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
                NSBezierPath(roundedRect: pillRect, xRadius: 7, yRadius: 7).fill()
                (badge as NSString).draw(at: NSPoint(x: pillRect.minX + 5, y: pillRect.minY + 1), withAttributes: Self.countBadgeAttrs)
            }
        } else {
            (name as NSString).draw(in: NSRect(x: labelX, y: 6.5, width: titleMaxWidth, height: 16), withAttributes: Self.titleDrawAttrs)
        }

        (meta as NSString).draw(in: NSRect(x: labelX, y: 24.5, width: titleMaxWidth, height: 13), withAttributes: Self.metaDrawAttrs)

        let cpuColor: NSColor = header.cpuBand == 2 ? .systemRed
            : header.cpuBand == 1 ? .systemOrange
            : (memoryFirst ? .secondaryLabelColor : .labelColor)
        let primaryColor: NSColor = memoryFirst ? .labelColor : cpuColor
        let secondaryColor: NSColor = memoryFirst ? cpuColor : .secondaryLabelColor

        drawMetricText(primaryText, primary: true, color: primaryColor,
                       at: NSPoint(x: metricRight - primaryWidth, y: 6.5))
        drawMetricText(secondaryText, primary: false, color: secondaryColor,
                       at: NSPoint(x: metricRight - secondaryWidth, y: 24.5))
    }

    private static let primaryLabelAttrs: [NSAttributedString.Key: Any] = [.font: primaryMetricFont, .foregroundColor: NSColor.labelColor]
    private static let primaryOrangeAttrs: [NSAttributedString.Key: Any] = [.font: primaryMetricFont, .foregroundColor: NSColor.systemOrange]
    private static let primaryRedAttrs: [NSAttributedString.Key: Any] = [.font: primaryMetricFont, .foregroundColor: NSColor.systemRed]
    private static let secondaryMutedAttrs: [NSAttributedString.Key: Any] = [.font: secondaryMetricFont, .foregroundColor: NSColor.secondaryLabelColor]
    private static let secondaryOrangeAttrs: [NSAttributedString.Key: Any] = [.font: secondaryMetricFont, .foregroundColor: NSColor.systemOrange]
    private static let secondaryRedAttrs: [NSAttributedString.Key: Any] = [.font: secondaryMetricFont, .foregroundColor: NSColor.systemRed]
    private static let badgeMeasureAttrs: [NSAttributedString.Key: Any] = [.font: badgeFont]

    private func drawMetricText(_ text: String, primary: Bool, color: NSColor, at point: NSPoint) {
        let attrs: [NSAttributedString.Key: Any]
        if primary {
            attrs = color === NSColor.systemRed ? Self.primaryRedAttrs
                : color === NSColor.systemOrange ? Self.primaryOrangeAttrs
                : Self.primaryLabelAttrs
        } else {
            attrs = color === NSColor.systemRed ? Self.secondaryRedAttrs
                : color === NSColor.systemOrange ? Self.secondaryOrangeAttrs
                : Self.secondaryMutedAttrs
        }
        (text as NSString).draw(at: point, withAttributes: attrs)
    }

    private func drawIcon(_ icon: ProcessIcon, in rect: NSRect) {
        switch icon {
        case .image(let image):
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        case .symbol(_, let tint):
            let color = NSColor(tint)
            drawIconBackground(color, in: rect)
            symbolImage?.draw(in: rect.insetBy(dx: 4, dy: 4), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        case .badge(let text, let tint, _):
            let color = NSColor(tint)
            drawIconBackground(color, in: rect)
            let width = (text as NSString).size(withAttributes: Self.badgeMeasureAttrs).width
            (text as NSString).draw(at: NSPoint(x: rect.midX - width / 2, y: rect.minY + 3.5),
                                    withAttributes: [.font: Self.badgeFont, .foregroundColor: color])
        }
    }

    private func drawIconBackground(_ color: NSColor, in rect: NSRect) {
        color.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 4.5, yRadius: 4.5).fill()
    }
}
