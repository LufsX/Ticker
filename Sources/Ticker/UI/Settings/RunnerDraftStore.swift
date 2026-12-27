import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Typed Adapter Over SettingsDraft for Runner Configuration

@MainActor
struct RunnerDraftStore {
    let draft: SettingsDraft
    typealias Entry = [String: Any]

    private static let prefix = "menubar.runner."
    private func key(_ name: String) -> String { Self.prefix + name }
    private func str(_ name: String) -> String? { draft.string(forKey: key(name)) }
    private func nonEmptyStr(_ name: String) -> String? { str(name).flatMap { $0.isEmpty ? nil : $0 } }
    private func set(_ name: String, _ value: Any?) { draft.setValue(value, forKey: key(name)) }
    private func setMany(_ pairs: [String: Any?]) {
        var updates = [String: Any?](minimumCapacity: pairs.count)
        for (name, value) in pairs { updates.updateValue(value, forKey: key(name)) }
        draft.setValues(updates)
    }

    var enabled: Bool { str("enabled") == "true" }
    var style: String { str("style") ?? "cat" }
    var customPath: String? { nonEmptyStr("customPath") }
    var defaultAnimation: String { str("defaultAnimation") ?? "" }
    var activeState: String { str("activeState") ?? "" }
    var metric: String { str("metric") ?? "cpu.usage" }
    var pauseBelowMin: Bool { str("pauseBelowMin") == "true" }
    var rawColor: String? { str("color") }
    var templateOverride: Bool? { str("template").map { $0 == "true" } }
    var states: [Entry] { draft.value(forKey: key("states")) as? [Entry] ?? [] }
    var basePetPack: PetPackManifest? {
        style == RunnerStyle.custom.rawValue ? MenuBarRunner.loadPetManifest(path: customPath) : nil
    }

    func setEnabled(_ on: Bool) { set("enabled", on ? "true" : "false") }
    func setActiveState(_ state: String) { set("activeState", state.isEmpty ? nil : state) }
    func setBaseStyle(_ newStyle: String) { set("style", newStyle) }
    func setBaseAsset(_ storedPath: String, template: Bool) { draft.selectRunnerAsset(storedPath, template: template) }
    func setBaseAnimation(_ anim: String) { set("defaultAnimation", anim.isEmpty ? nil : anim) }
    func setBaseTemplate(_ value: Bool?) { set("template", value.map { $0 ? "true" : "false" }) }
    func setBaseColor(_ value: String?) { set("color", value?.isEmpty == false ? value : nil) }
    func setBasePauseBelowMin(_ on: Bool) { set("pauseBelowMin", on ? "true" : "false") }
    func writeStates(_ nextStates: [Entry]) { set("states", nextStates.isEmpty ? nil : nextStates) }

    func setBaseMetric(_ newMetric: String) {
        setMany(["metric": newMetric, "minValue": nil, "maxValue": nil])
    }

    func setBaseNumber(_ name: String, rawValue: Double?) {
        set(name, rawValue.flatMap { $0.isFinite ? cleanNumberString($0) : nil })
    }

    func baseNumber(_ name: String) -> Double? {
        guard let text = str(name), let v = Double(text), v.isFinite else { return nil }
        return v
    }

    var isBaseFixedSpeed: Bool {
        guard let lo = baseNumber("minSpeed"), let hi = baseNumber("maxSpeed") else { return false }
        return abs(lo - hi) < 0.01
    }

    var baseFixedFps: Double {
        min(15, max(0.5, baseNumber("minSpeed") ?? MenuBarRunner.defaultMinSpeed))
    }

    func setBaseFixedSpeed(_ fps: Double) {
        let text = cleanNumberString((fps * 2).rounded() / 2, decimals: 1)
        setMany(["minSpeed": text, "maxSpeed": text, "pauseBelowMin": "false"])
    }

    func setBaseVariableSpeed() {
        if isBaseFixedSpeed { setMany(["minSpeed": nil, "maxSpeed": nil]) }
    }

    func mutateState(at index: Int, _ body: (inout Entry) -> Void) {
        var copy = states
        guard copy.indices.contains(index) else { return }
        body(&copy[index])
        writeStates(copy)
    }

    @inline(never)
    func setStateField(at index: Int, _ key: String, to value: Any?) {
        mutateState(at: index) { $0[key] = value }
    }

    @inline(never)
    func stateBoolBinding(at index: Int, _ key: String, value: Bool) -> Binding<Bool> {
        Binding(get: { value }, set: { setStateField(at: index, key, to: $0) })
    }

