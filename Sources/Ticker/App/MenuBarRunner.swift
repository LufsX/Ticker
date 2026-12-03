import AppKit
import CoreGraphics
import Foundation
import ImageIO

enum RunnerStyle: String, CaseIterable, Identifiable {
    case cat
    case dog
    case bird
    case turbine
    case custom

    var id: String { rawValue }

    var builtinFrameCount: Int {
        switch self {
        case .cat: return 5
        case .dog: return 5
        case .bird: return 4
        case .turbine: return 6
        case .custom: return 1
        }
    }

    var title: String {
        switch self {
        case .cat: return L("小猫")
        case .dog: return L("小狗")
        case .bird: return L("飞鸟")
        case .turbine: return L("涡轮")
        case .custom: return L("自定义")
        }
    }

    var symbol: String {
        switch self {
        case .cat: return "cat.fill"
        case .dog: return "dog.fill"
        case .bird: return "bird.fill"
        case .turbine: return "fan.fill"
        case .custom: return "photo.on.rectangle.angled"
        }
    }
}

enum RunnerPosition: String, CaseIterable, Identifiable {
    case leading
    case trailing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leading: return L("左侧")
        case .trailing: return L("右侧")
        }
    }
}

struct RunnerMetricScale {
    let defaultMin: Double
    let defaultMax: Double
    let uiScale: Double
    let uiUnit: String
    let step: Double
}

/// Computes RunCat-style animation cadence and draws built-in vector or custom imported
/// (GIF / APNG / WebP / RunCat RunnerGallery .zip / image folder) sprites without a second timer.
enum MenuBarRunner {
    static let width: CGFloat = 24
    static let height: CGFloat = 18
    static let maxCustomFrames = 60
    static let maxCustomWidthPt: CGFloat = 50
    static let minCustomWidthPt: CGFloat = 12

    static let supportedMetrics = ["cpu.usage", "gpu.usage", "mem.pct", "net.down"]

