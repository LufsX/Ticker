import AppKit
import Combine
import SwiftUI

// MARK: - Live Menu Bar Preview (Powered by Real MenuDSL + MenuBarRenderer)

private enum PreviewAlertLevel: Equatable {
    case none, warn, crit
}

private struct PreviewRunnerAsset: Equatable {
    let path: String
    let animation: String?
}

private struct RunnerSlotSignature: Equatable {
    struct StateVisual: Equatable {
        let style: String?
        let customPath: String?
        let animation: String?
    }
    let style: String
    let customPath: String?
    let defaultAnimation: String?
    let activeState: String?
    let states: [StateVisual]

    init?(_ config: Config.Menu.Runner) {
        // All built-in styles reserve the same width, including pinned states.
        guard config.style == RunnerStyle.custom.rawValue || config.states?.contains(where: {
            $0.style == RunnerStyle.custom.rawValue && ($0.isEnabled || $0.name == config.activeState)
        }) == true else { return nil }
        self.style = config.style
        self.customPath = config.customPath
        self.defaultAnimation = config.defaultAnimation
        self.activeState = config.activeState
        self.states = (config.states ?? []).filter(\.isEnabled).map {
            StateVisual(style: $0.style, customPath: $0.customPath, animation: $0.animation)
        }
    }
}

@MainActor
private final class MenuBarPreviewCache: ObservableObject {
    final class Slot {
        let id: String
        var help = ""
        private(set) var config: Config.Menu
        let renderer: MenuBarRenderer
        var dsl: MenuDSL
        var buffer: [MenuBarSegment] = []
        var runnerRGB: UInt32?
        var width: CGFloat { renderer.width + CGFloat(config.leftPadding + config.rightPadding) }

        init(_ spec: MenuBarSlotSpec, runnerWidth: CGFloat) {
            id = spec.slotID
            config = spec.config
            renderer = MenuBarRenderer(config, previewRunnerWidth: runnerWidth)
            dsl = MenuDSL(config)
        }

        func reuse(for spec: MenuBarSlotSpec, runnerWidth: CGFloat) -> Bool {
            guard !spec.hasRunner || renderer.runnerBounds.width == runnerWidth else { return false }
            if config == spec.config { return true }
            // Thresholds affect formatted colors and graph palettes, never glyph geometry.
            var next = spec.config
            next.thresholds = config.thresholds
            guard next == config else { return false }
            config = spec.config
            dsl = MenuDSL(config)
            return true
        }
    }

    private var lastConfig: Config.Menu?
    private var lastLayout: Config.Menu?
    private var lastFrameRevision: Int?
    private var lastAlertLevel: PreviewAlertLevel?
    private var slots: [Slot] = []
    private(set) var widths: [String: CGFloat] = [:]
    private var runnerWidth = MenuBarRunner.width
    private var syntheticTrends: [String: (baseKey: Double, points: [MetricPoint])] = [:]

    typealias Output = (slots: [Slot], playback: RunnerPreviewPlayback?, assetRequest: PreviewRunnerAsset?)