    @inline(never)
    func stateStringBinding(at index: Int, _ key: String, value: String) -> Binding<String> {
        Binding(get: { value }, set: { setStateField(at: index, key, to: $0) })
    }

    @inline(never)
    func stateNumberBinding(at index: Int, _ key: String, value: Double, scale: Double = 1, nilIfNonPositive: Bool = false) -> Binding<Double> {
        Binding(
            get: { value / scale },
            set: { next in setStateField(at: index, key, to: (nilIfNonPositive && next <= 0) ? nil : next * scale) }
        )
    }

    @inline(never)
    func setStateAsset(at index: Int, path: String, template: Bool) {
        mutateState(at: index) { entry in
            entry["style"] = RunnerStyle.custom.rawValue
            entry["customPath"] = path
            entry.removeValue(forKey: "animation")
            entry["template"] = template
        }
    }

    func renameState(at index: Int, to newName: String) {
        var copy = states
        guard copy.indices.contains(index) else { return }
        let oldName = copy[index]["name"] as? String ?? ""
        copy[index]["name"] = newName
        var updates: [String: Any?] = ["states": copy]
        if !oldName.isEmpty && (draft.rawValue(forKey: key("activeState")) as? String) == oldName {
            updates["activeState"] = newName
        }
        setMany(updates)
        if !oldName.isEmpty && draft.previewRunnerState == oldName {
            draft.previewRunnerState = newName
        }
    }

    func effectiveStyle(for row: Entry) -> String {
        row.string("style").flatMap { $0.isEmpty ? nil : $0 } ?? style
    }

    func effectiveCustomPath(for row: Entry) -> String? {
        guard effectiveStyle(for: row) == RunnerStyle.custom.rawValue else { return nil }
        if let raw = row.string("customPath"), !raw.isEmpty { return raw }
        return customPath
    }

    func effectiveAnimation(for row: Entry) -> String? {
        if let a = row.string("animation"), !a.isEmpty { return a }
        if effectiveCustomPath(for: row) == customPath {
            return defaultAnimation.isEmpty ? nil : defaultAnimation
        }
        return nil
    }

    func usage(for storedPath: String) -> (isDefault: Bool, stateCount: Int) {
        let isDef = style == RunnerStyle.custom.rawValue && customPath == storedPath
        let count = states.filter { $0.string("customPath") == storedPath }.count
        return (isDef, count)
    }

    func uniqueStateName(_ base: String) -> String {
        let existing = Set(states.compactMap { $0.string("name") })
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    static func trigger(of row: Entry) -> String {
        (row.string("trigger")?.lowercased()).flatMap { $0.isEmpty ? nil : $0 }
            ?? (row.string("metric")?.isEmpty == false ? "metric" : "manual")
    }
}

enum RunnerColorMode {
    static func mode(for raw: String?, defaultTag: String) -> String {
        guard let raw else { return defaultTag }
        return raw.lowercased() == "system" ? "system" : "custom"
    }

    static func apply(picked: String, currentMode: String, defaultTag: String, fallbackHex: String, write: (String?) -> Void) {
        switch picked {
        case defaultTag: write(nil)
        case "system": write("system")
        default: if currentMode != "custom" { write(fallbackHex) }
        }
    }
}

// MARK: - Main Runner Settings Studio (3 Focused Tabs)

enum RunnerTab: String, CaseIterable, Identifiable {
    case states
    case library
    case appearance

    var id: Self { self }

    var order: Int {
        switch self {
        case .states: return 0
        case .library: return 1
        case .appearance: return 2
        }
    }

    var title: String {
        switch self {
        case .states: return L("图标与状态")
        case .library: return L("素材库")
        case .appearance: return L("外观")
        }
    }

    var icon: String {
        switch self {
        case .states: return "sparkles.rectangle.stack"
        case .library: return "photo.on.rectangle.angled"
        case .appearance: return "slider.horizontal.3"
        }
    }
}


// MARK: - Async Non-Blocking Runner Icon Badge

struct AsyncRunnerIconBadge: View {
    let style: String
    let path: String?
    let animation: String?
    let template: Bool?
    let playing: Bool
    let frameUpdates: CurrentValueSubject<Int, Never>
    var fallbackImage: CGImage? = nil
    var badgeWidth: CGFloat = 26
    var badgeHeight: CGFloat = 22
    var showBackground: Bool = true
    var batchPreview = false

    private struct Request: Equatable {
        let path: String
        let animation: String?
        let thumbnailOnly: Bool
        let maximumSpriteWidth: Int?
    }

