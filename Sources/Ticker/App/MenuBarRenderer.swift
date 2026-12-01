import AppKit

struct MenuBarSegment {
    var text: String
    /// nil means "the system label colour", resolved at draw time.
    var color: NSColor?
}

/// Draws the menu bar title by hand.
///
/// The reason we do not use `button.title`: macOS renders an attributed title in
/// the menu bar's own colour scheme, so per-segment colours (thresholds) are
/// impossible. An NSImage gives us full control and lets us add sparklines later.
enum MenuBarRenderer {
    static let barHeight: CGFloat = 18

    static func render(_ segments: [MenuBarSegment],
                       font: NSFont,
                       scale: CGFloat) -> NSImage? {
        var attributed: [NSAttributedString] = []
        attributed.reserveCapacity(segments.count)
        var widths: [CGFloat] = []
        widths.reserveCapacity(segments.count)
        var total: CGFloat = 0

        for seg in segments where !seg.text.isEmpty {
            let color = seg.color ?? .labelColor
            let s = NSAttributedString(string: seg.text, attributes: [
                .font: font,
                .foregroundColor: color,
            ])
            let w = (s.size().width).rounded(.up)
            attributed.append(s)
            widths.append(w)
            total += w
        }

        guard !attributed.isEmpty, total > 0 else { return nil }
        total = total.rounded(.up)

        let pxW = max(1, Int((total * scale).rounded(.up)))
        let pxH = max(1, Int((barHeight * scale).rounded(.up)))

        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: pxW,
                                         pixelsHigh: pxH,
                                         bitsPerSample: 8,
                                         samplesPerPixel: 4,
                                         hasAlpha: true,
                                         isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: total, height: barHeight)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.shouldAntialias = true

        var x: CGFloat = 0
        for (idx, s) in attributed.enumerated() {
            let h = s.size().height
            let y = ((barHeight - h) / 2).rounded()
            s.draw(at: NSPoint(x: x, y: y))
            x += widths[idx]
        }

        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: NSSize(width: total, height: barHeight))
        image.isTemplate = false
        image.addRepresentation(rep)
        return image
    }
}
