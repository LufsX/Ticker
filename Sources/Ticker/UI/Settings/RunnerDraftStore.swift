import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Typed Adapter Over SettingsDraft for Runner Configuration

@MainActor
struct RunnerDraftStore {
    let draft: SettingsDraft
    typealias Entry = [String: Any]

    var enabled: Bool { (draft.values["menubar.runner.enabled"] as? String) == "true" }
    var style: String { draft.values["menubar.runner.style"] as? String ?? "cat" }
    var customPath: String? {
        let raw = draft.values["menubar.runner.customPath"] as? String
        return (raw?.isEmpty == false) ? raw : nil
    }
    var defaultAnimation: String { draft.values["menubar.runner.defaultAnimation"] as? String ?? "" }
    var activeState: String { draft.values["menubar.runner.activeState"] as? String ?? "" }
    var metric: String { draft.values["menubar.runner.metric"] as? String ?? "cpu.usage" }
    var position: String { draft.values["menubar.runner.position"] as? String ?? "leading" }
    var pauseBelowMin: Bool { (draft.values["menubar.runner.pauseBelowMin"] as? String) == "true" }
    var rawColor: String? { draft.values["menubar.runner.color"] as? String }
    var templateOverride: Bool? {
        guard let str = draft.values["menubar.runner.template"] as? String else { return nil }
        return str == "true"
    }
    var states: [Entry] { draft.values["menubar.runner.states"] as? [Entry] ?? [] }
    var basePetPack: PetPackManifest? {
        style == RunnerStyle.custom.rawValue ? MenuBarRunner.loadPetManifest(path: customPath) : nil
    }

    func setEnabled(_ on: Bool) {
        draft.values["menubar.runner.enabled"] = on ? "true" : "false"
    }

    func setActiveState(_ state: String) {
        var next = draft.values
        if state.isEmpty { next.removeValue(forKey: "menubar.runner.activeState") }
        else { next["menubar.runner.activeState"] = state }
        draft.values = next
    }

    func setPosition(_ pos: String) {
        draft.values["menubar.runner.position"] = pos
    }

    func setBaseStyle(_ newStyle: String) {
        var next = draft.values
        next["menubar.runner.style"] = newStyle
        draft.values = next
    }

    func setBaseAsset(_ storedPath: String, template: Bool) {
        draft.selectRunnerAsset(storedPath, template: template)
    }

    func setBaseAnimation(_ anim: String) {
        var next = draft.values
        if anim.isEmpty { next.removeValue(forKey: "menubar.runner.defaultAnimation") }
        else { next["menubar.runner.defaultAnimation"] = anim }
        draft.values = next
    }

    func setBaseTemplate(_ value: Bool?) {
        var next = draft.values
        if let value { next["menubar.runner.template"] = value ? "true" : "false" }
        else { next.removeValue(forKey: "menubar.runner.template") }
        draft.values = next
    }

    func setBaseColor(_ value: String?) {
        var next = draft.values
        if let value, !value.isEmpty { next["menubar.runner.color"] = value }
        else { next.removeValue(forKey: "menubar.runner.color") }
        draft.values = next
    }

    func setBaseMetric(_ newMetric: String) {
        var next = draft.values
        next["menubar.runner.metric"] = newMetric
        next.removeValue(forKey: "menubar.runner.minValue")
        next.removeValue(forKey: "menubar.runner.maxValue")
        draft.values = next
    }

    func setBaseNumber(_ key: String, rawValue: Double?) {
        var next = draft.values
        if let rawValue, rawValue.isFinite {
            next[key] = Int(exactly: rawValue).map(String.init) ?? String(rawValue)
        } else {
            next.removeValue(forKey: key)
        }
        draft.values = next
    }

    func baseNumber(_ key: String) -> Double? {
        guard let str = draft.values[key] as? String, let v = Double(str), v.isFinite else { return nil }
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
        var next = draft.values
        next["menubar.runner.minSpeed"] = text
        next["menubar.runner.maxSpeed"] = text
        next["menubar.runner.pauseBelowMin"] = "false"
        draft.values = next
    }

    func setBaseVariableSpeed() {
        var next = draft.values
        if isBaseFixedSpeed {
            next.removeValue(forKey: "menubar.runner.minSpeed")
            next.removeValue(forKey: "menubar.runner.maxSpeed")
        }
        draft.values = next
    }

    func setBasePauseBelowMin(_ on: Bool) {
        draft.values["menubar.runner.pauseBelowMin"] = on ? "true" : "false"
    }

    func writeStates(_ nextStates: [Entry]) {
        var next = draft.values
        if nextStates.isEmpty { next.removeValue(forKey: "menubar.runner.states") }
        else { next["menubar.runner.states"] = nextStates }
        draft.values = next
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
        var next = draft.values
        next["menubar.runner.states"] = copy
        if !oldName.isEmpty && (next["menubar.runner.activeState"] as? String) == oldName {
            next["menubar.runner.activeState"] = newName
        }
        draft.values = next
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
    @State private var inViewport = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func request(playing: Bool) -> Request? {
        guard style == RunnerStyle.custom.rawValue, let path, !path.isEmpty else { return nil }
        if !playing, fallbackImage != nil { return nil }
        return Request(path: path, animation: animation, thumbnailOnly: !playing,
                       maximumSpriteWidth: playing && batchPreview ? Int((badgeWidth - 2) * 2) : nil)
    }

    var body: some View {
        let playing = playing && inViewport
        let request = request(playing: playing)
        let current = loaded?.request == request ? loaded : nil
        let cached = current == nil ? request.flatMap {
            MenuBarRunner.cachedCustom(path: $0.path, animation: $0.animation, thumbnailOnly: $0.thumbnailOnly)
                ?? (playing ? MenuBarRunner.cachedCustom(path: $0.path, animation: $0.animation, thumbnailOnly: true) : nil)
        } : nil
        Group {
            if let first = current?.image ?? cached?.frames.first ?? fallbackImage {
                let frames = playing ? (current?.frames ?? cached?.frames ?? []) : []
                RunnerAssetThumb(
                    image: first,
                    template: template ?? current?.monochrome ?? cached?.isMonochrome ?? false,
                    frames: frames,
                    frameUpdates: frames.count > 1 ? frameUpdates : nil
                )
            } else if style != RunnerStyle.custom.rawValue && playing {
                let builtin = RunnerStyle(rawValue: style) ?? .cat
                RunnerAssetThumb(
                    builtinStyle: builtin == .custom ? .cat : builtin,
                    frameUpdates: frameUpdates
                )
            } else {
                Image(systemName: (RunnerStyle(rawValue: style) ?? .cat).symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .animation(PanelMotion.quick(reduced: reduced), value: "\(style):\(path ?? ""):\(animation ?? "")")
        .frame(width: badgeWidth, height: badgeHeight)
        .background {
            if showBackground {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            }
        }
        .onGeometryChange(for: Bool.self) { geometry in
            guard let viewport = geometry.bounds(of: .scrollView) else { return true }
            return viewport.intersects(CGRect(origin: .zero, size: geometry.size))
        } action: { visible in
            inViewport = visible
        }
        .task(id: request, priority: .utility) {
            guard let request else {
                loaded = nil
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
    }

    func makeNSView(context: Context) -> ThumbView { ThumbView(frame: .zero) }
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
