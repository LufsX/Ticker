import AppKit
import CoreGraphics
import Foundation
import ImageIO

@globalActor
actor RunnerAssetDecoding {
    static let shared = RunnerAssetDecoding()
}

extension MenuBarRunner {
    // MARK: - Custom Imported Runner Assets (GIF / APNG / WebP / RunCat ZIP / dsh-Go Pet Pack / Frame Folder)

    struct CustomAsset {
        var frames: [CGImage]
        let frameDurations: [Double]?
        let averageFrameDuration: Double?
        let width: CGFloat
        let displayNames: [String: String]
        let fallbackName: String
        let isMonochrome: Bool
        var animationCount = 0

        var isPetPack: Bool { animationCount > 0 }

        var displayName: String {
            L10n.resolved.localized(from: displayNames) ?? fallbackName
        }
    }

    struct RunnerMetadata {
        let displayName: [String: String]?
        let type: String?
    }

    struct ImportProblem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let runnersDirectory: URL = ConfigFile.url.deletingLastPathComponent().appendingPathComponent("runners", isDirectory: true)
    private static let runnersDirectoryPath: String = runnersDirectory.path

    static func resolveCustomURL(_ storedPath: String?) -> URL? {
        guard let raw = storedPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("/") {
            return URL(fileURLWithPath: raw)
        }
        if raw.hasPrefix("~") {
            return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
        }
        return URL(fileURLWithPath: runnersDirectoryPath + "/" + raw)
    }

    struct CacheKey: Hashable {
        let path: String
        let animation: String
        let stamp: FileStatStamp
        let maxWidth: Int
    }

    struct CacheEntry {
        let key: CacheKey
        let thumbnailOnly: Bool
        var checkedAt: TimeInterval
        let asset: CustomAsset?
    }

    static let cacheLock = NSLock()
    // Give previews their own quota so opening the editor cannot evict live animations.
    static var cache: [CacheEntry] = []
    private static var previewAllExpanded = false

