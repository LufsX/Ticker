import AppKit
import Foundation
import ImageIO

extension MenuBarRunner {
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

    static func collectImageFiles(in directory: URL) -> [URL] {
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

    static func loadMetadata(in directory: URL) -> RunnerMetadata? {
        let url = directory.appendingPathComponent("metadata.json")
        guard let data = try? Data(contentsOf: url),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return RunnerMetadata(
            displayName: obj["displayName"] as? [String: String],
            type: obj["type"] as? String
        )
    }

    static func decodeAsset(at url: URL, animation: String? = nil, thumbnailOnly: Bool = false) -> CustomAsset? {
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

    static func cleanDisplayName(from url: URL) -> String {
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
        let count = thumbnailOnly ? 1 : CGImageSourceGetCount(src)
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

    static func thumbnail(from source: CGImageSource, index: Int) -> CGImage? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions) else { return nil }
        return normalizeFrame(image)
    }
}
