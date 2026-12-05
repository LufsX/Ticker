import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PetPackManifest: Codable {
    struct Size: Codable {
        let w: Double
        let h: Double
    }
    struct Box: Codable {
        let x: Double
        let y: Double
        let w: Double
        let h: Double
    }
    struct Anchor: Codable {
        let x: Double?
        let baseline: Double?
    }
    struct FrameRef: Codable {
        let i: Int
        let ms: Int
    }
    struct Animation: Codable {
        let sheet: String
        let frameW: Int
        let frameH: Int
        let cols: Int
        let box: Box?
        let loop: Bool?
        let frames: [FrameRef]
    }
    struct Tier: Codable {
        let min: Int?
        let anim: String
    }
    struct Roam: Codable {
        let anim: String
        let faces: String?
    }

    let schema: Int
    let id: String
    let name: String?
    let author: String?
    let license: String?
    let source: String?
    let pixelArt: Bool?
    let scale: Double?
    let canvas: Size
    let anchor: Anchor?
    let contentBox: Box
    let animations: [String: Animation]
    let states: [String: [String]]
    let tiers: [String: [Tier]]?
    let reactions: [String: String]?
    let roam: Roam?

    var displayName: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? id : trimmed
    }

    var isPixelArt: Bool { pixelArt ?? true }
    var resolvedScale: Double {
        let s = scale ?? 1
        return s.isFinite && s > 0 ? s : 1
    }
}

/// Parses, validates, imports, and lazily decodes:
/// 1. dsh-Go schema-1 pet packs (`pack.json` + tiled PNG sheets)
/// 2. Codex pet packs (`pet.json` v1/v2 converted to schema-1 on import)
/// 3. Clawd-on-Desk theme packs (`theme.json` + `assets/*.{apng,gif,webp,png,jpg,svg}`)
enum PetPack {
    static let maxPackJSONBytes = 256 * 1024
    static let maxSheetBytes = 8 * 1024 * 1024
    static let maxTotalSheetBytes = 48 * 1024 * 1024
    static let maxSheetCount = 64
    static let maxSheetDimension = 4096
    static let maxTimelineFrames = 120

    private static let canonicalStatesList: StaticString =
        "idle thinking working executing juggling attention notification error sweeping carrying sleeping waking roam yawning dozing collapsing"