    func segments(
        config: Config.Menu,
        samples: PreviewSampleModel,
        alertLevel: PreviewAlertLevel,
        previewRunnerState: String?,
        width: CGFloat,
        loadedAsset: (request: PreviewRunnerAsset, asset: MenuBarRunner.CustomAsset?)?
    ) -> Output {
        // Only placement participates in grouping. The DSL receives the resolved
        // metric and color below, so it must not retain a previous fixed color.
        var layoutChanged = false
        if lastConfig != config {
            var layout = config
            var placement = Config.Menu.Runner()
            placement.enabled = config.runner.enabled
            placement.position = config.runner.position
            placement.standalone = config.runner.standalone
            layout.runner = placement
            layoutChanged = lastLayout != layout
            lastLayout = layout
            lastConfig = config
        }
        if let layout = lastLayout, layoutChanged || runnerWidth != width {
            slots = MenuBarGrouping.slots(for: layout).map { spec in
                let slot: Slot
                if let existing = slots.first(where: { $0.id == spec.slotID }), existing.reuse(for: spec, runnerWidth: width) {
                    slot = existing
                } else {
                    slot = Slot(spec, runnerWidth: width)
                    layoutChanged = true
                }
                slot.help = L("%@（约 %d pt）", spec.title, Int(slot.width.rounded()))
                return slot
            }
            widths = Dictionary(uniqueKeysWithValues: slots.map { ($0.id, $0.width) })
            runnerWidth = width
        }
        let (values, trends) = samples.frame
        var mergedValues = values
        for item in config.items where !item.isRunner && mergedValues[item.metric] == nil {
            mergedValues[item.metric] = TickerMeta.previewSamples[item.metric]
        }
        if config.runner.enabled && mergedValues[config.runner.metric] == nil {
            mergedValues[config.runner.metric] = TickerMeta.previewSamples[config.runner.metric]
        }
        switch alertLevel {
        case .none: break
        case .warn:
            for (metric, rule) in config.thresholds where rule.isEnabled {
                let stops = rule.resolvedStops
                guard let first = stops.first else { continue }
                if stops.count >= 2 {
                    let mid = stops[stops.count / 2 - 1]
                    let next = stops[stops.count / 2]
                    mergedValues[metric] = (mid.value + next.value) * 0.5
                } else {
                    mergedValues[metric] = first.value
                }
            }
        case .crit:
            for (metric, rule) in config.thresholds where rule.isEnabled {
                let stops = rule.resolvedStops
                guard let last = stops.last else { continue }
                let span = abs(last.value - (stops.first?.value ?? last.value))
                let delta = max(1, span * 0.25)
                let rawCrit = rule.resolvedDirection == .below ? last.value - delta : last.value + delta
                mergedValues[metric] = metric == "battery.watt" ? rawCrit : max(0, rawCrit)
            }
        }
        var playback: RunnerPreviewPlayback?
        var assetRequest: PreviewRunnerAsset?
        if let slot = slots.first(where: { $0.config.runner.enabled }) {
            let effectiveState = previewRunnerState ?? config.runner.activeState
            let resolved: ResolvedRunner
            if let effectiveState, !effectiveState.isEmpty {
                resolved = RunnerStateEvaluator.resolvePinned(config: config.runner, stateName: effectiveState)
            } else {
                var eval = RunnerStateEvaluator()
                resolved = eval.evaluate(
                    config: config.runner, values: mergedValues, idle: false,
                    hasActiveAlert: alertLevel == .crit, at: 0
                )
            }
            var asset: MenuBarRunner.CustomAsset?
            if resolved.style == RunnerStyle.custom.rawValue, let path = resolved.customPath, !path.isEmpty {
                let request = PreviewRunnerAsset(path: path, animation: resolved.animation)
                assetRequest = request
                if let loadedAsset, loadedAsset.request == request {
                    asset = loadedAsset.asset
                } else {
                    asset = MenuBarRunner.cachedCustom(path: path, animation: resolved.animation)
                }
            }
            if mergedValues[resolved.speedMetric] == nil {
                mergedValues[resolved.speedMetric] = TickerMeta.previewSamples[resolved.speedMetric]
            }
            slot.renderer.setPreviewRunner(resolved, asset: asset)
            slot.runnerRGB = slot.dsl.runnerRGB(values: mergedValues, overrideColor: resolved.color, metric: resolved.speedMetric)
            playback = RunnerPreviewPlayback(
                runner: resolved, timing: MenuBarRunner.frameTiming(for: resolved, asset: asset),
                firstFrame: asset?.frames.first.map { ObjectIdentifier($0) },
                load: MenuBarRunner.evaluateLoad(resolved: resolved, value: mergedValues[resolved.speedMetric]).load
            )
        }
        guard layoutChanged || lastFrameRevision != samples.frameRevision || lastAlertLevel != alertLevel else {
            return (slots, playback, assetRequest)
        }
        lastFrameRevision = samples.frameRevision
        lastAlertLevel = alertLevel
        var activeTrends = trends
        for item in config.items where !item.isRunner && item.resolvedGraph.needsTrend {
            let minNeeded = 12
            if (activeTrends[item.metric]?.count ?? 0) < minNeeded {
                let base = mergedValues[item.metric] ?? 40
                let baseKey = (base * 10).rounded()
                if let cached = syntheticTrends[item.metric], cached.baseKey == baseKey {
                    activeTrends[item.metric] = cached.points
                } else {
                    let kind = MetricFormat.formatKind(for: item.metric)
                    let pattern: [Double] = [0.22, 0.35, 0.52, 0.44, 0.68, 0.88, 0.60, 0.30, 0.48, 0.74, 0.92, 0.66, 0.42, 0.58, 0.82, 1.0]
                    let isPct = kind == .percent || kind == .batteryHealth
                    let totalPts = 60
                    let generated: [MetricPoint] = (0..<totalPts).map { idx in
                        let pos = Double(idx) / Double(totalPts - 1) * Double(pattern.count - 1)
                        let lo = Int(floor(pos))
                        let hi = min(pattern.count - 1, lo + 1)
                        let frac = pos - Double(lo)
                        let factor = pattern[lo] + (pattern[hi] - pattern[lo]) * frac
                        let v = isPct ? min(100, max(0, base * factor * 1.15)) : base * factor
                        return MetricPoint(timestamp: Double(idx), value: idx == totalPts - 1 ? base : v, segment: 0)
                    }
                    syntheticTrends[item.metric] = (baseKey, generated)
                    activeTrends[item.metric] = generated
                }
            }
        }
        for slot in slots {
            slot.dsl.updateSegments(&slot.buffer, values: mergedValues, trends: activeTrends)
        }
        return (slots, playback, assetRequest)
    }
}

