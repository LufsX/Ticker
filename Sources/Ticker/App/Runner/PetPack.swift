import AppKit
import CoreGraphics
import Foundation
import IOKit.ps
import ImageIO
import UniformTypeIdentifiers

final class PetPackManifest {
    struct Size {
        let w: Double
        let h: Double
    }
    struct Box {
        let x: Double
        let y: Double
        let w: Double
        let h: Double
    }
    struct Anchor {
        let x: Double?
        let baseline: Double?
    }
    struct FrameRef {
        let i: Int
        let ms: Int
    }
    struct Animation {
        let sheet: String
        let frameW: Int
        let frameH: Int
        let cols: Int
        let box: Box?
        let loop: Bool?
        let frames: [FrameRef]
    }
    struct Tier {
        let min: Int?
        let anim: String
    }
    struct Roam {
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

    init(
        schema: Int, id: String, name: String?, author: String?, license: String?, source: String?,
        pixelArt: Bool?, scale: Double?, canvas: Size, anchor: Anchor?, contentBox: Box,
        animations: [String: Animation], states: [String: [String]],
        tiers: [String: [Tier]]?, reactions: [String: String]?, roam: Roam?
    ) {
        self.schema = schema; self.id = id; self.name = name; self.author = author
        self.license = license; self.source = source; self.pixelArt = pixelArt; self.scale = scale
        self.canvas = canvas; self.anchor = anchor; self.contentBox = contentBox
        self.animations = animations; self.states = states; self.tiers = tiers
        self.reactions = reactions; self.roam = roam
    }

    var displayName: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? id : trimmed
    }

    var isPixelArt: Bool { pixelArt ?? true }
    var resolvedScale: Double {
        let s = scale ?? 1
        return s.isFinite && s > 0 ? s : 1
    }

    @inline(never)
    private static func parseBox(_ v: Any?) -> Box? {
        guard let d = v as? [String: Any],
              let x = JSONValue.double(d["x"]), let y = JSONValue.double(d["y"]),
              let w = JSONValue.double(d["w"]), let h = JSONValue.double(d["h"]) else { return nil }
        return Box(x: x, y: y, w: w, h: h)
    }