    static var isPreviewAllActive: Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return previewAllExpanded
    }

    static func setPreviewAllActive(_ active: Bool) {
        cacheLock.lock()
        previewAllExpanded = active
        cacheLock.unlock()
        if !active {
            PetPack.clearSheetDecodeCache()
            trimCache(relieveMemory: true)
        }
    }

    static func isSupportedImageExtension(_ ext: String) -> Bool {
        tickerInDelimitedSet(ext, "png gif webp apng jpg jpeg tiff tif heic bmp")
    }

    static func loadPetManifest(path: String?) -> PetPackManifest? {
        guard let url = resolveCustomURL(path) else { return nil }
        return PetPack.loadManifest(in: url)
    }

    static let uncachedSourceOptions: CFDictionary = [
        kCGImageSourceShouldCache: false
    ] as CFDictionary

    /// Notification badges are 256 px. Keep extra resolution for compositing
    /// without allocating a full bitmap for large continuous-tone photos.
    static func notificationFrame(at url: URL, preservePixels: Bool = false) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, uncachedSourceOptions) else { return nil }
        let limit = 512
        if !preservePixels, let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           max(properties[kCGImagePropertyPixelWidth] as? Int ?? 0,
               properties[kCGImagePropertyPixelHeight] as? Int ?? 0) > limit {
            let options = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, uncachedSourceOptions)
    }

    @inline(never)
    static func logicalWidth(forAspect aspect: CGFloat) -> CGFloat {
        min(maxCustomWidthPt, max(minCustomWidthPt, (customHeight * aspect).rounded()))
    }

    /// Reads only image header dimensions (no full pixel decode) to compute a logical menu-bar width.
    static func headerLogicalWidth(at url: URL, verticalTrimRatio: CGFloat = 1.0) -> CGFloat? {
        let trim = min(1.0, max(0.3, verticalTrimRatio))
        if url.pathExtension.lowercased() == "svg" {
            guard let img = NSImage(contentsOf: url), img.size.width > 0, img.size.height > 0 else { return nil }
            let aspect = img.size.width / (img.size.height * trim)
            return logicalWidth(forAspect: aspect)
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, uncachedSourceOptions),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let pw = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let ph = props[kCGImagePropertyPixelHeight] as? CGFloat,
              pw > 0, ph > 0 else { return nil }
        let aspect = pw / (ph * trim)
        return logicalWidth(forAspect: aspect)
    }

    /// Lightweight logical width measurement for slot reservation across all configured states/packs.
    static func slotWidth(for config: Config.Menu.Runner) -> CGFloat {
        func widthFor(style: String, customPath: String?, animation: String?, wholePack: Bool) -> CGFloat {
            guard style == RunnerStyle.custom.rawValue else { return width }
            guard let url = resolveCustomURL(customPath) else { return width }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return width }
            if isDir.boolValue {
                if let manifest = PetPack.loadManifest(in: url) {
                    if !wholePack,
                       let animKey = PetPack.resolveAnimationName(for: animation, in: manifest),
                       let anim = manifest.animations[animKey], anim.frameW == 0,
                       let fileW = headerLogicalWidth(
                           at: url.appendingPathComponent(anim.sheet),
                           verticalTrimRatio: PetPack.fileVerticalTrimRatio(in: manifest)
                       ) {
                        return fileW
                    }
                    return PetPack.logicalWidth(in: manifest, directory: url)
                }
                if let firstImg = collectImageFiles(in: url).first, let w = headerLogicalWidth(at: firstImg) {
                    return w
                }
                return width
            }
            if url.pathExtension.lowercased() == "zip" {
                return loadCustom(path: customPath, animation: animation)?.width ?? width
            }
            return headerLogicalWidth(at: url) ?? width
        }

        // Reserve at least the base asset's full pack width so switching animations inside the base pack never jitters.
        var maxW = widthFor(style: config.style, customPath: config.customPath, animation: config.defaultAnimation, wholePack: true)
        for rule in config.states ?? [] where rule.isEnabled {
            let resolved = ResolvedRunner.applying(rule, to: config)
            let w = widthFor(style: resolved.style, customPath: resolved.customPath, animation: resolved.animation, wholePack: resolved.animation == nil)
            maxW = max(maxW, w)
        }
        if let pinned = config.activeState, !pinned.isEmpty {
            let resolved = RunnerStateEvaluator.resolvePinned(config: config, stateName: pinned)
            let w = widthFor(style: resolved.style, customPath: resolved.customPath, animation: resolved.animation, wholePack: resolved.animation == nil)
            maxW = max(maxW, w)
        }
        return maxW
    }

    /// Bounds the lookup to the small decoded cache without reading or decoding the file.
    static func cachedCustom(path: String?, animation: String? = nil, thumbnailOnly: Bool = false, maximumSpriteWidth: Int? = nil) -> CustomAsset? {
        guard let url = resolveCustomURL(path) else { return nil }
        let resolvedPath = url.path
        let animKey = animation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let width = thumbnailOnly ? 0 : (maximumSpriteWidth ?? 0)
        return cache.first {
            $0.key.path == resolvedPath && $0.key.animation == animKey && $0.key.maxWidth == width && $0.thumbnailOnly == thumbnailOnly
        }?.asset
    }

    static func loadCustom(path: String?, animation: String? = nil, thumbnailOnly: Bool = false, maximumSpriteWidth: Int? = nil) -> CustomAsset? {
        guard let url = resolveCustomURL(path) else { return nil }
        let resolvedPath = url.path
        let animKey = animation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let maxW = thumbnailOnly ? 0 : (maximumSpriteWidth ?? 0)
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        if let idx = cache.firstIndex(where: {
            $0.key.path == resolvedPath && $0.key.animation == animKey && $0.key.maxWidth == maxW
                && $0.thumbnailOnly == thumbnailOnly && now - $0.checkedAt < 2.0
        }) {
            let hit = cache.remove(at: idx)
            cache.append(hit)
            cacheLock.unlock()
            return hit.asset
        }
        cacheLock.unlock()

        var st = stat()
        let stamp = stat(resolvedPath, &st) == 0 ? FileStatStamp(st) : .missing
        let key = CacheKey(path: resolvedPath, animation: animKey, stamp: stamp, maxWidth: maxW)
        cacheLock.lock()
        if let idx = cache.firstIndex(where: { $0.key == key && $0.thumbnailOnly == thumbnailOnly }) {
            var hit = cache.remove(at: idx)
            hit.checkedAt = now
            cache.append(hit)
            cacheLock.unlock()
            return hit.asset
        }
        cacheLock.unlock()

        let loaded: CustomAsset? = stamp == .missing ? nil : autoreleasepool {
            if maxW > 0, let asset = PetPack.decodeAnimation(at: url, animation: animKey.isEmpty ? nil : animKey, maximumSpriteWidth: maxW) {
                return asset
            }
            guard var asset = decodeAsset(at: url, animation: animKey.isEmpty ? nil : animKey, thumbnailOnly: thumbnailOnly) else { return nil }
            if maxW > 0 {
                // File animations and nested/ZIP packs use the general decoder.
                for index in asset.frames.indices where asset.frames[index].width > maxW {
                    guard !Task.isCancelled else { return nil }
                    let frame = asset.frames[index]
                    let height = max(1, Int((Double(frame.height) * Double(maxW) / Double(frame.width)).rounded()))
                    guard let context = makeRGBContext(width: maxW, height: height) else { return nil }
                    context.interpolationQuality = .high
                    context.draw(frame, in: CGRect(x: 0, y: 0, width: maxW, height: height))
                    guard let scaled = context.makeImage() else { return nil }
                    asset.frames[index] = scaled
                }
            }
            return asset
        }
        guard !Task.isCancelled else { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let entry = cache.first(where: { $0.key == key && $0.thumbnailOnly == thumbnailOnly }) { return entry.asset }
        cache.removeAll {
            $0.key.path == key.path && $0.key.animation == key.animation && $0.key.maxWidth == key.maxWidth && $0.key != key
        }
        let limit = thumbnailOnly ? 24 : (previewAllExpanded ? 20 : 4)
        if cache.count(where: { $0.thumbnailOnly == thumbnailOnly }) >= limit,
           let oldest = cache.firstIndex(where: { $0.thumbnailOnly == thumbnailOnly }) {
            cache.remove(at: oldest)
        }
        cache.append(CacheEntry(key: key, thumbnailOnly: thumbnailOnly, checkedAt: now, asset: loaded))
        return loaded
    }

    static func trimCache(clearThumbnails: Bool = false, relieveMemory: Bool = false) {
        cacheLock.lock()
        if clearThumbnails {
            cache.removeAll { $0.thumbnailOnly || $0.key.maxWidth > 0 }
        }
        var fullCount = cache.count(where: { !$0.thumbnailOnly })
        while fullCount > 4, let oldest = cache.firstIndex(where: { !$0.thumbnailOnly }) {
            cache.remove(at: oldest)
            fullCount -= 1
        }
        cacheLock.unlock()
        if clearThumbnails {
            PetPack.clearManifestCache()
        }
        if relieveMemory {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    @RunnerAssetDecoding
    static func loadForBadge(path: String, animation: String?, thumbnailOnly: Bool, maximumSpriteWidth: Int?) -> CustomAsset? {
        guard !Task.isCancelled else { return nil }
        return loadCustom(path: path, animation: animation, thumbnailOnly: thumbnailOnly, maximumSpriteWidth: maximumSpriteWidth)
    }

    @RunnerAssetDecoding
    static func previewSlotWidth(for config: Config.Menu.Runner) -> CGFloat {
        guard !Task.isCancelled else { return width }
        return autoreleasepool { slotWidth(for: config) }
    }

    struct LibraryEntry: Identifiable {
        var id: String { storedPath }
        let storedPath: String
        let displayName: String
        let isMonochrome: Bool
        let isPetPack: Bool
        let animationCount: Int
        let thumb: CGImage

        /// Stable CLI identifier accepted by `--notify --icon <id>`.
        var cliID: String { MenuBarRunner.cliID(forPath: storedPath) }
    }

    static func cliID(forPath path: String) -> String {
        let url = URL(fileURLWithPath: path)
        return url.pathExtension.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
    }

    static func sortedRunnerURLs() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: runnersDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return sortURLsByName(urls)
    }

    @inline(never)
    private static func sortIndices(count: Int, before: (Int, Int) -> Bool) -> [Int] {
        var src = Array(0..<count)
        guard count > 1 else { return src }
        var dst = src
        var width = 1
        while width < count {
            var left = 0
            while left < count {
                let mid = min(left + width, count)
                let right = min(left + width * 2, count)
                var i = left, j = mid, k = left
                while i < mid && j < right {
                    if before(src[j], src[i]) {
                        dst[k] = src[j]; j += 1
                    } else {
                        dst[k] = src[i]; i += 1
                    }
                    k += 1
                }
                while i < mid { dst[k] = src[i]; i += 1; k += 1 }
                while j < right { dst[k] = src[j]; j += 1; k += 1 }
                left += width * 2
            }
            swap(&src, &dst)
            width *= 2
        }
        return src
    }

    static func sortURLsByName(_ urls: [URL]) -> [URL] {
        let names = urls.map(\.lastPathComponent)
        return sortIndices(count: urls.count) {
            names[$0].localizedStandardCompare(names[$1]) == .orderedAscending
        }.map { urls[$0] }
    }

    @RunnerAssetDecoding
    static func libraryCount() -> Int {
        ((try? FileManager.default.contentsOfDirectory(
            at: runnersDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ))?.count) ?? 0
    }

    static func displayName(forStoredPath storedPath: String?) -> String? {
        guard let url = resolveCustomURL(storedPath) else { return nil }
        if let manifest = PetPack.loadManifest(in: url) { return manifest.displayName }
        if let cached = cachedCustom(path: storedPath, thumbnailOnly: true) { return cached.displayName }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        if isDir.boolValue, let meta = loadMetadata(in: url), let names = meta.displayName,
           let localized = L10n.resolved.localized(from: names), !localized.isEmpty {
            return localized
        }
        return cleanDisplayName(from: url)
    }

    @RunnerAssetDecoding
    static func listLibrary() -> [LibraryEntry] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: runnersDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let dated: [(Date, URL)] = items.map { url in
            let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return (d, url)
        }
        defer {
            PetPack.clearSheetDecodeCache()
        }
        return sortIndices(count: dated.count) { dated[$0].0 > dated[$1].0 }.compactMap { idx in
            let url = dated[idx].1
            guard !Task.isCancelled else { return nil }
            return autoreleasepool {
                let name = url.lastPathComponent
                guard let asset = loadCustom(path: url.path, thumbnailOnly: true), let first = asset.frames.first else { return nil }
                return LibraryEntry(
                    storedPath: name,
                    displayName: asset.displayName,
                    isMonochrome: asset.isMonochrome,
                    isPetPack: asset.isPetPack,
                    animationCount: asset.animationCount,
                    thumb: first
                )
            }
        }
    }

    static func deleteFromLibrary(_ storedPath: String) throws {
        let target = runnersDirectory.appendingPathComponent(storedPath).standardizedFileURL
        guard target.deletingLastPathComponent().path == runnersDirectory.standardizedFileURL.path else { return }
        let targetReal = target.resolvingSymlinksInPath().path
        let data = try ConfigFile.contents()
        if let data,
           let menu = try ConfigFile.rawDocument(data)["menubar"] as? [String: Any],
           let runner = menu["runner"] as? [String: Any] {
            if resolveCustomURL(runner["customPath"] as? String)?.resolvingSymlinksInPath().path == targetReal {
                throw ImportProblem(message: L("请先保存新的动态图标，再删除当前素材。"))
            }
            if let states = runner["states"] as? [[String: Any]],
               states.contains(where: { resolveCustomURL($0["customPath"] as? String)?.resolvingSymlinksInPath().path == targetReal }) {
                throw ImportProblem(message: L("该素材正被自定义状态引用，请先修改并保存配置后再删除。"))
            }
        }
        try FileManager.default.removeItem(at: target)
        cacheLock.lock()
        cache.removeAll { $0.key.path == target.path }
        cacheLock.unlock()
        PetPack.clearManifestCache()
    }
}