    static func isPetPackDirectory(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.appendingPathComponent("pack.json").path)
            || fm.fileExists(atPath: url.appendingPathComponent("theme.json").path)
    }

    private struct ManifestCacheEntry {
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: off_t
        let manifest: PetPackManifest?
    }
    private static let manifestCacheLock = NSLock()
    private static var manifestCache: [String: ManifestCacheEntry] = [:]

    static func clearManifestCache() {
        manifestCacheLock.lock()
        manifestCache.removeAll()
        manifestCacheLock.unlock()
    }

    static func loadManifest(in directory: URL) -> PetPackManifest? {
        let packURL = directory.appendingPathComponent("pack.json")
        let themeURL = directory.appendingPathComponent("theme.json")
        var st = stat()
        let activeURL: URL
        let isPack: Bool
        if stat(packURL.path, &st) == 0 {
            activeURL = packURL
            isPack = true
        } else if stat(themeURL.path, &st) == 0 {
            activeURL = themeURL
            isPack = false
        } else {
            return nil
        }
        let key = activeURL.path
        manifestCacheLock.lock()
        if let hit = manifestCache[key],
           hit.mtimeSec == st.st_mtimespec.tv_sec,
           hit.mtimeNsec == st.st_mtimespec.tv_nsec,
           hit.size == st.st_size {
            manifestCacheLock.unlock()
            return hit.manifest
        }
        manifestCacheLock.unlock()

        var decoded: PetPackManifest?
        if st.st_size <= maxPackJSONBytes,
           let data = try? Data(contentsOf: activeURL), data.count <= maxPackJSONBytes {
            if isPack {
                if let manifest = try? JSONDecoder().decode(PetPackManifest.self, from: data),
                   manifest.schema == 1, !manifest.animations.isEmpty {
                    decoded = manifest
                }
            } else {
                decoded = parseClawdThemeManifest(from: data, in: directory)
            }
        }
        manifestCacheLock.lock()
        if manifestCache.count >= 24 { manifestCache.removeAll(keepingCapacity: true) }
        manifestCache[key] = ManifestCacheEntry(
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec,
            size: st.st_size,
            manifest: decoded
        )
        manifestCacheLock.unlock()
        return decoded
    }

    static func orderedStates(in manifest: PetPackManifest) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for sub in String(describing: canonicalStatesList).split(separator: " ") {
            let state = String(sub)
            if manifest.states[state]?.isEmpty == false {
                result.append(state)
                seen.insert(state)
            }
        }
        for state in manifest.states.keys.sorted() where !seen.contains(state) && manifest.states[state]?.isEmpty == false {
            result.append(state)
            seen.insert(state)
        }
        return result
    }

    static func orderedAnimations(in manifest: PetPackManifest) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for state in orderedStates(in: manifest) {
            for anim in manifest.states[state] ?? [] where manifest.animations[anim] != nil && seen.insert(anim).inserted {
                result.append(anim)
            }
        }
        for anim in manifest.animations.keys.sorted() where seen.insert(anim).inserted {
            result.append(anim)
        }
        return result
    }

    /// Resolves either a direct animation key, a dsh-Go state name, a reaction key, or `"roam"`.
    static func resolveAnimationName(for requested: String?, in manifest: PetPackManifest) -> String? {
        let key = requested?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !key.isEmpty {
            if manifest.animations[key] != nil { return key }
            if let list = manifest.states[key] {
                if let first = list.first(where: { manifest.animations[$0] != nil }) { return first }
            }
            if let react = manifest.reactions?[key], manifest.animations[react] != nil { return react }
            if key == "roam", let roamAnim = manifest.roam?.anim, manifest.animations[roamAnim] != nil { return roamAnim }
            if let tiers = manifest.tiers?[key],
               let first = tiers.first(where: { manifest.animations[$0.anim] != nil }) {
                return first.anim
            }
        }
        if let idle = manifest.states["idle"]?.first(where: { manifest.animations[$0] != nil }) {
            return idle
        }
        if manifest.animations["idle"] != nil { return "idle" }
        return manifest.animations.keys.sorted().first
    }

    private static let stateAliases = """
    待机 idle
    思考 thinking
    工作中 working
    执行工具 executing
    多线程 juggling
    完成/关注 attention
    等待确认 notification
    异常 error
    整理中 sweeping
    搬运中 carrying
    休眠 sleeping dsh-sleep sleep
    唤醒 waking wake
    游走 roam
    打哈欠 yawning yawn
    打盹 dozing nap snooze
    趴下 collapsing
    打字中 typing typing-fast
    听音乐 music
    开心 happy
    整理压缩 compacting
    游泳 swim swimming
    构建中 building
    指挥中 conducting
    拖拽中 drag dragging
    东张西望 idle-look
    喷水玩耍 idle-spout
    轻戳左侧 poke-left
    轻戳右侧 poke-right
    爱心微笑 smile-hearts
    点赞 thumbs-up
    挠痒痒 tickle
    跳跃 jumping jump
    奔跑 running run
    向左奔跑 running-left
    向右奔跑 running-right
    散步 walking walk
    挥手 waving wave
    等待中 waiting wait
    检查中 review reviewing
    失败 failed fail
    轻点左侧 clickleft click-left tapleft tap-left
    轻点右侧 clickright click-right tapright tap-right
    跳舞 dancing dance
    庆祝 celebrating celebrate
    吃东西 eating eat
    喝水 drinking drink
    编码中 coding
    阅读中 reading
    充电中 charging
    伸懒腰 stretch stretching
    警告 alert warning
    头晕 dizzy
    惊讶 shocked surprised
    哭泣 cry crying
    生气 angry
    喜爱 love
    摸头 pat pet
    完成 success done
    加载中 loading
    专注中 focus
    """

    static func stateLabel(_ name: String) -> String {
        let lower = name.lowercased()
        guard !lower.isEmpty else { return name }
        for line in stateAliases.split(separator: "\n") {
            let words = line.split(separator: " ")
            if words.dropFirst().contains(where: { $0 == lower }) {
                return L10n.string(String(words[0]))
            }
        }
        return name
    }

    /// Generates sensible default Ticker state rules tailored to the states present in a pet pack.
    static func recommendedStateRules(for manifest: PetPackManifest) -> [[String: Any]] {
        let specs: [(anim: String, allowDirectAnim: Bool, name: String, trigger: String, metric: String?, op: String?, val: Any?)] = [
            ("error", true, "高温异常", "metric", "temp.cpu", ">=", 80.0),
            ("notification", false, "告警触发", "alert", nil, nil, nil),
            ("juggling", false, "极高负载", "metric", "cpu.usage", ">=", 85.0),
            ("working", false, "高负载", "metric", "cpu.usage", ">=", 50.0),
            ("thinking", false, "中负载", "metric", "cpu.usage", ">=", 20.0),
            ("sleeping", false, "空闲休眠", "idle", nil, nil, nil),
            ("attention", false, "充电中", "metric", "battery.state", "==", "charging")
        ]
        var rules: [[String: Any]] = []
        for s in specs {
            let has = manifest.states[s.anim]?.isEmpty == false || (s.allowDirectAnim && manifest.animations[s.anim] != nil)
            guard has else { continue }
            var r: [String: Any] = ["name": L10n.string(s.name), "enabled": true, "trigger": s.trigger, "animation": s.anim]
            if let m = s.metric { r["metric"] = m }
            if let op = s.op { r["op"] = op }
            if let v = s.val { r["value"] = v }
            rules.append(r)
        }
        return rules
    }


    /// Shared vertical trim ratio for file-based theme packs (e.g. Clawd-on-Desk `calico`)
    /// so empty space below `baselineY` is trimmed uniformly across all states, keeping the character large and consistent.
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
        return maxW > 0 ? maxW : MenuBarRunner.width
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

    private static let decodedSheetOptions: CFDictionary = [
        kCGImageSourceShouldCache: true,
        kCGImageSourceShouldCacheImmediately: true
    ] as CFDictionary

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
        guard let src = CGImageSourceCreateWithURL(sheetURL as CFURL, MenuBarRunner.uncachedSourceOptions) else { return nil }
        var options = MenuBarRunner.uncachedSourceOptions
        // Lazy crops repeatedly decode the same PNG. Keep decoded pixels only for this
        // animation, and only for sheets within the normal import size limit.
        if !thumbnailOnly, anim.frames.count > 1,
           let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int, width <= maxSheetDimension,
           let height = properties[kCGImagePropertyPixelHeight] as? Int, height <= maxSheetDimension {
            options = decodedSheetOptions
        }
        guard let sheet = CGImageSourceCreateImageAtIndex(src, 0, options) else { return nil }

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
