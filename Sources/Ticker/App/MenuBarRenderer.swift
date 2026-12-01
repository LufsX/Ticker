import AppKit

/// AppKit resolves labelColor under the status button's drawing appearance.
enum MenuBarRenderer {
    static let barHeight: CGFloat = 18

    static func render(_ segments: [MenuBarSegment], font: NSFont, scale: CGFloat) -> NSImage? {
        let runs = segments.map { segment in
            let color = segment.rgb.map { rgb in
                NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                        blue: CGFloat(rgb & 255) / 255, alpha: 1)
            } ?? .labelColor
            let text = NSAttributedString(string: segment.text, attributes: [.font: font, .foregroundColor: color])
            let size = text.size()
            return (text: text, size: size, width: ceil(size.width) + CGFloat(segment.sparkWidth), color: color)
        }
        let width = runs.reduce(0) { $0 + $1.width }
        guard width > 0, width * scale <= 16384 else { return nil }
        let size = NSSize(width: width, height: barHeight)
        return NSImage(size: size, flipped: false) { _ in
            var x: CGFloat = 0
            for (s, run) in zip(segments, runs) {
                run.text.draw(at: NSPoint(x: x, y: ((barHeight - run.size.height) / 2).rounded()))
                let heights = s.heights
                if heights.count >= 2 {
                    let path = NSBezierPath()
                    let left = x + ceil(run.size.width) + 1
                    for (i, height) in heights.enumerated() {
                        let point = NSPoint(x: left + CGFloat(i * (s.sparkWidth - 2)) / CGFloat(heights.count - 1),
                                            y: CGFloat(4 + height))
                        if i == 0 { path.move(to: point) } else { path.line(to: point) }
                    }
                    run.color.setStroke(); path.lineWidth = 1; path.stroke()
                }
                x += run.width
            }
            return true
        }
    }
}
