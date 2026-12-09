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
    private struct GlyphKey: Hashable {
        let font: ObjectIdentifier
        let text: String
    }
    private struct GlyphRun {
        let line: CTLine, width: CGFloat
    }
    // Separate static captions/separators from dynamic reading CTLine cache so
    // oscillating readings never evict static labels.
    private var staticRuns: [GlyphKey: GlyphRun] = [:]
    private var runs: [GlyphKey: GlyphRun] = [:]
    private var fontAttrs: [ObjectIdentifier: CFDictionary] = [:]

    private static func makeTextAttributes(for font: NSFont) -> CFDictionary {
        var keys: (UnsafeRawPointer?, UnsafeRawPointer?) = (
            UnsafeRawPointer(Unmanaged.passUnretained(kCTFontAttributeName).toOpaque()),
            UnsafeRawPointer(Unmanaged.passUnretained(kCTForegroundColorFromContextAttributeName).toOpaque())
        )
        var vals: (UnsafeRawPointer?, UnsafeRawPointer?) = (
            UnsafeRawPointer(Unmanaged.passUnretained(font).toOpaque()),
            UnsafeRawPointer(Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        )
        var kcb = kCFTypeDictionaryKeyCallBacks
        var vcb = kCFTypeDictionaryValueCallBacks
        return withUnsafeMutablePointer(to: &keys) { kp in
            kp.withMemoryRebound(to: UnsafeRawPointer?.self, capacity: 2) { kb in
                withUnsafeMutablePointer(to: &vals) { vp in
                    vp.withMemoryRebound(to: UnsafeRawPointer?.self, capacity: 2) { vb in
                        CFDictionaryCreate(kCFAllocatorDefault, kb, vb, 2, &kcb, &vcb)!
                    }
                }
            }
        }
    }

    /// Measure text width via CoreText so NSStringDrawing never allocates NSFont's 128 KB glyph advancement cache.
    private static func measureWidth(_ text: String, font: NSFont, attrs: CFDictionary? = nil) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let string = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs ?? makeTextAttributes(for: font))!
        let line = CTLineCreateWithAttributedString(string)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    private func textAttributes(for font: NSFont) -> CFDictionary {
        let key = ObjectIdentifier(font)
        if let cached = fontAttrs[key] { return cached }
        let dict = Self.makeTextAttributes(for: font)
        fontAttrs[key] = dict
        return dict
    }

    func trimTransientCaches() {
        runs.removeAll()
        paletteGradCache.removeAll()
        washGradCache.removeAll()
    }

    private func glyphs(_ text: String, font: NSFont, isStatic: Bool = false) -> GlyphRun {
        let key = GlyphKey(font: ObjectIdentifier(font), text: text)
        if isStatic {
            if let cached = staticRuns[key] { return cached }
            let string = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, textAttributes(for: font))!
            let line = CTLineCreateWithAttributedString(string)
            let run = GlyphRun(line: line, width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
            staticRuns[key] = run
            return run
        }
        if let cached = runs[key] { return cached }
        let string = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, textAttributes(for: font))!
        let line = CTLineCreateWithAttributedString(string)
        let run = GlyphRun(line: line, width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        if runs.count >= 96 { runs.removeAll(keepingCapacity: true) }
        runs[key] = run
        return run
    }
    static let barHeight: CGFloat = 22
    private let columns: [Column]
    private let separator: String, gap: CGFloat, labelFont: NSFont
    private let runnerConfig: Config.Menu.Runner?
    private let runnerPosition: RunnerPosition
    private let runnerSlotWidth: CGFloat
    private var resolvedRunner: ResolvedRunner?
    private var runnerAsset: MenuBarRunner.CustomAsset?
    private var activeRunnerWidth: CGFloat {
        if resolvedRunner?.style == RunnerStyle.custom.rawValue, let asset = runnerAsset {
            return asset.width
        }
        return MenuBarRunner.width
    }
    private var runnerWidth: CGFloat { runnerSlotWidth }
    private let runnerGap: CGFloat = 4
    private let metricsWidth: CGFloat
    var width: CGFloat {
        guard runnerConfig != nil else { return max(12, metricsWidth) }
        return columns.isEmpty ? runnerWidth : runnerWidth + runnerGap + metricsWidth
    }
    private static let faceCacheLock = NSLock()
    private static var faceCache: [String: String] = [:]

    private static func faceName(_ name: String, weight: MenuBarFontWeight, size: CGFloat) -> String {
        let cacheKey = "\(name)\0\(weight.rawValue)"
        faceCacheLock.lock()
        if let hit = faceCache[cacheKey] {
            faceCacheLock.unlock()
            return hit
        }
        faceCacheLock.unlock()

        var resolved = name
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
                resolved = psName
            }
        }
        faceCacheLock.lock()
        if faceCache.count >= 32 { faceCache.removeAll(keepingCapacity: true) }
        faceCache[cacheKey] = resolved
        faceCacheLock.unlock()
        return resolved
    }

    init(_ config: Config.Menu, previewRunnerWidth: CGFloat? = nil) {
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
        let separatorWidth = Self.measureWidth(separator, font: labelFont)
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
            else if key == "battery.state" { example = L("使用电池") }
            else if key == "battery.time" { example = L10n.duration(8 * 3600 + 58 * 60) }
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
            let w = ceil(Self.measureWidth(sample, font: font))
            let graph = item.resolvedGraph
            let graphW: CGFloat
            switch graph {
            case .none: graphW = 0
            case .sparkline: graphW = CGFloat((item.sparkWidth ?? 24).rounded())
            case .bar: graphW = 8
            case .ring: graphW = paired ? 11 : (captioned ? 13 : 15)
            }
            return Row(index: i, font: font, sampleWidth: w, graph: graph, graphWidth: graphW, stacked: itemStacked)
        }
        var layout: [Column] = [], i = 0
        while i < items.count {
            let metric = items[i].metric
            let itemStacked = items[i].resolvedStacked(defaultLayout: config.layout)
            let nextStacked = i + 1 < items.count ? items[i+1].resolvedStacked(defaultLayout: config.layout) : false
            let allowPair = (items[i].pairNetwork ?? true) && (i + 1 < items.count ? (items[i+1].pairNetwork ?? true) : true)
            let pair = allowPair && itemStacked && nextStacked && MetricFormat.isNetworkRate(metric) && i + 1 < items.count
                && MetricFormat.isNetworkRate(items[i+1].metric) && items[i+1].metric != metric
                && (items[i].label ?? "").isEmpty && (items[i+1].label ?? "").isEmpty
            let caption = itemStacked && !pair ? (items[i].label ?? MetricFormat.label(metric).caption) : ""
            let rows = pair ? [row(i, paired: true, captioned: false, itemStacked: true), row(i+1, paired: true, captioned: false, itemStacked: true)]
                            : [row(i, paired: false, captioned: !caption.isEmpty, itemStacked: itemStacked)]
            let captionFont = caption.isEmpty ? labelFont : resolvedItemFont(items[i], size: 7)
            let labelWidth = Self.measureWidth(caption, font: captionFont)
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
        runnerSlotWidth = config.runner.enabled
            ? (previewRunnerWidth ?? MenuBarRunner.slotWidth(for: config.runner))
            : MenuBarRunner.width
        let initialResolved = config.runner.enabled
            ? RunnerStateEvaluator.resolvePinned(config: config.runner, stateName: config.runner.activeState)
            : nil
        resolvedRunner = initialResolved
        runnerAsset = initialResolved.flatMap {
            previewRunnerWidth == nil && $0.style == RunnerStyle.custom.rawValue
                ? MenuBarRunner.loadCustom(path: $0.customPath, animation: $0.animation)
                : nil
        }
        metricsWidth = layout.reduce(0) { $0 + $1.width } + CGFloat(max(0, layout.count - 1)) * gap
    }

    var activeRunnerConfig: Config.Menu.Runner? { runnerConfig }
    var activeResolvedRunner: ResolvedRunner? { resolvedRunner }
    var activeRunnerAsset: MenuBarRunner.CustomAsset? { runnerAsset }

    func releaseRunnerAsset() {
        runnerAsset = nil
    }

    func setPreviewRunner(_ runner: ResolvedRunner, asset: MenuBarRunner.CustomAsset?) {
        resolvedRunner = runner
        runnerAsset = asset
    }

    @discardableResult
    func setResolvedRunner(_ next: ResolvedRunner?) -> Bool {
        guard runnerConfig != nil else { return false }
        let target = next ?? runnerConfig.map { ResolvedRunner.base(from: $0) }
        guard resolvedRunner != target else { return false }
        resolvedRunner = target
        runnerAsset = target.flatMap {
            $0.style == RunnerStyle.custom.rawValue
                ? MenuBarRunner.loadCustom(path: $0.customPath, animation: $0.animation)
                : nil
        }
        return true
    }

    @discardableResult
    func refreshCustomAsset() -> Bool {
        guard let resolved = resolvedRunner, resolved.style == RunnerStyle.custom.rawValue else { return false }
        let asset = MenuBarRunner.loadCustom(path: resolved.customPath, animation: resolved.animation)
        guard asset?.frames.first !== runnerAsset?.frames.first else { return false }
        runnerAsset = asset
        return true
    }

    var runnerBounds: CGRect {
        guard runnerConfig != nil else { return .zero }
        return CGRect(x: runnerPosition == .leading ? 0 : width - runnerWidth, y: 0,
                      width: runnerWidth, height: Self.barHeight)
    }

    /// Horizontally centered sprite rect inside the fixed `runnerBounds` slot so switching
    /// between different states or packs never shifts menu bar text.
    var activeRunnerDrawBounds: CGRect {
        let slot = runnerBounds
        guard !slot.isEmpty else { return .zero }
        let hasCustom = resolvedRunner?.style == RunnerStyle.custom.rawValue && runnerAsset != nil
        let spriteW = min(slot.width, activeRunnerWidth)
        let spriteH = hasCustom ? MenuBarRunner.customHeight : MenuBarRunner.height
        let x = slot.minX + ((slot.width - spriteW) * 0.5).rounded()
        let y = ((Self.barHeight - spriteH) * 0.5).rounded()
        return CGRect(x: x, y: y, width: spriteW, height: spriteH)
    }

    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private var paletteGradCache: [(UInt32, UInt32, UInt32, Int, CGGradient)] = []
    private var washGradCache: [(UInt32, Bool, CGGradient)] = []

    private static func cgColor(_ rgb: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255,
                alpha: alpha)
    }

    private static func setInterpolatedColor(
        palette: [UInt32], fraction: CGFloat, alpha: CGFloat = 1, in context: CGContext, stroke: Bool
    ) {
        let r, g, b: CGFloat
        if palette.count == 3 {
            let t = min(1, max(0, fraction))
            let cA: UInt32, cB: UInt32, u: CGFloat
            if t < 0.5 {
                cA = palette[0]; cB = palette[1]; u = t * 2
            } else {
                cA = palette[1]; cB = palette[2]; u = (t - 0.5) * 2
            }
            r = (CGFloat(cA >> 16) + (CGFloat(cB >> 16) - CGFloat(cA >> 16)) * u) / 255
            g = (CGFloat((cA >> 8) & 255) + (CGFloat((cB >> 8) & 255) - CGFloat((cA >> 8) & 255)) * u) / 255
            b = (CGFloat(cA & 255) + (CGFloat(cB & 255) - CGFloat(cA & 255)) * u) / 255
        } else {
            let c = palette.first ?? 0x34C759
            r = CGFloat(c >> 16) / 255
            g = CGFloat((c >> 8) & 255) / 255
            b = CGFloat(c & 255) / 255
        }
        var comps: (CGFloat, CGFloat, CGFloat, CGFloat) = (r, g, b, alpha)
        withUnsafePointer(to: &comps) {
            $0.withMemoryRebound(to: CGFloat.self, capacity: 4) { ptr in
                if stroke {
                    context.setStrokeColorSpace(Self.srgbSpace)
                    context.setStrokeColor(ptr)
                } else {
                    context.setFillColorSpace(Self.srgbSpace)
                    context.setFillColor(ptr)
                }
            }
        }
    }

    @inline(never)
    private func paletteGradient(palette: [UInt32], alpha: CGFloat = 1) -> CGGradient? {
        guard palette.count == 3 else { return nil }
        let c0 = palette[0], c1 = palette[1], c2 = palette[2]
        let am = Int((alpha * 1000).rounded())
        for entry in paletteGradCache where entry.0 == c0 && entry.1 == c1 && entry.2 == c2 && entry.3 == am {
            return entry.4
        }
        let colors = [Self.cgColor(c0, alpha: alpha), Self.cgColor(c1, alpha: alpha), Self.cgColor(c2, alpha: alpha)] as CFArray
        let locs: [CGFloat] = [0, 0.5, 1]
        guard let grad = CGGradient(colorsSpace: Self.srgbSpace, colors: colors, locations: locs) else { return nil }
        if paletteGradCache.count >= 8 { paletteGradCache.removeAll(keepingCapacity: true) }
        paletteGradCache.append((c0, c1, c2, am, grad))
        return grad
    }

    @inline(never)
    private func washGradient(rgb: UInt32?, isDark darkOverride: Bool?) -> CGGradient? {
        let isDark = rgb == nil && (darkOverride ?? (NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua))
        let keyRGB = rgb ?? UInt32.max
        for entry in washGradCache where entry.0 == keyRGB && entry.1 == isDark {
            return entry.2
        }
        let baseColor: CGColor = rgb.map { Self.cgColor($0, alpha: 0.16) }
            ?? NSColor.labelColor.withAlphaComponent(0.14).cgColor
        let clearColor = baseColor.copy(alpha: 0.01) ?? baseColor
        guard let grad = CGGradient(colorsSpace: Self.srgbSpace, colors: [clearColor, baseColor] as CFArray, locations: [0, 1]) else { return nil }
        if washGradCache.count >= 8 { washGradCache.removeAll(keepingCapacity: true) }
        washGradCache.append((keyRGB, isDark, grad))
        return grad
    }

    private static func setFillRGB(_ rgb: UInt32?, in context: CGContext, labelColor: CGColor, alpha: CGFloat = 1) {
        if let rgb {
            var comps: (CGFloat, CGFloat, CGFloat, CGFloat) = (
                CGFloat(rgb >> 16) / 255,
                CGFloat((rgb >> 8) & 255) / 255,
                CGFloat(rgb & 255) / 255,
                alpha
            )
            context.setFillColorSpace(Self.srgbSpace)
            withUnsafePointer(to: &comps) {
                $0.withMemoryRebound(to: CGFloat.self, capacity: 4) { context.setFillColor($0) }
            }
        } else if alpha < 1, let faded = labelColor.copy(alpha: labelColor.alpha * alpha) {
            context.setFillColor(faded)
        } else {
            context.setFillColor(labelColor)
        }
    }

    private static func setStrokeRGB(_ rgb: UInt32?, in context: CGContext, labelColor: CGColor, alpha: CGFloat = 1) {
        if let rgb {
            var comps: (CGFloat, CGFloat, CGFloat, CGFloat) = (
                CGFloat(rgb >> 16) / 255,
                CGFloat((rgb >> 8) & 255) / 255,
                CGFloat(rgb & 255) / 255,
                alpha
            )
            context.setStrokeColorSpace(Self.srgbSpace)
            withUnsafePointer(to: &comps) {
                $0.withMemoryRebound(to: CGFloat.self, capacity: 4) { context.setStrokeColor($0) }
            }
        } else if alpha < 1, let faded = labelColor.copy(alpha: labelColor.alpha * alpha) {
            context.setStrokeColor(faded)
        } else {
            context.setStrokeColor(labelColor)
        }
    }

    func invalidateChangedSegments(_ mask: UInt64, in view: NSView, leftPadding: CGFloat) {
        if mask == UInt64.max || columns.isEmpty {
            view.needsDisplay = true
            return
        }
        let viewH = view.bounds.height
        var x: CGFloat = runnerConfig != nil && runnerPosition == .leading ? runnerWidth + runnerGap : 0
        for (index, col) in columns.enumerated() {
            if index > 0 { x += gap }
            var hit = false
            for row in col.rows where row.index < 64 && (mask & (1 << UInt64(row.index))) != 0 {
                hit = true
                break
            }
            if hit {
                view.setNeedsDisplay(CGRect(x: floor(leftPadding + x), y: 0, width: ceil(col.width) + 1, height: viewH))
            }
            x += col.width
        }
    }

    func draw(_ segments: [MenuBarSegment], scale: CGFloat, runnerFrame: Int = 0, runnerRGB: UInt32? = nil,
              dirtyRect: CGRect? = nil, includeRunner: Bool = true, isDark: Bool? = nil) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let labelCGColor = NSColor.labelColor.cgColor
        let bounds = runnerBounds
        if includeRunner, let resolved = resolvedRunner, dirtyRect?.intersects(bounds) != false {
            let color = runnerRGB.map {
                NSColor(srgbRed: CGFloat($0 >> 16) / 255, green: CGFloat(($0 >> 8) & 255) / 255, blue: CGFloat($0 & 255) / 255, alpha: 1)
            } ?? .labelColor
            let drawBounds = activeRunnerDrawBounds
            MenuBarRunner.draw(resolved: resolved, asset: runnerAsset, frame: runnerFrame, in: context, origin: drawBounds.origin, color: color)
            if let dirtyRect {
                let onlyRunner = runnerPosition == .leading ? dirtyRect.maxX <= bounds.maxX + runnerGap
                    : dirtyRect.minX >= bounds.minX - runnerGap
                if onlyRunner { return }
            }
        }
        context.textMatrix = .identity
        func drawText(_ string: String, font: NSFont, rgb: UInt32?, x: CGFloat, midY: CGFloat, room: CGFloat, leading: Bool = false, isStatic: Bool = false) {
            guard !string.isEmpty else { return }
            let run = glyphs(string, font: font, isStatic: isStatic)
            let fit = min(1, room / max(1, run.width))
            let left = leading ? x : x + ((room - run.width * fit) / 2).rounded()
            let baseline = ((midY - (font.ascender + font.descender) / 2) * scale).rounded() / scale
            Self.setFillRGB(rgb, in: context, labelColor: labelCGColor)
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
        if columns.isEmpty && runnerConfig == nil { drawText("—", font: labelFont, rgb: nil, x: 0, midY: 11, room: width, isStatic: true) }
        for (index, col) in columns.enumerated() {
            if index > 0 {
                if dirtyRect == nil || (x + gap >= dirtyRect!.minX && x <= dirtyRect!.maxX) {
                    if separator == "|" {
                        Self.setFillRGB(nil, in: context, labelColor: labelCGColor, alpha: 0.75)
                        context.fill(CGRect(x: x + floor(gap / 2), y: 3, width: 1 / scale, height: 16))
                    } else { drawText(separator, font: labelFont, rgb: nil, x: x, midY: 11, room: gap, isStatic: true) }
                }
                x += gap
            }
            if let dirtyRect, x + col.width < dirtyRect.minX || x > dirtyRect.maxX {
                x += col.width
                continue
            }
            for (line, row) in col.rows.enumerated() where segments.indices.contains(row.index) {
                let segment = segments[row.index]
                let paired = col.rows.count == 2
                let midY: CGFloat = paired ? (line == 0 ? 16 : 6) : col.caption == nil ? 11 : 15
                let textX = x + col.leadingInset
                let textWidth = col.width - col.leadingInset - row.graphWidth
                drawText(segment.text, font: row.font, rgb: segment.rgb, x: textX, midY: midY, room: textWidth, leading: paired)
                let graphX = textX + textWidth
                let useGradient = segment.gradient && segment.palette.count == 3
                switch row.graph {
                case .none: break
                case .sparkline:
                    if segment.heights.count >= 2 {
                        let plotH: CGFloat = paired ? 7.0 : (col.caption != nil ? 9.5 : 12.0)
                        let bottomY = midY - plotH / 2
                        let topY = midY + plotH / 2
                        let leftX = graphX + 1.5
                        let plotW = max(2, row.graphWidth - 3.5)
                        let count = segment.heights.count
                        let stepX = plotW / CGFloat(count - 1)
                        let lastFrac = CGFloat(min(20, max(0, segment.heights[count - 1]))) / 20.0
                        let lastPt = CGPoint(x: leftX + CGFloat(count - 1) * stepX, y: bottomY + lastFrac * plotH)

                        // Subtle area wash under curve for immediate readability (zero CGMutablePath allocations)
                        context.saveGState()
                        context.beginPath()
                        context.move(to: CGPoint(x: leftX, y: bottomY))
                        for i in 0..<count {
                            let frac = CGFloat(min(20, max(0, segment.heights[i]))) / 20.0
                            context.addLine(to: CGPoint(x: leftX + CGFloat(i) * stepX, y: bottomY + frac * plotH))
                        }
                        context.addLine(to: CGPoint(x: lastPt.x, y: bottomY))
                        context.closePath()
                        context.clip()
                        if useGradient, let fillGrad = paletteGradient(palette: segment.palette, alpha: 0.24) {
                            context.drawLinearGradient(fillGrad, start: CGPoint(x: 0, y: bottomY), end: CGPoint(x: 0, y: topY), options: [])
                        } else if let wash = washGradient(rgb: segment.rgb, isDark: isDark) {
                            context.drawLinearGradient(wash, start: CGPoint(x: 0, y: bottomY), end: CGPoint(x: 0, y: topY), options: [])
                        }
                        context.restoreGState()

                        // Crisp sparkline stroke
                        context.saveGState()
                        context.setLineWidth(1.2)
                        context.setLineCap(.round)
                        context.setLineJoin(.round)
                        context.beginPath()
                        for i in 0..<count {
                            let frac = CGFloat(min(20, max(0, segment.heights[i]))) / 20.0
                            let p = CGPoint(x: leftX + CGFloat(i) * stepX, y: bottomY + frac * plotH)
                            if i == 0 { context.move(to: p) } else { context.addLine(to: p) }
                        }
                        if useGradient, let lineGrad = paletteGradient(palette: segment.palette, alpha: 1) {
                            context.replacePathWithStrokedPath()
                            context.clip()
                            context.drawLinearGradient(lineGrad, start: CGPoint(x: 0, y: bottomY), end: CGPoint(x: 0, y: topY), options: [])
                        } else {
                            Self.setStrokeRGB(segment.rgb, in: context, labelColor: labelCGColor)
                            context.strokePath()
                        }
                        context.restoreGState()

                        // Live current-value endpoint dot
                        let dotR: CGFloat = paired ? 1.15 : 1.45
                        let dotRect = CGRect(x: lastPt.x - dotR, y: lastPt.y - dotR, width: dotR * 2, height: dotR * 2)
                        context.saveGState()
                        if useGradient {
                            Self.setInterpolatedColor(palette: segment.palette, fraction: lastFrac, alpha: 1, in: context, stroke: false)
                        } else {
                            Self.setFillRGB(segment.rgb, in: context, labelColor: labelCGColor)
                        }
                        context.fillEllipse(in: dotRect)
                        context.restoreGState()
                    }
                case .bar:
                    let barW: CGFloat = 4.0
                    let barH: CGFloat = paired ? 7.5 : (col.caption != nil ? 11.0 : 13.5)
                    let radius = barW / 2
                    let rect = CGRect(x: graphX + 2.5, y: midY - barH / 2, width: barW, height: barH)
                    Self.setFillRGB(useGradient ? nil : segment.rgb, in: context, labelColor: labelCGColor, alpha: 0.20)
                    context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                    context.fillPath()
                    let frac = CGFloat(min(100, max(0, segment.level))) / 100
                    let fillH = frac > 0 ? max(barW, barH * frac) : 0
                    if fillH > 0 {
                        let fillRect = CGRect(x: rect.minX, y: rect.minY, width: barW, height: fillH)
                        let pill = CGPath(roundedRect: fillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
                        if useGradient, let grad = paletteGradient(palette: segment.palette, alpha: 1) {
                            context.saveGState()
                            context.addPath(pill)
                            context.clip()
                            context.drawLinearGradient(grad, start: CGPoint(x: rect.midX, y: rect.minY),
                                                       end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
                            context.restoreGState()
                        } else {
                            Self.setFillRGB(segment.rgb, in: context, labelColor: labelCGColor)
                            context.addPath(pill)
                            context.fillPath()
                        }
                    }
                case .ring:
                    let diameter: CGFloat = paired ? 8.0 : (col.caption != nil ? 10.0 : 12.0)
                    let radius = diameter / 2
                    let center = CGPoint(x: graphX + 2.5 + radius, y: midY)
                    let lineW: CGFloat = paired ? 1.4 : 1.75
                    let arcR = radius - lineW / 2
                    context.saveGState()
                    context.setLineWidth(lineW)
                    context.setLineCap(.round)
                    Self.setStrokeRGB(useGradient ? nil : segment.rgb, in: context, labelColor: labelCGColor, alpha: 0.20)
                    context.addArc(center: center, radius: arcR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
                    context.strokePath()
                    let frac = CGFloat(min(100, max(0, segment.level))) / 100
                    if frac > 0 {
                        let start = CGFloat.pi / 2
                        if useGradient {
                            let steps = max(2, Int((frac * 12).rounded(.up)))
                            let totalSweep = CGFloat.pi * 2 * frac
                            for s in 0..<steps {
                                let t0 = CGFloat(s) / CGFloat(steps)
                                let t1 = CGFloat(s + 1) / CGFloat(steps)
                                let a0 = start - totalSweep * t0
                                let a1 = start - totalSweep * t1
                                let colorFrac = frac * ((t0 + t1) * 0.5)
                                Self.setInterpolatedColor(palette: segment.palette, fraction: colorFrac, alpha: 1, in: context, stroke: true)
                                context.addArc(center: center, radius: arcR, startAngle: a0, endAngle: a1, clockwise: true)
                                context.strokePath()
                            }
                        } else {
                            Self.setStrokeRGB(segment.rgb, in: context, labelColor: labelCGColor)
                            context.addArc(center: center, radius: arcR,
                                           startAngle: start, endAngle: start - .pi * 2 * frac, clockwise: true)
                            context.strokePath()
                        }
                    }
                    context.restoreGState()
                }
            }
            if let label = col.caption { drawText(label, font: col.captionFont, rgb: nil, x: x, midY: 4.5, room: col.width, isStatic: true) }
            x += col.width
        }
    }
}
