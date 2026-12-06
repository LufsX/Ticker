import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Typed Adapter Over SettingsDraft for Runner Configuration

@MainActor
struct RunnerDraftStore {
    let draft: SettingsDraft
    typealias Entry = [String: Any]

    var enabled: Bool { (draft.value(forKey: "menubar.runner.enabled") as? String) == "true" }
    var style: String { draft.value(forKey: "menubar.runner.style") as? String ?? "cat" }
    var customPath: String? {
        let raw = draft.value(forKey: "menubar.runner.customPath") as? String
        return (raw?.isEmpty == false) ? raw : nil
    }
    var defaultAnimation: String { draft.value(forKey: "menubar.runner.defaultAnimation") as? String ?? "" }
    var activeState: String { draft.value(forKey: "menubar.runner.activeState") as? String ?? "" }
    var metric: String { draft.value(forKey: "menubar.runner.metric") as? String ?? "cpu.usage" }
    var position: String { draft.value(forKey: "menubar.runner.position") as? String ?? "leading" }
    var pauseBelowMin: Bool { (draft.value(forKey: "menubar.runner.pauseBelowMin") as? String) == "true" }
    var rawColor: String? { draft.value(forKey: "menubar.runner.color") as? String }
    var templateOverride: Bool? {
        guard let str = draft.value(forKey: "menubar.runner.template") as? String else { return nil }
        return str == "true"
    }
    var states: [Entry] { draft.value(forKey: "menubar.runner.states") as? [Entry] ?? [] }
    var basePetPack: PetPackManifest? {
        style == RunnerStyle.custom.rawValue ? MenuBarRunner.loadPetManifest(path: customPath) : nil
    }

    func setEnabled(_ on: Bool) {
        draft.setValue(on ? "true" : "false", forKey: "menubar.runner.enabled")
    }

    func setActiveState(_ state: String) {
        draft.setValue(state.isEmpty ? nil : state, forKey: "menubar.runner.activeState")
    }

    func setPosition(_ pos: String) {
        draft.setValue(pos, forKey: "menubar.runner.position")
    }

    func setBaseStyle(_ newStyle: String) {
        draft.setValue(newStyle, forKey: "menubar.runner.style")
    }

    func setBaseAsset(_ storedPath: String, template: Bool) {
        draft.selectRunnerAsset(storedPath, template: template)
    }

    func setBaseAnimation(_ anim: String) {
        draft.setValue(anim.isEmpty ? nil : anim, forKey: "menubar.runner.defaultAnimation")
    }

    func setBaseTemplate(_ value: Bool?) {
        draft.setValue(value.map { $0 ? "true" : "false" }, forKey: "menubar.runner.template")
    }

    func setBaseColor(_ value: String?) {
        let next = (value?.isEmpty == false) ? value : nil
        draft.setValue(next, forKey: "menubar.runner.color")
    }

    func setBaseMetric(_ newMetric: String) {
        draft.setValues([
            "menubar.runner.metric": newMetric,
            "menubar.runner.minValue": nil,
            "menubar.runner.maxValue": nil,
        ])
    }

    func setBaseNumber(_ key: String, rawValue: Double?) {
        let encoded = rawValue.flatMap { $0.isFinite ? (Int(exactly: $0).map(String.init) ?? String($0)) : nil }
        draft.setValue(encoded, forKey: key)
    }

    func baseNumber(_ key: String) -> Double? {
        guard let str = draft.value(forKey: key) as? String, let v = Double(str), v.isFinite else { return nil }
        return v
    }

    var isBaseFixedSpeed: Bool {
        guard let lo = baseNumber("menubar.runner.minSpeed"),
              let hi = baseNumber("menubar.runner.maxSpeed") else { return false }
        return abs(lo - hi) < 0.01
    }

    var baseFixedFps: Double {
        let raw = baseNumber("menubar.runner.minSpeed") ?? MenuBarRunner.defaultMinSpeed
        return min(15, max(0.5, raw))
    }

    func setBaseFixedSpeed(_ fps: Double) {
        let r = (fps * 2).rounded() / 2
        let text = Int(exactly: r).map(String.init) ?? String(r)
        draft.setValues([
            "menubar.runner.minSpeed": text,
            "menubar.runner.maxSpeed": text,
            "menubar.runner.pauseBelowMin": "false",
        ])
    }

    func setBaseVariableSpeed() {
        if isBaseFixedSpeed {
            draft.setValues([
                "menubar.runner.minSpeed": nil,
                "menubar.runner.maxSpeed": nil,
            ])
        }
    }

