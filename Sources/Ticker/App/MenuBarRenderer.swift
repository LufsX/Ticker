import AppKit
import CoreText

/// Column geometry depends only on the configuration. Live samples draw inside those bounds.
final class MenuBarRenderer {
    private struct Row {
        let index: Int, font: NSFont, sampleWidth: CGFloat, spark: CGFloat
    }
    private struct Column {
        let rows: [Row], caption: String?, captionFont: NSFont, width: CGFloat, leadingInset: CGFloat
    }
    private struct GlyphRun {
        let text: String, line: CTLine, width: CGFloat
    }
    // Each slot has one font for this renderer's lifetime. Retain only its last reading.
    private var runs: [Int: GlyphRun] = [:]

    private func glyphs(_ text: String, font: NSFont, slot: Int) -> GlyphRun {
        if let cached = runs[slot], cached.text == text { return cached }
        let string = NSAttributedString(string: text, attributes: [.font: font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
        let line = CTLineCreateWithAttributedString(string)
        let run = GlyphRun(text: text, line: line, width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        runs[slot] = run
        return run
    }
    static let barHeight: CGFloat = 22
    private let columns: [Column]
    private let stacked: Bool, separator: String, gap: CGFloat, labelFont: NSFont
    let width: CGFloat
    init(_ config: Config.Menu) {
        let double = config.layout == "stacked"
        stacked = double
        func font(_ name: String, _ size: CGFloat) -> NSFont {
            switch name {
            case "System-Regular": return .monospacedDigitSystemFont(ofSize: size, weight: .regular)
            case "System-Bold": return .monospacedDigitSystemFont(ofSize: size, weight: .bold)
            default: return NSFont(name: name, size: size)
                    ?? NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size)
                    ?? .monospacedDigitSystemFont(ofSize: size, weight: .regular)
            }
        }
        labelFont = font(config.font.name, 7)
        separator = config.separator.trimmingCharacters(in: .whitespaces)
        let separatorWidth = (separator as NSString).size(withAttributes: [.font: labelFont]).width
        let dividerWidth = separator == "|" ? 1 : ceil(separatorWidth)
        gap = CGFloat(config.itemSpacing) + (separator.isEmpty && !config.separator.isEmpty ? 1 : dividerWidth)
        let items = config.items.filter { ConfigFile.isKnownMetric($0.metric) }
        func row(_ i: Int, paired: Bool, captioned: Bool) -> Row {
            let item = items[i], key = item.metric
            let size = item.fontSize ?? config.font.size
            let limit: CGFloat = paired ? (item.fontSize == nil ? 9 : 10) : captioned ? 12 : 16
            let font = font(item.fontName ?? config.font.name, min(size, limit))
            let unit = MetricFormat.parts(key, 1e6, displayUnit: item.unit).1
            let example: String
            if MetricFormat.isNetworkRate(key) { example = "88.8" }
            else if key.hasPrefix("disk.") || key.hasPrefix("mem.") && !["mem.pct", "mem.pressure"].contains(key) || key.hasPrefix("swap.") { example = "888.8" }
            else if key == "mem.pressure" { example = "warning" }
            else if key.hasPrefix("temp.") { example = double ? "888" : "888.8" }
            else if unit == "W" { example = "88.88" }
            else if unit == "GHz" { example = "8.88" }
            else if unit == "mW" || unit == "MHz" || key.hasPrefix("fan.") { example = "8888" }
            else { example = "888" }
            let rate = ["net.up", "net.down", "disk.io", "disk.read", "disk.write"].contains(key)
            let implicit = rate && !item.displayTemplate.contains("{u}") && !item.displayTemplate.contains("/s")
            var sample = item.displayTemplate.replacingOccurrences(of: "{u}", with: unit)
            for token in ["{v}", "{min}", "{max}"] {
                sample = sample.replacingOccurrences(of: token, with: example + (implicit ? " " + unit : ""))
            }
            let w = ceil((sample as NSString).size(withAttributes: [.font: font]).width)
            return Row(index: i, font: font, sampleWidth: w, spark: item.sparkline == true ? CGFloat((item.sparkWidth ?? 24).rounded()) : 0)
        }
        var layout: [Column] = [], i = 0
        while i < items.count {
            let metric = items[i].metric
            let pair = double && MetricFormat.isNetworkRate(metric) && i + 1 < items.count
                && MetricFormat.isNetworkRate(items[i+1].metric) && items[i+1].metric != metric
                && (items[i].label ?? "").isEmpty && (items[i+1].label ?? "").isEmpty
            let caption = double && !pair ? (items[i].label ?? MetricFormat.label(metric).caption) : ""
            let rows = pair ? [row(i, paired: true, captioned: false), row(i+1, paired: true, captioned: false)]
                            : [row(i, paired: false, captioned: !caption.isEmpty)]
            let captionFont = font(items[i].fontName ?? config.font.name, 7)
            let labelWidth = (caption as NSString).size(withAttributes: [.font: captionFont]).width
            // Paired rows are leading-aligned, unlike centered columns which have natural side breathing room.
            // Reserve a small leading inset after a separator so ↑/↓ arrows never crowd the divider.
            let leadingInset: CGFloat = pair && !layout.isEmpty ? 3.5 : 0
            layout.append(Column(rows: rows, caption: caption.isEmpty ? nil : caption, captionFont: captionFont,
                                 width: leadingInset + max(ceil(labelWidth), rows.map { $0.sampleWidth + $0.spark }.max() ?? 0),
                                 leadingInset: leadingInset))
            i += rows.count
        }
        columns = layout
        width = max(12, layout.reduce(0) { $0 + $1.width } + CGFloat(max(0, layout.count - 1)) * gap)
    }

    func render(_ segments: [MenuBarSegment], scale: CGFloat) -> NSImage? {
        guard width * scale <= 16384 else { return nil }
        return NSImage(size: NSSize(width: width, height: Self.barHeight), flipped: false) { [self] _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.textMatrix = .identity
            func draw(_ string: String, slot: Int = 0, font: NSFont, color: NSColor, x: CGFloat, midY: CGFloat, room: CGFloat, leading: Bool = false) {
                guard !string.isEmpty else { return }
                let run = glyphs(string, font: font, slot: slot)
                let fit = min(1, room / max(1, run.width))
                let left = leading ? x : x + ((room - run.width * fit) / 2).rounded()
                let baseline = ((midY - (font.ascender + font.descender) / 2) * scale).rounded() / scale
                color.setFill()
                if fit < 1 {
                    context.saveGState()
                    context.translateBy(x: left, y: baseline)
                    context.scaleBy(x: fit, y: 1)
                    context.textPosition = .zero
                    CTLineDraw(run.line, context)
                    context.restoreGState()
                } else {
                    context.textPosition = CGPoint(x: left, y: baseline)
                    CTLineDraw(run.line, context)
                }
            }
            var x: CGFloat = 0
            if columns.isEmpty { draw("—", font: labelFont, color: .labelColor, x: 0, midY: 11, room: width) }
            for (index, col) in columns.enumerated() {
                if index > 0 {
                    if separator == "|" {
                        NSColor.labelColor.withAlphaComponent(0.75).setFill()
                        NSBezierPath(rect: NSRect(x: x + floor(gap / 2), y: 3, width: 1 / scale, height: 16)).fill()
                    } else { draw(separator, font: labelFont, color: .labelColor, x: x, midY: 11, room: gap) }
                    x += gap
                }
                for (line, row) in col.rows.enumerated() where segments.indices.contains(row.index) {
                    let segment = segments[row.index]
                    let color = segment.rgb.map { NSColor(srgbRed: CGFloat($0 >> 16) / 255, green: CGFloat(($0 >> 8) & 255) / 255, blue: CGFloat($0 & 255) / 255, alpha: 1) } ?? .labelColor
                    let paired = col.rows.count == 2
                    let midY: CGFloat = paired ? (line == 0 ? 16 : 6) : col.caption == nil ? 11 : 15
                    let textX = x + col.leadingInset
                    let textWidth = col.width - col.leadingInset - row.spark
                    draw(segment.text, slot: row.index + 1, font: row.font, color: color, x: textX, midY: midY, room: textWidth, leading: paired)
                    if segment.heights.count >= 2 {
                        let path = NSBezierPath()
                        for (i, h) in segment.heights.enumerated() {
                            let p = NSPoint(x: textX + textWidth + 1 + CGFloat(i) * (row.spark - 2) / CGFloat(segment.heights.count - 1), y: midY + CGFloat(h - 5) * (stacked ? 0.7 : 1))
                            if i == 0 { path.move(to: p) } else { path.line(to: p) }
                        }
                        color.setStroke(); path.stroke()
                    }
                }
                if let label = col.caption { draw(label, slot: -index-1, font: col.captionFont, color: .labelColor, x: x, midY: 4.5, room: col.width) }
                x += col.width
            }
            return true
        }
    }
}
