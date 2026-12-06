import AppKit
import CoreGraphics
import Foundation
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
    static func strictBool(_ v: Any?) -> Bool? {
        guard let num = v as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else { return nil }
        return num.boolValue
    }

    @inline(never)
    static func strictInt(_ v: Any?) -> Int? {
        guard let num = v as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: num.doubleValue)
    }

    @inline(never)
    static func strictDouble(_ v: Any?) -> Double? {
        guard let num = v as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let d = num.doubleValue
        return d.isFinite ? d : nil
    }

    @inline(never)
    private static func parseBox(_ v: Any?) -> Box? {
        guard let d = v as? [String: Any],
              let x = strictDouble(d["x"]), let y = strictDouble(d["y"]),
              let w = strictDouble(d["w"]), let h = strictDouble(d["h"]) else { return nil }
        return Box(x: x, y: y, w: w, h: h)
    }

    @inline(never)
    static func decode(from data: Data) throws -> PetPackManifest {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.coderReadCorrupt)
        }

        guard let schema = strictInt(root["schema"]),
              let id = root["id"] as? String,
              let canvasObj = root["canvas"] as? [String: Any],
              let cw = strictDouble(canvasObj["w"]), let ch = strictDouble(canvasObj["h"]),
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
                  let fw = strictInt(d["frameW"]),
                  let fh = strictInt(d["frameH"]),
                  let cols = strictInt(d["cols"]),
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
                      let fi = strictInt(fd["i"]),
                      let fms = strictInt(fd["ms"]) else {
                    throw CocoaError(.coderReadCorrupt)
                }
                frames.append(FrameRef(i: fi, ms: fms))
            }
            let loopVal: Bool?
            if let lv = d["loop"], !(lv is NSNull) {
                guard let b = strictBool(lv) else { throw CocoaError(.coderReadCorrupt) }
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
            anchor = Anchor(x: strictDouble(ad["x"]), baseline: strictDouble(ad["baseline"]))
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
                    tList.append(Tier(min: strictInt(obj["min"]), anim: anim))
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
            pixelArt: strictBool(root["pixelArt"]),
            scale: strictDouble(root["scale"]),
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
        var out: [String: Any] = [
            "schema": schema,
            "id": id,
            "canvas": ["w": canvas.w, "h": canvas.h],
            "contentBox": boxObj(contentBox),
            "states": states
        ]
        if let name { out["name"] = name }
        if let author { out["author"] = author }
        if let license { out["license"] = license }
        if let source { out["source"] = source }
        if let pixelArt { out["pixelArt"] = pixelArt }
        if let scale { out["scale"] = scale }
        if let anchor {
            var a: [String: Any] = [:]
            if let x = anchor.x { a["x"] = x }
            if let b = anchor.baseline { a["baseline"] = b }
            out["anchor"] = a
        }
        var animObj: [String: Any] = [:]
        for (k, anim) in animations {
            var d: [String: Any] = [
                "sheet": anim.sheet,
                "frameW": anim.frameW,
                "frameH": anim.frameH,
                "cols": anim.cols,
                "frames": anim.frames.map { ["i": $0.i, "ms": $0.ms] }
            ]
            if let box = anim.box { d["box"] = boxObj(box) }
            if let loop = anim.loop { d["loop"] = loop }
            animObj[k] = d
        }
        out["animations"] = animObj
        if let reactions { out["reactions"] = reactions }
        if let roam {
            var r: [String: Any] = ["anim": roam.anim]
            if let f = roam.faces { r["faces"] = f }
            out["roam"] = r
        }
        return out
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

    private struct ManifestCacheEntry {
        let filePath: String
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: off_t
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
                filePath: "", mtimeSec: 0, mtimeNsec: 0, size: 0,
                checkedAt: now, manifest: nil, logicalWidth: nil
            )
            manifestCacheLock.unlock()
            return nil
        }
        let filePath = activeURL.path
        manifestCacheLock.lock()
        if let hit = manifestCache[dirKey],
           hit.filePath == filePath,
           hit.mtimeSec == st.st_mtimespec.tv_sec,
           hit.mtimeNsec == st.st_mtimespec.tv_nsec,
           hit.size == st.st_size {
            manifestCache[dirKey] = ManifestCacheEntry(
                filePath: hit.filePath, mtimeSec: hit.mtimeSec, mtimeNsec: hit.mtimeNsec, size: hit.size,
                checkedAt: now, manifest: hit.manifest, logicalWidth: hit.logicalWidth
            )
            manifestCacheLock.unlock()
            return hit.manifest
        }
        manifestCacheLock.unlock()

        var decoded: PetPackManifest?
        if st.st_size <= maxPackJSONBytes,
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
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec,
            size: st.st_size,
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
}
