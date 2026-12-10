import AppKit
import CoreGraphics
import Foundation
import ImageIO

extension PetPack {
    static func fileVerticalTrimRatio(in manifest: PetPackManifest) -> CGFloat {
        let ch = manifest.canvas.h
        guard ch > 32 else { return 1.0 }
        let baseline = manifest.anchor?.baseline ?? (manifest.contentBox.y + manifest.contentBox.h)
        guard baseline > 0, baseline < ch * 0.96 else { return 1.0 }
        let padded = min(ch, baseline + max(4, ch * 0.04))
        return CGFloat(min(1.0, max(0.5, padded / ch)))
    }

    private static func decodeFileAnimation(
        at fileURL: URL,
        manifest: PetPackManifest,
        thumbnailOnly: Bool
    ) -> MenuBarRunner.CustomAsset? {
        let frames: [CGImage]
        let durations: [Double]?
        let trimRatio = fileVerticalTrimRatio(in: manifest)

        if fileURL.pathExtension.lowercased() == "svg" {
            guard let nsImg = NSImage(contentsOf: fileURL) else { return nil }
            let size = nsImg.size
            let aspect = (size.width > 0 && size.height > 0) ? (size.width / (size.height * trimRatio)) : 1.0
            let targetH = Int((MenuBarRunner.customHeight * 2).rounded())
            let targetW = max(Int(MenuBarRunner.minCustomWidthPt * 2),
                              min(Int(MenuBarRunner.maxCustomWidthPt * 2), Int((CGFloat(targetH) * aspect).rounded())))
            guard let ctx = MenuBarRunner.makeRGBContext(width: targetW, height: targetH) else { return nil }
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            let drawH = CGFloat(targetH) / trimRatio
            let drawY = CGFloat(targetH) - drawH
            nsImg.draw(in: NSRect(x: 0, y: drawY, width: CGFloat(targetW), height: drawH),
                       from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            guard let cg = ctx.makeImage() else { return nil }
            frames = [cg]
            durations = nil
        } else {
            (frames, durations) = MenuBarRunner.decodeImageFrames(at: fileURL, thumbnailOnly: thumbnailOnly, trimRatio: trimRatio)
        }
        guard let first = frames.first else { return nil }
        let aspect = CGFloat(first.width) / max(1, CGFloat(first.height))
        let logicalWidth = MenuBarRunner.logicalWidth(forAspect: aspect)
        return MenuBarRunner.CustomAsset(
            frames: frames,
            frameDurations: durations,
            averageFrameDuration: durations.map { $0.reduce(0, +) / Double($0.count) },
            width: logicalWidth,
            displayNames: [:],
            fallbackName: manifest.displayName,
            isMonochrome: MenuBarRunner.detectMonochrome(first),
            animationCount: manifest.animations.count
        )
    }

    /// Shared body-anchored stage viewport in art-pixel coordinates (top-left origin) across all
    /// animations of a dsh-Go pack: keeps the character body large (~18–21 pt in the 22 pt menu bar),
    /// feet baseline pixel-locked, and width identical across every state.
    static func stageRect(in manifest: PetPackManifest) -> CGRect {
        let cb = CGRect(x: manifest.contentBox.x, y: manifest.contentBox.y,
                        width: max(1, manifest.contentBox.w), height: max(1, manifest.contentBox.h))
        var minX = cb.minX, minY = cb.minY, maxX = cb.maxX, maxY = cb.maxY
        for anim in manifest.animations.values where anim.frameW > 0 {
            if let b = anim.box, b.w > 0, b.h > 0 {
                minX = min(minX, b.x)
                minY = min(minY, b.y)
                maxX = max(maxX, b.x + b.w)
                maxY = max(maxY, b.y + b.h)
            }
        }
        let bottom = cb.maxY
        let top = max(minY, bottom - cb.height * 1.28)
        let anchorX = manifest.anchor?.x ?? cb.midX
        let halfW = min(max(anchorX - minX, maxX - anchorX), cb.width * 0.70)
        let left = max(minX, anchorX - halfW)
        let right = min(maxX, anchorX + halfW)
        let w = max(cb.width, right - left)
        let h = max(cb.height, bottom - top)
        if w > 0, h > 0, w.isFinite, h.isFinite {
            return CGRect(x: left, y: top, width: w, height: h)
        }
        return CGRect(x: 0, y: 0, width: max(1, manifest.canvas.w), height: max(1, manifest.canvas.h))
    }

    static func logicalWidth(in manifest: PetPackManifest, directory: URL? = nil) -> CGFloat {
        let hasSpriteSheet = manifest.animations.values.contains { $0.frameW > 0 }
        if hasSpriteSheet {
            let stage = stageRect(in: manifest)
            let aspect = stage.width / max(1, stage.height)
            return MenuBarRunner.logicalWidth(forAspect: aspect)
        }
        // File-based theme pack (e.g. Clawd-on-Desk APNG/GIF): read image headers only (no pixel decode)
        // to reserve the widest state's slot width and prevent horizontal menu bar shifting.
        guard let directory else { return MenuBarRunner.width }
        if let cached = cachedLogicalWidth(in: directory) { return cached }
        let trimRatio = fileVerticalTrimRatio(in: manifest)
        var maxW: CGFloat = 0
        var seen = Set<String>()
        for anim in manifest.animations.values {
            guard seen.insert(anim.sheet).inserted else { continue }
            let fileURL = directory.appendingPathComponent(anim.sheet)
            if let w = MenuBarRunner.headerLogicalWidth(at: fileURL, verticalTrimRatio: trimRatio) {
                maxW = max(maxW, w)
            }
        }
        let resolved = maxW > 0 ? maxW : MenuBarRunner.width
        storeLogicalWidth(resolved, in: directory)
        return resolved
    }

    /// Extracts a crisp full-resolution first frame from a pet pack for notification thumbnails.
    /// Supports exact names as well as case-insensitive prefix matching on state/animation names
    /// (including hyphenated segments like `calico-happy` matching `hap`).
    @inline(never)
    static func decodeNotificationImage(
        at directory: URL,
        animation requested: String?
    ) -> (image: CGImage, pixelArt: Bool)? {
        guard let manifest = loadManifest(in: directory),
              let animName = resolveNotificationAction(requested, in: manifest),
              let anim = manifest.animations[animName] else { return nil }

        let sheetURL = directory.appendingPathComponent(anim.sheet)
        if anim.frameW == 0 {
            if sheetURL.pathExtension.lowercased() == "svg" {
                guard let nsImg = NSImage(contentsOf: sheetURL),
                      let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
                return (cg, false)
            }
            guard let img = MenuBarRunner.notificationFrame(at: sheetURL, preservePixels: manifest.isPixelArt) else { return nil }
            return (img, manifest.isPixelArt)
        }
        guard let firstRef = anim.frames.first, anim.frameW > 0, anim.frameH > 0, anim.cols > 0,
              let src = CGImageSourceCreateWithURL(sheetURL as CFURL, MenuBarRunner.uncachedSourceOptions),
              let sheet = CGImageSourceCreateImageAtIndex(src, 0, MenuBarRunner.uncachedSourceOptions) else { return nil }
        let col = firstRef.i % anim.cols
        let row = firstRef.i / anim.cols
        guard firstRef.i >= 0, col < sheet.width / anim.frameW, row < sheet.height / anim.frameH,
              let cropped = sheet.cropping(to: CGRect(x: col * anim.frameW, y: row * anim.frameH, width: anim.frameW, height: anim.frameH)) else {
            return nil
        }
        return (cropped, manifest.isPixelArt)
    }

    @inline(never)
    private static func resolveNotificationAction(_ raw: String?, in manifest: PetPackManifest) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            let needle = trimmed.lowercased()
            if manifest.animations[trimmed] != nil { return trimmed }
            if let exactAnim = manifest.animations.keys.first(where: { $0.lowercased() == needle }) { return exactAnim }
            if let exactState = manifest.states.keys.first(where: { $0.lowercased() == needle }),
               let resolved = resolveAnimationName(for: exactState, in: manifest) { return resolved }
            if let st = orderedStates(in: manifest).first(where: { $0.lowercased().hasPrefix(needle) }),
               let resolved = resolveAnimationName(for: st, in: manifest) { return resolved }
            let anims = orderedAnimations(in: manifest)
            if let anim = anims.first(where: { $0.lowercased().hasPrefix(needle) }) { return anim }
            if let anim = anims.first(where: { $0.lowercased().split(separator: "-").dropFirst().contains { $0.hasPrefix(needle) } }) {
                return anim
            }
        }
        for candidate in ["notification", "attention", "happy", "idle"]
            where manifest.animations[candidate] != nil || manifest.states[candidate] != nil {
            if let resolved = resolveAnimationName(for: candidate, in: manifest) { return resolved }
        }
        return resolveAnimationName(for: nil, in: manifest)
    }

    // MARK: - Lazy Animation Decoding

    private struct CachedSheet {
        let path: String
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: off_t
        let image: CGImage
    }
    private static let sheetCacheLock = NSLock()
    private static var lastDecodedSheet: CachedSheet?
    private static var sheetCacheGeneration = 0
    private static let decodedImageOptions = [
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceShouldCache: true
    ] as CFDictionary

    static func clearSheetDecodeCache() {
        sheetCacheLock.lock()
        lastDecodedSheet = nil
        sheetCacheGeneration &+= 1
        sheetCacheLock.unlock()
    }

    private static func loadSheetImage(at sheetURL: URL, allowCache: Bool) -> CGImage? {
        let path = sheetURL.path
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        var generation = 0
        if allowCache {
            sheetCacheLock.lock()
            generation = sheetCacheGeneration
            if let hit = lastDecodedSheet,
               hit.path == path, hit.mtimeSec == st.st_mtimespec.tv_sec,
               hit.mtimeNsec == st.st_mtimespec.tv_nsec, hit.size == st.st_size {
                let img = hit.image
                sheetCacheLock.unlock()
                return img
            }
            sheetCacheLock.unlock()
        }

        // Decode one atlas for all cell crops without copying it into a second bitmap.
        guard let src = CGImageSourceCreateWithURL(sheetURL as CFURL, MenuBarRunner.uncachedSourceOptions),
              let image = CGImageSourceCreateImageAtIndex(src, 0, decodedImageOptions),
              image.width > 0, image.height > 0 else { return nil }
        // Large atlases are transient. A preview session can otherwise hold up to 64 MiB
        // for the last sheet alone, even after every visible cell has been composited.
        // Budget for up to 16 bits per channel, including alpha.
        if allowCache, image.width <= (1024 * 1024) / image.height {
            sheetCacheLock.lock()
            if generation == sheetCacheGeneration, !Task.isCancelled {
                lastDecodedSheet = CachedSheet(path: path, mtimeSec: st.st_mtimespec.tv_sec,
                                               mtimeNsec: st.st_mtimespec.tv_nsec, size: st.st_size, image: image)
            }
            sheetCacheLock.unlock()
        }
        return image
    }

    static func decodeAnimation(
        at directory: URL,
        animation requested: String?,
        thumbnailOnly: Bool = false,
        maximumSpriteWidth: Int? = nil
    ) -> MenuBarRunner.CustomAsset? {
        guard let manifest = loadManifest(in: directory),
              let animName = resolveAnimationName(for: requested, in: manifest),
              let anim = manifest.animations[animName] else { return nil }

        let sheetURL = directory.appendingPathComponent(anim.sheet)
        if anim.frameW == 0 {
            guard maximumSpriteWidth == nil else { return nil }
            return decodeFileAnimation(at: sheetURL, manifest: manifest, thumbnailOnly: thumbnailOnly)
        }
        guard !anim.frames.isEmpty, anim.frameW > 0, anim.frameH > 0, anim.cols > 0 else { return nil }
        // Never retain a 14-64 MB full spritesheet in static cache for one-off thumbnail decodes
        // (e.g. listLibrary() across distinct packs or AlertNotifications temp ZIP extractions).
        let retainSheet = !thumbnailOnly && (maximumSpriteWidth != nil || MenuBarRunner.isPreviewAllActive)
        let sheet: CGImage
        if thumbnailOnly {
            guard let src = CGImageSourceCreateWithURL(sheetURL as CFURL, MenuBarRunner.uncachedSourceOptions),
                  let raw = CGImageSourceCreateImageAtIndex(src, 0, MenuBarRunner.uncachedSourceOptions),
                  raw.width > 0, raw.height > 0 else { return nil }
            sheet = raw
        } else {
            guard let loaded = loadSheetImage(at: sheetURL, allowCache: retainSheet) else { return nil }
            sheet = loaded
        }
        defer {
            if !retainSheet {
                malloc_zone_pressure_relief(nil, 0)
            }
        }

        let stage = stageRect(in: manifest)
        let box = anim.box ?? manifest.contentBox
        let logicalWidth = MenuBarRunner.logicalWidth(forAspect: stage.width / max(1, stage.height))
        let width = Int(logicalWidth * 2)
        let dstW = min(width, maximumSpriteWidth ?? width)
        let dstH = max(1, Int((MenuBarRunner.customHeight * 2 * CGFloat(dstW) / CGFloat(width)).rounded()))
        let targetH = CGFloat(dstH)
        guard let ctx = MenuBarRunner.makeRGBContext(width: dstW, height: dstH) else { return nil }
        let outputRect = CGRect(x: 0, y: 0, width: dstW, height: dstH)
        let stageScale = min(targetH / max(1, stage.height), CGFloat(dstW) / max(1, stage.width))
        let stageDrawW = stage.width * stageScale
        let stageDrawH = stage.height * stageScale
        let stageOriginX = (CGFloat(dstW) - stageDrawW) * 0.5
        let stageOriginY = (CGFloat(dstH) - stageDrawH) * 0.5
        let relX = box.x - stage.minX
        let relBottom = max(0, stage.maxY - (box.y + box.h))
        let drawRect = CGRect(
            x: stageOriginX + relX * stageScale,
            y: stageOriginY + relBottom * stageScale,
            width: box.w * stageScale,
            height: box.h * stageScale
        )
        ctx.interpolationQuality = manifest.isPixelArt && manifest.resolvedScale <= 1.01
            && CGFloat(anim.frameH) <= drawRect.height ? .none : .high

        let timeline = compactTimeline(anim.frames, limit: maxTimelineFrames)
        var cellCache: [Int: CGImage] = [:]
        cellCache.reserveCapacity(thumbnailOnly ? 1 : min(timeline.count, 48))

        var frames: [CGImage] = []
        var durations: [Double] = []
        frames.reserveCapacity(thumbnailOnly ? 1 : timeline.count)
        if !thumbnailOnly { durations.reserveCapacity(timeline.count) }

        for ref in timeline {
            guard !Task.isCancelled else { return nil }
            let composited: CGImage
            if let cached = cellCache[ref.i] {
                composited = cached
            } else {
                var built: CGImage?
                autoreleasepool {
                    let col = ref.i % anim.cols
                    let row = ref.i / anim.cols
                    guard ref.i >= 0, col < sheet.width / anim.frameW, row < sheet.height / anim.frameH else { return }
                    let crop = CGRect(x: col * anim.frameW, y: row * anim.frameH, width: anim.frameW, height: anim.frameH)
                    guard let cropped = sheet.cropping(to: crop) else { return }
                    ctx.clear(outputRect)
                    ctx.draw(cropped, in: drawRect)
                    built = ctx.makeImage()
                }
                guard let img = built else { continue }
                cellCache[ref.i] = img
                composited = img
            }
            frames.append(composited)
            if thumbnailOnly { break }
            durations.append(max(0.02, Double(ref.ms) / 1000.0))
        }
        guard let first = frames.first else { return nil }

        let avgDuration = durations.isEmpty ? nil : durations.reduce(0, +) / Double(durations.count)
        return MenuBarRunner.CustomAsset(
            frames: frames,
            frameDurations: thumbnailOnly ? nil : durations,
            averageFrameDuration: avgDuration,
            width: logicalWidth,
            displayNames: [:],
            fallbackName: manifest.displayName,
            isMonochrome: MenuBarRunner.detectMonochrome(first),
            animationCount: manifest.animations.count
        )
    }

    private static func compactTimeline(_ frames: [PetPackManifest.FrameRef], limit: Int) -> [PetPackManifest.FrameRef] {
        let sampled: [PetPackManifest.FrameRef]
        if frames.count > limit, limit > 0 {
            var tmp: [PetPackManifest.FrameRef] = []
            tmp.reserveCapacity(limit)
            for slot in 0..<limit {
                let start = slot * frames.count / limit
                let end = max(start + 1, (slot + 1) * frames.count / limit)
                var sumMs = 0
                for idx in start..<end { sumMs += max(1, frames[idx].ms) }
                tmp.append(.init(i: frames[start].i, ms: sumMs))
            }
            sampled = tmp
        } else {
            sampled = frames
        }
        var coalesced: [PetPackManifest.FrameRef] = []
        coalesced.reserveCapacity(sampled.count)
        for ref in sampled {
            let ms = max(1, ref.ms)
            if let last = coalesced.last, last.i == ref.i {
                coalesced[coalesced.count - 1] = .init(i: last.i, ms: last.ms + ms)
            } else {
                coalesced.append(.init(i: ref.i, ms: ms))
            }
        }
        return coalesced
    }
}