private struct MenuBarPreviewDrawing: NSViewRepresentable {
    let renderer: MenuBarRenderer
    let segments: [MenuBarSegment]
    let samples: PreviewSampleModel
    let playback: RunnerPreviewPlayback?
    let runnerRGB: UInt32?
    let dark: Bool

    final class DrawingView: NSView {
        let samples: PreviewSampleModel
        var renderer: MenuBarRenderer?
        var segments: [MenuBarSegment] = []
        var runnerRGB: UInt32?
        var playback: RunnerPreviewPlayback?
        private var runnerHost: RunnerSpriteLayerHost?
        private var framesReleased = false
        private var playing: RunnerPreviewPlayback?
        private var animationRevision = 0
        private var activeSub: AnyCancellable?

        init(samples: PreviewSampleModel) {
            self.samples = samples
            super.init(frame: .zero)
            wantsLayer = true
            activeSub = samples.menuTabActiveSubject
                .dropFirst()
                .sink { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.syncPlayback()
                    }
                }
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            runnerHost?.layout(in: self, renderer: renderer, leftPadding: 0,
                              barHeight: MenuBarRenderer.barHeight, scale: window?.backingScaleFactor ?? 2)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncSprites()
            syncPlayback()
        }

        func syncSprites() {
            guard renderer?.activeRunnerConfig != nil else {
                runnerHost?.layer.removeFromSuperlayer()
                runnerHost = nil
                return
            }
            if runnerHost == nil {
                let host = RunnerSpriteLayerHost()
                layer?.addSublayer(host.layer)
                runnerHost = host
            }
            let scale = window?.backingScaleFactor ?? 2
            let effAppearance = appearance ?? effectiveAppearance
            runnerHost?.sync(in: self, renderer: renderer, leftPadding: 0,
                            scale: scale, appearance: effAppearance, rgb: runnerRGB)
            framesReleased = false
        }

        func syncPlayback() {
            let active = window != nil && samples.isMenuTabActive
            if !active {
                if !framesReleased {
                    runnerHost?.releaseFrames()
                    framesReleased = true
                }
            } else if framesReleased {
                syncSprites()
            }
            let next = active && playback?.isAnimated == true ? playback : nil
            guard playing != next else { return }
            let restart = playing?.runner.style != next?.runner.style || playing?.firstFrame != next?.firstFrame
                || playing?.timing != next?.timing
            playing = next
            if restart {
                animationRevision &+= 1
                setFrame(0, force: true)
            }
            let revision = animationRevision
            samples.setRunnerPreview?(next, ObjectIdentifier(self), restart) { [weak self] frame in
                guard let self, self.animationRevision == revision else { return }
                self.setFrame(frame)
            }
        }