    @inline(never)
    static func decode(from data: Data) throws -> PetPackManifest {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.coderReadCorrupt)
        }

        guard let schema = JSONValue.int(root["schema"]),
              let id = root["id"] as? String,
              let canvasObj = root["canvas"] as? [String: Any],
              let cw = JSONValue.double(canvasObj["w"]), let ch = JSONValue.double(canvasObj["h"]),
              let contentBox = parseBox(root["contentBox"]),
              let rawAnims = root["animations"] as? [String: Any],
              let rawStates = root["states"] as? [String: Any] else {
            throw CocoaError(.coderValueNotFound)
        }

        var anims: [String: Animation] = [:]
        anims.reserveCapacity(rawAnims.count)
        for (k, v) in rawAnims {
            guard let d = v as? [String: Any],
                  let sheet = d["sheet"] as? String,
                  let fw = JSONValue.int(d["frameW"]),
                  let fh = JSONValue.int(d["frameH"]),
                  let cols = JSONValue.int(d["cols"]),
                  let rawFrames = d["frames"] as? [Any] else {
                throw CocoaError(.coderReadCorrupt)
            }
            let box: Box?
            if let bVal = d["box"], !(bVal is NSNull) {
                guard let parsed = parseBox(bVal) else { throw CocoaError(.coderReadCorrupt) }
                box = parsed
            } else {
                box = nil
            }
            var frames: [FrameRef] = []
            frames.reserveCapacity(rawFrames.count)
            for item in rawFrames {
                guard let fd = item as? [String: Any],
                      let fi = JSONValue.int(fd["i"]),
                      let fms = JSONValue.int(fd["ms"]) else {
                    throw CocoaError(.coderReadCorrupt)
                }
                frames.append(FrameRef(i: fi, ms: fms))
            }
            let loopVal: Bool?
            if let lv = d["loop"], !(lv is NSNull) {
                guard let b = JSONValue.bool(lv) else { throw CocoaError(.coderReadCorrupt) }
                loopVal = b
            } else {
                loopVal = nil
            }
            anims[k] = Animation(sheet: sheet, frameW: fw, frameH: fh, cols: cols, box: box, loop: loopVal, frames: frames)
        }

        var states: [String: [String]] = [:]
        states.reserveCapacity(rawStates.count)
        for (k, v) in rawStates {
            guard let arr = v as? [Any] else { throw CocoaError(.coderReadCorrupt) }
            var names: [String] = []
            names.reserveCapacity(arr.count)
            for elem in arr {
                guard let s = elem as? String else { throw CocoaError(.coderReadCorrupt) }
                names.append(s)
            }
            states[k] = names
        }

        var anchor: Anchor?
        if let av = root["anchor"], !(av is NSNull) {
            guard let ad = av as? [String: Any] else { throw CocoaError(.coderReadCorrupt) }
            anchor = Anchor(x: JSONValue.double(ad["x"]), baseline: JSONValue.double(ad["baseline"]))
        }

        var tiers: [String: [Tier]]?
        if let tv = root["tiers"], !(tv is NSNull) {
            guard let td = tv as? [String: Any] else { throw CocoaError(.coderReadCorrupt) }
            var map: [String: [Tier]] = [:]
            for (tk, listVal) in td {
                guard let arr = listVal as? [Any] else { throw CocoaError(.coderReadCorrupt) }
                var tList: [Tier] = []
                for item in arr {
                    guard let obj = item as? [String: Any], let anim = obj["anim"] as? String else {
                        throw CocoaError(.coderReadCorrupt)
                    }
                    tList.append(Tier(min: JSONValue.int(obj["min"]), anim: anim))
                }
                map[tk] = tList
            }
            tiers = map
        }

        var reactions: [String: String]?
        if let rv = root["reactions"], !(rv is NSNull) {
            guard let rd = rv as? [String: String] else { throw CocoaError(.coderReadCorrupt) }
            reactions = rd
        }

        var roam: Roam?
        if let rmv = root["roam"], !(rmv is NSNull) {
            guard let rmd = rmv as? [String: Any], let rAnim = rmd["anim"] as? String else {
                throw CocoaError(.coderReadCorrupt)
            }
            roam = Roam(anim: rAnim, faces: rmd["faces"] as? String)
        }

        return PetPackManifest(
            schema: schema,
            id: id,
            name: root["name"] as? String,
            author: root["author"] as? String,
            license: root["license"] as? String,
            source: root["source"] as? String,
            pixelArt: JSONValue.bool(root["pixelArt"]),
            scale: JSONValue.double(root["scale"]),
            canvas: Size(w: cw, h: ch),
            anchor: anchor,
            contentBox: contentBox,
            animations: anims,
            states: states,
            tiers: tiers,
            reactions: reactions,
            roam: roam
        )
    }

    @inline(never)
    func toJSONObject() -> [String: Any] {
        func boxObj(_ b: Box) -> [String: Any] { ["x": b.x, "y": b.y, "w": b.w, "h": b.h] }
        let animObj: [String: Any] = animations.mapValues { anim in
            ConfigFile.jsonFields(
                ("sheet", anim.sheet),
                ("frameW", anim.frameW),
                ("frameH", anim.frameH),
                ("cols", anim.cols),
                ("frames", anim.frames.map { ["i": $0.i, "ms": $0.ms] }),
                ("box", anim.box.map(boxObj)),
                ("loop", anim.loop)
            )
        }
        return ConfigFile.jsonFields(
            ("schema", schema),
            ("id", id),
            ("canvas", ["w": canvas.w, "h": canvas.h]),
            ("contentBox", boxObj(contentBox)),
            ("states", states),
            ("name", name),
            ("author", author),
            ("license", license),
            ("source", source),
            ("pixelArt", pixelArt),
            ("scale", scale),
            ("anchor", anchor.map { ConfigFile.jsonFields(("x", $0.x), ("baseline", $0.baseline)) }),
            ("animations", animObj),
            ("reactions", reactions),
            ("roam", roam.map { ConfigFile.jsonFields(("anim", $0.anim), ("faces", $0.faces)) })
        )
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

    private static let canonicalStates: [String] =
        "idle thinking working executing juggling attention notification error sweeping carrying sleeping waking roam yawning dozing collapsing"
            .split(separator: " ")
            .map(String.init)

    static func isPetPackDirectory(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.appendingPathComponent("pack.json").path)
            || fm.fileExists(atPath: url.appendingPathComponent("theme.json").path)
    }

    /// Resolves a pet pack directory at `url` or one subdirectory deep (skipping `__MACOSX`).
    static func resolveDirectory(at url: URL) -> URL? {
        if isPetPackDirectory(url) { return url }
        guard let subEntries = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return nil }
        for sub in subEntries where sub.lastPathComponent != "__MACOSX" {
            if (try? sub.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
               isPetPackDirectory(sub) {
                return sub
            }
        }
        return nil
    }

    private struct ManifestCacheEntry {
        let filePath: String
        let stamp: FileStatStamp
        let checkedAt: TimeInterval
        let manifest: PetPackManifest?
        var logicalWidth: CGFloat?
    }
    private static let manifestCacheLock = NSLock()
    private static var manifestCache: [String: ManifestCacheEntry] = [:]
    private static let statFreshSeconds: TimeInterval = 2.0

    static func clearManifestCache() {
        manifestCacheLock.lock()
        manifestCache.removeAll()
        manifestCacheLock.unlock()
        clearSheetDecodeCache()
    }

    static func cachedLogicalWidth(in directory: URL) -> CGFloat? {
        manifestCacheLock.lock()
        let w = manifestCache[directory.path]?.logicalWidth
        manifestCacheLock.unlock()
        return w
    }

    static func storeLogicalWidth(_ width: CGFloat, in directory: URL) {
        manifestCacheLock.lock()
        if var entry = manifestCache[directory.path] {
            entry.logicalWidth = width
            manifestCache[directory.path] = entry
        }
        manifestCacheLock.unlock()
    }

    static func loadManifest(in directory: URL) -> PetPackManifest? {
        let dirKey = directory.path
        let now = ProcessInfo.processInfo.systemUptime
        manifestCacheLock.lock()
        if let hit = manifestCache[dirKey], now - hit.checkedAt < statFreshSeconds {
            manifestCacheLock.unlock()
            return hit.manifest
        }
        manifestCacheLock.unlock()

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
            manifestCacheLock.lock()
            if manifestCache.count >= 32 { manifestCache.removeAll(keepingCapacity: true) }
            manifestCache[dirKey] = ManifestCacheEntry(
                filePath: "", stamp: FileStatStamp(),
                checkedAt: now, manifest: nil, logicalWidth: nil
            )
            manifestCacheLock.unlock()
            return nil
        }
        let filePath = activeURL.path
        let stamp = FileStatStamp(st)
        manifestCacheLock.lock()
        if let hit = manifestCache[dirKey], hit.filePath == filePath, hit.stamp == stamp {
            manifestCache[dirKey] = ManifestCacheEntry(
                filePath: hit.filePath, stamp: hit.stamp,
                checkedAt: now, manifest: hit.manifest, logicalWidth: hit.logicalWidth
            )
            manifestCacheLock.unlock()
            return hit.manifest
        }
        manifestCacheLock.unlock()

        var decoded: PetPackManifest?
        if stamp.size <= maxPackJSONBytes,
           let data = try? Data(contentsOf: activeURL), data.count <= maxPackJSONBytes {
            if isPack {
                if let manifest = try? PetPackManifest.decode(from: data),
                   manifest.schema == 1, !manifest.animations.isEmpty {
                    decoded = manifest
                }
            } else {
                decoded = parseClawdThemeManifest(from: data, in: directory)
            }
        }
        manifestCacheLock.lock()
        if manifestCache.count >= 32 { manifestCache.removeAll(keepingCapacity: true) }
        manifestCache[dirKey] = ManifestCacheEntry(
            filePath: filePath,
            stamp: stamp,
            checkedAt: now,
            manifest: decoded,
            logicalWidth: nil
        )
        manifestCacheLock.unlock()
        return decoded
    }

    static func orderedStates(in manifest: PetPackManifest) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for state in canonicalStates {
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
        if !key.isEmpty, let match = exactAnimationName(for: key, in: manifest) { return match }
        if let idle = manifest.states["idle"]?.first(where: { manifest.animations[$0] != nil }) {
            return idle
        }
        if manifest.animations["idle"] != nil { return "idle" }
        return manifest.animations.keys.min()
    }

    static func exactAnimationName(for key: String, in manifest: PetPackManifest) -> String? {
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
        return nil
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

    private static let stateAliasMap: [String: String] = {
        var map: [String: String] = [:]
        for line in stateAliases.split(separator: "\n") {
            let words = line.split(separator: " ")
            guard let label = words.first else { continue }
            let canonical = String(label)
            for alias in words.dropFirst() {
                map[String(alias)] = canonical
            }
        }
        return map
    }()

    static func stateLabel(_ name: String) -> String {
        let lower = name.lowercased()
        guard !lower.isEmpty else { return name }
        if let key = stateAliasMap[lower] {
            return L10n.string(key)
        }
        return name
    }

    private static let machineHasBattery: Bool = {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return false
        }
        for item in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, item)?.takeUnretainedValue() as? [String: Any],
                  let type = desc[kIOPSTypeKey] as? String else { continue }
            if type == kIOPSInternalBatteryType { return true }
        }
        return false
    }()

    // At most seven rules plus the default. Compare shared frame buffers directly,
    // ignoring playback timing, without copying or hashing every frame index.
    private struct ActionPicker {
        let manifest: PetPackManifest
        var used: [PetPackManifest.Animation] = []

        init(_ manifest: PetPackManifest, excluding base: String?) {
            self.manifest = manifest
            if let key = resolveAnimationName(for: base, in: manifest), let anim = manifest.animations[key] {
                used.append(anim)
            }
        }

        mutating func claim(_ candidates: [String]) -> String? {
            for candidate in candidates {
                guard let key = exactAnimationName(for: candidate, in: manifest),
                      let anim = manifest.animations[key],
                      !used.contains(where: { sameFrames($0, anim) }) else { continue }
                used.append(anim)
                return candidate
            }
            return nil
        }
    }

    private static func sameFrames(_ lhs: PetPackManifest.Animation, _ rhs: PetPackManifest.Animation) -> Bool {
        lhs.sheet == rhs.sheet && lhs.frameW == rhs.frameW && lhs.frameH == rhs.frameH &&
            lhs.cols == rhs.cols && lhs.frames.count == rhs.frames.count &&
            lhs.frames.elementsEqual(rhs.frames, by: { $0.i == $1.i })
    }

    static func firstDistinctAction(
        from candidates: [String],
        in manifest: PetPackManifest,
        excluding baseAnimation: String? = nil
    ) -> String? {
        var picker = ActionPicker(manifest, excluding: baseAnimation)
        return picker.claim(candidates)
    }

    /// Generates adaptive Ticker state rules tailored to the distinct animations actually present in a pet pack.
    /// Deduplicates aliased/identical animations (including those matching the base idle animation),
    /// adapts CPU load thresholds to the number of available load tiers, and skips battery rules on desktop Macs.
    static func recommendedStateRules(
        for manifest: PetPackManifest,
        defaultAnimation: String? = nil,
        hasBattery: Bool? = nil
    ) -> [[String: Any]] {
        var picker = ActionPicker(manifest, excluding: defaultAnimation)

        // Allocate animations by semantic priority so sparse packs assign their few distinct
        // animations to the highest-value states without generating duplicate rules.
        let errorAnim = picker.claim(["error", "failed", "fail", "dizzy", "angry", "warning"])
        let activeLoadAnim = picker.claim(["working", "typing", "coding", "executing", "running", "building", "sweeping", "carrying", "roam", "walking"])
        let peakLoadAnim = picker.claim(["juggling", "typing-fast", "conducting", "running", "executing", "building"])
        let lightLoadAnim = picker.claim(["thinking", "reading", "focus", "review", "reviewing", "loading", "waiting", "talk", "nod"])
        let sleepAnim = picker.claim(["sleeping", "sleep", "dsh-sleep", "dozing", "nap", "snooze", "yawning", "collapsing"])
        let supportsBattery = hasBattery ?? machineHasBattery
        let alertCandidates = supportsBattery
            ? ["notification", "alert", "warning", "shocked", "surprised"]
            : ["notification", "alert", "warning", "shocked", "surprised", "attention"]
        let alertAnim = picker.claim(alertCandidates)
        let chargingAnim = supportsBattery
            ? picker.claim(["charging", "attention", "happy", "celebrating", "waking", "love"])
            : nil

        var rules: [[String: Any]] = []
        func addThreshold(_ name: String, _ threshold: Double, _ animation: String, metric: String = "cpu.usage") {
            rules.append([
                "name": name, "enabled": true, "trigger": "metric",
                "metric": metric, "op": ">=", "value": threshold, "animation": animation,
            ])
        }

        if let anim = errorAnim {
            addThreshold(L("高温异常"), 80, anim, metric: "temp.cpu")
        }
        if let anim = alertAnim {
            rules.append([
                "name": L("告警触发"),
                "enabled": true,
                "trigger": "alert",
                "animation": anim,
            ])
        }
        // First match wins, so emit the highest available CPU threshold first.
        if let peakLoadAnim, activeLoadAnim != nil {
            addThreshold(L("极高负载"), 80, peakLoadAnim)
        }
        if let activeLoadAnim {
            let threshold: Double = lightLoadAnim == nil ? 35 : (peakLoadAnim == nil ? 50 : 45)
            addThreshold(L("高负载"), threshold, activeLoadAnim)
        } else if let peakLoadAnim {
            addThreshold(L("高负载"), lightLoadAnim == nil ? 35 : 60, peakLoadAnim)
        }
        if let lightLoadAnim {
            if activeLoadAnim == nil && peakLoadAnim == nil {
                addThreshold(L("高负载"), 35, lightLoadAnim)
            } else {
                addThreshold(L("中负载"), 20, lightLoadAnim)
            }
        }
        if let anim = sleepAnim {
            rules.append([
                "name": L("空闲休眠"),
                "enabled": true,
                "trigger": "idle",
                "pauseBelowMin": false,
                "animation": anim,
            ])
        }
        if let anim = chargingAnim {
            rules.append([
                "name": L("充电中"),
                "enabled": true,
                "trigger": "metric",
                "metric": "battery.state",
                "op": "==",
                "value": "charging",
                "animation": anim,
            ])
        }
        return rules
    }


    /// Shared vertical trim ratio for file-based theme packs (e.g. Clawd-on-Desk `calico`)
    /// so empty space below `baselineY` is trimmed uniformly across all states, keeping the character large and consistent.
}
