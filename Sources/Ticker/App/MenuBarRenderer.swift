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
        let segmentIndex: Int, font: NSFont, sampleWidth: CGFloat, graph: MenuBarGraph, graphWidth: CGFloat, graphHeight: CGFloat, graphSpacing: CGFloat, stacked: Bool
    }
    private struct Column {
        let originX: CGFloat, hasSeparator: Bool
        let rows: [Row], caption: String?, captionFont: NSFont, labelOnTop: Bool
        let valueMidY: CGFloat, captionMidY: CGFloat, width: CGFloat, textColumnWidth: CGFloat
        let leadingInset: CGFloat, sideBySideGraph: Bool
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

    static func makeTextAttributes(for font: NSFont) -> CFDictionary {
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

    private struct CachedGraphBox {
        let scale: CGFloat
        let boxRect: CGRect
        let strokeW: CGFloat
        let fillPath: CGPath
        let strokePath: CGPath
        let clipPath: CGPath
        let innerLeft: CGFloat
        let innerW: CGFloat
        let innerBottom: CGFloat
        let innerH: CGFloat
        let innerTop: CGFloat
    }
    private struct LabelAlphaCache {
        let base: CGColor
        let boxFill: CGColor    // alpha 0.045
        let trackFill: CGColor  // alpha 0.20
        let boxStroke: CGColor  // alpha 0.22
        let divider: CGColor    // alpha 0.75
        let barMono: CGColor    // alpha 0.85
    }
    private var graphBoxCache: [Int: CachedGraphBox] = [:]
    private var labelAlphaCache: LabelAlphaCache?

    private func labelAlphas(for base: CGColor) -> LabelAlphaCache {
        if let cached = labelAlphaCache, cached.base == base { return cached }
        let baseA = base.alpha
        let created = LabelAlphaCache(
            base: base,
            boxFill: base.copy(alpha: baseA * 0.045) ?? base,
            trackFill: base.copy(alpha: baseA * 0.20) ?? base,
            boxStroke: base.copy(alpha: baseA * 0.22) ?? base,
            divider: base.copy(alpha: baseA * 0.75) ?? base,
            barMono: base.copy(alpha: baseA * 0.85) ?? base
        )
        labelAlphaCache = created
        return created
    }

    private func graphBox(for rowIndex: Int, boxRect: CGRect, scale: CGFloat) -> CachedGraphBox {
        if let cached = graphBoxCache[rowIndex], cached.scale == scale, cached.boxRect == boxRect {
            return cached
        }
        let strokeW = max(0.5, 1.0 / scale)
        let frameRadius: CGFloat = min(2.2, boxRect.height * 0.25)
        let fillPath = CGPath(roundedRect: boxRect, cornerWidth: frameRadius, cornerHeight: frameRadius, transform: nil)
        let strokePath = CGPath(roundedRect: boxRect.insetBy(dx: strokeW * 0.5, dy: strokeW * 0.5),
                                cornerWidth: frameRadius, cornerHeight: frameRadius, transform: nil)
        let clipRect = boxRect.insetBy(dx: 1.0, dy: 0.5)
        let clipRadius = max(0.8, frameRadius - 0.8)
        let clipPath = CGPath(roundedRect: clipRect, cornerWidth: clipRadius, cornerHeight: clipRadius, transform: nil)
        let innerLeft = boxRect.minX + 1.5
        let innerW = max(2, boxRect.width - 3.0)
        let padY = min(1.5, max(0.75, (boxRect.height - 3.0) * 0.25))
        let innerBottom = boxRect.minY + padY
        let innerH = max(2, boxRect.height - padY * 2.0)
        let created = CachedGraphBox(
            scale: scale,
            boxRect: boxRect,
            strokeW: strokeW,
            fillPath: fillPath,
            strokePath: strokePath,
            clipPath: clipPath,
            innerLeft: innerLeft,
            innerW: innerW,
            innerBottom: innerBottom,
            innerH: innerH,
            innerTop: innerBottom + innerH
        )
        graphBoxCache[rowIndex] = created
        return created
    }

    func trimTransientCaches() {
        runs.removeAll()
        paletteGradCache.removeAll()
        washGradCache.removeAll()
        graphBoxCache.removeAll()
        labelAlphaCache = nil
    }

    private func glyphs(_ text: String, font: NSFont, isStatic: Bool = false) -> GlyphRun {
        let key = GlyphKey(font: ObjectIdentifier(font), text: text)
        if let cached = isStatic ? staticRuns[key] : runs[key] { return cached }
        let string = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, textAttributes(for: font))!
        let line = CTLineCreateWithAttributedString(string)
        let run = GlyphRun(line: line, width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        if isStatic {
            staticRuns[key] = run
        } else {
            if runs.count >= 96 { runs.removeAll(keepingCapacity: true) }
            runs[key] = run
        }
        return run
    }
    static let barHeight: CGFloat = 22
    static func histogramBarCount(forWidth width: CGFloat) -> Int {
        let innerW = max(2, width - 5.0)
        return max(1, Int(((innerW + 0.5) / 2.0).rounded(.down)))
    }
    private let columns: [Column]
    private let separator: String, gap: CGFloat, labelFont: NSFont
    private let runnerConfig: Config.Menu.Runner?
    private let runnerOriginX: CGFloat
    private let runnerWidth: CGFloat
    let width: CGFloat
    private var resolvedRunner: ResolvedRunner?
    private var runnerAsset: MenuBarRunner.CustomAsset?
    private var activeRunnerWidth: CGFloat {
        if resolvedRunner?.style == RunnerStyle.custom.rawValue, let asset = runnerAsset {
            return asset.width
        }
        return MenuBarRunner.width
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
        func resolvedCaptionFont(_ item: Config.Menu.Item) -> NSFont {
            let size = CGFloat(min(11.0, max(5.0, item.labelFontSize ?? config.labelFont?.size ?? 7.0)))
            let name = item.labelFontName ?? config.labelFont?.name ?? item.fontName ?? config.font.name
            let weight: MenuBarFontWeight
            let explicitWeight: Bool
            if let raw = item.labelFontWeight, let parsed = MenuBarFontWeight(rawValue: raw.lowercased()) {
                weight = parsed; explicitWeight = true
            } else if let raw = config.labelFont?.weight, let parsed = MenuBarFontWeight(rawValue: raw.lowercased()) {
                weight = parsed; explicitWeight = true
            } else if let raw = item.fontWeight, let parsed = MenuBarFontWeight(rawValue: raw.lowercased()) {
                weight = parsed; explicitWeight = true
            } else if name == "System-Bold" {
                weight = .bold; explicitWeight = true
            } else {
                weight = defaultWeight; explicitWeight = hasGlobalWeight
            }
            return font(name, size, weight: weight, explicitWeight: explicitWeight)
        }
        let globalLabelSize = CGFloat(min(11.0, max(5.0, config.labelFont?.size ?? 7.0)))
        let globalLabelName = config.labelFont?.name ?? config.font.name
        let globalLabelWeight = (config.labelFont?.weight.flatMap { MenuBarFontWeight(rawValue: $0.lowercased()) }) ?? defaultWeight
        let hasGlobalLabelWeight = config.labelFont?.weight != nil || hasGlobalWeight
        labelFont = font(globalLabelName, globalLabelSize, weight: globalLabelWeight, explicitWeight: hasGlobalLabelWeight)
        separator = config.separator.trimmingCharacters(in: .whitespaces)
        let separatorWidth = Self.measureWidth(separator, font: labelFont)
        let dividerWidth = separator == "|" ? 1 : ceil(separatorWidth)
        gap = CGFloat(config.itemSpacing) + (separator.isEmpty && !config.separator.isEmpty ? 1 : dividerWidth)
        runnerConfig = config.runner.enabled ? config.runner : nil
        runnerWidth = config.runner.enabled ? (previewRunnerWidth ?? MenuBarRunner.slotWidth(for: config.runner)) : 0
        // Runner occupies a gap in the segment array, so row indices match MenuDSL
        // even for paired columns. Legacy direct callers may omit the item.
        var items: [Config.Menu.Item] = []
        var runnerIndex: Int?
        for item in config.items {
            if item.isRunner {
                if config.runner.enabled && runnerIndex == nil { runnerIndex = items.count }
            } else if ConfigFile.isKnownMetric(item.metric) { items.append(item) }
        }
        if config.runner.enabled && runnerIndex == nil {
            runnerIndex = config.runner.position == "trailing" ? items.count : 0
        }
        func row(_ i: Int, paired: Bool, captioned: Bool, itemStacked: Bool, captionHeight: CGFloat = 0) -> Row {
            let item = items[i], key = item.metric
            let size = item.fontSize ?? config.font.size
            let limit: CGFloat = paired ? (item.fontSize == nil ? 9 : 10) : captioned ? 12 : 16
            let font = resolvedItemFont(item, size: min(size, limit))
            let kind = MetricFormat.formatKind(for: key)
            let power = kind == .powerW || kind == .powerMW || kind == .adapterW
            let unit = MetricFormat.parts(kind: kind, power ? 1 : 1e6, displayUnit: item.unit).1
            let example: String
            if MetricFormat.isNetworkRate(key) { example = "88.8" }
            else if key.hasPrefix("disk.") || key.hasPrefix("mem.") && !["mem.pct", "mem.pressure", "mem.pressurePct"].contains(key) || key.hasPrefix("swap.") { example = "888.8" }
            else if key == "mem.pressure" { example = "warning" }
            else if key == "battery.state" { example = L("使用电池") }
            else if key == "battery.time" { example = L10n.duration(8 * 3600 + 58 * 60) }
            else if key.hasPrefix("temp.") { example = itemStacked ? "888" : "888.8" }
            else if unit == "W" { example = key == "battery.watt" ? "−88.8" : "88.8" }
            else if unit == "GHz" { example = "8.88" }
            else if unit == "mW" || unit == "MHz" || kind == .loadM || key.hasPrefix("fan.") { example = "8888" }
            else { example = "888" }
            let rate = kind == .netRate || kind == .byteRate
            let implicit = rate && !item.displayTemplate.contains("{u}") && !item.displayTemplate.contains("/s")
            var sample = item.displayTemplate.replacingOccurrences(of: "{u}", with: unit)
            for token in ["{v}", "{min}", "{max}"] {
                sample = sample.replacingOccurrences(of: token, with: example + (implicit ? " " + unit : ""))
            }
            let w = ceil(Self.measureWidth(sample, font: font))
            let graph = item.resolvedGraph
            let graphSharesVerticalWithCaption = !paired && captioned && w == 0
            let defaultGraphH: CGFloat
            switch graph {
            case .none: defaultGraphH = 0
            case .sparkline, .histogram:
                defaultGraphH = paired ? 8.0 : (graphSharesVerticalWithCaption ? 10.5 : 14.0)
            case .bar:
                defaultGraphH = paired ? 7.5 : (graphSharesVerticalWithCaption ? 11.0 : 13.5)
            case .ring:
                defaultGraphH = paired ? 8.0 : (graphSharesVerticalWithCaption ? 10.0 : 12.0)
            }
            let availableHeight = graphSharesVerticalWithCaption ? Self.barHeight - 3 - max(4, captionHeight) : 20
            let maxHeight: CGFloat = paired ? 10 : max(6, availableHeight)
            let requestedHeight = item.graphHeight.map { max(6, CGFloat($0.rounded())) } ?? defaultGraphH
            let graphH = graph == .none ? 0 : min(maxHeight, requestedHeight)
            let graphW: CGFloat
            switch graph {
            case .none: graphW = 0
            case .sparkline, .histogram:
                // Two points of outer padding, three inside the frame and one drawable slot.
                graphW = min(256, max(7, CGFloat((item.sparkWidth ?? (graph == .histogram ? 28 : 24)).rounded())))
            case .bar: graphW = 8
            case .ring: graphW = ceil(graphH) + 3
            }
            let graphGap: CGFloat
            if graph == .none || w == 0 {
                graphGap = 0
            } else if let customGap = item.graphSpacing, customGap.isFinite {
                graphGap = min(16.0, max(0.0, CGFloat(customGap.rounded())))
            } else {
                graphGap = (!paired && captioned) ? 2.0 : 0.0
            }
            return Row(segmentIndex: i, font: font, sampleWidth: w, graph: graph, graphWidth: graphW, graphHeight: graphH, graphSpacing: graphGap, stacked: itemStacked)
        }
        var layout: [Column] = [], i = 0
        let runnerGap: CGFloat = 4
        var x: CGFloat = 0
        var iconX: CGFloat = 0
        while i <= items.count {
            if i == runnerIndex {
                if i > 0 { x += runnerGap }
                iconX = x
                x += runnerWidth
                if i < items.count { x += runnerGap }
            }
            guard i < items.count else { break }
            let hasSeparator = i > 0 && i != runnerIndex
            if hasSeparator { x += gap }
            let metric = items[i].metric
            let itemStacked = items[i].resolvedStacked(defaultLayout: config.layout)
            let pair = i + 1 < items.count && runnerIndex != i + 1 && items[i].pairNetwork != false && items[i + 1].pairNetwork != false
                && items[i].canPairNetwork(with: items[i + 1], layout: config.layout)
            let caption = itemStacked && !pair ? (items[i].label ?? MetricFormat.label(metric).caption) : ""
            let captionFont = caption.isEmpty ? labelFont : resolvedCaptionFont(items[i])
            let rows = pair ? [row(i, paired: true, captioned: false, itemStacked: true), row(i+1, paired: true, captioned: false, itemStacked: true)]
                            : [row(i, paired: false, captioned: !caption.isEmpty, itemStacked: itemStacked, captionHeight: captionFont.capHeight)]
            let labelOnTop = !caption.isEmpty && items[i].resolvedLabelPosition(defaultPosition: config.labelPosition) == .top
            let sideBySideGraph = !caption.isEmpty && !pair && rows[0].graph != .none && rows[0].sampleWidth > 0
            let valueMidY: CGFloat
            let captionMidY: CGFloat
            if caption.isEmpty {
                valueMidY = 11.0
                captionMidY = 4.5
            } else {
                let lblH = max(4.0, captionFont.capHeight)
                let graphVerticalH: CGFloat = (!sideBySideGraph && rows[0].graph != .none) ? rows[0].graphHeight : 0
                let rawValH = max(5.0, graphVerticalH > 0 ? graphVerticalH : rows[0].font.capHeight)
                let maxValH = max(5.0, Self.barHeight - 2.0 - lblH - 1.0)
                let valH = min(rawValH, maxValH)
                let topH = labelOnTop ? lblH : valH
                let botH = labelOnTop ? valH : lblH
                let vGap = min(3.5, max(1.0, (19.0 - topH - botH) * 0.5))
                let totalH = topH + vGap + botH
                let bottomEdge = max(0.5, (Self.barHeight - totalH) * 0.5)
                let botMidY = bottomEdge + botH * 0.5
                let topMidY = bottomEdge + botH + vGap + topH * 0.5
                valueMidY = labelOnTop ? botMidY : topMidY
                captionMidY = labelOnTop ? topMidY : botMidY
            }
            let labelWidth = Self.measureWidth(caption, font: captionFont)
            // Paired rows are leading-aligned, unlike centered columns which have natural side breathing room.
            // Reserve a small leading inset after a separator so ↑/↓ arrows never crowd the divider.
            let leadingInset: CGFloat = pair && hasSeparator ? 3.5 : 0
            let textColWidth: CGFloat
            let colWidth: CGFloat
            if sideBySideGraph {
                textColWidth = max(ceil(labelWidth), rows[0].sampleWidth)
                colWidth = leadingInset + textColWidth + rows[0].graphSpacing + rows[0].graphWidth
            } else {
                textColWidth = max(ceil(labelWidth), rows.map { $0.sampleWidth + $0.graphSpacing + $0.graphWidth }.max() ?? 0)
                colWidth = leadingInset + textColWidth
            }
            layout.append(Column(originX: x, hasSeparator: hasSeparator, rows: rows, caption: caption.isEmpty ? nil : caption, captionFont: captionFont,
                                 labelOnTop: labelOnTop, valueMidY: valueMidY, captionMidY: captionMidY,
                                 width: colWidth, textColumnWidth: textColWidth,
                                 leadingInset: leadingInset, sideBySideGraph: sideBySideGraph))
            x += colWidth
            i += rows.count
        }
        columns = layout
        runnerOriginX = iconX
        width = config.runner.enabled ? x : max(12, x)
        let initialResolved = config.runner.enabled
            ? RunnerStateEvaluator.resolvePinned(config: config.runner, stateName: config.runner.activeState)
            : nil
        resolvedRunner = initialResolved
        runnerAsset = initialResolved.flatMap {
            previewRunnerWidth == nil && $0.style == RunnerStyle.custom.rawValue
                ? MenuBarRunner.loadCustom(path: $0.customPath, animation: $0.animation)
                : nil
        }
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
                ? MenuBarRunner.cachedCustom(path: $0.customPath, animation: $0.animation)
                : nil
        }
        return true
    }

    private var customAssetLoadToken = 0

    func loadCustomAssetAsync(onLoaded: @escaping () -> Void) {
        guard let resolved = resolvedRunner,
              resolved.style == RunnerStyle.custom.rawValue,
              runnerAsset == nil,
              let path = resolved.customPath, !path.isEmpty else { return }
        if let hit = MenuBarRunner.cachedCustom(path: path, animation: resolved.animation) {
            runnerAsset = hit
            onLoaded()
            return
        }
        customAssetLoadToken &+= 1
        let token = customAssetLoadToken
        let animation = resolved.animation
        Task { @MainActor [weak self] in
            let asset = await MenuBarRunner.loadForBadge(
                path: path, animation: animation, thumbnailOnly: false, maximumSpriteWidth: nil
            )
            guard let self, self.customAssetLoadToken == token,
                  self.resolvedRunner == resolved, let asset else { return }
            self.runnerAsset = asset
            onLoaded()
        }
    }

    @discardableResult
    func refreshCustomAsset() -> Bool {
        guard let resolved = resolvedRunner, resolved.style == RunnerStyle.custom.rawValue else { return false }
        let asset = MenuBarRunner.cachedCustom(path: resolved.customPath, animation: resolved.animation)
        guard asset?.frames.first !== runnerAsset?.frames.first else { return false }
        runnerAsset = asset
        return true
    }

    var runnerBounds: CGRect {
        guard runnerConfig != nil else { return .zero }
        return CGRect(x: runnerOriginX, y: 0, width: runnerWidth, height: Self.barHeight)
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

    static func cgColor(_ rgb: UInt32, alpha: CGFloat = 1) -> CGColor {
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

    private static func setRGB(_ rgb: UInt32?, in context: CGContext, labelColor: CGColor, alpha: CGFloat = 1, stroke: Bool = false) {
        if let rgb {
            var comps: (CGFloat, CGFloat, CGFloat, CGFloat) = (
                CGFloat(rgb >> 16) / 255,
                CGFloat((rgb >> 8) & 255) / 255,
                CGFloat(rgb & 255) / 255,
                alpha
            )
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
        } else {
            let color = (alpha < 1 ? labelColor.copy(alpha: labelColor.alpha * alpha) : nil) ?? labelColor
            if stroke { context.setStrokeColor(color) } else { context.setFillColor(color) }
        }
    }

    func invalidateChangedSegments(_ mask: UInt64, in view: NSView, leftPadding: CGFloat) {
        if mask == UInt64.max || columns.isEmpty {
            view.needsDisplay = true
            return
        }
        let viewH = view.bounds.height
        for col in columns {
            for row in col.rows where row.segmentIndex < 64 && (mask & (1 << UInt64(row.segmentIndex))) != 0 {
                view.setNeedsDisplay(CGRect(x: floor(leftPadding + col.originX), y: 0, width: ceil(col.width) + 1, height: viewH))
                break
            }
        }
    }

    func draw(_ segments: [MenuBarSegment], scale: CGFloat, dirtyRect: CGRect? = nil, isDark: Bool? = nil) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let labelCGColor = NSColor.labelColor.cgColor
        let alphas = labelAlphas(for: labelCGColor)
        context.textMatrix = .identity
        func drawText(_ string: String, font: NSFont, rgb: UInt32?, x: CGFloat, midY: CGFloat, room: CGFloat, leading: Bool = false, isStatic: Bool = false) {
            guard !string.isEmpty else { return }
            let run = glyphs(string, font: font, isStatic: isStatic)
            let fit = min(1, room / max(1, run.width))
            let left = leading ? x : x + ((room - run.width * fit) / 2).rounded()
            let baseline = ((midY - (font.ascender + font.descender) / 2) * scale).rounded() / scale
            Self.setRGB(rgb, in: context, labelColor: labelCGColor)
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
        if columns.isEmpty && runnerConfig == nil { drawText("—", font: labelFont, rgb: nil, x: 0, midY: 11, room: width, isStatic: true) }
        for col in columns {
            let x = col.originX
            if col.hasSeparator && !separator.isEmpty {
                let start = x - gap
                if dirtyRect == nil || (x >= dirtyRect!.minX && start <= dirtyRect!.maxX) {
                    if separator == "|" {
                        context.setFillColor(alphas.divider)
                        context.fill(CGRect(x: start + floor(gap / 2), y: 3, width: 1 / scale, height: 16))
                    } else { drawText(separator, font: labelFont, rgb: nil, x: start, midY: 11, room: gap, isStatic: true) }
                }
            }
            if let dirtyRect, x + col.width < dirtyRect.minX || x > dirtyRect.maxX { continue }
            for (line, row) in col.rows.enumerated() where segments.indices.contains(row.segmentIndex) {
                let segment = segments[row.segmentIndex]
                let paired = col.rows.count == 2
                let midY: CGFloat = paired ? (line == 0 ? 16 : 6) : col.valueMidY
                let graphMidY: CGFloat = col.sideBySideGraph ? (Self.barHeight * 0.5) : midY
                let textX = x + col.leadingInset
                let textWidth = col.sideBySideGraph ? col.textColumnWidth : (col.width - col.leadingInset - row.graphSpacing - row.graphWidth)
                if row.sampleWidth > 0 {
                    drawText(segment.text, font: row.font, rgb: segment.rgb, x: textX, midY: midY, room: textWidth, leading: paired)
                }
                let graphX: CGFloat
                if col.sideBySideGraph {
                    graphX = x + col.width - row.graphWidth
                } else if row.sampleWidth > 0 {
                    graphX = textX + textWidth + row.graphSpacing
                } else {
                    graphX = textX + ((col.width - col.leadingInset - row.graphWidth) * 0.5).rounded()
                }
                let useGradient = segment.colorMode == .gradient && segment.palette.count == 3
                let useLevel = segment.colorMode == .level
                switch row.graph {
                case .none: break
                case .sparkline, .histogram:
                    let boxH = row.graphHeight
                    let boxX = ((graphX + 1.0) * scale).rounded() / scale
                    let rawBoxY = ((graphMidY - boxH / 2) * scale).rounded() / scale
                    let boxY = min(Self.barHeight - 1.0 - boxH, max(1.0, rawBoxY))
                    let boxW = max(4, ((row.graphWidth - 2.0) * scale).rounded() / scale)
                    let boxRect = CGRect(x: boxX, y: boxY, width: boxW, height: boxH)
                    let box = graphBox(for: row.segmentIndex, boxRect: boxRect, scale: scale)

                    // Subtle recessed container so fixed 0–100% bounds are legible at a glance
                    context.saveGState()
                    context.setFillColor(alphas.boxFill)
                    context.addPath(box.fillPath)
                    context.fillPath()
                    context.setStrokeColor(alphas.boxStroke)
                    context.setLineWidth(box.strokeW)
                    context.addPath(box.strokePath)
                    context.strokePath()
                    context.restoreGState()

                    let innerLeft = box.innerLeft
                    let innerW = box.innerW
                    let innerBottom = box.innerBottom
                    let innerH = box.innerH
                    let innerTop = box.innerTop

                    if row.graph == .sparkline {
                        let count = segment.heights.count
                        if count >= 2 {
                            let hasTimeX = segment.xs.count == count
                            let stepX = innerW / CGFloat(count - 1)
                            func samplePt(_ idx: Int) -> CGPoint {
                                let xPos = hasTimeX
                                    ? innerLeft + (CGFloat(segment.xs[idx]) / 1000.0) * innerW
                                    : innerLeft + CGFloat(idx) * stepX
                                let frac = CGFloat(min(100, segment.heights[idx])) / 100.0
                                return CGPoint(x: xPos, y: innerBottom + frac * innerH)
                            }
                            let lastFrac = CGFloat(min(100, segment.heights[count - 1])) / 100.0
                            let lastPt = samplePt(count - 1)

                            context.saveGState()
                            context.addPath(box.clipPath)
                            context.clip()

                            let levelColored = useLevel && segment.barColors.count == count
                            let areaPath = CGMutablePath()
                            let strokePath: CGMutablePath?
                            if levelColored {
                                strokePath = nil
                                let firstPt = samplePt(0)
                                ChartCurve.traceSpline(
                                    0..<count,
                                    point: samplePt,
                                    move: { areaPath.move(to: $0) },
                                    line: { areaPath.addLine(to: $0) },
                                    curve: { to, c1, c2 in areaPath.addCurve(to: to, control1: c1, control2: c2) }
                                )
                                areaPath.addLine(to: CGPoint(x: lastPt.x, y: innerBottom))
                                areaPath.addLine(to: CGPoint(x: firstPt.x, y: innerBottom))
                                areaPath.closeSubpath()
                            } else {
                                let sp = CGMutablePath()
                                ChartCurve.append(0..<count, point: samplePt, baseline: innerBottom, stroke: sp, area: areaPath)
                                strokePath = sp
                            }

                            // Subtle area wash under monotone cubic spline
                            context.saveGState()
                            context.addPath(areaPath)
                            context.clip()
                            if (useGradient || useLevel), let fillGrad = paletteGradient(palette: segment.palette, alpha: 0.22) {
                                context.drawLinearGradient(fillGrad, start: CGPoint(x: 0, y: innerBottom), end: CGPoint(x: 0, y: innerTop), options: [])
                            } else if let wash = washGradient(rgb: segment.rgb, isDark: isDark) {
                                context.drawLinearGradient(wash, start: CGPoint(x: 0, y: innerBottom), end: CGPoint(x: 0, y: innerTop), options: [])
                            }
                            context.restoreGState()

                            // Crisp monotone cubic spline stroke (matches HistoryPlot)
                            context.saveGState()
                            context.setLineWidth(1.15)
                            context.setLineCap(.round)
                            context.setLineJoin(.round)
                            if levelColored {
                                // Batch consecutive same-color segments into a single strokePath() call
                                var prev = CGPoint.zero
                                var segIndex = 0
                                var activeColor: UInt32? = nil
                                var pathOpen = false
                                func flushBatch() {
                                    guard pathOpen else { return }
                                    context.strokePath()
                                    pathOpen = false
                                }
                                func prepareColor(_ rgb: UInt32) {
                                    if activeColor != rgb {
                                        flushBatch()
                                        activeColor = rgb
                                        Self.setRGB(rgb, in: context, labelColor: labelCGColor, stroke: true)
                                    }
                                    if !pathOpen {
                                        context.beginPath()
                                        context.move(to: prev)
                                        pathOpen = true
                                    }
                                }
                                ChartCurve.traceSpline(
                                    0..<count,
                                    point: samplePt,
                                    move: { prev = $0; segIndex = 0 },
                                    line: { to in
                                        segIndex += 1
                                        prepareColor(segment.barColors[min(segIndex, count - 1)])
                                        context.addLine(to: to)
                                        prev = to
                                    },
                                    curve: { to, c1, c2 in
                                        segIndex += 1
                                        prepareColor(segment.barColors[min(segIndex, count - 1)])
                                        context.addCurve(to: to, control1: c1, control2: c2)
                                        prev = to
                                    }
                                )
                                flushBatch()
                            } else if let strokePath {
                                context.addPath(strokePath)
                                if useGradient, let lineGrad = paletteGradient(palette: segment.palette, alpha: 1) {
                                    context.replacePathWithStrokedPath()
                                    context.clip()
                                    context.drawLinearGradient(lineGrad, start: CGPoint(x: 0, y: innerBottom), end: CGPoint(x: 0, y: innerTop), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                                } else {
                                    Self.setRGB(segment.rgb, in: context, labelColor: labelCGColor, stroke: true)
                                    context.strokePath()
                                }
                            }
                            context.restoreGState()
                            context.restoreGState() // end inner clip

                            // Live current-value endpoint dot
                            let dotR: CGFloat = boxH <= 9 ? 1.0 : 1.25
                            let clampedDotX = min(boxRect.maxX - dotR - 0.5, max(boxRect.minX + dotR + 0.5, lastPt.x))
                            let dotRect = CGRect(x: clampedDotX - dotR, y: lastPt.y - dotR, width: dotR * 2, height: dotR * 2)
                            context.saveGState()
                            if useLevel, let lastColor = segment.barColors.last {
                                Self.setRGB(lastColor, in: context, labelColor: labelCGColor)
                            } else if useGradient {
                                Self.setInterpolatedColor(palette: segment.palette, fraction: lastFrac, alpha: 1, in: context, stroke: false)
                            } else {
                                Self.setRGB(segment.rgb, in: context, labelColor: labelCGColor)
                            }
                            context.fillEllipse(in: dotRect)
                            context.restoreGState()
                        }
                    } else {
                        // Histogram (time-series vertical bars, right-aligned)
                        let count = segment.heights.count
                        if count >= 1 {
                            let barW: CGFloat = 1.5
                            let barGap: CGFloat = 0.5
                            let rightEdge = boxRect.maxX - 1.5
                            let grad = useGradient ? paletteGradient(palette: segment.palette, alpha: 1) : nil
                            context.saveGState()
                            if let grad {
                                // Single compound clip + single drawLinearGradient call across all bars
                                var hasBars = false
                                context.beginPath()
                                for i in 0..<count {
                                    let slotFromRight = count - 1 - i
                                    let barX = rightEdge - CGFloat(slotFromRight + 1) * barW - CGFloat(slotFromRight) * barGap
                                    if barX < innerLeft - 0.1 { continue }
                                    let raw = segment.heights[i]
                                    guard raw > 0 else { continue }
                                    let barH = max(1.0, innerH * CGFloat(min(100, raw)) / 100.0)
                                    context.addRect(CGRect(x: barX, y: innerBottom, width: barW, height: barH))
                                    hasBars = true
                                }
                                if hasBars {
                                    context.clip()
                                    context.drawLinearGradient(grad, start: CGPoint(x: 0, y: innerBottom), end: CGPoint(x: 0, y: innerTop), options: [])
                                }
                            } else if useLevel && segment.barColors.count == count {
                                var lastBarRGB: UInt32? = nil
                                for i in 0..<count {
                                    let slotFromRight = count - 1 - i
                                    let barX = rightEdge - CGFloat(slotFromRight + 1) * barW - CGFloat(slotFromRight) * barGap
                                    if barX < innerLeft - 0.1 { continue }
                                    let raw = segment.heights[i]
                                    guard raw > 0 else { continue }
                                    let barH = max(1.0, innerH * CGFloat(min(100, raw)) / 100.0)
                                    let c = segment.barColors[i]
                                    if lastBarRGB != c {
                                        lastBarRGB = c
                                        Self.setRGB(c, in: context, labelColor: labelCGColor)
                                    }
                                    context.fill(CGRect(x: barX, y: innerBottom, width: barW, height: barH))
                                }
                            } else {
                                if let rgb = segment.rgb {
                                    Self.setRGB(rgb, in: context, labelColor: labelCGColor)
                                } else {
                                    context.setFillColor(alphas.barMono)
                                }
                                var hasBars = false
                                for i in 0..<count {
                                    let slotFromRight = count - 1 - i
                                    let barX = rightEdge - CGFloat(slotFromRight + 1) * barW - CGFloat(slotFromRight) * barGap
                                    if barX < innerLeft - 0.1 { continue }
                                    let raw = segment.heights[i]
                                    guard raw > 0 else { continue }
                                    let barH = max(1.0, innerH * CGFloat(min(100, raw)) / 100.0)
                                    context.addRect(CGRect(x: barX, y: innerBottom, width: barW, height: barH))
                                    hasBars = true
                                }
                                if hasBars { context.fillPath() }
                            }
                            context.restoreGState()
                        }
                    }
                case .bar:
                    let barW: CGFloat = 4.0
                    let barH = row.graphHeight
                    let radius = barW / 2
                    let barY = min(Self.barHeight - 1.0 - barH, max(1.0, graphMidY - barH / 2))
                    let rect = CGRect(x: graphX + 2.5, y: barY, width: barW, height: barH)
                    let levelTint = useLevel ? segment.barColors.first : nil
                    let activeRGB = levelTint ?? segment.rgb
                    if useGradient || activeRGB == nil {
                        context.setFillColor(alphas.trackFill)
                    } else {
                        Self.setRGB(activeRGB, in: context, labelColor: labelCGColor, alpha: 0.20)
                    }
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
                            Self.setRGB(activeRGB, in: context, labelColor: labelCGColor)
                            context.addPath(pill)
                            context.fillPath()
                        }
                    }
                case .ring:
                    let diameter = row.graphHeight
                    let radius = diameter / 2
                    let centerY = min(Self.barHeight - 1.0 - radius, max(1.0 + radius, graphMidY))
                    let center = CGPoint(x: graphX + 1.5 + radius, y: centerY)
                    let lineW: CGFloat = diameter <= 9 ? 1.4 : 1.75
                    let arcR = radius - lineW / 2
                    let levelTint = useLevel ? segment.barColors.first : nil
                    let activeRGB = levelTint ?? segment.rgb
                    context.saveGState()
                    context.setLineWidth(lineW)
                    context.setLineCap(.round)
                    if useGradient || activeRGB == nil {
                        context.setStrokeColor(alphas.trackFill)
                    } else {
                        Self.setRGB(activeRGB, in: context, labelColor: labelCGColor, alpha: 0.20, stroke: true)
                    }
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
                            Self.setRGB(activeRGB, in: context, labelColor: labelCGColor, stroke: true)
                            context.addArc(center: center, radius: arcR,
                                           startAngle: start, endAngle: start - .pi * 2 * frac, clockwise: true)
                            context.strokePath()
                        }
                    }
                    context.restoreGState()
                }
            }
            if let label = col.caption {
                let captionX = col.sideBySideGraph ? (x + col.leadingInset) : x
                let captionRoom = col.sideBySideGraph ? col.textColumnWidth : col.width
                drawText(label, font: col.captionFont, rgb: nil, x: captionX, midY: col.captionMidY, room: captionRoom, isStatic: true)
            }
        }
    }
}
