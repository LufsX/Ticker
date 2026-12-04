import AppKit
import CoreText

extension MenuBarFontWeight {
    var nsWeight: NSFont.Weight {
        switch self {
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        }
    }

    fileprivate var ctWeight: CGFloat {
        switch self {
        case .light: return -0.4
        case .regular: return 0.0
        case .medium: return 0.23
        case .semibold: return 0.3
        case .bold: return 0.4
        case .heavy: return 0.56
        }
    }

    fileprivate var styleHintList: StaticString {
        switch self {
        case .light: return "light"
        case .regular: return "regular|book|roman"
        case .medium: return "medium"
        case .semibold: return "semibold|demibold|demi bold|demi"
        case .bold: return "bold"
        case .heavy: return "heavy|extrabold|black"
        }
    }
}

/// Column geometry depends only on the configuration. Live samples draw inside those bounds.
final class MenuBarRenderer {
    private struct Row {
        let index: Int, font: NSFont, sampleWidth: CGFloat, graph: MenuBarGraph, graphWidth: CGFloat, stacked: Bool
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
    private let separator: String, gap: CGFloat, labelFont: NSFont
    private let runnerConfig: Config.Menu.Runner?
    private let runnerPosition: RunnerPosition
    private var runnerAsset: MenuBarRunner.CustomAsset?
    private var runnerWidth: CGFloat { runnerAsset?.width ?? MenuBarRunner.width }
    private let runnerGap: CGFloat = 4
    private let metricsWidth: CGFloat
    var width: CGFloat {
        guard runnerConfig != nil else { return max(12, metricsWidth) }
        return columns.isEmpty ? runnerWidth : runnerWidth + runnerGap + metricsWidth
    }
    private static func faceName(_ name: String, weight: MenuBarFontWeight, size: CGFloat) -> String {
        let baseFont = CTFontCreateWithName(name as CFString, size, nil)
        let family = (CTFontCopyFamilyName(baseFont) as String?) ?? name
        let query = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        let mandatory = NSSet(object: kCTFontFamilyNameAttribute) as CFSet
        if let matches = CTFontDescriptorCreateMatchingFontDescriptors(query, mandatory) as? [CTFontDescriptor],
           !matches.isEmpty {
            let upright = matches.filter { desc in
                guard let traits = CTFontDescriptorCopyAttribute(desc, kCTFontTraitsAttribute) as? NSDictionary,
                      let symRaw = (traits[kCTFontSymbolicTrait] as? NSNumber)?.uint32Value else { return true }
                let sym = CTFontSymbolicTraits(rawValue: symRaw)
                return !sym.contains(.traitItalic) && !sym.contains(.traitCondensed)
            }
            let pool = upright.isEmpty ? matches : upright
            let target = weight.ctWeight
            let hints = weight.styleHintList
            var bestDesc: CTFontDescriptor?
            var bestScore = (Int.max, Int.max, Int.max)
            for desc in pool {
                let traits = CTFontDescriptorCopyAttribute(desc, kCTFontTraitsAttribute) as? NSDictionary
                let w = CGFloat((traits?[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0)
                let style = ((CTFontDescriptorCopyAttribute(desc, kCTFontStyleNameAttribute) as? String) ?? "").lowercased()
                let exact = tickerInDelimitedSet(style, hints, separator: 124)
                let hintRank = exact ? 0 : (style.contains("bold") && (weight == .bold || weight == .semibold || weight == .heavy) ? 1 : 2)
                let s = (Int((abs(w - target) * 1000).rounded()), hintRank, Int((abs(w) * 1000).rounded()))
                if s < bestScore {
                    bestScore = s
                    bestDesc = desc
                }
            }
            if let bestDesc, let psName = CTFontDescriptorCopyAttribute(bestDesc, kCTFontNameAttribute) as? String {
                return psName
            }
        }
        return name
    }

    init(_ config: Config.Menu) {
        let defaultWeight = config.font.resolvedWeight
        let hasGlobalWeight = config.font.weight != nil
        var faces: [(name: String, weight: MenuBarFontWeight, face: String)] = []
        func font(_ name: String, _ size: CGFloat, weight: MenuBarFontWeight, explicitWeight: Bool) -> NSFont {
            switch name {
            case "System-Regular", "System-Bold", "System":
                return .monospacedDigitSystemFont(ofSize: size, weight: weight.nsWeight)
            case "SF Mono":
                return .monospacedSystemFont(ofSize: size, weight: weight.nsWeight)
            default:
                if (!explicitWeight || weight == .regular), let exact = NSFont(name: name, size: size) {
                    let sym = CTFontGetSymbolicTraits(exact)
                    if !explicitWeight || (!sym.contains(.traitBold) && !sym.contains(.traitItalic)) {
                        return exact
                    }
                }
                let face: String
                if let cached = faces.first(where: { $0.name == name && $0.weight == weight })?.face {
                    face = cached
                } else {
                    face = Self.faceName(name, weight: weight, size: size)
                    faces.append((name, weight, face))
                }
                return NSFont(name: face, size: size)
                    ?? .monospacedDigitSystemFont(ofSize: size, weight: weight.nsWeight)
            }
        }
        func resolvedItemFont(_ item: Config.Menu.Item, size: CGFloat) -> NSFont {
            let name = item.fontName ?? config.font.name
            let weight: MenuBarFontWeight
            let explicitWeight: Bool
            if let raw = item.fontWeight, let parsed = MenuBarFontWeight(rawValue: raw.lowercased()) {
                weight = parsed
                explicitWeight = true
            } else if item.fontName == "System-Bold" {
                weight = .bold
                explicitWeight = true
            } else {
                weight = defaultWeight
                explicitWeight = hasGlobalWeight
            }
            return font(name, size, weight: weight, explicitWeight: explicitWeight)
        }
        labelFont = font(config.font.name, 7, weight: defaultWeight, explicitWeight: hasGlobalWeight)
        separator = config.separator.trimmingCharacters(in: .whitespaces)
        let separatorWidth = (separator as NSString).size(withAttributes: [.font: labelFont]).width
        let dividerWidth = separator == "|" ? 1 : ceil(separatorWidth)
        gap = CGFloat(config.itemSpacing) + (separator.isEmpty && !config.separator.isEmpty ? 1 : dividerWidth)
        let items = config.items.filter { ConfigFile.isKnownMetric($0.metric) }
        func row(_ i: Int, paired: Bool, captioned: Bool, itemStacked: Bool) -> Row {
            let item = items[i], key = item.metric
            let size = item.fontSize ?? config.font.size
            let limit: CGFloat = paired ? (item.fontSize == nil ? 9 : 10) : captioned ? 12 : 16
            let font = resolvedItemFont(item, size: min(size, limit))
            let unit = MetricFormat.parts(key, 1e6, displayUnit: item.unit).1
            let example: String
            if MetricFormat.isNetworkRate(key) { example = "88.8" }
            else if key.hasPrefix("disk.") || key.hasPrefix("mem.") && !["mem.pct", "mem.pressure"].contains(key) || key.hasPrefix("swap.") { example = "888.8" }
            else if key == "mem.pressure" { example = "warning" }
            else if key.hasPrefix("temp.") { example = itemStacked ? "888" : "888.8" }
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
            let graph = item.resolvedGraph
            let graphW: CGFloat
            switch graph {
            case .none: graphW = 0
            case .sparkline: graphW = CGFloat((item.sparkWidth ?? 24).rounded())
            case .bar: graphW = 7
            case .ring: graphW = paired ? 11 : (captioned ? 13 : 15)
            }
            return Row(index: i, font: font, sampleWidth: w, graph: graph, graphWidth: graphW, stacked: itemStacked)
        }
        var layout: [Column] = [], i = 0
        while i < items.count {
            let metric = items[i].metric
            let itemStacked = items[i].resolvedStacked(defaultLayout: config.layout)
            let nextStacked = i + 1 < items.count ? items[i+1].resolvedStacked(defaultLayout: config.layout) : false
            let pair = itemStacked && nextStacked && MetricFormat.isNetworkRate(metric) && i + 1 < items.count
                && MetricFormat.isNetworkRate(items[i+1].metric) && items[i+1].metric != metric
                && (items[i].label ?? "").isEmpty && (items[i+1].label ?? "").isEmpty
            let caption = itemStacked && !pair ? (items[i].label ?? MetricFormat.label(metric).caption) : ""
            let rows = pair ? [row(i, paired: true, captioned: false, itemStacked: true), row(i+1, paired: true, captioned: false, itemStacked: true)]
                            : [row(i, paired: false, captioned: !caption.isEmpty, itemStacked: itemStacked)]
            let captionFont = caption.isEmpty ? labelFont : resolvedItemFont(items[i], size: 7)
            let labelWidth = (caption as NSString).size(withAttributes: [.font: captionFont]).width
            // Paired rows are leading-aligned, unlike centered columns which have natural side breathing room.
            // Reserve a small leading inset after a separator so ↑/↓ arrows never crowd the divider.
            let leadingInset: CGFloat = pair && !layout.isEmpty ? 3.5 : 0
            layout.append(Column(rows: rows, caption: caption.isEmpty ? nil : caption, captionFont: captionFont,
                                 width: leadingInset + max(ceil(labelWidth), rows.map { $0.sampleWidth + $0.graphWidth }.max() ?? 0),
                                 leadingInset: leadingInset))
            i += rows.count
        }
        columns = layout
        runnerConfig = config.runner.enabled ? config.runner : nil
        runnerPosition = RunnerPosition(rawValue: config.runner.position) ?? .leading
        runnerAsset = config.runner.enabled && config.runner.style == RunnerStyle.custom.rawValue
            ? MenuBarRunner.loadCustom(path: config.runner.customPath) : nil
        metricsWidth = layout.reduce(0) { $0 + $1.width } + CGFloat(max(0, layout.count - 1)) * gap
    }

    var activeRunnerConfig: Config.Menu.Runner? { runnerConfig }
    var activeRunnerAsset: MenuBarRunner.CustomAsset? { runnerAsset }

    @discardableResult
    func refreshCustomAsset() -> Bool {
        guard let runnerConfig, runnerConfig.style == RunnerStyle.custom.rawValue else { return false }
        let asset = MenuBarRunner.loadCustom(path: runnerConfig.customPath)
        guard asset?.frames.first !== runnerAsset?.frames.first else { return false }
        runnerAsset = asset
        return true
    }

    var runnerBounds: CGRect {
        guard runnerConfig != nil else { return .zero }
        return CGRect(x: runnerPosition == .leading ? 0 : width - runnerWidth, y: 2,
                      width: runnerWidth, height: MenuBarRunner.height)
    }

    private static func setFillRGB(_ rgb: UInt32?, in context: CGContext, alpha: CGFloat = 1) {
        if let rgb {
            context.setFillColor(CGColor(srgbRed: CGFloat(rgb >> 16) / 255,
                                         green: CGFloat((rgb >> 8) & 255) / 255,
                                         blue: CGFloat(rgb & 255) / 255,
                                         alpha: alpha))
        } else {
            (alpha < 1 ? NSColor.labelColor.withAlphaComponent(alpha) : NSColor.labelColor).setFill()
        }
    }

    private static func setStrokeRGB(_ rgb: UInt32?, in context: CGContext, alpha: CGFloat = 1) {
        if let rgb {
            context.setStrokeColor(CGColor(srgbRed: CGFloat(rgb >> 16) / 255,
                                           green: CGFloat((rgb >> 8) & 255) / 255,
                                           blue: CGFloat(rgb & 255) / 255,
                                           alpha: alpha))
        } else {
            (alpha < 1 ? NSColor.labelColor.withAlphaComponent(alpha) : NSColor.labelColor).setStroke()
        }
    }

    func draw(_ segments: [MenuBarSegment], scale: CGFloat, runnerFrame: Int = 0, runnerRGB: UInt32? = nil,
              dirtyRect: CGRect? = nil, includeRunner: Bool = true) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let bounds = runnerBounds
        if includeRunner, let runner = runnerConfig, dirtyRect?.intersects(bounds) != false {
            let color = runnerRGB.map {
                NSColor(srgbRed: CGFloat($0 >> 16) / 255, green: CGFloat(($0 >> 8) & 255) / 255, blue: CGFloat($0 & 255) / 255, alpha: 1)
            } ?? .labelColor
            MenuBarRunner.draw(config: runner, asset: runnerAsset, frame: runnerFrame, in: context, origin: bounds.origin, color: color)
            if let dirtyRect {
                let onlyRunner = runnerPosition == .leading ? dirtyRect.maxX <= bounds.maxX + runnerGap
                    : dirtyRect.minX >= bounds.minX - runnerGap
                if onlyRunner { return }
            }
        }
        context.textMatrix = .identity
        func drawText(_ string: String, slot: Int = 0, font: NSFont, rgb: UInt32?, x: CGFloat, midY: CGFloat, room: CGFloat, leading: Bool = false) {
            guard !string.isEmpty else { return }
            let run = glyphs(string, font: font, slot: slot)
            let fit = min(1, room / max(1, run.width))
            let left = leading ? x : x + ((room - run.width * fit) / 2).rounded()
            let baseline = ((midY - (font.ascender + font.descender) / 2) * scale).rounded() / scale
            Self.setFillRGB(rgb, in: context)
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
        var x: CGFloat = runnerConfig != nil && runnerPosition == .leading ? runnerWidth + runnerGap : 0
        if columns.isEmpty && runnerConfig == nil { drawText("—", font: labelFont, rgb: nil, x: 0, midY: 11, room: width) }
        for (index, col) in columns.enumerated() {
            if index > 0 {
                if separator == "|" {
                    Self.setFillRGB(nil, in: context, alpha: 0.75)
                    context.fill(CGRect(x: x + floor(gap / 2), y: 3, width: 1 / scale, height: 16))
                } else { drawText(separator, font: labelFont, rgb: nil, x: x, midY: 11, room: gap) }
                x += gap
            }
            for (line, row) in col.rows.enumerated() where segments.indices.contains(row.index) {
                let segment = segments[row.index]
                let paired = col.rows.count == 2
                let midY: CGFloat = paired ? (line == 0 ? 16 : 6) : col.caption == nil ? 11 : 15
                let textX = x + col.leadingInset
                let textWidth = col.width - col.leadingInset - row.graphWidth
                drawText(segment.text, slot: row.index + 1, font: row.font, rgb: segment.rgb, x: textX, midY: midY, room: textWidth, leading: paired)
                let graphX = textX + textWidth
                switch row.graph {
                case .none: break
                case .sparkline:
                    if segment.heights.count >= 2 {
                        context.saveGState()
                        context.setLineWidth(1)
                        Self.setStrokeRGB(segment.rgb, in: context)
                        let denom = CGFloat(segment.heights.count - 1)
                        let yScale: CGFloat = row.stacked ? 0.7 : 1
                        for (i, h) in segment.heights.enumerated() {
                            let p = CGPoint(x: graphX + 1 + CGFloat(i) * (row.graphWidth - 2) / denom,
                                            y: midY + CGFloat(h - 5) * yScale)
                            if i == 0 { context.move(to: p) } else { context.addLine(to: p) }
                        }
                        context.strokePath()
                        context.restoreGState()
                    }
                case .bar:
                    let barW: CGFloat = 3.5
                    let barH: CGFloat = paired ? 7 : (col.caption != nil ? 10.5 : 13)
                    let radius = barW / 2
                    let rect = CGRect(x: graphX + 2.5, y: midY - barH / 2, width: barW, height: barH)
                    Self.setFillRGB(segment.rgb, in: context, alpha: 0.22)
                    context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                    context.fillPath()
                    let frac = CGFloat(min(100, max(0, segment.level))) / 100
                    let fillH = frac > 0 ? max(barW, barH * frac) : 0
                    if fillH > 0 {
                        Self.setFillRGB(segment.rgb, in: context)
                        let fillRect = CGRect(x: rect.minX, y: rect.minY, width: barW, height: fillH)
                        context.addPath(CGPath(roundedRect: fillRect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                        context.fillPath()
                    }
                case .ring:
                    let diameter: CGFloat = paired ? 7.5 : (col.caption != nil ? 9.5 : 11.5)
                    let radius = diameter / 2
                    let center = CGPoint(x: graphX + 2.5 + radius, y: midY)
                    let lineW: CGFloat = paired ? 1.3 : 1.6
                    context.saveGState()
                    context.setLineWidth(lineW)
                    context.setLineCap(.round)
                    Self.setStrokeRGB(segment.rgb, in: context, alpha: 0.22)
                    context.addArc(center: center, radius: radius - lineW / 2, startAngle: 0, endAngle: .pi * 2, clockwise: false)
                    context.strokePath()
                    let frac = CGFloat(min(100, max(0, segment.level))) / 100
                    if frac > 0 {
                        Self.setStrokeRGB(segment.rgb, in: context)
                        let start = CGFloat.pi / 2
                        context.addArc(center: center, radius: radius - lineW / 2,
                                       startAngle: start, endAngle: start - .pi * 2 * frac, clockwise: true)
                        context.strokePath()
                    }
                    context.restoreGState()
                }
            }
            if let label = col.caption { drawText(label, slot: -index-1, font: col.captionFont, rgb: nil, x: x, midY: 4.5, room: col.width) }
            x += col.width
        }
    }
}