        func teardown() {
            activeSub?.cancel()
            activeSub = nil
            playback = nil
            syncPlayback()
            renderer = nil
            syncSprites()
        }

        private func setFrame(_ frame: Int, force: Bool = false) {
            if samples.runnerFrame.value != frame { samples.runnerFrame.send(frame) }
            runnerHost?.setFrame(frame, force: force)
        }

        override func draw(_ dirtyRect: NSRect) {
            renderer?.draw(segments, scale: window?.backingScaleFactor ?? 2, dirtyRect: dirtyRect)
        }
    }

    func makeNSView(context: Context) -> DrawingView {
        DrawingView(samples: samples)
    }

    static func dismantleNSView(_ view: DrawingView, coordinator: ()) {
        view.teardown()
    }

    func updateNSView(_ view: DrawingView, context: Context) {
        let appearance: NSAppearance.Name = dark ? .darkAqua : .aqua
        var needsSpriteSync = false
        if view.appearance?.name != appearance {
            view.appearance = NSAppearance(named: appearance)
            view.needsDisplay = true
            needsSpriteSync = true
        }
        let rendererChanged = view.renderer !== renderer
        let textChanged = rendererChanged || view.segments != segments
        let runnerChanged = rendererChanged || view.runnerRGB != runnerRGB
            || view.playback?.runner.style != playback?.runner.style
            || view.playback?.runner.template != playback?.runner.template
            || view.playback?.firstFrame != playback?.firstFrame
        if textChanged || runnerChanged {
            view.renderer = renderer
            view.segments = segments
            view.runnerRGB = runnerRGB
            if textChanged { view.needsDisplay = true }
            if runnerChanged { needsSpriteSync = true }
        }
        view.playback = playback
        view.syncPlayback()
        if needsSpriteSync { view.syncSprites() }
    }
}