    func setBasePauseBelowMin(_ on: Bool) {
        draft.setValue(on ? "true" : "false", forKey: "menubar.runner.pauseBelowMin")
    }

    func writeStates(_ nextStates: [Entry]) {
        draft.setValue(nextStates.isEmpty ? nil : nextStates, forKey: "menubar.runner.states")
    }

    func mutateState(at index: Int, _ body: (inout Entry) -> Void) {
        var copy = states
        guard copy.indices.contains(index) else { return }
        body(&copy[index])
        writeStates(copy)
    }

    func renameState(at index: Int, to newName: String) {
        var copy = states
        guard copy.indices.contains(index) else { return }
        let oldName = copy[index]["name"] as? String ?? ""
        copy[index]["name"] = newName
        var updates: [String: Any?] = ["menubar.runner.states": copy]
        if !oldName.isEmpty && (draft.rawValue(forKey: "menubar.runner.activeState") as? String) == oldName {
            updates["menubar.runner.activeState"] = newName
        }
        draft.setValues(updates)
        if !oldName.isEmpty && draft.previewRunnerState == oldName {
            draft.previewRunnerState = newName
        }
    }

    func effectiveStyle(for row: Entry) -> String {
        (row["style"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? style
    }

    func effectiveCustomPath(for row: Entry) -> String? {
        guard effectiveStyle(for: row) == RunnerStyle.custom.rawValue else { return nil }
        if let raw = row["customPath"] as? String, !raw.isEmpty { return raw }
        return customPath
    }

    func effectiveAnimation(for row: Entry) -> String? {
        if let a = row["animation"] as? String, !a.isEmpty { return a }
        if effectiveCustomPath(for: row) == customPath {
            return defaultAnimation.isEmpty ? nil : defaultAnimation
        }
        return nil
    }

    func usage(for storedPath: String) -> (isDefault: Bool, stateCount: Int) {
        let isDef = style == RunnerStyle.custom.rawValue && customPath == storedPath
        let count = states.filter { ($0["customPath"] as? String) == storedPath }.count
        return (isDef, count)
    }

    func uniqueStateName(_ base: String) -> String {
        let existing = Set(states.compactMap { $0["name"] as? String })
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    static func trigger(of row: Entry) -> String {
        ((row["trigger"] as? String)?.lowercased()).flatMap { $0.isEmpty ? nil : $0 }
            ?? ((row["metric"] as? String)?.isEmpty == false ? "metric" : "manual")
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
        case .appearance: return L("外观与位置")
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

    @State private var loaded: (request: Request, image: CGImage, monochrome: Bool, frames: [CGImage])?
    @State private var inViewport = true

    private func request(playing: Bool) -> Request? {
        guard style == RunnerStyle.custom.rawValue, let path, !path.isEmpty else { return nil }
        if !playing, fallbackImage != nil { return nil }
        return Request(path: path, animation: animation, thumbnailOnly: !playing,
                       maximumSpriteWidth: playing && batchPreview ? Int((badgeWidth - 2) * 2) : nil)
    }

    var body: some View {
        let activePlay = playing && inViewport
        let request = request(playing: activePlay)
        let current = loaded?.request == request ? loaded : nil
        let cached = current == nil ? request.flatMap {
            MenuBarRunner.cachedCustom(path: $0.path, animation: $0.animation, thumbnailOnly: $0.thumbnailOnly)
                ?? (activePlay ? MenuBarRunner.cachedCustom(path: $0.path, animation: $0.animation, thumbnailOnly: true) : nil)
        } : nil
        Group {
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
                Image(systemName: (RunnerStyle(rawValue: style) ?? .cat).symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: badgeWidth, height: badgeHeight)
        .background {
            if showBackground {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            }
        }
        .modifier(ViewportTrackingModifier(enabled: playing, inViewport: $inViewport))
        .task(id: request, priority: .utility) {
            guard let request else {
                loaded = nil
                return
            }
            if let hit = MenuBarRunner.cachedCustom(path: request.path, animation: request.animation, thumbnailOnly: request.thumbnailOnly),
               let first = hit.frames.first,
               (request.thumbnailOnly || hit.frames.count > 1) {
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
        }
    }
}

private struct ViewportTrackingModifier: ViewModifier {
    let enabled: Bool
    @Binding var inViewport: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.onGeometryChange(for: Bool.self) { geometry in
                guard let viewport = geometry.bounds(of: .scrollView) else { return true }
                return viewport.intersects(CGRect(origin: .zero, size: geometry.size))
            } action: { visible in
                if inViewport != visible { inViewport = visible }
            }
        } else {
            content
        }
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