    @ViewState private var loaded: (request: Request, image: CGImage, monochrome: Bool, frames: [CGImage])?
    @ViewState private var inViewport = true

    private func request(playing: Bool) -> Request? {
        guard style == RunnerStyle.custom.rawValue, let path, !path.isEmpty else { return nil }
        if !playing, fallbackImage != nil { return nil }
        return Request(path: path, animation: animation, thumbnailOnly: !playing,
                       maximumSpriteWidth: playing && batchPreview ? Int((badgeWidth - 2) * 2) : nil)
    }

    @inline(never)
    var body: AnyView {
        let activePlay = playing && inViewport
        let request = request(playing: activePlay)
        let current = loaded?.request == request ? loaded : nil
        let cached = current == nil ? request.flatMap {
            MenuBarRunner.cachedCustom(path: $0.path, animation: $0.animation, thumbnailOnly: $0.thumbnailOnly, maximumSpriteWidth: $0.maximumSpriteWidth)
                ?? (activePlay ? MenuBarRunner.cachedCustom(path: $0.path, animation: $0.animation, thumbnailOnly: true) : nil)
        } : nil
        return AnyView(erasedGroup {
            if let first = current?.image ?? cached?.frames.first ?? fallbackImage {
                let frames = activePlay ? (current?.frames ?? cached?.frames ?? []) : []
                RunnerAssetThumb(
                    image: first,
                    template: template ?? current?.monochrome ?? cached?.isMonochrome ?? false,
                    frames: frames,
                    frameUpdates: frames.count > 1 ? frameUpdates : nil
                )
            } else if style != RunnerStyle.custom.rawValue && activePlay {
                let builtin = RunnerStyle(rawValue: style) ?? .cat
                RunnerAssetThumb(
                    builtinStyle: builtin == .custom ? .cat : builtin,
                    frameUpdates: frameUpdates
                )
            } else {
                uiIcon((RunnerStyle(rawValue: style) ?? .cat).symbol, size: 12, style: .secondary)
            }
        }
        .frame(width: badgeWidth, height: badgeHeight)
        .background {
            if showBackground {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(primaryInk(0.055))
            }
        }
        .modifier(ViewportTrackingModifier(enabled: playing, inViewport: $inViewport))
        .task(id: request, priority: .utility) {
            guard let request else {
                loaded = nil
                return
            }
            if let hit = MenuBarRunner.cachedCustom(path: request.path, animation: request.animation, thumbnailOnly: request.thumbnailOnly, maximumSpriteWidth: request.maximumSpriteWidth),
               let first = hit.frames.first {
                loaded = (request, first, hit.isMonochrome, request.thumbnailOnly ? [] : hit.frames)
                return
            }
            if !request.thumbnailOnly || loaded?.request != request {
                loaded?.frames = []
            }
            let asset = await MenuBarRunner.loadForBadge(
                path: request.path, animation: request.animation, thumbnailOnly: request.thumbnailOnly,
                maximumSpriteWidth: request.maximumSpriteWidth
            )
            guard !Task.isCancelled else { return }
            if let asset, let first = asset.frames.first {
                loaded = (request, first, asset.isMonochrome, request.thumbnailOnly ? [] : asset.frames)
            } else {
                loaded = nil
            }
        })
    }
}

private struct ViewportTrackingModifier: ViewModifier {
    let enabled: Bool
    @Binding var inViewport: Bool

    @inline(never)
    func body(content: Content) -> AnyView {
        if enabled {
            return AnyView(content.onGeometryChange(for: Bool.self) { geometry in
                guard let viewport = geometry.bounds(of: .scrollView) else { return true }
                return viewport.intersects(CGRect(origin: .zero, size: geometry.size))
            } action: { visible in
                if inViewport != visible { inViewport = visible }
            })
        }
        return AnyView(content)
    }
}

// MARK: - Thumbnail Renderer

struct RunnerAssetThumb: NSViewRepresentable {
    var image: CGImage? = nil
    var template: Bool = false
    var frames: [CGImage] = []
    var builtinStyle: RunnerStyle? = nil
    var frameUpdates: CurrentValueSubject<Int, Never>? = nil