struct MenuBarPreviewCard: View, Equatable {
    let draft: SettingsDraft
    let samples: PreviewSampleModel
    var language: AppLanguage.Resolved = L10n.resolved

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.draft === rhs.draft
            && lhs.samples === rhs.samples
            && lhs.language == rhs.language
    }

    private static let slotGap: CGFloat = 9
    @StateObject private var cache = MenuBarPreviewCache()
    @ViewState private var darkBackdrop = (NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    @ViewState private var alertLevel: PreviewAlertLevel = .none
    @ViewState private var measuredRunnerWidth = MenuBarRunner.width
    @ViewState private var loadedRunnerAsset: (request: PreviewRunnerAsset, asset: MenuBarRunner.CustomAsset?)?
    @ViewState private var screenRevision = 0
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var notchAvailableWidth: CGFloat? {
        _ = screenRevision
        guard let width = NSScreen.main?.auxiliaryTopRightArea?.width, width > 0 else { return nil }
        return width
    }

    @inline(never)
    var body: AnyView {
        let config = draft.previewMenuConfig()
        let previewRunnerState = draft.previewRunnerState
        let widthKey = config.runner.enabled ? RunnerSlotSignature(config.runner) : nil
        let runnerWidth = widthKey == nil ? MenuBarRunner.width : measuredRunnerWidth
        let preview = cache.segments(
            config: config,
            samples: samples,
            alertLevel: alertLevel,
            previewRunnerState: previewRunnerState,
            width: runnerWidth,
            loadedAsset: loadedRunnerAsset
        )
        let totalWidth = preview.slots.reduce(CGFloat.zero) { $0 + $1.width }
            + CGFloat(max(0, preview.slots.count - 1)) * Self.slotGap
        let widths = cache.widths
        let widest = widths.count > 1 ? widths.values.max() : nil
        let notchAvailable = notchAvailableWidth
        let exceedsNotchSafeWidth = notchAvailable.map { available in
            totalWidth > max(0, min(available - 180, available * 0.55))
        } ?? false
        let activeAssetRequest = samples.isMenuPaneVisible ? preview.assetRequest : nil
        return AnyView(SurfaceCard(padding: 10, cornerRadius: 10, highlighted: true) {
            erasedVStack(alignment: .leading, spacing: 8) {
                previewHeaderBar(
                    totalWidth: totalWidth, widest: widest,
                    previewRunnerState: previewRunnerState,
                    hasThresholds: !config.thresholds.isEmpty,
                    notchAvailable: notchAvailable,
                    exceedsNotchSafeWidth: exceedsNotchSafeWidth
                )
                previewBarStrip(preview)
            }
        }
        .onChange(of: widths, initial: true) { _, measured in
            if samples.slotWidths != measured { samples.slotWidths = measured }
            if let id = samples.selectedSlotID, measured[id] == nil { samples.selectedSlotID = nil }
            if let id = samples.hoveredSlotID, measured[id] == nil { samples.hoveredSlotID = nil }
        }
        .onChange(of: draft.menuEditorRev) { samples.clearSlotFocus() }
        .onDisappear {
            samples.clearSlotFocus()
            loadedRunnerAsset = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screenRevision &+= 1
        }
        .task(id: widthKey, priority: .utility) {
            await measureRunnerWidth(for: widthKey)
        }
        .task(id: activeAssetRequest, priority: .utility) {
            await loadRunnerAsset(for: activeAssetRequest)
        })
    }

    @MainActor
    @inline(never)
    private func measureRunnerWidth(for widthKey: RunnerSlotSignature?) async {
        guard widthKey != nil else { return }
        let runnerConfig = draft.previewMenuConfig().runner
        let measured = await MenuBarRunner.previewSlotWidth(for: runnerConfig)
        guard !Task.isCancelled else { return }
        if measuredRunnerWidth != measured { measuredRunnerWidth = measured }
    }

    @MainActor
    @inline(never)
    private func loadRunnerAsset(for request: PreviewRunnerAsset?) async {
        guard let request else {
            loadedRunnerAsset = nil
            return
        }
        if let hit = MenuBarRunner.cachedCustom(path: request.path, animation: request.animation) {
            loadedRunnerAsset = (request, hit)
            return
        }
        let asset = await MenuBarRunner.loadForBadge(
            path: request.path, animation: request.animation, thumbnailOnly: false, maximumSpriteWidth: nil
        )
        guard !Task.isCancelled else { return }
        loadedRunnerAsset = (request, asset)
    }

    @inline(never)
    private func previewHeaderBar(
        totalWidth: CGFloat, widest: CGFloat?,
        previewRunnerState: String?,
        hasThresholds: Bool,
        notchAvailable: CGFloat?,
        exceedsNotchSafeWidth: Bool
    ) -> AnyView {
        erasedHStack(spacing: 5) {
            previewHeaderTitle(totalWidth: totalWidth, widest: widest, exceedsNotchSafeWidth: exceedsNotchSafeWidth)
                .layoutPriority(2)
            if exceedsNotchSafeWidth, let available = notchAvailable {
                notchWarningIcon(totalWidth: totalWidth, available: available)
                    .layoutPriority(2)
                    .erasedTransition(.badge, reduced: reduced)
            }
            if let previewState = previewRunnerState, !previewState.isEmpty {
                previewStateBadge(previewState)
                    .layoutPriority(1)
                    .erasedTransition(.badge, reduced: reduced)
            }
            Spacer(minLength: 2)
            previewHeaderControls(hasThresholds: hasThresholds)
                .layoutPriority(2)
        }
        .erasedMotion(.standard, reduced: reduced, value: previewRunnerState)
        .erasedMotion(.micro, reduced: reduced, value: exceedsNotchSafeWidth)
    }

    @inline(never)
    private func previewHeaderTitle(totalWidth: CGFloat, widest: CGFloat?, exceedsNotchSafeWidth: Bool) -> AnyView {
        let estimate = L("约 %d pt", Int(totalWidth.rounded()))
        let detail = widest.map { L("最宽分组约 %d pt，含系统间距共约 %d pt", Int($0.rounded()), Int(totalWidth.rounded())) }
        return erasedHStack(spacing: 5) {
            SectionIconBadge(icon: "eye.fill", tint: .accentColor)
            uiText(L("菜单栏预览"), size: 12.5, weight: .semibold, lineLimit: 1)
                .erasedFixedSize(horizontal: true, vertical: false)
            StatusPill(text: estimate, color: exceedsNotchSafeWidth ? .orange : .secondary)
                .erasedHelp(detail ?? estimate)
                .accessibilityLabel(detail ?? estimate)
        }
    }

    @inline(never)
    private func notchWarningIcon(totalWidth: CGFloat, available: CGFloat) -> AnyView {
        uiIcon("exclamationmark.triangle.fill", size: 10.5, weight: .semibold, color: .orange)
            .erasedHelp(L(
                "宽度约 %d pt，可能超出刘海屏右侧空间（约 %d pt），建议精简项目或改用双行",
                Int(totalWidth.rounded()),
                Int(available.rounded())
            ))
    }

    @inline(never)
    private func previewStateBadge(_ previewState: String) -> AnyView {
        erasedPlainButton {
            withAnimation(PanelMotion.micro(reduced: reduced)) { draft.previewRunnerState = nil }
        } label: {
            erasedHStack(spacing: 3) {
                uiIcon("eye.fill", size: 8.5, weight: .semibold, color: .purple)
                uiText(previewState, size: 10, weight: .medium, color: .purple, lineLimit: 1, truncation: .tail)
                uiIcon("xmark", size: 8, weight: .bold, color: .purple)
            }
            .padding(horizontal: 6, vertical: 2.5)
            .erasedCapsuleSurface(fill: Color.purple.opacity(0.14), stroke: Color.purple.opacity(0.35))
        }
        .erasedHelp(L("正在预览「%@」，点击退出", previewState))
    }

    @inline(never)
    private func previewHeaderControls(hasThresholds: Bool) -> AnyView {
        erasedHStack(spacing: 5) {
            if hasThresholds {
                alertChip(title: L("警告"), icon: "exclamationmark.triangle.fill", tint: .orange, level: .warn, help: L("预览警告色"))
                alertChip(title: L("严重"), icon: "flame.fill", tint: .red, level: .crit, help: L("预览严重色"))
            }
            erasedHStack(spacing: 2) {
                backdropButton(isDark: true, icon: "moon.fill", helpText: L("深色背景"))
                backdropButton(isDark: false, icon: "sun.max.fill", helpText: L("浅色背景"))
            }
            .background {
                SlidingTrackHighlight(
                    count: 2, selectedIndex: darkBackdrop ? 0 : 1, spacing: 2,
                    surface: AnyView(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .shadow(color: .black.opacity(0.08), radius: 1, y: 0.5))
                )
            }
            .erasedPadding(2)
            .erasedRoundedFill(primaryInk(0.06), radius: 7)
        }
    }

    @inline(never)
    private func previewBarStrip(_ preview: MenuBarPreviewCache.Output) -> AnyView {
        GeometryReader { geo in
            ScrollView(.horizontal, showsIndicators: false) {
                erasedHStack(spacing: Self.slotGap) {
                    Spacer(minLength: 10)
                    ForEach(preview.slots, id: \.id) { slot in
                        if slot.renderer.width * displayScale <= 16384 {
                            previewDrawingBadge(slot, playback: slot.config.runner.enabled ? preview.playback : nil)
                        }
                    }
                    previewSystemTray
                }
                .erasedFlexFrame(minWidth: geo.size.width, minHeight: 28, alignment: .trailing)
            }
            .defaultScrollAnchor(.trailing)
        }
        .erasedFrame(height: 28)
        .background { previewStripBackdrop }
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(primaryInk(0.14), lineWidth: 0.75)
        )
        .erasedMotion(.standard, reduced: reduced, value: darkBackdrop)
    }

    @inline(never)
    private func previewDrawingBadge(_ slot: MenuBarPreviewCache.Slot, playback: RunnerPreviewPlayback?) -> AnyView {
        let drawing = MenuBarPreviewDrawing(
            renderer: slot.renderer,
            segments: slot.buffer,
            samples: samples,
            playback: playback.map {
                var playback = $0
                playback.playsBadges = samples.previewAllAnimations
                return playback
            },
            runnerRGB: slot.runnerRGB,
            dark: darkBackdrop
        )
        .erasedFrame(width: slot.renderer.width, height: MenuBarRenderer.barHeight)
        .erasedPadding(leading: CGFloat(slot.config.leftPadding), trailing: CGFloat(slot.config.rightPadding))
        .erasedFrame(height: 24)
        .erasedAllowsHitTesting(false)
        return AnyView(PreviewSlotButton(samples: samples, id: slot.id, help: slot.help, dark: darkBackdrop, drawing: drawing))
    }

    @inline(never)
    private var previewSystemTray: AnyView {
        let fg = darkBackdrop ? Color.white.opacity(0.85) : Color.black.opacity(0.82)
        return erasedHStack(spacing: 8) {
            uiIcon("wifi", size: 11.5, weight: .medium, color: fg)
            uiIcon("battery.75percent", size: 11.5, weight: .medium, color: fg)
            uiText("12:30", size: 11.5, weight: .medium, color: fg, monospacedDigit: true)
        }
        .erasedPadding(.trailing, 10)
    }

    @inline(never)
    private var previewStripBackdrop: AnyView {
        erasedZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.89, green: 0.91, blue: 0.95), Color(red: 0.94, green: 0.95, blue: 0.97)], startPoint: .leading, endPoint: .trailing))
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.13, green: 0.15, blue: 0.20), Color(red: 0.17, green: 0.19, blue: 0.24)], startPoint: .leading, endPoint: .trailing))
                .erasedOpacity(darkBackdrop ? 1 : 0)
        }
    }

    @inline(never)
    private func backdropButton(isDark: Bool, icon: String, helpText: String) -> AnyView {
        let active = darkBackdrop == isDark
        return erasedPlainButton {
            darkBackdrop = isDark
        } label: {
            uiIcon(icon, size: 9.5, weight: .semibold, style: active ? .primary : .secondary)
                .erasedFrame(width: 22, height: 20)
                .erasedContentRect()
        }
        .accessibilityAddTraits(active ? .isSelected : [])
        .erasedHelp(helpText)
    }

    @inline(never)
    private func alertChip(title: String, icon: String, tint: Color, level: PreviewAlertLevel, help: String) -> AnyView {
        let active = alertLevel == level
        let fg: Color = active ? tint : .secondary
        return erasedPlainButton {
            withAnimation(PanelMotion.quick(reduced: reduced)) {
                alertLevel = active ? .none : level
            }
        } label: {
            erasedHStack(spacing: 3) {
                uiIcon(icon, size: 9.5, weight: .semibold, color: fg)
                uiText(title, size: 10.5, weight: active ? .semibold : .medium, color: fg, lineLimit: 1)
            }
            .erasedFixedSize(horizontal: true, vertical: false)
            .padding(horizontal: 6, vertical: 3.5)
            .erasedCapsuleSurface(
                fill: active ? tint.opacity(0.16) : primaryInk(0.045),
                stroke: active ? tint.opacity(0.45) : primaryInk(0.08)
            )
        }
        .erasedMotion(.quick, reduced: reduced, value: active)
        .erasedHelp(help)
    }
}

private struct PreviewSlotButton: View {
    let samples: PreviewSampleModel
    let id: String
    let help: String
    let dark: Bool
    let drawing: AnyView
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let selected = samples.selectedSlotID == id
        let highlighted = samples.highlights(id)
        let base = dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
        return AnyView(erasedPlainButton {
            samples.selectedSlotID = selected ? nil : id
        } label: {
            drawing
                .cardSurface(radius: 4, fill: highlighted ? Color.white.opacity(0.16) : base,
                             stroke: highlighted ? Color.accentColor : .clear, lineWidth: selected ? 1.5 : 1)
                .erasedContentRect()
                .erasedMotion(.micro, reduced: reduced, value: highlighted)
        }
        .erasedOnHover { samples.hoverSlot(id, over: $0) }
        .erasedHelp(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : []))
    }
}
