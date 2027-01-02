import AppKit
import SwiftUI

// The live row uses one native control for drawing, keyboard activation, and accessibility.
struct ProcessRowHeader: NSViewRepresentable {
    let item: ProcessDisplayItem
    let model: ProcessesModel
    let expanded: Bool
    let sortColumn: ProcessSortColumn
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
    private static let titleAttrs = MenuBarRenderer.makeTextAttributes(for: titleFont)
    private static let metaAttrs = MenuBarRenderer.makeTextAttributes(for: metaFont)
    private static let primaryAttrs = MenuBarRenderer.makeTextAttributes(for: primaryMetricFont)
    private static let secondaryAttrs = MenuBarRenderer.makeTextAttributes(for: secondaryMetricFont)
    private static let badgeAttrs = MenuBarRenderer.makeTextAttributes(for: badgeFont)
    private static let countBadgeCTAttrs = MenuBarRenderer.makeTextAttributes(for: countBadgeFont)
    private static let ellipsisTitleLine = makeCTLine("…", attrs: titleAttrs)
    private static let ellipsisMetaLine = makeCTLine("…", attrs: metaAttrs)

    private static func makeCTLine(_ text: String, attrs: CFDictionary) -> CTLine {
        let cfStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs)!
        return CTLineCreateWithAttributedString(cfStr)
    }

    private static func width(of line: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    private static func drawCTText(
        _ original: CTLine,
        font: NSFont,
        color: CGColor,
        in ctx: CGContext,
        x: CGFloat,
        topY: CGFloat,
        maxWidth: CGFloat? = nil,
        ellipsis: CTLine? = nil
    ) {
        var line = original
        if let maxWidth {
            if maxWidth <= 0 { return }
            if width(of: line) > maxWidth, let ellipsis,
               let truncated = CTLineCreateTruncatedLine(line, Double(maxWidth), .end, ellipsis) {
                line = truncated
            }
        }
        let baselineY = topY + font.ascender
        ctx.saveGState()
        ctx.setFillColor(color)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
    private static let chevronPath: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -1.9, y: -3.5))
        p.addLine(to: CGPoint(x: 1.8, y: 0))
        p.addLine(to: CGPoint(x: -1.9, y: 3.5))
        return p
    }()

    private struct RenderSignature: Equatable {
        let primaryID: ProcessRow.ID
        let name: String
        let membersCount: Int
        let threads: Int
        let isStopped: Bool
        let nice: Int32
        let cpuTenths: Int
        let cpuBand: Int
        let memoryKey: Int
        let rateKey: Int
        let sortColumn: ProcessSortColumn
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
    private var groupBadge: String?
    private var badgeIsStopped = false
    private var meta = ""
    private var cpu = ""
    private var memory = ""
    private var primaryText = ""
    private var secondaryText = ""
    private var titleLine: CTLine?
    private var titleWidth: CGFloat = 0
    private var badgeLine: CTLine?
    private var badgeWidth: CGFloat = 0
    private var metaLine: CTLine?
    private var primaryLine: CTLine?
    private var primaryWidth: CGFloat = 0
    private var secondaryLine: CTLine?
    private var secondaryWidth: CGFloat = 0
    private var iconBadgeLine: CTLine?
    private var iconBadgeWidth: CGFloat = 0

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
                let color: NSColor
                switch header.sortColumn {
                case .cpu:
                    color = header.cpuBand == 2 ? NSColor.systemRed.withAlphaComponent(0.55)
                        : header.cpuBand == 1 ? NSColor.systemOrange.withAlphaComponent(0.5)
                        : NSColor.controlAccentColor.withAlphaComponent(0.28)
                case .power:
                    color = NSColor.systemOrange.withAlphaComponent(0.45)
                case .diskIO:
                    color = NSColor.systemBlue.withAlphaComponent(0.35)
                case .wakeups:
                    color = NSColor.systemPurple.withAlphaComponent(0.35)
                default:
                    color = NSColor.systemTeal.withAlphaComponent(0.32)
                }
                barLayer.backgroundColor = color.cgColor
            }
            CATransaction.commit()
        }
    }

    private func setHoverVisual(hovered: Bool, animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(PanelMotion.microDuration)
        CATransaction.setAnimationTimingFunction(PanelMotion.caMicroTiming)
        hoverLayer.opacity = hovered ? 0.04 : 0
        chevronLayer.opacity = hovered ? 0.85 : 0.55
        CATransaction.commit()
    }

    override func mouseEntered(with event: NSEvent) {
        guard presentation?.model.isScrolling != true else { return }
        setHoverVisual(hovered: true, animated: !(presentation?.reduced ?? false))
    }

    override func mouseExited(with event: NSEvent) {
        guard hoverLayer.opacity > 0 || chevronLayer.opacity > 0.6 else { return }
        let animated = presentation?.model.isScrolling != true && !(presentation?.reduced ?? false)
        setHoverVisual(hovered: false, animated: animated)
    }

    override func accessibilityLabel() -> String? {
        groupBadge.map { "\(name) \($0)" } ?? name
    }

    override func accessibilityValue() -> Any? {
        "\(meta), CPU \(cpu), \(L("内存")) \(memory)"
    }

    func update(from header: ProcessRowHeader) {
        let item = header.item
        let col = header.sortColumn
        let signature = RenderSignature(
            primaryID: item.primary.id,
            name: item.name,
            membersCount: item.memberCount,
            threads: item.threads,
            isStopped: !item.isGroup && item.primary.isStopped,
            nice: item.isGroup ? 0 : item.primary.nice,
            cpuTenths: header.cpuTenths,
            cpuBand: header.cpuBand,
            memoryKey: header.memoryKey,
            rateKey: item.headerRateKey(for: col),
            sortColumn: col,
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

        var iconChanged = false
        if iconRefresh {
            let nextIcon = header.model.icon(for: item.primary)
            if nextIcon != icon {
                icon = nextIcon
                iconChanged = true
                if case .symbol(let sName, let tint) = nextIcon {
                    symbolImage = ProcessIconCache.shared.symbolImage(name: sName, tint: tint)
                } else {
                    symbolImage = nil
                }
                iconBadgeLine = nil
                iconBadgeWidth = 0
            }
        }

        let sortChanged = prev?.sortColumn != signature.sortColumn
        let barStyleKey: Int = switch col {
        case .cpu: header.cpuBand
        case .power: 6
        case .diskIO: 4
        case .wakeups: 5
        default: 3
        }
        if barStyleKey != lastBarStyleKey {
            lastBarStyleKey = barStyleKey
            updateColors(barOnly: true)
        }
        let visibleBarPercent = header.barPercent >= 3 ? header.barPercent : 0
        if lastBarPercent != visibleBarPercent || identityChanged {
            if header.reduced { barLayer.removeAllAnimations() }
            let significantDelta = sortChanged || abs(visibleBarPercent - lastBarPercent) >= 5
            let animateBar = lastBarPercent >= 0 && !identityChanged && significantDelta && window != nil && bounds.width > 0 && !header.reduced
            let showBar = visibleBarPercent > 0
            let scale = showBar ? CGFloat(visibleBarPercent) / 100 : 0.001
            CATransaction.begin()
            CATransaction.setDisableActions(!animateBar)
            CATransaction.setAnimationDuration(sortChanged ? PanelMotion.standardDuration : PanelMotion.microDuration)
            CATransaction.setAnimationTimingFunction(sortChanged ? PanelMotion.caTimingFunction : PanelMotion.caMicroTiming)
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
            CATransaction.setAnimationTimingFunction(PanelMotion.caTimingFunction)
            chevronLayer.transform = targetTransform
            CATransaction.commit()
            lastExpanded = header.expanded
            setAccessibilityExpanded(header.expanded)
        }

        let metaChanged = identityChanged || prev?.membersCount != signature.membersCount
            || prev?.threads != signature.threads || prev?.nice != signature.nice
        let stoppedChanged = prev?.isStopped != signature.isStopped
        let cpuChanged = prev == nil || prev?.cpuTenths != signature.cpuTenths
        let memChanged = prev == nil || prev?.memoryKey != signature.memoryKey
        let rateChanged = sortChanged || prev?.rateKey != signature.rateKey
        let textChanged = metaChanged || stoppedChanged || cpuChanged || memChanged || rateChanged || prev?.cpuBand != signature.cpuBand

        if identityChanged || prev?.membersCount != signature.membersCount || stoppedChanged {
            if name != item.name {
                name = item.name
                titleLine = nil
            }
            let nextBadge: String? = item.isGroup ? "×\(item.memberCount)" : (signature.isStopped ? L("已暂停") : nil)
            badgeIsStopped = !item.isGroup && signature.isStopped
            if groupBadge != nextBadge {
                groupBadge = nextBadge
                badgeLine = nil
            }
        }
        if metaChanged {
            meta = item.metaSummary
            metaLine = nil
        }
        if cpuChanged {
            cpu = formatProcessCPUTenths(header.cpuTenths)
        }
        if memChanged {
            memory = MetricFormat.display("mem.used", Double(item.memoryBytes))
        }
        let prevPrimary = primaryText
        let prevSecondary = secondaryText
        switch col {
        case .memory:
            primaryText = memory
            if cpuChanged || sortChanged { secondaryText = "\(cpu) CPU" }
        case .power, .diskIO, .wakeups:
            if rateChanged {
                primaryText = col == .power ? formatProcessPower(item.powerWatts)
                    : (col == .diskIO ? formatProcessDiskRate(item.diskIOPerSec) : formatProcessWakeups(item.wakeupsPerSec))
            }
            if cpuChanged || memChanged || sortChanged {
                secondaryText = "\(cpu) · \(memory)"
            }
        default:
            primaryText = cpu
            secondaryText = memory
        }
        if primaryText != prevPrimary { primaryLine = nil }
        if secondaryText != prevSecondary { secondaryLine = nil }
        if textChanged || iconChanged { needsDisplay = true }
    }

    @objc private func press() { presentation?.onPress() }

    func teardown() {
        presentation = nil
        target = nil
        icon = nil
        symbolImage = nil
        titleLine = nil
        badgeLine = nil
        metaLine = nil
        primaryLine = nil
        secondaryLine = nil
        iconBadgeLine = nil
    }

    private static func fillRoundedRect(_ rect: CGRect, radius: CGFloat, color: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setFillColor(color)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let header = presentation, let ctx = NSGraphicsContext.current?.cgContext else { return }
        // Shape lazily on draw so offscreen rows do zero CoreText work, while onscreen rows reuse cached lines.
        let primary: CTLine
        if let cached = primaryLine {
            primary = cached
        } else {
            let line = Self.makeCTLine(primaryText, attrs: Self.primaryAttrs)
            primaryLine = line
            primaryWidth = Self.width(of: line)
            primary = line
        }
        let secondary: CTLine
        if let cached = secondaryLine {
            secondary = cached
        } else {
            let line = Self.makeCTLine(secondaryText, attrs: Self.secondaryAttrs)
            secondaryLine = line
            secondaryWidth = Self.width(of: line)
            secondary = line
        }
        let title: CTLine
        if let cached = titleLine {
            title = cached
        } else {
            let line = Self.makeCTLine(name, attrs: Self.titleAttrs)
            titleLine = line
            titleWidth = Self.width(of: line)
            title = line
        }
        let metaL: CTLine
        if let cached = metaLine {
            metaL = cached
        } else {
            let line = Self.makeCTLine(meta, attrs: Self.metaAttrs)
            metaLine = line
            metaL = line
        }
        let badge: CTLine?
        if let groupBadge {
            if let cached = badgeLine {
                badge = cached
            } else {
                let line = Self.makeCTLine(groupBadge, attrs: Self.countBadgeCTAttrs)
                badgeLine = line
                badgeWidth = ceil(Self.width(of: line)) + 10
                badge = line
            }
        } else {
            badge = nil
        }

        let leading: CGFloat = 9
        let trailing = bounds.width - 9
        let labelX = leading + 26
        let metricRight = trailing - 18
        let metricColW = max(primaryWidth, secondaryWidth)
        let titleMaxWidth = max(0, metricRight - metricColW - 12 - labelX)
        let labelCG = NSColor.labelColor.cgColor
        let secondaryCG = NSColor.secondaryLabelColor.cgColor

        if isHighlighted {
            Self.fillRoundedRect(bounds, radius: 9, color: NSColor.labelColor.withAlphaComponent(0.06).cgColor, in: ctx)
        }

        if let icon { drawIcon(icon, in: NSRect(x: leading, y: 13, width: 18, height: 18), ctx: ctx) }

        let nameSpace = badge == nil ? titleMaxWidth : max(0, titleMaxWidth - badgeWidth - 5)
        Self.drawCTText(title, font: Self.titleFont, color: labelCG,
                        in: ctx, x: labelX, topY: 6.5, maxWidth: nameSpace, ellipsis: Self.ellipsisTitleLine)
        if let badge, nameSpace > 0 {
            let drawnNameW = min(titleWidth, nameSpace)
            let pillRect = NSRect(x: labelX + drawnNameW + 5, y: 7.5, width: badgeWidth, height: 14)
            let pillTint = badgeIsStopped ? NSColor.systemOrange : NSColor.controlAccentColor
            Self.fillRoundedRect(pillRect, radius: 7, color: pillTint.withAlphaComponent(0.14).cgColor, in: ctx)
            Self.drawCTText(badge, font: Self.countBadgeFont, color: pillTint.cgColor,
                            in: ctx, x: pillRect.minX + 5, topY: pillRect.minY + 1)
        }

        Self.drawCTText(metaL, font: Self.metaFont, color: secondaryCG,
                        in: ctx, x: labelX, topY: 24.5, maxWidth: titleMaxWidth, ellipsis: Self.ellipsisMetaLine)

        let col = header.sortColumn
        let cpuColor: NSColor = header.cpuBand == 2 ? .systemRed
            : header.cpuBand == 1 ? .systemOrange
            : (col == .cpu || col == .name || col == .pid ? .labelColor : .secondaryLabelColor)
        let primaryColor: NSColor
        let secondaryColor: NSColor
        switch col {
        case .memory:
            primaryColor = .labelColor
            secondaryColor = cpuColor
        case .power, .diskIO, .wakeups:
            primaryColor = primaryText == "—" ? .tertiaryLabelColor : (col == .power && header.item.powerWatts >= 1.0 ? .systemOrange : .labelColor)
            secondaryColor = .secondaryLabelColor
        default:
            primaryColor = cpuColor
            secondaryColor = .secondaryLabelColor
        }

        Self.drawCTText(primary, font: Self.primaryMetricFont,
                        color: primaryColor.cgColor, in: ctx, x: metricRight - primaryWidth, topY: 6.5)
        Self.drawCTText(secondary, font: Self.secondaryMetricFont,
                        color: secondaryColor.cgColor, in: ctx, x: metricRight - secondaryWidth, topY: 24.5)
    }

    private func drawIcon(_ icon: ProcessIcon, in rect: NSRect, ctx: CGContext) {
        switch icon {
        case .image(let image):
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        case .symbol(_, let tint):
            let color = NSColor(tint)
            Self.fillRoundedRect(rect, radius: 4.5, color: color.withAlphaComponent(0.16).cgColor, in: ctx)
            symbolImage?.draw(in: rect.insetBy(dx: 4, dy: 4), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        case .badge(let text, let tint, _):
            let color = NSColor(tint)
            Self.fillRoundedRect(rect, radius: 4.5, color: color.withAlphaComponent(0.16).cgColor, in: ctx)
            let line: CTLine
            if let cached = iconBadgeLine {
                line = cached
            } else {
                let created = Self.makeCTLine(text, attrs: Self.badgeAttrs)
                iconBadgeLine = created
                iconBadgeWidth = Self.width(of: created)
                line = created
            }
            Self.drawCTText(line, font: Self.badgeFont, color: color.cgColor,
                            in: ctx, x: rect.midX - iconBadgeWidth / 2, topY: rect.minY + 3.5)
        }
    }
}
