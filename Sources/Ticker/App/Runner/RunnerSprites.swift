import AppKit
import CoreGraphics
import Foundation

extension MenuBarRunner {
    static func makeRGBContext(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    /// 2-byte/px Gray+Alpha context for monochrome menu bar frames (50% less pixel memory than RGBA).
    static func makeGrayAlphaContext(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 2,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    /// Downscales any frame to 2x Retina menu bar height (44 px), clamped to max width 108 px,
    /// keeping RAM under ~0.5 MB even for large imported GIFs.
    static func normalizeFrame(_ image: CGImage, pixelArt: Bool = false) -> CGImage? {
        let srcW = CGFloat(image.width)
        let srcH = CGFloat(image.height)
        guard srcW > 0, srcH > 0 else { return nil }
        let targetH: CGFloat = customHeight * 2 // 44 px (2x Retina for 22 pt menu bar icon)
        let maxW: CGFloat = maxCustomWidthPt * 2 // 108 px
        let minW: CGFloat = minCustomWidthPt * 2 // 28 px
        let scale = min(targetH / srcH, maxW / srcW)
        let dstW = max(Int(minW), min(Int(maxW), Int((srcW * scale).rounded())))
        let dstH = Int(targetH)
        let drawW = srcW * scale
        let drawH = srcH * scale
        let drawRect = CGRect(x: (CGFloat(dstW) - drawW) * 0.5, y: (CGFloat(dstH) - drawH) * 0.5, width: drawW, height: drawH)

        guard let ctx = makeRGBContext(width: dstW, height: dstH) else { return nil }
        ctx.interpolationQuality = (pixelArt && srcH <= targetH) ? .none : .high
        ctx.draw(image, in: drawRect)
        return ctx.makeImage()
    }

    /// Detects monochrome silhouette sprites (such as RunCat RunnerGallery packs) so they
    /// automatically render as adaptive template icons in Light/Dark mode.
    static func detectMonochrome(_ image: CGImage) -> Bool {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let ctx = makeRGBContext(width: w, height: h), let data = ctx.data else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let ptr = data.assumingMemoryBound(to: UInt8.self)
        var visible = 0
        var colorful = 0
        var transparent = 0
        let total = w * h
        for i in 0..<total {
            let off = i * 4
            let a = ptr[off + 3]
            if a < 32 { transparent += 1; continue }
            visible += 1
            // Unpremultiply approximate chroma check
            let r = Int(ptr[off])
            let g = Int(ptr[off + 1])
            let b = Int(ptr[off + 2])
            let spread = max(r, g, b) - min(r, g, b)
            if spread > 22 { colorful += 1 }
        }
        // Must have transparency (silhouette) and virtually no colored pixels
        guard visible > 0, transparent > total / 10 else { return false }
        return Double(colorful) / Double(visible) < 0.02
    }

    static func renderFrames(resolved: ResolvedRunner, asset: CustomAsset?, scale: CGFloat,
                             appearance: NSAppearance, rgb: UInt32?) -> [CGImage] {
        let style = RunnerStyle(rawValue: resolved.style) ?? .cat
        if style == .custom, let asset, !asset.frames.isEmpty, !(resolved.template ?? asset.isMonochrome) {
            return asset.frames
        }
        let backingScale = max(1, scale)
        let hasCustom = style == .custom && asset != nil && !(asset?.frames.isEmpty ?? true)
        let count = hasCustom ? asset!.frames.count : (style == .custom ? RunnerStyle.cat.builtinFrameCount : style.builtinFrameCount)
        let logicalW = hasCustom ? asset!.width : width
        let logicalH = hasCustom ? customHeight : height
        let pxW = max(1, Int((logicalW * backingScale).rounded()))
        let pxH = max(1, Int((logicalH * backingScale).rounded()))
        var out: [CGImage] = []
        var composited: [ObjectIdentifier: CGImage] = [:]
        out.reserveCapacity(count)
        appearance.performAsCurrentDrawingAppearance {
            let nsColor = rgb.map {
                NSColor(srgbRed: CGFloat($0 >> 16) / 255, green: CGFloat(($0 >> 8) & 255) / 255, blue: CGFloat($0 & 255) / 255, alpha: 1)
            } ?? NSColor.labelColor
            for f in 0..<count {
                let sourceID = hasCustom ? asset.map { ObjectIdentifier($0.frames[f]) } : nil
                if let sourceID, let previous = composited[sourceID] {
                    out.append(previous)
                    continue
                }
                guard let ctx = (rgb == nil ? makeGrayAlphaContext(width: pxW, height: pxH) : makeRGBContext(width: pxW, height: pxH)) else { continue }
                let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = nsCtx
                ctx.scaleBy(x: backingScale, y: backingScale)
                draw(resolved: resolved, asset: asset, frame: f, in: ctx, origin: .zero, color: nsColor)
                NSGraphicsContext.restoreGraphicsState()
                if let img = ctx.makeImage() {
                    out.append(img)
                    if let sourceID { composited[sourceID] = img }
                }
            }
        }
        return out
    }

    // MARK: - Drawing (Built-in Vector + Custom Imported Frames)

    static func draw(resolved: ResolvedRunner, asset: CustomAsset?, frame: Int, in context: CGContext, origin: CGPoint, color: NSColor) {
        let style = RunnerStyle(rawValue: resolved.style) ?? .cat
        if style == .custom {
            if let asset, !asset.frames.isEmpty {
                let image = asset.frames[abs(frame) % asset.frames.count]
                let rect = CGRect(x: origin.x, y: origin.y, width: asset.width, height: customHeight)
                let useTemplate = resolved.template ?? asset.isMonochrome
                context.saveGState()
                defer { context.restoreGState() }
                if useTemplate {
                    context.clip(to: rect, mask: image)
                    color.setFill()
                    context.fill(rect)
                } else {
                    context.interpolationQuality = .high
                    context.draw(image, in: rect)
                }
                return
            }
            // Fallback to cat silhouette if custom asset is missing
            draw(style: .cat, frame: frame, in: context, origin: origin, color: color)
            return
        }
        draw(style: style, frame: frame, in: context, origin: origin, color: color)
    }

    // MARK: - Cached Procedural Sprite Frames (24x18 design box, bottom-left origin)

    private struct SpriteFrame {
        let fills: [CGPath]
        let stroke: CGPath?
        let lineWidth: CGFloat
    }

    private static let catFrames: [SpriteFrame] = (0..<5).map(buildCatFrame)
    private static let dogFrames: [SpriteFrame] = (0..<5).map(buildDogFrame)
    private static let birdFrames: [SpriteFrame] = (0..<4).map(buildBirdFrame)
    private static let turbineFrames: [SpriteFrame] = (0..<6).map(buildTurbineFrame)

    static func draw(style: RunnerStyle, frame: Int, in context: CGContext, origin: CGPoint, color: NSColor) {
        let frames: [SpriteFrame]
        switch style {
        case .cat, .custom: frames = catFrames
        case .dog: frames = dogFrames
        case .bird: frames = birdFrames
        case .turbine: frames = turbineFrames
        }
        let sprite = frames[abs(frame) % frames.count]
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: origin.x, y: origin.y)
        color.setFill()
        for path in sprite.fills {
            context.addPath(path)
            context.fillPath()
        }
        if let stroke = sprite.stroke {
            color.setStroke()
            context.setLineWidth(sprite.lineWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(stroke)
            context.strokePath()
        }
    }

    // MARK: - Running Cat (5-frame feline bound; coordinates stored as tenths of a point)

    private static let catTable: [Int16] = [
        86, 4, 186, 114, 34, 112, 10, 102, 158, 82, 190, 64, 220, 58, 148, 78, 176, 54, 200, 40, 78, 82, 52, 58, 24, 44, 88, 78, 68, 52, 48, 32,
        84, 10, 180, 112, 40, 126, 18, 138, 156, 82, 168, 52, 176, 22, 146, 80, 146, 50, 138, 24, 80, 84, 72, 54, 56, 32, 90, 82, 94, 52, 84, 28,
        90, 24, 172, 114, 44, 138, 22, 154, 148, 84, 134, 54, 120, 24, 140, 82, 120, 54, 106, 36, 86, 88, 112, 58, 138, 24, 94, 86, 122, 58, 148, 38,
        92, 12, 182, 120, 38, 130, 15, 128, 156, 88, 184, 72, 210, 64, 148, 86, 170, 62, 188, 46, 80, 86, 74, 52, 66, 20, 90, 84, 94, 52, 92, 20,
        95, 2, 188, 122, 34, 122, 12, 116, 160, 90, 192, 74, 222, 70, 150, 88, 178, 66, 202, 52, 76, 90, 54, 66, 30, 54, 86, 86, 68, 60, 50, 42
    ]

    private static func pt10(_ x: Int16, _ y: Int16) -> CGPoint {
        CGPoint(x: CGFloat(x) * 0.1, y: CGFloat(y) * 0.1)
    }

    private static func polyFill(_ coords: [CGPoint]) -> CGPath {
        let p = CGMutablePath()
        p.addLines(between: coords)
        p.closeSubpath()
        return p
    }

    private static func buildCatFrame(_ index: Int) -> SpriteFrame {
        let b = index * 32
        let bodyY = CGFloat(catTable[b]) * 0.1
        let arch = CGFloat(catTable[b + 1]) * 0.1
        let headX = CGFloat(catTable[b + 2]) * 0.1
        let headY = CGFloat(catTable[b + 3]) * 0.1
        let rumpX: CGFloat = 6.8
        let chestX = headX - 2.6
        let midX = (rumpX + chestX) * 0.5

        let torso = CGMutablePath()
        torso.move(to: CGPoint(x: rumpX, y: bodyY + 1.0))
        torso.addQuadCurve(to: CGPoint(x: chestX, y: bodyY + 1.6), control: CGPoint(x: midX, y: bodyY + 2.3 + arch))
        torso.addLine(to: CGPoint(x: chestX + 0.6, y: bodyY - 1.5))
        torso.addQuadCurve(to: CGPoint(x: rumpX + 0.4, y: bodyY - 1.4), control: CGPoint(x: midX, y: bodyY - 1.6 + arch * 0.6))
        torso.addQuadCurve(to: CGPoint(x: rumpX, y: bodyY + 1.0), control: CGPoint(x: rumpX - 1.2, y: bodyY - 0.2))
        torso.closeSubpath()

        let fills: [CGPath] = [
            torso,
            spriteEllipse(CGRect(x: headX - 2.4, y: headY - 2.1, width: 5.2, height: 4.3)),
            polyFill([CGPoint(x: headX - 1.6, y: headY + 1.4), CGPoint(x: headX - 1.1, y: headY + 4.3), CGPoint(x: headX + 0.3, y: headY + 1.7)]),
            polyFill([CGPoint(x: headX + 0.1, y: headY + 1.5), CGPoint(x: headX + 1.2, y: headY + 4.1), CGPoint(x: headX + 2.0, y: headY + 1.3)]),
            polyFill([CGPoint(x: chestX - 1.2, y: bodyY + 1.4), CGPoint(x: headX - 1.4, y: headY + 1.0), CGPoint(x: headX - 0.2, y: headY - 1.6), CGPoint(x: chestX + 0.6, y: bodyY - 1.4)])
        ]

        let stroke = CGMutablePath()
        stroke.move(to: CGPoint(x: rumpX, y: bodyY + 0.6))
        stroke.addQuadCurve(to: pt10(catTable[b + 6], catTable[b + 7]), control: pt10(catTable[b + 4], catTable[b + 5]))
        for l in 0..<4 {
            let o = b + 8 + l * 6
            stroke.move(to: pt10(catTable[o], catTable[o + 1]))
            stroke.addLine(to: pt10(catTable[o + 2], catTable[o + 3]))
            stroke.addLine(to: pt10(catTable[o + 4], catTable[o + 5]))
        }
        return SpriteFrame(fills: fills, stroke: stroke, lineWidth: 1.85)
    }

    // MARK: - Running Dog (5-frame lively hound)

    private static let dogTable: [Int16] = [
        2, 2, -6, 34, 44, 152, -8, 182, -32, 206, 44, 140, -10, 164, -36, 182, 30, 74, -8, 50, -32, 28, 42, 86, -10, 66, -36, 50, 30,
        -4, 5, 2, 26, 36, 150, -8, 160, -36, 166, 20, 138, -10, 138, -36, 132, 22, 76, -8, 74, -36, 62, 28, 88, -10, 94, -36, 88, 24,
        5, 13, 8, 42, 50, 146, -8, 130, -34, 114, 26, 136, -10, 116, -32, 102, 38, 82, -8, 106, -32, 130, 26, 92, -10, 118, -30, 140, 38,
        8, 6, 4, 48, 46, 152, -8, 178, -28, 198, 50, 142, -10, 162, -34, 176, 38, 76, -8, 72, -38, 64, 20, 88, -10, 92, -38, 90, 20,
        5, 1, -4, 30, 40, 154, -8, 184, -26, 208, 54, 142, -10, 168, -32, 188, 40, 74, -8, 54, -30, 34, 48, 86, -10, 70, -34, 54, 36
    ]

    private static func buildDogFrame(_ index: Int) -> SpriteFrame {
        let b = index * 29
        let y0: CGFloat = 8.4 + CGFloat(dogTable[b]) * 0.1
        let arch = CGFloat(dogTable[b + 1]) * 0.1
        let earSwing = CGFloat(dogTable[b + 2]) * 0.1
        let hx: CGFloat = 17.6, hy: CGFloat = y0 + 3.2

        let torso = CGMutablePath()
        torso.move(to: CGPoint(x: 6.4, y: y0 + 1.5))
        torso.addQuadCurve(to: CGPoint(x: 15.6, y: y0 + 2.0), control: CGPoint(x: 11.0, y: y0 + 2.6 + arch))
        torso.addLine(to: CGPoint(x: 16.4, y: y0 - 1.8))
        torso.addQuadCurve(to: CGPoint(x: 6.8, y: y0 - 1.6), control: CGPoint(x: 11.4, y: y0 - 1.9 + arch * 0.4))
        torso.addQuadCurve(to: CGPoint(x: 6.4, y: y0 + 1.5), control: CGPoint(x: 5.2, y: y0))
        torso.closeSubpath()

        let ear = CGMutablePath()
        ear.move(to: CGPoint(x: hx - 0.6, y: hy + 1.6))
        ear.addQuadCurve(to: CGPoint(x: hx - 2.4 + earSwing, y: hy - 1.4), control: CGPoint(x: hx - 2.8 + earSwing, y: hy + 1.0))
        ear.addQuadCurve(to: CGPoint(x: hx + 0.4, y: hy + 0.6), control: CGPoint(x: hx - 0.8, y: hy - 1.0))
        ear.closeSubpath()

        let fills: [CGPath] = [
            torso,
            spriteEllipse(CGRect(x: hx - 2.3, y: hy - 2.0, width: 4.5, height: 4.3)),
            CGPath(roundedRect: CGRect(x: hx + 1.0, y: hy - 1.4, width: 3.4, height: 2.5), cornerWidth: 1.1, cornerHeight: 1.1, transform: nil),
            ear,
            polyFill([CGPoint(x: 14.2, y: y0 + 1.6), CGPoint(x: hx - 1.4, y: hy + 1.2), CGPoint(x: hx + 0.4, y: hy - 1.6), CGPoint(x: 16.2, y: y0 - 1.6)])
        ]

        let stroke = CGMutablePath()
        stroke.move(to: CGPoint(x: 6.2, y: y0 + 1.2))
        stroke.addQuadCurve(to: CGPoint(x: CGFloat(dogTable[b + 3]) * 0.1, y: y0 + CGFloat(dogTable[b + 4]) * 0.1),
                            control: CGPoint(x: 4.5, y: y0 + 2.2))
        for l in 0..<4 {
            let o = b + 5 + l * 6
            stroke.move(to: CGPoint(x: CGFloat(dogTable[o]) * 0.1, y: y0 + CGFloat(dogTable[o + 1]) * 0.1))
            stroke.addLine(to: CGPoint(x: CGFloat(dogTable[o + 2]) * 0.1, y: y0 + CGFloat(dogTable[o + 3]) * 0.1))
            stroke.addLine(to: pt10(dogTable[o + 4], dogTable[o + 5]))
        }
        return SpriteFrame(fills: fills, stroke: stroke, lineWidth: 1.95)
    }

    // MARK: - Flying Bird (4-frame wingbeat)

    private static let birdTable: [Int16] = [
        -6, 102, 10, 80, 86, 122, 58, 144, 12, 142, 56,
        4, 96, 10, 54, 52, 98, 44, 148, 8, 124, 34,
        10, 100, -2, 74, -74, 114, -48, 146, -4, 138, -44,
        2, 100, -1, 64, -42, 100, -32, 146, 0, 126, -24
    ]

    private static func buildBirdFrame(_ index: Int) -> SpriteFrame {
        let b = index * 11
        let y0: CGFloat = 8.4 + CGFloat(birdTable[b]) * 0.1
        let body = CGMutablePath()
        body.move(to: CGPoint(x: 2.2, y: y0 + 1.4))
        body.addLine(to: CGPoint(x: 6.4, y: y0 + 0.6))
        body.addQuadCurve(to: CGPoint(x: 16.6, y: y0 + 2.2), control: CGPoint(x: 11.6, y: y0 + 2.8))
        body.addQuadCurve(to: CGPoint(x: 20.0, y: y0 + 1.4), control: CGPoint(x: 18.6, y: y0 + 2.6))
        body.addLine(to: CGPoint(x: 22.4, y: y0 + 0.8))
        body.addLine(to: CGPoint(x: 19.6, y: y0 - 0.2))
        body.addQuadCurve(to: CGPoint(x: 6.4, y: y0 - 1.4), control: CGPoint(x: 14.0, y: y0 - 2.6))
        body.addLine(to: CGPoint(x: 1.8, y: y0 - 1.8))
        body.addLine(to: CGPoint(x: 4.4, y: y0 - 0.2))
        body.closeSubpath()

        func wpt(_ o: Int) -> CGPoint {
            CGPoint(x: CGFloat(birdTable[b + o]) * 0.1, y: y0 + CGFloat(birdTable[b + o + 1]) * 0.1)
        }
        let wing = CGMutablePath()
        wing.move(to: wpt(1))
        wing.addQuadCurve(to: wpt(3), control: wpt(5))
        wing.addQuadCurve(to: wpt(7), control: wpt(9))
        wing.closeSubpath()
        return SpriteFrame(fills: [body, wing], stroke: nil, lineWidth: 0)
    }

    // MARK: - Spinning Turbine (6-frame 3-blade rotor)

    private static func spriteEllipse(_ rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        path.addEllipse(in: rect)
        return path
    }

    private static func buildTurbineFrame(_ index: Int) -> SpriteFrame {
        let cx: CGFloat = 12, cy: CGFloat = 9
        let baseAngle = CGFloat(index) * (.pi / 9)
        var fills = [spriteEllipse(CGRect(x: cx - 2.0, y: cy - 2.0, width: 4.0, height: 4.0))]

        for b in 0..<3 {
            let a = baseAngle + CGFloat(b) * (2 * .pi / 3)
            let blade = CGMutablePath()
            let p0 = CGPoint(x: cx + cos(a - 0.25) * 1.8, y: cy + sin(a - 0.25) * 1.8)
            let tip = CGPoint(x: cx + cos(a + 0.30) * 6.9, y: cy + sin(a + 0.30) * 6.9)
            let c1 = CGPoint(x: cx + cos(a - 0.42) * 5.8, y: cy + sin(a - 0.42) * 5.8)
            let c2 = CGPoint(x: cx + cos(a + 0.68) * 5.0, y: cy + sin(a + 0.68) * 5.0)
            let p1 = CGPoint(x: cx + cos(a + 0.28) * 1.8, y: cy + sin(a + 0.28) * 1.8)
            blade.move(to: p0)
            blade.addQuadCurve(to: tip, control: c1)
            blade.addQuadCurve(to: p1, control: c2)
            blade.closeSubpath()
            fills.append(blade)
        }

        let stroke = CGMutablePath()
        stroke.addEllipse(in: CGRect(x: cx - 7.8, y: cy - 7.8, width: 15.6, height: 15.6))
        return SpriteFrame(fills: fills, stroke: stroke, lineWidth: 1.15)
    }
}
