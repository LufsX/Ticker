import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension PetPack {
    // MARK: - Import (dsh-Go pack.json & Codex pet.json)

    /// Returns `true` if `sourceFolder` is a dsh-Go or Codex pet pack and was imported to `destination`.
    /// Returns `false` if neither `pack.json` nor `pet.json` is present (so caller can run standard import).
    static func importIfPetPack(from sourceFolder: URL, to destination: URL) throws -> Bool {
        let matches = findManifests(in: sourceFolder)
        // Keep the import precedence for folders containing multiple formats.
        if let files = matches["pack.json"], let url = files.first {
            guard files.count == 1 else {
                throw MenuBarRunner.ImportProblem(message: L("宠物包包含多个 %@，请仅保留一个。", "pack.json"))
            }
            try importDSHPack(manifestURL: url, to: destination)
        } else if let files = matches["pet.json"], let url = files.first {
            guard files.count == 1 else {
                throw MenuBarRunner.ImportProblem(message: L("宠物包包含多个 %@，请仅保留一个。", "pet.json"))
            }
            try importCodexPack(manifestURL: url, to: destination)
        } else if let files = matches["theme.json"], let url = files.first {
            guard files.count == 1 else {
                throw MenuBarRunner.ImportProblem(message: L("宠物包包含多个 %@，请仅保留一个。", "theme.json"))
            }
            try importClawdTheme(manifestURL: url, to: destination)
        } else {
            return false
        }
        return true
    }

    /// Finds manifest files at root or exactly one subdirectory deep (matching dsh-Go §1).
    private static func findManifests(in root: URL) -> [String: [URL]] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        var found: [String: [URL]] = [:]
        func scan(_ directory: URL, descend: Bool) {
            guard let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                            options: [.skipsHiddenFiles]) else { return }
            for entry in entries {
                let name = entry.lastPathComponent
                guard !name.hasPrefix("._"), name != "__MACOSX",
                      let values = try? entry.resourceValues(forKeys: keys), values.isSymbolicLink != true else { continue }
                if descend, values.isDirectory == true {
                    scan(entry, descend: false)
                } else if values.isRegularFile == true {
                    let filename = name.lowercased()
                    guard tickerInDelimitedSet(filename, "pack.json pet.json theme.json") else { continue }
                    found[filename, default: []].append(entry)
                }
            }
        }
        scan(root, descend: true)
        return found
    }

    private static func isValidFlatFilename(_ name: String, allowedExtensions: StaticString) -> Bool {
        guard !name.isEmpty, name.utf16.count <= 120, !name.hasPrefix(".") else { return false }
        if name.contains("/") || name.contains("\\") || name.contains("\0") || name.contains(":") { return false }
        guard let dot = name.lastIndex(of: "."), dot > name.startIndex else { return false }
        let ext = String(name[name.index(after: dot)...]).lowercased()
        return !ext.isEmpty && tickerInDelimitedSet(ext, allowedExtensions)
    }

    private static func normalizedFileKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func indexFlatFiles(in directory: URL) throws -> [String: URL] {
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        var exact: [String: URL] = [:]
        var folded = Set<String>()
        for entry in entries {
            let name = entry.lastPathComponent
            if name == "__MACOSX" || name.hasPrefix("._") { continue }
            let vals = try entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if vals.isSymbolicLink == true {
                throw MenuBarRunner.ImportProblem(message: L("宠物包不允许包含符号链接。"))
            }
            guard vals.isRegularFile == true else { continue }
            let key = normalizedFileKey(name)
            if !folded.insert(key).inserted {
                throw MenuBarRunner.ImportProblem(message: L("宠物包内存在重名文件（%@）。", name))
            }
            exact[name] = entry
        }
        return exact
    }

    private static func importDSHPack(manifestURL: URL, to destination: URL) throws {
        let fm = FileManager.default
        let data = try Data(contentsOf: manifestURL)
        guard data.count <= maxPackJSONBytes else {
            throw MenuBarRunner.ImportProblem(message: L("%@ 文件过大（上限 256 KB）。", "pack.json"))
        }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            throw MenuBarRunner.ImportProblem(message: L("pack.json 不能包含 UTF-8 BOM。"))
        }
        let manifest: PetPackManifest
        do {
            manifest = try JSONDecoder().decode(PetPackManifest.self, from: data)
        } catch {
            throw MenuBarRunner.ImportProblem(message: L("%@ 解析失败：%@", "pack.json", error.localizedDescription))
        }

        let packDir = manifestURL.deletingLastPathComponent()
        let fileMap = try indexFlatFiles(in: packDir)
        let referencedSheets = try validateManifest(manifest, files: fileMap)

        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        do {
            try data.write(to: destination.appendingPathComponent("pack.json"), options: .atomic)
            for sheetName in referencedSheets {
                guard let src = fileMap[sheetName] else { continue }
                try fm.copyItem(at: src, to: destination.appendingPathComponent(sheetName))
            }
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }

    @inline(never)
    private static func validateManifest(_ manifest: PetPackManifest, files: [String: URL]) throws -> [String] {
        guard manifest.schema == 1 else {
            throw MenuBarRunner.ImportProblem(message: L("不支持该版本的宠物包清单（仅支持 schema 1）。"))
        }
        guard !manifest.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MenuBarRunner.ImportProblem(message: L("pack.json 缺少有效的 id 字段。"))
        }
        guard manifest.canvas.w.isFinite && manifest.canvas.w > 0 && manifest.canvas.h.isFinite && manifest.canvas.h > 0 else {
            throw MenuBarRunner.ImportProblem(message: L("pack.json 的 canvas 尺寸无效。"))
        }
        guard manifest.contentBox.w.isFinite && manifest.contentBox.w > 0 && manifest.contentBox.h.isFinite && manifest.contentBox.h > 0 else {
            throw MenuBarRunner.ImportProblem(message: L("pack.json 的 contentBox 尺寸无效。"))
        }
        guard !manifest.animations.isEmpty else {
            throw MenuBarRunner.ImportProblem(message: L("pack.json 至少需要包含一段动画。"))
        }
        guard let idleAnims = manifest.states["idle"], !idleAnims.isEmpty,
              idleAnims.allSatisfy({ manifest.animations[$0] != nil }) else {
            throw MenuBarRunner.ImportProblem(message: L("pack.json 必须包含有效的 states.idle 动画映射。"))
        }

        var sheetDims: [String: (w: Int, h: Int)] = [:]
        var totalSheetBytes = 0

        for (animName, anim) in manifest.animations {
            guard isValidFlatFilename(anim.sheet, allowedExtensions: "png") else {
                throw MenuBarRunner.ImportProblem(message: L("动画 %@ 的图集文件名无效（%@）。", animName, anim.sheet))
            }
            guard (1...maxSheetDimension).contains(anim.frameW),
                  (1...maxSheetDimension).contains(anim.frameH),
                  (1...maxSheetDimension).contains(anim.cols) else {
                throw MenuBarRunner.ImportProblem(message: L("动画 %@ 的网格参数（frameW/frameH/cols）无效。", animName))
            }
            guard !anim.frames.isEmpty else {
                throw MenuBarRunner.ImportProblem(message: L("动画 %@ 缺少帧序列。", animName))
            }

            let dims: (w: Int, h: Int)
            if let cached = sheetDims[anim.sheet] {
                dims = cached
            } else {
                guard sheetDims.count < maxSheetCount else {
                    throw MenuBarRunner.ImportProblem(message: L("宠物包图集数量超过上限（%d 张）。", maxSheetCount))
                }
                guard let sheetURL = files[anim.sheet] else {
                    throw MenuBarRunner.ImportProblem(message: L("宠物包缺少图集文件：%@", anim.sheet))
                }
                let size = (try? sheetURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size > 0, size <= maxSheetBytes else {
                    throw MenuBarRunner.ImportProblem(message: L("动画资源 %@ 体积超过 8 MB 限制。", anim.sheet))
                }
                totalSheetBytes += size
                guard totalSheetBytes <= maxTotalSheetBytes else {
                    throw MenuBarRunner.ImportProblem(message: L("宠物包资源总大小超过 48 MB 限制。"))
                }
                guard let src = CGImageSourceCreateWithURL(sheetURL as CFURL, MenuBarRunner.uncachedSourceOptions) else {
                    throw MenuBarRunner.ImportProblem(message: L("无法读取图集 PNG：%@", anim.sheet))
                }
                if CGImageSourceGetCount(src) != 1 {
                    throw MenuBarRunner.ImportProblem(message: L("图集 %@ 必须为静态 PNG（不支持 APNG）。", anim.sheet))
                }
                guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                      let pw = props[kCGImagePropertyPixelWidth] as? Int,
                      let ph = props[kCGImagePropertyPixelHeight] as? Int,
                      pw > 0, ph > 0, pw <= maxSheetDimension, ph <= maxSheetDimension else {
                    throw MenuBarRunner.ImportProblem(message: L("图集 %@ 尺寸无效或超过 4096px。", anim.sheet))
                }
                dims = (pw, ph)
                sheetDims[anim.sheet] = dims
            }

            guard anim.cols * anim.frameW <= dims.w else {
                throw MenuBarRunner.ImportProblem(message: L("动画 %@ 的列数超出图集 %@ 宽度。", animName, anim.sheet))
            }
            for frame in anim.frames {
                guard frame.i >= 0, frame.ms >= 1 else {
                    throw MenuBarRunner.ImportProblem(message: L("动画 %@ 含无效帧索引或时长。", animName))
                }
                let col = frame.i % anim.cols
                let row = frame.i / anim.cols
                if (col + 1) * anim.frameW > dims.w || (row + 1) * anim.frameH > dims.h {
                    throw MenuBarRunner.ImportProblem(message: L("动画 %@ 第 %d 格超出图集 %@ 边界。", animName, frame.i, anim.sheet))
                }
            }
        }
        return Array(sheetDims.keys).sorted()
    }

    // MARK: - Codex pet.json Compatibility (§7 of dsh-Go pets guide)

    private static func strictInt(_ value: Any?) -> Int? {
        guard let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: num.doubleValue)
    }

    private static func strictDouble(_ value: Any?) -> Double? {
        guard let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let d = num.doubleValue
        return d.isFinite ? d : nil
    }

    @inline(never)
    private static func splitColonItems(_ spec: String) -> [[String]] {
        spec.split(separator: " ").map { $0.split(separator: ":").map(String.init) }
    }

    @inline(never)
    private static func importCodexPack(manifestURL: URL, to destination: URL) throws {
        let fm = FileManager.default
        let data = try Data(contentsOf: manifestURL)
        guard data.count <= maxPackJSONBytes else {
            throw MenuBarRunner.ImportProblem(message: L("%@ 文件过大（上限 256 KB）。", "pet.json"))
        }
        let codex: [String: Any]
        do {
            codex = try ConfigFile.rawDocument(data)
        } catch {
            throw MenuBarRunner.ImportProblem(message: L("%@ 解析失败：%@", "pet.json", error.localizedDescription))
        }
        let version: Int
        if let rawV = codex["spriteVersionNumber"], !(rawV is NSNull) {
            guard let parsed = strictInt(rawV) else {
                throw MenuBarRunner.ImportProblem(message: L("%@ 解析失败：%@", "pet.json", "spriteVersionNumber"))
            }
            version = parsed
        } else {
            version = 1
        }
        guard version == 1 || version == 2 else {
            throw MenuBarRunner.ImportProblem(message: L("仅支持 spriteVersionNumber 1 或 2 的 Codex 宠物包。"))
        }
        let rawSheet = (codex["spritesheetPath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sourceSheetName = rawSheet.isEmpty ? "spritesheet.webp" : rawSheet
        guard isValidFlatFilename(sourceSheetName, allowedExtensions: "png webp") else {
            throw MenuBarRunner.ImportProblem(message: L("Codex 宠物图集文件名无效（%@）。", sourceSheetName))
        }

        let packDir = manifestURL.deletingLastPathComponent()
        let fileMap = try indexFlatFiles(in: packDir)
        guard let sheetURL = fileMap[sourceSheetName] else {
            throw MenuBarRunner.ImportProblem(message: L("宠物包缺少图集文件：%@", sourceSheetName))
        }
        let expectedH = version == 1 ? 1872 : 2288
        let gridW: Int, gridH: Int, cols: Int, rows: Int
        if let rawFrame = codex["frame"], !(rawFrame is NSNull) {
            guard let f = rawFrame as? [String: Any],
                  let fw = strictInt(f["width"]), let fh = strictInt(f["height"]),
                  let fc = strictInt(f["columns"]), let fr = strictInt(f["rows"]) else {
                throw MenuBarRunner.ImportProblem(message: L("Codex 宠物网格尺寸与图集不匹配。"))
            }
            guard version == 1 || (fw == 192 && fh == 208 && fc == 8 && fr == 11) else {
                throw MenuBarRunner.ImportProblem(message: L("Codex v2 宠物包不支持自定义网格尺寸。"))
            }
            guard (1...1536).contains(fw), (1...1536).contains(fc), fw * fc == 1536,
                  (1...expectedH).contains(fh), (1...expectedH).contains(fr), fh * fr == expectedH else {
                throw MenuBarRunner.ImportProblem(message: L("Codex 宠物网格尺寸与图集不匹配。"))
            }
            gridW = fw; gridH = fh; cols = fc; rows = fr
        } else {
            gridW = 192; gridH = 208; cols = 8; rows = version == 1 ? 9 : 11
        }
        let rawOverrides = codex["animations"] as? [String: Any]
        if version == 2, let rawOverrides, !rawOverrides.isEmpty {
            throw MenuBarRunner.ImportProblem(message: L("Codex v2 宠物包不支持自定义动画覆盖。"))
        }

        guard let src = CGImageSourceCreateWithURL(sheetURL as CFURL, MenuBarRunner.uncachedSourceOptions),
              CGImageSourceGetCount(src) == 1,
              let cgSheet = CGImageSourceCreateImageAtIndex(src, 0, MenuBarRunner.uncachedSourceOptions) else {
            throw MenuBarRunner.ImportProblem(message: L("无法读取图集 PNG：%@", sourceSheetName))
        }
        guard cgSheet.width == 1536, cgSheet.height == expectedH else {
            throw MenuBarRunner.ImportProblem(message: L("Codex 图集尺寸应为 1536×%d。", expectedH))
        }

        var tracks: [String: (frames: [PetPackManifest.FrameRef], loop: Bool)] = [
            "idle": ([1680, 660, 660, 840, 840, 1920].enumerated().map { .init(i: $0.offset, ms: $0.element) }, true)
        ]
        for p in splitColonItems("running-right:1:8:120:220 running-left:2:8:120:220 waving:3:4:140:280 jumping:4:5:140:280 failed:5:8:140:240 waiting:6:6:150:260 running:7:6:120:220 review:8:6:150:280") {
            let r = Int(p[1])!, cnt = Int(p[2])!, ms = Int(p[3])!, lastMs = Int(p[4])!
            tracks[p[0]] = ((0..<cnt).map { .init(i: r * 8 + $0, ms: $0 == cnt - 1 ? lastMs : ms) }, true)
        }
        if let rawOverrides {
            for (key, val) in rawOverrides {
                guard let ov = val as? [String: Any], let rawList = ov["frames"] as? [Any], !rawList.isEmpty else {
                    throw MenuBarRunner.ImportProblem(message: L("Codex 动画 %@ 配置无效。", key))
                }
                let indices = rawList.compactMap(strictInt)
                let rawFPS = ov["fps"]
                let fps = rawFPS == nil || rawFPS is NSNull ? 8.0 : (strictDouble(rawFPS) ?? -1)
                guard indices.count == rawList.count, fps > 0, fps <= 60,
                      let ms = Int(exactly: (1000 / fps).rounded()) else {
                    throw MenuBarRunner.ImportProblem(message: L("Codex 动画 %@ 配置无效。", key))
                }
                tracks[key] = (indices.map { .init(i: $0, ms: ms) }, (ov["loop"] as? Bool) ?? true)
            }
        }
        let maxIndex = cols * rows
        for (name, track) in tracks where track.frames.contains(where: { $0.i < 0 || $0.i >= maxIndex }) {
            throw MenuBarRunner.ImportProblem(message: L("Codex 动画 %@ 帧索引越界。", name))
        }

        let targetSheetName = sourceSheetName.lowercased().hasSuffix(".webp")
            ? String(sourceSheetName.dropLast(5)) + ".png"
            : sourceSheetName
        let box = PetPackManifest.Box(x: 0, y: 0, w: Double(gridW), h: Double(gridH))
        var anims: [String: PetPackManifest.Animation] = [:]
        for (name, track) in tracks {
            anims[name] = PetPackManifest.Animation(
                sheet: targetSheetName, frameW: gridW, frameH: gridH, cols: cols,
                box: box, loop: track.loop, frames: track.frames
            )
        }
        var sleepName = "dsh-sleep"
        while anims[sleepName] != nil { sleepName += "-" }
        let idleFirst = tracks["idle"]?.frames.first?.i ?? 0
        anims[sleepName] = PetPackManifest.Animation(
            sheet: targetSheetName, frameW: gridW, frameH: gridH, cols: cols,
            box: box, loop: true, frames: [.init(i: idleFirst, ms: 1000)]
        )

        var stateMap: [String: [String]] = ["sleeping": [sleepName]]
        for kv in splitColonItems("idle:idle thinking:waiting working:running juggling:running notification:waiting attention:review error:failed sweeping:running carrying:running waking:jumping") {
            stateMap[kv[0]] = [kv[1]]
        }
        var reactMap: [String: String] = [:]
        for kv in splitColonItems("tapLeft:waving tapRight:waving tickle:jumping drag:running-right") {
            reactMap[kv[0]] = kv[1]
        }

        let idText = (codex["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedID = idText.isEmpty ? "codex-pet" : idText
        let displayText = (codex["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let manifest = PetPackManifest(
            schema: 1,
            id: resolvedID,
            name: (displayText?.isEmpty == false) ? displayText : resolvedID,
            author: codex["author"] as? String,
            license: codex["license"] as? String,
            source: codex["source"] as? String,
            pixelArt: false,
            scale: 1,
            canvas: .init(w: Double(gridW), h: Double(gridH)),
            anchor: .init(x: Double(gridW / 2), baseline: Double(gridH)),
            contentBox: box,
            animations: anims,
            states: stateMap,
            tiers: nil,
            reactions: reactMap,
            roam: .init(anim: "running-right", faces: "right")
        )

        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        do {
            let destSheet = destination.appendingPathComponent(targetSheetName)
            if sourceSheetName.lowercased().hasSuffix(".webp") {
                guard let dest = CGImageDestinationCreateWithURL(destSheet as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                    throw MenuBarRunner.ImportProblem(message: L("无法写入转换后的 PNG 图集。"))
                }
                CGImageDestinationAddImage(dest, cgSheet, nil)
                guard CGImageDestinationFinalize(dest) else {
                    throw MenuBarRunner.ImportProblem(message: L("无法写入转换后的 PNG 图集。"))
                }
            } else {
                try fm.copyItem(at: sheetURL, to: destSheet)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let packData = try encoder.encode(manifest)
            try packData.write(to: destination.appendingPathComponent("pack.json"), options: .atomic)
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }

    // MARK: - Clawd-on-Desk theme.json Compatibility

    private static func clawdAssetURL(_ filename: String, in directory: URL) -> URL? {
        guard isValidFlatFilename(filename, allowedExtensions: "apng gif webp png jpg jpeg tiff tif heic bmp svg") else { return nil }
        let fm = FileManager.default
        let inAssets = directory.appendingPathComponent("assets").appendingPathComponent(filename)
        if fm.fileExists(atPath: inAssets.path) { return inAssets }
        let atRoot = directory.appendingPathComponent(filename)
        if fm.fileExists(atPath: atRoot.path) { return atRoot }
        return nil
    }

    private static func clawdAnimKey(for filename: String) -> String {
        URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
    }

    @inline(never)
    static func parseClawdThemeManifest(from data: Data, in directory: URL) -> PetPackManifest? {
        guard let theme = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let rawV = theme["schemaVersion"], strictInt(rawV) != 1 { return nil }

        var animations: [String: PetPackManifest.Animation] = [:]
        var states: [String: [String]] = [:]

        func registerFile(_ filename: String) -> String? {
            guard let resolved = clawdAssetURL(filename, in: directory) else { return nil }
            let relPath = resolved.deletingLastPathComponent().lastPathComponent == "assets"
                ? "assets/" + filename
                : filename
            let key = clawdAnimKey(for: filename)
            if animations[key] == nil {
                animations[key] = PetPackManifest.Animation(
                    sheet: relPath, frameW: 0, frameH: 0, cols: 1, box: nil, loop: true, frames: []
                )
            }
            return key
        }

        if let rawStates = theme["states"] as? [String: [String]] {
            for (stateName, files) in rawStates {
                var keys: [String] = []
                for f in files {
                    if let key = registerFile(f), !keys.contains(key) { keys.append(key) }
                }
                if !keys.isEmpty { states[stateName] = keys }
            }
        }
        if let idleAnims = theme["idleAnimations"] as? [Any] {
            var rasterIdleKeys: [String] = []
            for entry in idleAnims {
                let file = (entry as? String) ?? (entry as? [String: Any])?["file"] as? String
                if let file, let key = registerFile(file), !file.lowercased().hasSuffix(".svg") {
                    rasterIdleKeys.append(key)
                }
            }
            if !rasterIdleKeys.isEmpty {
                let currentIdle = states["idle"] ?? []
                let firstIsSVG = currentIdle.first.flatMap { animations[$0]?.sheet.lowercased().hasSuffix(".svg") } ?? true
                states["idle"] = firstIsSVG
                    ? rasterIdleKeys + currentIdle.filter { !rasterIdleKeys.contains($0) }
                    : currentIdle + rasterIdleKeys.filter { !currentIdle.contains($0) }
            }
        }
        for tierKey in ["workingTiers", "jugglingTiers"] {
            for tier in (theme[tierKey] as? [[String: Any]]) ?? [] {
                if let f = tier["file"] as? String { _ = registerFile(f) }
            }
        }
        var reactions: [String: String] = [:]
        for (reactName, entry) in (theme["reactions"] as? [String: [String: Any]]) ?? [:] {
            if let f = entry["file"] as? String, let key = registerFile(f) { reactions[reactName] = key }
            for f in (entry["files"] as? [String]) ?? [] {
                if let key = registerFile(f), reactions[reactName] == nil { reactions[reactName] = key }
            }
        }
        if let miniStates = (theme["miniMode"] as? [String: Any])?["states"] as? [String: [String]] {
            for (miniState, files) in miniStates where states[miniState] == nil {
                var keys: [String] = []
                for f in files {
                    if let key = registerFile(f), !keys.contains(key) { keys.append(key) }
                }
                if !keys.isEmpty { states[miniState] = keys }
            }
        }

        guard !animations.isEmpty else { return nil }
        if states["idle"]?.isEmpty != false {
            if let firstAnim = animations.keys.sorted().first { states["idle"] = [firstAnim] }
        }
        let fallbackID = directory.lastPathComponent
        let viewBox = theme["viewBox"] as? [String: Any]
        let cw = strictDouble(viewBox?["width"]).flatMap { $0 > 0 ? $0 : nil } ?? 32
        let ch = strictDouble(viewBox?["height"]).flatMap { $0 > 0 ? $0 : nil } ?? 32
        let layout = theme["layout"] as? [String: Any]
        let cb = layout?["contentBox"] as? [String: Any]
        let box: PetPackManifest.Box
        if let cb,
           let bw = strictDouble(cb["width"] ?? cb["w"]),
           let bh = strictDouble(cb["height"] ?? cb["h"]),
           bw > 0, bh > 0 {
            box = PetPackManifest.Box(x: strictDouble(cb["x"]) ?? 0, y: strictDouble(cb["y"]) ?? 0, w: bw, h: bh)
        } else {
            box = PetPackManifest.Box(x: 0, y: 0, w: cw, h: ch)
        }
        let anchor: PetPackManifest.Anchor? = layout.map {
            PetPackManifest.Anchor(x: strictDouble($0["centerX"]), baseline: strictDouble($0["baselineY"]))
        }
        return PetPackManifest(
            schema: 1,
            id: fallbackID,
            name: theme["name"] as? String,
            author: theme["author"] as? String,
            license: theme["license"] as? String,
            source: theme["repo"] as? String,
            pixelArt: false,
            scale: 1,
            canvas: .init(w: cw, h: ch),
            anchor: anchor,
            contentBox: box,
            animations: animations,
            states: states,
            tiers: nil,
            reactions: reactions.isEmpty ? nil : reactions,
            roam: nil
        )
    }

    @inline(never)
    private static func importClawdTheme(manifestURL: URL, to destination: URL) throws {
        let fm = FileManager.default
        let data = try Data(contentsOf: manifestURL)
        guard data.count <= maxPackJSONBytes else {
            throw MenuBarRunner.ImportProblem(message: L("%@ 文件过大（上限 256 KB）。", "theme.json"))
        }
        let themeDir = manifestURL.deletingLastPathComponent()
        guard let manifest = parseClawdThemeManifest(from: data, in: themeDir) else {
            throw MenuBarRunner.ImportProblem(message: L("theme.json 无效或未找到可用的动画资源。"))
        }

        var referencedFiles: [(src: URL, rel: String)] = []
        var seenRel = Set<String>()
        var totalBytes = 0
        for anim in manifest.animations.values {
            guard seenRel.insert(anim.sheet).inserted else { continue }
            let src = themeDir.appendingPathComponent(anim.sheet)
            let vals = try src.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if vals.isSymbolicLink == true {
                throw MenuBarRunner.ImportProblem(message: L("宠物包不允许包含符号链接。"))
            }
            guard vals.isRegularFile == true else { continue }
            let size = vals.fileSize ?? 0
            guard size > 0, size <= maxSheetBytes else {
                throw MenuBarRunner.ImportProblem(message: L("动画资源 %@ 体积超过 8 MB 限制。", src.lastPathComponent))
            }
            totalBytes += size
            guard totalBytes <= maxTotalSheetBytes else {
                throw MenuBarRunner.ImportProblem(message: L("宠物包资源总大小超过 48 MB 限制。"))
            }
            referencedFiles.append((src, anim.sheet))
        }
        guard !referencedFiles.isEmpty else {
            throw MenuBarRunner.ImportProblem(message: L("未找到可用的主题动画文件。"))
        }

        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        do {
            try data.write(to: destination.appendingPathComponent("theme.json"), options: .atomic)
            for item in referencedFiles {
                let dst = destination.appendingPathComponent(item.rel)
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: item.src, to: dst)
            }
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }
}
