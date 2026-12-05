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
        let frames: [CGImage]
        let frameDurations: [Double]?
        let averageFrameDuration: Double?
        let width: CGFloat
        let displayNames: [String: String]
        let fallbackName: String
        let isMonochrome: Bool
        var animationCount = 0

        var isPetPack: Bool { animationCount > 0 }

        var displayName: String {
            let key: String
            switch L10n.resolved {
            case .zhHans: key = "zh-Hans"
            case .zhHant: key = "zh-Hant"
            case .en: key = "en"
            }
            return displayNames[key] ?? displayNames["en"] ?? fallbackName
        }
    }

    private struct RunnerMetadata: Decodable {
        let displayName: [String: String]?
        let type: String?
    }

    struct ImportProblem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static var runnersDirectory: URL {
        ConfigFile.url.deletingLastPathComponent().appendingPathComponent("runners", isDirectory: true)
    }

    static func resolveCustomURL(_ storedPath: String?) -> URL? {
        guard let raw = storedPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("/") || raw.hasPrefix("~") {
            return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
        }
        return runnersDirectory.appendingPathComponent(raw)
    }

    private struct CacheKey: Hashable {
        let path: String
        let animation: String
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: off_t
    }

    private struct CacheEntry {
        let key: CacheKey
        let thumbnailOnly: Bool
        let asset: CustomAsset?
    }

    private static let cacheLock = NSLock()
    // Give previews their own quota so opening the editor cannot evict live animations.
    private static var cache: [CacheEntry] = []

    private static func isSupportedImageExtension(_ ext: String) -> Bool {
        tickerInDelimitedSet(ext, "png gif webp apng jpg jpeg tiff tif heic bmp")
    }

    static func loadPetManifest(path: String?) -> PetPackManifest? {
        guard let url = resolveCustomURL(path) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return nil }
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
    static func cachedCustom(path: String?, animation: String? = nil, thumbnailOnly: Bool = false) -> CustomAsset? {
        guard let url = resolveCustomURL(path) else { return nil }
        let resolvedPath = url.path
        let animKey = animation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let hit = cache.first(where: { $0.key.path == resolvedPath && $0.key.animation == animKey && $0.thumbnailOnly == thumbnailOnly }) {
            return hit.asset
        }
        if thumbnailOnly, let hit = cache.first(where: { $0.key.path == resolvedPath && $0.key.animation == animKey && !$0.thumbnailOnly }) {
            return hit.asset
        }
        return nil
    }

    static func loadCustom(path: String?, animation: String? = nil, thumbnailOnly: Bool = false) -> CustomAsset? {
        guard let url = resolveCustomURL(path) else { return nil }
        let resolvedPath = url.path
        var st = stat()
        guard stat(resolvedPath, &st) == 0 else { return nil }
        let animKey = animation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let key = CacheKey(path: resolvedPath, animation: animKey, mtimeSec: st.st_mtimespec.tv_sec,
                           mtimeNsec: st.st_mtimespec.tv_nsec, size: st.st_size)
        cacheLock.lock()
        if let idx = cache.firstIndex(where: { $0.key == key && $0.thumbnailOnly == thumbnailOnly }) {
            let hit = cache.remove(at: idx)
            cache.append(hit)
            cacheLock.unlock()
            return hit.asset
        }
        if thumbnailOnly, let hit = cache.first(where: { $0.key == key && !$0.thumbnailOnly }) {
            cacheLock.unlock()
            return hit.asset
        }
        cacheLock.unlock()

        let loaded: CustomAsset? = autoreleasepool {
            decodeAsset(at: url, animation: animKey.isEmpty ? nil : animKey, thumbnailOnly: thumbnailOnly)
        }
        guard !Task.isCancelled else { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let entry = cache.first(where: { $0.key == key && $0.thumbnailOnly == thumbnailOnly }) { return entry.asset }
        cache.removeAll {
            $0.key.path == key.path && $0.key.animation == key.animation && $0.key != key
        }
        let limit = thumbnailOnly ? 16 : 4
        if cache.count(where: { $0.thumbnailOnly == thumbnailOnly }) >= limit,
           let oldest = cache.firstIndex(where: { $0.thumbnailOnly == thumbnailOnly }) {
            cache.remove(at: oldest)
        }
        cache.append(CacheEntry(key: key, thumbnailOnly: thumbnailOnly, asset: loaded))
        return loaded
    }

    static func trimCache(clearThumbnails: Bool = false) {
        cacheLock.lock()
        if clearThumbnails {
            cache.removeAll { $0.thumbnailOnly }
        }
        var fullCount = cache.count(where: { !$0.thumbnailOnly })
        while fullCount > 1, let oldest = cache.firstIndex(where: { !$0.thumbnailOnly }) {
            cache.remove(at: oldest)
            fullCount -= 1
        }
        cacheLock.unlock()
        if clearThumbnails {
            PetPack.clearManifestCache()
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    @RunnerAssetDecoding
    static func loadForBadge(path: String, animation: String?, thumbnailOnly: Bool, maximumSpriteWidth: Int?) -> CustomAsset? {
        guard !Task.isCancelled else { return nil }
        let asset: CustomAsset? = autoreleasepool {
            if let maximumSpriteWidth, let url = resolveCustomURL(path),
               let asset = PetPack.decodeAnimation(at: url, animation: animation, maximumSpriteWidth: maximumSpriteWidth) {
                return asset
            }
            return loadCustom(path: path, animation: animation, thumbnailOnly: thumbnailOnly)
        }
        if maximumSpriteWidth != nil, (asset?.frames.count ?? 0) > 1 {
            malloc_zone_pressure_relief(nil, 0)
        }
        return asset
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

    private static func sortURLsByName(_ urls: [URL]) -> [URL] {
        urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    static func libraryCount() -> Int {
        ((try? FileManager.default.contentsOfDirectory(
            at: runnersDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ))?.count) ?? 0
    }

    static func displayName(forStoredPath storedPath: String?) -> String? {
        guard let url = resolveCustomURL(storedPath) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        if isDir.boolValue {
            if let manifest = PetPack.loadManifest(in: url) { return manifest.displayName }
            if let meta = loadMetadata(in: url), let names = meta.displayName {
                let key: String
                switch L10n.resolved {
                case .zhHans: key = "zh-Hans"
                case .zhHant: key = "zh-Hant"
                case .en: key = "en"
                }
                if let localized = names[key] ?? names["en"], !localized.isEmpty { return localized }
            }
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
        let entries: [LibraryEntry] = dated.sorted { $0.0 > $1.0 }.compactMap { _, url in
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
        malloc_zone_pressure_relief(nil, 0)
        return entries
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
    }

    static func importSources(_ urls: [URL]) throws -> (storedPath: String, asset: CustomAsset) {
        guard let source = urls.first else { throw ImportProblem(message: L("未选择可导入的动画或图片文件。")) }
        let fm = FileManager.default
        let name = sanitizeName(source.deletingPathExtension().lastPathComponent) + "-" + UUID().uuidString.prefix(6).lowercased()
        try fm.createDirectory(at: runnersDirectory, withIntermediateDirectories: true)
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &directory) else {
            throw ImportProblem(message: L("所选文件不存在或无法读取。"))
        }
        let ext = source.pathExtension.lowercased()
        let sequence = urls.count > 1 || directory.boolValue || ext == "zip"
        let destination = runnersDirectory.appendingPathComponent(sequence ? name : name + "." + ext)
        let temporary = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var extracted = false
        defer { if extracted { try? fm.removeItem(at: temporary) } }
        if sequence {
            let files: [URL]
            let metadataDirectory: URL?
            var importedPetPack = false
            if urls.count > 1 {
                files = sortURLsByName(urls.filter { isSupportedImageExtension($0.pathExtension.lowercased()) })
                metadataDirectory = nil
            } else {
                if !directory.boolValue {
                    try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
                    extracted = true
                    guard extractZip(source, to: temporary) else { throw ImportProblem(message: L("无法解压该 ZIP 动画包。")) }
                }
                let folder = extracted ? temporary : source
                if try PetPack.importIfPetPack(from: folder, to: destination) {
                    importedPetPack = true
                    files = []
                    metadataDirectory = nil
                } else {
                    files = collectImageFiles(in: folder)
                    metadataDirectory = folder
                }
            }
            if !importedPetPack {
                guard !files.isEmpty else { throw ImportProblem(message: L("未找到支持的图片文件。")) }
                try fm.createDirectory(at: destination, withIntermediateDirectories: false)
                do {
                    if let metadataDirectory { copyMetadataIfPresent(from: metadataDirectory, to: destination) }
                    for (index, i) in stridedIndices(count: files.count, limit: maxCustomFrames).enumerated() {
                        let file = files[i]
                        let target = destination.appendingPathComponent(String(format: "frame-%03d", index)).appendingPathExtension(file.pathExtension)
                        try fm.copyItem(at: file, to: target)
                    }
                } catch {
                    try? fm.removeItem(at: destination)
                    throw error
                }
            }
        } else {
            guard isSupportedImageExtension(ext) else {
                throw ImportProblem(message: L("仅支持 GIF、PNG/APNG、WebP、图片文件夹或 ZIP 动画/宠物包。"))
            }
            try fm.copyItem(at: source, to: destination)
        }
        guard let asset = loadCustom(path: destination.path) else {
            try? fm.removeItem(at: destination)
            throw ImportProblem(message: L("无法解析所选图片或动画文件。"))
        }
        return (destination.lastPathComponent, asset)
    }

    private static func sanitizeName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return collapsed.isEmpty ? "runner" : String(collapsed.prefix(24))
    }

    private static func extractZip(_ zipURL: URL, to destination: URL) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-xk", zipURL.path, destination.path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func collectImageFiles(in directory: URL) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var found: [URL] = []
        for case let item as URL in enumerator {
            if item.lastPathComponent == "__MACOSX" {
                enumerator.skipDescendants()
                continue
            }
            if item.lastPathComponent.hasPrefix("._") { continue }
            guard let vals = try? item.resourceValues(forKeys: [.isRegularFileKey]),
                  vals.isRegularFile == true else { continue }
            if isSupportedImageExtension(item.pathExtension.lowercased()) {
                found.append(item)
            }
        }
        return sortURLsByName(found)
    }

    private static func copyMetadataIfPresent(from sourceDir: URL, to destDir: URL) {
        let fm = FileManager.default
        let direct = sourceDir.appendingPathComponent("metadata.json")
        if fm.fileExists(atPath: direct.path) {
            try? fm.copyItem(at: direct, to: destDir.appendingPathComponent("metadata.json"))
            return
        }
        guard let enumerator = fm.enumerator(at: sourceDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return }
        for case let item as URL in enumerator {
            if item.lastPathComponent == "__MACOSX" { enumerator.skipDescendants(); continue }
            if item.lastPathComponent.lowercased() == "metadata.json" {
                try? fm.copyItem(at: item, to: destDir.appendingPathComponent("metadata.json"))
                return
            }
        }
    }

    private static func loadMetadata(in directory: URL) -> RunnerMetadata? {
        let url = directory.appendingPathComponent("metadata.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(RunnerMetadata.self, from: data)
    }

    private static func decodeAsset(at url: URL, animation: String? = nil, thumbnailOnly: Bool = false) -> CustomAsset? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        let fallbackName = cleanDisplayName(from: url)

        if isDir.boolValue {
            if PetPack.isPetPackDirectory(url) {
                return PetPack.decodeAnimation(at: url, animation: animation, thumbnailOnly: thumbnailOnly)
            }
            // Also check one level deep for unpacked external pet pack folders or direct ZIP reads.
            if let subEntries = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                for sub in subEntries where sub.lastPathComponent != "__MACOSX" {
                    if (try? sub.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                       PetPack.isPetPackDirectory(sub) {
                        return PetPack.decodeAnimation(at: sub, animation: animation, thumbnailOnly: thumbnailOnly)
                    }
                }
            }
            let meta = loadMetadata(in: url)
            let files = collectImageFiles(in: url)
            guard !files.isEmpty else { return nil }
            let indices = stridedIndices(count: files.count, limit: maxCustomFrames)
            var frames: [CGImage] = []
            frames.reserveCapacity(thumbnailOnly ? 1 : indices.count)
            var aspectSum: CGFloat = 0
            for i in indices {
                guard !Task.isCancelled else { return nil }
                var scaledImg: CGImage?
                autoreleasepool {
                    guard let src = CGImageSourceCreateWithURL(files[i] as CFURL, uncachedSourceOptions) else { return }
                    scaledImg = thumbnail(from: src, index: 0)
                }
                guard let scaled = scaledImg else { continue }
                aspectSum += CGFloat(scaled.width) / max(1, CGFloat(scaled.height))
                frames.append(scaled)
                if thumbnailOnly { break }
            }
            guard let first = frames.first else { return nil }
            let avgAspect = aspectSum / CGFloat(frames.count)
            let logicalWidth = logicalWidth(forAspect: avgAspect)
            let isMono: Bool
            if let type = meta?.type?.lowercased() {
                isMono = type == "monochrome" || type == "template"
            } else {
                isMono = detectMonochrome(first)
            }
            return CustomAsset(frames: frames, frameDurations: nil, averageFrameDuration: nil, width: logicalWidth,
                               displayNames: meta?.displayName ?? [:], fallbackName: fallbackName,
                               isMonochrome: isMono)
        }

        if url.pathExtension.lowercased() == "zip" {
            let tempDir = fm.temporaryDirectory.appendingPathComponent("ticker-zip-read-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tempDir) }
            guard extractZip(url, to: tempDir) else { return nil }
            return decodeAsset(at: tempDir, animation: animation, thumbnailOnly: thumbnailOnly).map {
                CustomAsset(frames: $0.frames, frameDurations: $0.frameDurations,
                            averageFrameDuration: $0.averageFrameDuration, width: $0.width,
                            displayNames: $0.displayNames,
                            fallbackName: $0.isPetPack ? $0.fallbackName : fallbackName,
                            isMonochrome: $0.isMonochrome, animationCount: $0.animationCount)
            }
        }

        let (frames, _) = decodeImageFrames(at: url, thumbnailOnly: thumbnailOnly)
        guard let first = frames.first else { return nil }
        let aspect = CGFloat(first.width) / max(1, CGFloat(first.height))
        let logicalWidth = logicalWidth(forAspect: aspect)
        return CustomAsset(frames: frames, frameDurations: nil, averageFrameDuration: nil, width: logicalWidth,
                           displayNames: [:], fallbackName: fallbackName,
                           isMonochrome: detectMonochrome(first))
    }

    private static func cleanDisplayName(from url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        // Strip the generated "-xxxxxx" 6-char hex suffix for nicer display
        if base.count > 7, let dash = base.lastIndex(of: "-") {
            let tail = base[base.index(after: dash)...]
            if tail.count == 6 && tail.allSatisfy(\.isHexDigit) {
                let prefix = String(base[..<dash])
                if !prefix.isEmpty { return prefix }
            }
        }
        return base
    }

    private static func stridedIndices(count: Int, limit: Int) -> [Int] {
        guard count > limit else { return Array(0..<count) }
        return (0..<limit).map { Int(Double($0) * Double(count) / Double(limit)) }
    }

    private static let thumbnailOptions: CFDictionary = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: Int(maxCustomWidthPt * 2),
        kCGImageSourceShouldCache: false,
        kCGImageSourceShouldCacheImmediately: false
    ] as CFDictionary

    static func decodeImageFrames(at url: URL, thumbnailOnly: Bool, trimRatio: CGFloat? = nil) -> ([CGImage], [Double]?) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, uncachedSourceOptions) else { return ([], nil) }
        let count = CGImageSourceGetCount(src)
        let limit = min(count, maxCustomFrames)
        let options = trimRatio.map {
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: max(120, Int((maxCustomWidthPt * 2 / $0).rounded())),
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: false
            ] as CFDictionary
        } ?? thumbnailOptions
        let readDelays = !thumbnailOnly && trimRatio != nil
        var frames: [CGImage] = []
        var durations: [Double] = []
        frames.reserveCapacity(thumbnailOnly ? 1 : limit)
        if readDelays { durations.reserveCapacity(limit) }
        for slot in 0..<limit {
            guard !Task.isCancelled else { return ([], nil) }
            let index = count == limit ? slot : Int(Double(slot) * Double(count) / Double(limit))
            autoreleasepool {
                guard var image = CGImageSourceCreateThumbnailAtIndex(src, index, options) else { return }
                if let trimRatio, trimRatio < 0.99 {
                    let cropHeight = max(1, Int((CGFloat(image.height) * trimRatio).rounded()))
                    if cropHeight < image.height,
                       let cropped = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: cropHeight)) {
                        image = cropped
                    }
                }
                guard let normalized = normalizeFrame(image) else { return }
                frames.append(normalized)
                if readDelays, let delay = imageSourceFrameDelay(src, index: index) {
                    durations.append(delay)
                }
            }
            if thumbnailOnly, !frames.isEmpty { break }
        }
        return (frames, !durations.isEmpty && durations.count == frames.count ? durations : nil)
    }

    private static func imageSourceFrameDelay(_ source: CGImageSource, index: Int) -> Double? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else { return nil }
        func read(_ dictKey: CFString, _ unclamped: CFString, _ clamped: CFString) -> Double? {
            guard let sub = props[dictKey] as? [CFString: Any] else { return nil }
            if let v = sub[unclamped] as? Double, v > 0 { return v }
            if let v = sub[clamped] as? Double, v > 0 { return v }
            return nil
        }
        if let v = read(kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime) { return v }
        if let v = read(kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime) { return v }
        if let v = read(kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime) { return v }
        return nil
    }

    private static func thumbnail(from source: CGImageSource, index: Int) -> CGImage? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions) else { return nil }
        return normalizeFrame(image)
    }
}