    final class ThumbView: NSView {
        private let spriteLayer: CALayer = {
            let l = CALayer()
            l.contentsGravity = .resizeAspect
            let null = NSNull()
            l.actions = ["contents": null, "bounds": null, "position": null, "frame": null, "hidden": null]
            l.isHidden = true
            return l
        }()
        var image: CGImage?
        var template = false
        var frames: [CGImage] = []
        var builtinStyle: RunnerStyle?
        var builtinFrame = 0
        var frameUpdates: CurrentValueSubject<Int, Never>?
        var subscription: AnyCancellable?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.addSublayer(spriteLayer)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            let target = bounds.insetBy(dx: 1, dy: 1)
            if spriteLayer.frame != target { spriteLayer.frame = target }
        }

        private var usesDirectLayer: Bool { builtinStyle == nil && !template }

        func syncMode() {
            if usesDirectLayer {
                spriteLayer.contents = image
                if spriteLayer.isHidden != (image == nil) { spriteLayer.isHidden = (image == nil) }
            } else {
                if !spriteLayer.isHidden {
                    spriteLayer.isHidden = true
                    spriteLayer.contents = nil
                }
                if window != nil { needsDisplay = true }
            }
        }

        func show(_ next: CGImage) {
            guard image !== next else { return }
            image = next
            if usesDirectLayer {
                spriteLayer.contents = next
                if spriteLayer.isHidden { spriteLayer.isHidden = false }
            } else if window != nil, !visibleRect.isEmpty {
                needsDisplay = true
            }
        }

        func showBuiltin(frame: Int) {
            guard builtinFrame != frame else { return }
            builtinFrame = frame
            if window != nil, !visibleRect.isEmpty { needsDisplay = true }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, !usesDirectLayer { needsDisplay = true }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            if !usesDirectLayer { needsDisplay = true }
        }

        override func draw(_ dirtyRect: NSRect) {
            guard !usesDirectLayer, let ctx = NSGraphicsContext.current?.cgContext else { return }
            if let builtinStyle {
                let scale = min((bounds.width - 4) / MenuBarRunner.width, (bounds.height - 4) / MenuBarRunner.height)
                let drawW = MenuBarRunner.width * scale
                let drawH = MenuBarRunner.height * scale
                ctx.saveGState()
                defer { ctx.restoreGState() }
                ctx.translateBy(x: (bounds.width - drawW) * 0.5, y: (bounds.height - drawH) * 0.5)
                ctx.scaleBy(x: scale, y: scale)
                MenuBarRunner.draw(style: builtinStyle, frame: builtinFrame, in: ctx, origin: .zero, color: .secondaryLabelColor)
                return
            }
            guard let image else { return }
            let iw = CGFloat(image.width), ih = CGFloat(image.height)
            guard iw > 0, ih > 0 else { return }
            let scale = min((bounds.width - 2) / iw, (bounds.height - 2) / ih)
            let w = iw * scale, h = ih * scale
            let rect = CGRect(x: (bounds.width - w) * 0.5, y: (bounds.height - h) * 0.5, width: w, height: h)
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.clip(to: rect, mask: image)
            NSColor.labelColor.setFill()
            ctx.fill(rect)
        }
        func teardown() {
            subscription?.cancel()
            subscription = nil
            frameUpdates = nil
            frames.removeAll(keepingCapacity: false)
            image = nil
            spriteLayer.contents = nil
            spriteLayer.isHidden = true
        }
    }

    func makeNSView(context: Context) -> ThumbView { ThumbView(frame: .zero) }
    static func dismantleNSView(_ view: ThumbView, coordinator: ()) { view.teardown() }
    func updateNSView(_ view: ThumbView, context: Context) {
        view.frames = frames
        var modeChanged = false
        if view.builtinStyle != builtinStyle {
            view.builtinStyle = builtinStyle
            modeChanged = true
        }
        if view.template != template {
            view.template = template
            modeChanged = true
        }
        let frame = frameUpdates?.value ?? 0
        if let builtinStyle {
            let count = max(1, builtinStyle.builtinFrameCount)
            view.showBuiltin(frame: frame % count)
        } else if !frames.isEmpty {
            view.show(frames[frame % frames.count])
        } else if let image {
            view.show(image)
        }
        if modeChanged { view.syncMode() }
        guard view.frameUpdates !== frameUpdates else { return }
        view.frameUpdates = frameUpdates
        view.subscription = frameUpdates?.sink { [weak view] index in
            guard let view, view.window != nil, !view.visibleRect.isEmpty else { return }
            if let builtin = view.builtinStyle {
                view.showBuiltin(frame: index % max(1, builtin.builtinFrameCount))
            } else if !view.frames.isEmpty {
                view.show(view.frames[index % view.frames.count])
            }
        }
    }
}