    static func metricScale(for metric: String) -> RunnerMetricScale {
        switch metric {
        case "cpu.usage", "gpu.usage", "mem.pct", "battery.pct":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 100, uiScale: 1, uiUnit: "%", step: 5)
        case let k where k.hasPrefix("cpu.core."):
            return RunnerMetricScale(defaultMin: 0, defaultMax: 100, uiScale: 1, uiUnit: "%", step: 5)
        case let k where k.hasPrefix("temp."):
            return RunnerMetricScale(defaultMin: 35, defaultMax: 90, uiScale: 1, uiUnit: "°C", step: 5)
        case "power.total", "battery.watt":
            return RunnerMetricScale(defaultMin: 1, defaultMax: 25, uiScale: 1, uiUnit: "W", step: 1)
        case "cpu.power", "gpu.power", "ane.power":
            return RunnerMetricScale(defaultMin: 500, defaultMax: 15_000, uiScale: 1, uiUnit: "mW", step: 500)
        case let k where k.hasPrefix("cpu.freq"):
            return RunnerMetricScale(defaultMin: 600, defaultMax: 3500, uiScale: 1, uiUnit: "MHz", step: 100)
        case let k where k.hasPrefix("fan."):
            return RunnerMetricScale(defaultMin: 1200, defaultMax: 5500, uiScale: 1, uiUnit: "RPM", step: 200)
        case "net.up", "net.down":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 20_000_000, uiScale: 1_000_000, uiUnit: "MB/s", step: 1)
        case "disk.io", "disk.read", "disk.write":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 500_000_000, uiScale: 1_000_000, uiUnit: "MB/s", step: 10)
        case "mem.pressure":
            return RunnerMetricScale(defaultMin: 1, defaultMax: 4, uiScale: 1, uiUnit: "", step: 1)
        case "disk.free", "disk.physicalFree", "disk.purgeable", "disk.total":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 200_000_000_000, uiScale: 1_000_000_000, uiUnit: "GB", step: 10)
        default:
            return RunnerMetricScale(defaultMin: 0, defaultMax: 16_000_000_000, uiScale: 1_000_000_000, uiUnit: "GB", step: 1)
        }
    }

    static func evaluateLoad(config: Config.Menu.Runner, value: Double?) -> (load: Double, paused: Bool) {
        let scale = metricScale(for: config.metric)
        let lo = config.minValue ?? scale.defaultMin
        let hi = config.maxValue ?? scale.defaultMax
        guard let raw = value, raw.isFinite, lo != hi else {
            return (0, config.pauseBelowMin == true)
        }
        let v = (config.metric == "battery.watt" && lo >= 0 && hi > 0) ? abs(raw) : raw
        let inverted = hi < lo
        let belowStart = inverted ? (v > lo) : (v < lo)
        if config.pauseBelowMin == true && belowStart {
            return (0, true)
        }
        let normalized = (v - lo) / (hi - lo)
        return (min(max(normalized, 0), 1), false)
    }

    static func frameInterval(load: Double, onBattery: Bool, idle: Bool) -> Double {
        let clamped = min(max(load, 0), 1)
        // Leave room for an unaligned hardware sample within the five-wakeup budget.
        let fastest = onBattery ? 1.0 / 3.0 : 0.25
        let slowest = (idle && clamped < 0.06) ? 0.80 : 0.48
        return fastest + (slowest - fastest) * pow(1 - clamped, 1.55)
    }

    static func frameCount(for config: Config.Menu.Runner) -> Int {
        let style = RunnerStyle(rawValue: config.style) ?? .cat
        if style == .custom {
            return loadCustom(path: config.customPath)?.frames.count ?? 1
        }
        return style.builtinFrameCount
    }

    // MARK: - Custom Imported Runner Assets (GIF / APNG / WebP / RunCat ZIP / Frame Folder)

    struct CustomAsset {
        let frames: [CGImage]
        let width: CGFloat
        let displayNames: [String: String]
        let fallbackName: String
        let author: String?
        let isMonochrome: Bool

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
        let author: String?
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
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: off_t
    }

    private static let cacheLock = NSLock()
    // The live status item and an unsaved settings preview may use different assets.
    private static var cache: [(key: CacheKey, asset: CustomAsset?)] = []

    private static let imageExtensions: Set<String> = [
        "png", "gif", "webp", "apng", "jpg", "jpeg", "tiff", "tif", "heic", "bmp"
    ]

    static func loadCustom(path: String?) -> CustomAsset? {
        guard let url = resolveCustomURL(path) else { return nil }
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        let key = CacheKey(path: url.path, mtimeSec: st.st_mtimespec.tv_sec,
                           mtimeNsec: st.st_mtimespec.tv_nsec, size: st.st_size)
        cacheLock.lock()
        if let entry = cache.first(where: { $0.key == key }) {
            cacheLock.unlock()
            return entry.asset
        }
        cacheLock.unlock()

        let loaded = decodeAsset(at: url)
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let entry = cache.first(where: { $0.key == key }) { return entry.asset }
        cache.removeAll { $0.key.path == key.path }
        if cache.count == 2 { cache.removeFirst() }
        cache.append((key, loaded))
        return loaded
    }

    struct LibraryEntry: Identifiable {
        var id: String { storedPath }
        let storedPath: String
        let displayName: String
        let isMonochrome: Bool
        let thumb: CGImage
    }

    private static func sortURLsByName(_ urls: [URL]) -> [URL] {
        urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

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
        return dated.sorted { $0.0 > $1.0 }.compactMap { _, url in
            guard !Task.isCancelled else { return nil }
            let name = url.lastPathComponent
            guard let asset = decodeAsset(at: url, thumbnailOnly: true), let first = asset.frames.first else { return nil }
            return LibraryEntry(
                storedPath: name,
                displayName: asset.displayName,
                isMonochrome: asset.isMonochrome,
                thumb: first
            )
        }
    }

    static func deleteFromLibrary(_ storedPath: String) throws {
        let target = runnersDirectory.appendingPathComponent(storedPath).standardizedFileURL
        guard target.deletingLastPathComponent().path == runnersDirectory.standardizedFileURL.path else { return }
        let data = try ConfigFile.contents()
        if let data,
           let menu = try ConfigFile.rawDocument(data)["menubar"] as? [String: Any],
           let runner = menu["runner"] as? [String: Any],
           resolveCustomURL(runner["customPath"] as? String)?.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path {
            throw ImportProblem(message: L("请先保存新的动态图标，再删除当前素材。"))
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
            if urls.count > 1 {
                files = sortURLsByName(urls.filter { imageExtensions.contains($0.pathExtension.lowercased()) })
                metadataDirectory = nil
            } else {
                if !directory.boolValue {
                    try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
                    extracted = true
                    guard extractZip(source, to: temporary) else { throw ImportProblem(message: L("无法解压该 ZIP 动画包。")) }
                }
                let folder = extracted ? temporary : source
                files = collectImageFiles(in: folder)
                metadataDirectory = folder
            }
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
        } else {
            guard imageExtensions.contains(ext) else {
                throw ImportProblem(message: L("仅支持 GIF、PNG/APNG、WebP、图片文件夹或 RunCat ZIP 动画包。"))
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
            if imageExtensions.contains(item.pathExtension.lowercased()) {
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

    private static func decodeAsset(at url: URL, thumbnailOnly: Bool = false) -> CustomAsset? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        let fallbackName = cleanDisplayName(from: url)

        if isDir.boolValue {
            let meta = loadMetadata(in: url)
            let files = collectImageFiles(in: url)
            guard !files.isEmpty else { return nil }
            let indices = stridedIndices(count: files.count, limit: maxCustomFrames)
            var frames: [CGImage] = []
            frames.reserveCapacity(thumbnailOnly ? 1 : indices.count)
            var aspectSum: CGFloat = 0
            for i in indices {
                guard let src = CGImageSourceCreateWithURL(files[i] as CFURL, nil),
                      let scaled = thumbnail(from: src, index: 0) else { continue }
                aspectSum += CGFloat(scaled.width) / max(1, CGFloat(scaled.height))
                frames.append(scaled)
                if thumbnailOnly { break }
            }
            guard let first = frames.first else { return nil }
            let avgAspect = aspectSum / CGFloat(frames.count)
            let logicalWidth = min(maxCustomWidthPt, max(minCustomWidthPt, (height * avgAspect).rounded()))
            let isMono: Bool
            if let type = meta?.type?.lowercased() {
                isMono = type == "monochrome" || type == "template"
            } else {
                isMono = detectMonochrome(first)
            }
            return CustomAsset(frames: frames, width: logicalWidth,
                               displayNames: meta?.displayName ?? [:], fallbackName: fallbackName,
                               author: meta?.author, isMonochrome: isMono)
        }

        if url.pathExtension.lowercased() == "zip" {
            let tempDir = fm.temporaryDirectory.appendingPathComponent("ticker-zip-read-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tempDir) }
            guard extractZip(url, to: tempDir) else { return nil }
            return decodeAsset(at: tempDir, thumbnailOnly: thumbnailOnly).map {
                CustomAsset(frames: $0.frames, width: $0.width,
                            displayNames: $0.displayNames, fallbackName: fallbackName,
                            author: $0.author, isMonochrome: $0.isMonochrome)
            }
        }

        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(src)
        guard count > 0 else { return nil }
        let indices = stridedIndices(count: count, limit: maxCustomFrames)
        var frames: [CGImage] = []
        frames.reserveCapacity(thumbnailOnly ? 1 : indices.count)
        for i in indices {
            guard let scaled = thumbnail(from: src, index: i) else { continue }
            frames.append(scaled)
            if thumbnailOnly { break }
        }
        guard let first = frames.first else { return nil }
        let aspect = CGFloat(first.width) / max(1, CGFloat(first.height))
        let logicalWidth = min(maxCustomWidthPt, max(minCustomWidthPt, (height * aspect).rounded()))
        return CustomAsset(frames: frames, width: logicalWidth,
                           displayNames: [:], fallbackName: fallbackName,
                           author: nil, isMonochrome: detectMonochrome(first))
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
        kCGImageSourceThumbnailMaxPixelSize: Int(maxCustomWidthPt * 2)
    ] as CFDictionary

    private static func thumbnail(from source: CGImageSource, index: Int) -> CGImage? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions) else { return nil }
        return normalizeFrame(image)
    }

    /// Downscales any frame to 2x Retina height (36 px), clamped to max width 100 px,
    /// keeping RAM under ~0.5 MB even for large imported GIFs.
    private static func normalizeFrame(_ image: CGImage) -> CGImage? {
        let srcW = CGFloat(image.width)
        let srcH = CGFloat(image.height)
        guard srcW > 0, srcH > 0 else { return nil }
        let targetH: CGFloat = height * 2 // 36 px (2x Retina for 18 pt menu bar icon)
        let maxW: CGFloat = maxCustomWidthPt * 2 // 100 px
        let minW: CGFloat = minCustomWidthPt * 2 // 24 px
        let scale = min(targetH / srcH, maxW / srcW)
        let dstW = max(Int(minW), min(Int(maxW), Int((srcW * scale).rounded())))
        let dstH = Int(targetH)
        let drawW = srcW * scale
        let drawH = srcH * scale
        let drawRect = CGRect(x: (CGFloat(dstW) - drawW) * 0.5, y: (CGFloat(dstH) - drawH) * 0.5, width: drawW, height: drawH)

        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: dstW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: drawRect)
        return ctx.makeImage()
    }

    /// Detects monochrome silhouette sprites (such as RunCat RunnerGallery packs) so they
    /// automatically render as adaptive template icons in Light/Dark mode.
    private static func detectMonochrome(_ image: CGImage) -> Bool {
        let w = image.width, h = image.height
        guard w > 0, h > 0,
              let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let data = ctx.data else { return false }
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

    // MARK: - Drawing (Built-in Vector + Custom Imported Frames)

    static func draw(config: Config.Menu.Runner, asset: CustomAsset?, frame: Int, in context: CGContext, origin: CGPoint, color: NSColor) {
        let style = RunnerStyle(rawValue: config.style) ?? .cat
        if style == .custom {
            if let asset, !asset.frames.isEmpty {
                let image = asset.frames[abs(frame) % asset.frames.count]
                let rect = CGRect(x: origin.x, y: origin.y, width: asset.width, height: height)
                let useTemplate = config.template ?? asset.isMonochrome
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

    // MARK: - Running Cat (5-frame feline bound)

    private struct CatPose {
        let bodyY: CGFloat
        let arch: CGFloat
        let headX: CGFloat, headY: CGFloat
        let tailMid: CGPoint, tailTip: CGPoint
        let f1: (CGPoint, CGPoint, CGPoint)
        let f2: (CGPoint, CGPoint, CGPoint)
        let h1: (CGPoint, CGPoint, CGPoint)
        let h2: (CGPoint, CGPoint, CGPoint)
    }

    private static func buildCatFrame(_ index: Int) -> SpriteFrame {
        let poses: [CatPose] = [
            CatPose(
                bodyY: 8.6, arch: 0.4, headX: 18.6, headY: 11.4,
                tailMid: CGPoint(x: 3.4, y: 11.2), tailTip: CGPoint(x: 1.0, y: 10.2),
                f1: (CGPoint(x: 15.8, y: 8.2), CGPoint(x: 19.0, y: 6.4), CGPoint(x: 22.0, y: 5.8)),
                f2: (CGPoint(x: 14.8, y: 7.8), CGPoint(x: 17.6, y: 5.4), CGPoint(x: 20.0, y: 4.0)),
                h1: (CGPoint(x: 7.8, y: 8.2), CGPoint(x: 5.2, y: 5.8), CGPoint(x: 2.4, y: 4.4)),
                h2: (CGPoint(x: 8.8, y: 7.8), CGPoint(x: 6.8, y: 5.2), CGPoint(x: 4.8, y: 3.2))
            ),
            CatPose(
                bodyY: 8.4, arch: 1.0, headX: 18.0, headY: 11.2,
                tailMid: CGPoint(x: 4.0, y: 12.6), tailTip: CGPoint(x: 1.8, y: 13.8),
                f1: (CGPoint(x: 15.6, y: 8.2), CGPoint(x: 16.8, y: 5.2), CGPoint(x: 17.6, y: 2.2)),
                f2: (CGPoint(x: 14.6, y: 8.0), CGPoint(x: 14.6, y: 5.0), CGPoint(x: 13.8, y: 2.4)),
                h1: (CGPoint(x: 8.0, y: 8.4), CGPoint(x: 7.2, y: 5.4), CGPoint(x: 5.6, y: 3.2)),
                h2: (CGPoint(x: 9.0, y: 8.2), CGPoint(x: 9.4, y: 5.2), CGPoint(x: 8.4, y: 2.8))
            ),
            CatPose(
                bodyY: 9.0, arch: 2.4, headX: 17.2, headY: 11.4,
                tailMid: CGPoint(x: 4.4, y: 13.8), tailTip: CGPoint(x: 2.2, y: 15.4),
                f1: (CGPoint(x: 14.8, y: 8.4), CGPoint(x: 13.4, y: 5.4), CGPoint(x: 12.0, y: 2.4)),
                f2: (CGPoint(x: 14.0, y: 8.2), CGPoint(x: 12.0, y: 5.4), CGPoint(x: 10.6, y: 3.6)),
                h1: (CGPoint(x: 8.6, y: 8.8), CGPoint(x: 11.2, y: 5.8), CGPoint(x: 13.8, y: 2.4)),
                h2: (CGPoint(x: 9.4, y: 8.6), CGPoint(x: 12.2, y: 5.8), CGPoint(x: 14.8, y: 3.8))
            ),
            CatPose(
                bodyY: 9.2, arch: 1.2, headX: 18.2, headY: 12.0,
                tailMid: CGPoint(x: 3.8, y: 13.0), tailTip: CGPoint(x: 1.5, y: 12.8),
                f1: (CGPoint(x: 15.6, y: 8.8), CGPoint(x: 18.4, y: 7.2), CGPoint(x: 21.0, y: 6.4)),
                f2: (CGPoint(x: 14.8, y: 8.6), CGPoint(x: 17.0, y: 6.2), CGPoint(x: 18.8, y: 4.6)),
                h1: (CGPoint(x: 8.0, y: 8.6), CGPoint(x: 7.4, y: 5.2), CGPoint(x: 6.6, y: 2.0)),
                h2: (CGPoint(x: 9.0, y: 8.4), CGPoint(x: 9.4, y: 5.2), CGPoint(x: 9.2, y: 2.0))
            ),
            CatPose(
                bodyY: 9.5, arch: 0.2, headX: 18.8, headY: 12.2,
                tailMid: CGPoint(x: 3.4, y: 12.2), tailTip: CGPoint(x: 1.2, y: 11.6),
                f1: (CGPoint(x: 16.0, y: 9.0), CGPoint(x: 19.2, y: 7.4), CGPoint(x: 22.2, y: 7.0)),
                f2: (CGPoint(x: 15.0, y: 8.8), CGPoint(x: 17.8, y: 6.6), CGPoint(x: 20.2, y: 5.2)),
                h1: (CGPoint(x: 7.6, y: 9.0), CGPoint(x: 5.4, y: 6.6), CGPoint(x: 3.0, y: 5.4)),
                h2: (CGPoint(x: 8.6, y: 8.6), CGPoint(x: 6.8, y: 6.0), CGPoint(x: 5.0, y: 4.2))
            ),
        ]
        let p = poses[index]
        var fills: [CGPath] = []

        let torso = CGMutablePath()
        let rumpX: CGFloat = 6.8
        let chestX = p.headX - 2.6
        let midX = (rumpX + chestX) * 0.5
        torso.move(to: CGPoint(x: rumpX, y: p.bodyY + 1.0))
        torso.addQuadCurve(to: CGPoint(x: chestX, y: p.bodyY + 1.6),
                           control: CGPoint(x: midX, y: p.bodyY + 2.3 + p.arch))
        torso.addLine(to: CGPoint(x: chestX + 0.6, y: p.bodyY - 1.5))
        torso.addQuadCurve(to: CGPoint(x: rumpX + 0.4, y: p.bodyY - 1.4),
                           control: CGPoint(x: midX, y: p.bodyY - 1.6 + p.arch * 0.6))
        torso.addQuadCurve(to: CGPoint(x: rumpX, y: p.bodyY + 1.0),
                           control: CGPoint(x: rumpX - 1.2, y: p.bodyY - 0.2))
        torso.closeSubpath()
        fills.append(torso)

        fills.append(CGPath(ellipseIn: CGRect(x: p.headX - 2.4, y: p.headY - 2.1, width: 5.2, height: 4.3), transform: nil))

        let ear1 = CGMutablePath()
        ear1.move(to: CGPoint(x: p.headX - 1.6, y: p.headY + 1.4))
        ear1.addLine(to: CGPoint(x: p.headX - 1.1, y: p.headY + 4.3))
        ear1.addLine(to: CGPoint(x: p.headX + 0.3, y: p.headY + 1.7))
        ear1.closeSubpath()
        fills.append(ear1)

        let ear2 = CGMutablePath()
        ear2.move(to: CGPoint(x: p.headX + 0.1, y: p.headY + 1.5))
        ear2.addLine(to: CGPoint(x: p.headX + 1.2, y: p.headY + 4.1))
        ear2.addLine(to: CGPoint(x: p.headX + 2.0, y: p.headY + 1.3))
        ear2.closeSubpath()
        fills.append(ear2)

        let neck = CGMutablePath()
        neck.move(to: CGPoint(x: chestX - 1.2, y: p.bodyY + 1.4))
        neck.addLine(to: CGPoint(x: p.headX - 1.4, y: p.headY + 1.0))
        neck.addLine(to: CGPoint(x: p.headX - 0.2, y: p.headY - 1.6))
        neck.addLine(to: CGPoint(x: chestX + 0.6, y: p.bodyY - 1.4))
        neck.closeSubpath()
        fills.append(neck)

        let stroke = CGMutablePath()
        stroke.move(to: CGPoint(x: rumpX, y: p.bodyY + 0.6))
        stroke.addQuadCurve(to: p.tailTip, control: p.tailMid)

        for leg in [p.f1, p.f2, p.h1, p.h2] {
            stroke.move(to: leg.0)
            stroke.addLine(to: leg.1)
            stroke.addLine(to: leg.2)
        }
        return SpriteFrame(fills: fills, stroke: stroke, lineWidth: 1.85)
    }

    // MARK: - Running Dog (5-frame lively hound)

    private static func buildDogFrame(_ index: Int) -> SpriteFrame {
        let bounce: CGFloat = [0.2, -0.4, 0.5, 0.8, 0.5][index]
        let arch: CGFloat = [0.2, 0.5, 1.3, 0.6, 0.1][index]
        let y0: CGFloat = 8.4 + bounce

        var fills: [CGPath] = []
        let torso = CGMutablePath()
        torso.move(to: CGPoint(x: 6.4, y: y0 + 1.5))
        torso.addQuadCurve(to: CGPoint(x: 15.6, y: y0 + 2.0), control: CGPoint(x: 11.0, y: y0 + 2.6 + arch))
        torso.addLine(to: CGPoint(x: 16.4, y: y0 - 1.8))
        torso.addQuadCurve(to: CGPoint(x: 6.8, y: y0 - 1.6), control: CGPoint(x: 11.4, y: y0 - 1.9 + arch * 0.4))
        torso.addQuadCurve(to: CGPoint(x: 6.4, y: y0 + 1.5), control: CGPoint(x: 5.2, y: y0))
        torso.closeSubpath()
        fills.append(torso)

        let hx: CGFloat = 17.6
        let hy: CGFloat = y0 + 3.2
        fills.append(CGPath(ellipseIn: CGRect(x: hx - 2.3, y: hy - 2.0, width: 4.5, height: 4.3), transform: nil))
        fills.append(CGPath(roundedRect: CGRect(x: hx + 1.0, y: hy - 1.4, width: 3.4, height: 2.5), cornerWidth: 1.1, cornerHeight: 1.1, transform: nil))

        let earSwing: CGFloat = [-0.6, 0.2, 0.8, 0.4, -0.4][index]
        let ear = CGMutablePath()
        ear.move(to: CGPoint(x: hx - 0.6, y: hy + 1.6))
        ear.addQuadCurve(to: CGPoint(x: hx - 2.4 + earSwing, y: hy - 1.4), control: CGPoint(x: hx - 2.8 + earSwing, y: hy + 1.0))
        ear.addQuadCurve(to: CGPoint(x: hx + 0.4, y: hy + 0.6), control: CGPoint(x: hx - 0.8, y: hy - 1.0))
        ear.closeSubpath()
        fills.append(ear)

        let neck = CGMutablePath()
        neck.move(to: CGPoint(x: 14.2, y: y0 + 1.6))
        neck.addLine(to: CGPoint(x: hx - 1.4, y: hy + 1.2))
        neck.addLine(to: CGPoint(x: hx + 0.4, y: hy - 1.6))
        neck.addLine(to: CGPoint(x: 16.2, y: y0 - 1.6))
        neck.closeSubpath()
        fills.append(neck)

        let stroke = CGMutablePath()
        let tailWag: CGPoint = [
            CGPoint(x: 3.4, y: y0 + 4.4), CGPoint(x: 2.6, y: y0 + 3.6),
            CGPoint(x: 4.2, y: y0 + 5.0), CGPoint(x: 4.8, y: y0 + 4.6),
            CGPoint(x: 3.0, y: y0 + 4.0)
        ][index]
        stroke.move(to: CGPoint(x: 6.2, y: y0 + 1.2))
        stroke.addQuadCurve(to: tailWag, control: CGPoint(x: 4.5, y: y0 + 2.2))

        let legSets: [[(CGPoint, CGPoint, CGPoint)]] = [
            [(CGPoint(x: 15.2, y: y0 - 0.8), CGPoint(x: 18.2, y: y0 - 3.2), CGPoint(x: 20.6, y: 4.4)),
             (CGPoint(x: 14.0, y: y0 - 1.0), CGPoint(x: 16.4, y: y0 - 3.6), CGPoint(x: 18.2, y: 3.0)),
             (CGPoint(x: 7.4, y: y0 - 0.8), CGPoint(x: 5.0, y: y0 - 3.2), CGPoint(x: 2.8, y: 4.2)),
             (CGPoint(x: 8.6, y: y0 - 1.0), CGPoint(x: 6.6, y: y0 - 3.6), CGPoint(x: 5.0, y: 3.0))],
            [(CGPoint(x: 15.0, y: y0 - 0.8), CGPoint(x: 16.0, y: y0 - 3.6), CGPoint(x: 16.6, y: 2.0)),
             (CGPoint(x: 13.8, y: y0 - 1.0), CGPoint(x: 13.8, y: y0 - 3.6), CGPoint(x: 13.2, y: 2.2)),
             (CGPoint(x: 7.6, y: y0 - 0.8), CGPoint(x: 7.4, y: y0 - 3.6), CGPoint(x: 6.2, y: 2.8)),
             (CGPoint(x: 8.8, y: y0 - 1.0), CGPoint(x: 9.4, y: y0 - 3.6), CGPoint(x: 8.8, y: 2.4))],
            [(CGPoint(x: 14.6, y: y0 - 0.8), CGPoint(x: 13.0, y: y0 - 3.4), CGPoint(x: 11.4, y: 2.6)),
             (CGPoint(x: 13.6, y: y0 - 1.0), CGPoint(x: 11.6, y: y0 - 3.2), CGPoint(x: 10.2, y: 3.8)),
             (CGPoint(x: 8.2, y: y0 - 0.8), CGPoint(x: 10.6, y: y0 - 3.2), CGPoint(x: 13.0, y: 2.6)),
             (CGPoint(x: 9.2, y: y0 - 1.0), CGPoint(x: 11.8, y: y0 - 3.0), CGPoint(x: 14.0, y: 3.8))],
            [(CGPoint(x: 15.2, y: y0 - 0.8), CGPoint(x: 17.8, y: y0 - 2.8), CGPoint(x: 19.8, y: 5.0)),
             (CGPoint(x: 14.2, y: y0 - 1.0), CGPoint(x: 16.2, y: y0 - 3.4), CGPoint(x: 17.6, y: 3.8)),
             (CGPoint(x: 7.6, y: y0 - 0.8), CGPoint(x: 7.2, y: y0 - 3.8), CGPoint(x: 6.4, y: 2.0)),
             (CGPoint(x: 8.8, y: y0 - 1.0), CGPoint(x: 9.2, y: y0 - 3.8), CGPoint(x: 9.0, y: 2.0))],
            [(CGPoint(x: 15.4, y: y0 - 0.8), CGPoint(x: 18.4, y: y0 - 2.6), CGPoint(x: 20.8, y: 5.4)),
             (CGPoint(x: 14.2, y: y0 - 1.0), CGPoint(x: 16.8, y: y0 - 3.2), CGPoint(x: 18.8, y: 4.0)),
             (CGPoint(x: 7.4, y: y0 - 0.8), CGPoint(x: 5.4, y: y0 - 3.0), CGPoint(x: 3.4, y: 4.8)),
             (CGPoint(x: 8.6, y: y0 - 1.0), CGPoint(x: 7.0, y: y0 - 3.4), CGPoint(x: 5.4, y: 3.6))],
        ]
        for leg in legSets[index] {
            stroke.move(to: leg.0)
            stroke.addLine(to: leg.1)
            stroke.addLine(to: leg.2)
        }
        return SpriteFrame(fills: fills, stroke: stroke, lineWidth: 1.95)
    }

    // MARK: - Flying Bird (4-frame wingbeat)

    private static func buildBirdFrame(_ index: Int) -> SpriteFrame {
        let lift: CGFloat = [-0.6, 0.4, 1.0, 0.2][index]
        let y0: CGFloat = 8.4 + lift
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

        let wing = CGMutablePath()
        switch index {
        case 0:
            wing.move(to: CGPoint(x: 10.2, y: y0 + 1.0))
            wing.addQuadCurve(to: CGPoint(x: 8.0, y: y0 + 8.6), control: CGPoint(x: 12.2, y: y0 + 5.8))
            wing.addQuadCurve(to: CGPoint(x: 14.4, y: y0 + 1.2), control: CGPoint(x: 14.2, y: y0 + 5.6))
            wing.closeSubpath()
        case 1:
            wing.move(to: CGPoint(x: 9.6, y: y0 + 1.0))
            wing.addQuadCurve(to: CGPoint(x: 5.4, y: y0 + 5.2), control: CGPoint(x: 9.8, y: y0 + 4.4))
            wing.addQuadCurve(to: CGPoint(x: 14.8, y: y0 + 0.8), control: CGPoint(x: 12.4, y: y0 + 3.4))
            wing.closeSubpath()
        case 2:
            wing.move(to: CGPoint(x: 10.0, y: y0 - 0.2))
            wing.addQuadCurve(to: CGPoint(x: 7.4, y: y0 - 7.4), control: CGPoint(x: 11.4, y: y0 - 4.8))
            wing.addQuadCurve(to: CGPoint(x: 14.6, y: y0 - 0.4), control: CGPoint(x: 13.8, y: y0 - 4.4))
            wing.closeSubpath()
        default:
            wing.move(to: CGPoint(x: 10.0, y: y0 - 0.1))
            wing.addQuadCurve(to: CGPoint(x: 6.4, y: y0 - 4.2), control: CGPoint(x: 10.0, y: y0 - 3.2))
            wing.addQuadCurve(to: CGPoint(x: 14.6, y: y0), control: CGPoint(x: 12.6, y: y0 - 2.4))
            wing.closeSubpath()
        }
        return SpriteFrame(fills: [body, wing], stroke: nil, lineWidth: 0)
    }

    // MARK: - Spinning Turbine (6-frame 3-blade rotor)

    private static func buildTurbineFrame(_ index: Int) -> SpriteFrame {
        let cx: CGFloat = 12, cy: CGFloat = 9
        let baseAngle = CGFloat(index) * (.pi / 9)
        var fills: [CGPath] = [CGPath(ellipseIn: CGRect(x: cx - 2.0, y: cy - 2.0, width: 4.0, height: 4.0), transform: nil)]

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
