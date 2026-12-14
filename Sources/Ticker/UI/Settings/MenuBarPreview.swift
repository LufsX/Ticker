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

    init(_ config: Config.Menu.Runner) {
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
    private var lastConfig: Config.Menu?
    private var dsl = MenuDSL(Config.Menu())
    private var buffer: [MenuBarSegment] = []
    private var renderer = MenuBarRenderer(Config.Menu())
    private var runnerWidth = MenuBarRunner.width
    private var lastRGB: UInt32?
    private var syntheticTrends: [String: (baseKey: Double, points: [MetricPoint])] = [:]

    typealias Output = (renderer: MenuBarRenderer, segments: [MenuBarSegment], runnerRGB: UInt32?,
                        playback: RunnerPreviewPlayback?, assetRequest: PreviewRunnerAsset?)

    func cachedOutput() -> Output {
        renderer.releaseRunnerAsset()
        return (renderer, buffer, lastRGB, nil, nil)
    }

    func segments(
        config: Config.Menu,
        values: [String: Double],
        trends: [String: [MetricPoint]],
        alertLevel: PreviewAlertLevel,
        previewRunnerState: String?,
        width: CGFloat,
        loadedAsset: (request: PreviewRunnerAsset, asset: MenuBarRunner.CustomAsset?)?
    ) -> Output {
        let configChanged = lastConfig != config
        if configChanged || runnerWidth != width {
            runnerWidth = width
            renderer = MenuBarRenderer(config, previewRunnerWidth: width)
        }
        if configChanged {
            lastConfig = config
            dsl = MenuDSL(config)
        }
        var mergedValues = values
        for item in config.items where mergedValues[item.metric] == nil {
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
        if config.runner.enabled {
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
            renderer.setPreviewRunner(resolved, asset: asset)
            playback = RunnerPreviewPlayback(
                runner: resolved, timing: MenuBarRunner.frameTiming(for: resolved, asset: asset),
                firstFrame: asset?.frames.first.map { ObjectIdentifier($0) },
                load: MenuBarRunner.evaluateLoad(resolved: resolved, value: mergedValues[resolved.speedMetric]).load
            )
        }
        var activeTrends = trends
        for item in config.items where item.resolvedGraph.needsTrend {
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
        dsl.updateSegments(&buffer, values: mergedValues, trends: activeTrends)
        let rgb = dsl.runnerRGB(
            values: mergedValues,
            overrideColor: renderer.activeResolvedRunner?.color,
            metric: renderer.activeResolvedRunner?.speedMetric
        )
        lastRGB = rgb
        return (renderer, buffer, rgb, playback, assetRequest)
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
        private let runnerHost = RunnerSpriteLayerHost()
        private var playing: RunnerPreviewPlayback?
        private var animationRevision = 0

        private var runnerSuspended: Bool { playback == nil && renderer?.activeRunnerConfig != nil }

        init(samples: PreviewSampleModel) {
            self.samples = samples
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(runnerHost.layer)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            guard !runnerSuspended else { return }
            runnerHost.layout(in: self, renderer: renderer, leftPadding: 0,
                              barHeight: MenuBarRenderer.barHeight, scale: window?.backingScaleFactor ?? 2)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncSprites()
            syncPlayback()
        }

        func syncSprites() {
            guard !runnerSuspended else {
                runnerHost.releaseFrames()
                return
            }
            let scale = window?.backingScaleFactor ?? 2
            let effAppearance = appearance ?? effectiveAppearance
            runnerHost.sync(in: self, renderer: renderer, leftPadding: 0,
                            scale: scale, appearance: effAppearance, rgb: runnerRGB)
        }

        func syncPlayback() {
            let next = window != nil && playback?.isAnimated == true ? playback : nil
            guard playing != next else { return }
            let restart = playing?.runner != next?.runner || playing?.firstFrame != next?.firstFrame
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

        private func setFrame(_ frame: Int, force: Bool = false) {
            if samples.runnerFrame.value != frame { samples.runnerFrame.send(frame) }
            runnerHost.setFrame(frame, force: force)
        }

        override func draw(_ dirtyRect: NSRect) {
            renderer?.draw(segments, scale: window?.backingScaleFactor ?? 2, dirtyRect: dirtyRect)
        }
    }

    func makeNSView(context: Context) -> DrawingView {
        DrawingView(samples: samples)
    }

    static func dismantleNSView(_ view: DrawingView, coordinator: ()) {
        view.playback = nil
        view.syncPlayback()
        view.renderer = nil
        view.syncSprites()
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
            || view.playback?.runner != playback?.runner || view.playback?.firstFrame != playback?.firstFrame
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

struct MenuBarPreviewCard: View {
    let draft: SettingsDraft
    let samples: PreviewSampleModel
    var isActive: Bool = true

    @StateObject private var cache = MenuBarPreviewCache()
    @State private var darkBackdrop = (NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    @State private var alertLevel: PreviewAlertLevel = .none
    @State private var measuredRunnerWidth: (key: RunnerSlotSignature, width: CGFloat)?
    @State private var loadedRunnerAsset: (request: PreviewRunnerAsset, asset: MenuBarRunner.CustomAsset?)?
    @State private var screenRevision = 0
    @Namespace private var backdropNamespace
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
        let widthKey = isActive && config.runner.enabled ? RunnerSlotSignature(config.runner) : nil
        let runnerWidth = measuredRunnerWidth?.width ?? MenuBarRunner.width
        let preview = isActive
            ? cache.segments(
                config: config,
                values: samples.frame.values,
                trends: samples.frame.trends,
                alertLevel: alertLevel,
                previewRunnerState: previewRunnerState,
                width: runnerWidth,
                loadedAsset: loadedRunnerAsset
            )
            : cache.cachedOutput()
        let width = preview.renderer.width
        let totalWidth = width + CGFloat(config.leftPadding + config.rightPadding)
        let notchAvailable = notchAvailableWidth
        let exceedsNotchSafeWidth = notchAvailable.map { available in
            totalWidth > max(0, min(available - 180, available * 0.55))
        } ?? false
        return AnyView(AnyView(SurfaceCard(padding: 10, cornerRadius: 10, highlighted: true) {
            VStack(alignment: .leading, spacing: 8) {
                previewHeaderBar(
                    totalWidth: totalWidth,
                    previewRunnerState: previewRunnerState,
                    hasThresholds: !config.thresholds.isEmpty,
                    notchAvailable: notchAvailable,
                    exceedsNotchSafeWidth: exceedsNotchSafeWidth
                )
                previewBarStrip(config: config, preview: preview, width: width)
            }
        })
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screenRevision &+= 1
        }
        .task(id: widthKey, priority: .utility) {
            await measureRunnerWidth(for: widthKey)
        }
        .task(id: preview.assetRequest, priority: .utility) {
            await loadRunnerAsset(for: preview.assetRequest)
        })
    }

    @MainActor
    @inline(never)
    private func measureRunnerWidth(for widthKey: RunnerSlotSignature?) async {
        guard let widthKey, widthKey != measuredRunnerWidth?.key else { return }
        let runnerConfig = draft.previewMenuConfig().runner
        let measured = await MenuBarRunner.previewSlotWidth(for: runnerConfig)
        guard !Task.isCancelled else { return }
        measuredRunnerWidth = (widthKey, measured)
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
        totalWidth: CGFloat,
        previewRunnerState: String?,
        hasThresholds: Bool,
        notchAvailable: CGFloat?,
        exceedsNotchSafeWidth: Bool
    ) -> AnyView {
        AnyView(AnyView(HStack(spacing: 5) {
            previewHeaderTitle(totalWidth: totalWidth, exceedsNotchSafeWidth: exceedsNotchSafeWidth)
                .layoutPriority(2)
            if exceedsNotchSafeWidth, let available = notchAvailable {
                notchWarningIcon(totalWidth: totalWidth, available: available)
                    .layoutPriority(2)
                    .transition(PanelMotion.badge(reduced: reduced))
            }
            if let previewState = previewRunnerState, !previewState.isEmpty {
                previewStateBadge(previewState)
                    .layoutPriority(1)
                    .transition(PanelMotion.badge(reduced: reduced))
            }
            Spacer(minLength: 2)
            previewHeaderControls(hasThresholds: hasThresholds)
                .layoutPriority(2)
        })
        .animation(PanelMotion.standard(reduced: reduced), value: previewRunnerState)
        .animation(PanelMotion.micro(reduced: reduced), value: exceedsNotchSafeWidth))
    }

    @inline(never)
    private func previewHeaderTitle(totalWidth: CGFloat, exceedsNotchSafeWidth: Bool) -> AnyView {
        AnyView(HStack(spacing: 5) {
            SectionIconBadge(icon: "eye.fill", tint: .accentColor)
            Text(L("菜单栏预览"))
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            StatusPill(text: "\(Int(totalWidth.rounded())) pt", color: exceedsNotchSafeWidth ? .orange : .secondary)
        })
    }

    @inline(never)
    private func notchWarningIcon(totalWidth: CGFloat, available: CGFloat) -> AnyView {
        AnyView(Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.orange)
            .help(L(
                "当前宽度约 %d pt，在刘海屏右侧可用空间（约 %d pt）中可能被刘海遮挡，建议精简项目或改用双行布局",
                Int(totalWidth.rounded()),
                Int(available.rounded())
            )))
    }

    @inline(never)
    private func previewStateBadge(_ previewState: String) -> AnyView {
        AnyView(Button {
            withAnimation(PanelMotion.micro(reduced: reduced)) { draft.previewRunnerState = nil }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "eye.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                Text(previewState)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Color.purple)
            .padding(horizontal: 6, vertical: 2.5)
            .background(CapsuleSurface(fill: Color.purple.opacity(0.14), stroke: Color.purple.opacity(0.35)))
        }
        .buttonStyle(.plain)
        .help(L("正在预览「%@」，点击退出", previewState)))
    }

    @inline(never)
    private func previewHeaderControls(hasThresholds: Bool) -> AnyView {
        AnyView(HStack(spacing: 5) {
            if hasThresholds {
                alertChip(title: L("警告"), icon: "exclamationmark.triangle.fill", tint: .orange, level: .warn, help: L("预览警告色"))
                alertChip(title: L("严重"), icon: "flame.fill", tint: .red, level: .crit, help: L("预览严重色"))
            }
            HStack(spacing: 2) {
                backdropButton(isDark: true, icon: "moon.fill", helpText: L("深色背景"))
                backdropButton(isDark: false, icon: "sun.max.fill", helpText: L("浅色背景"))
            }
            .padding(2)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        })
    }

    @inline(never)
    private func previewBarStrip(config: Config.Menu, preview: MenuBarPreviewCache.Output, width: CGFloat) -> AnyView {
        AnyView(GeometryReader { geo in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    Spacer(minLength: 10)
                    if width * displayScale <= 16384 {
                        previewDrawingBadge(config: config, preview: preview, width: width)
                    }
                    previewSystemTray
                }
                .frame(minWidth: geo.size.width, minHeight: 28, alignment: .trailing)
            }
            .defaultScrollAnchor(.trailing)
        }
        .frame(height: 28)
        .background { previewStripBackdrop }
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .animation(PanelMotion.standard(reduced: reduced), value: darkBackdrop))
    }

    @inline(never)
    private func previewDrawingBadge(config: Config.Menu, preview: MenuBarPreviewCache.Output, width: CGFloat) -> AnyView {
        AnyView(MenuBarPreviewDrawing(
            renderer: preview.renderer,
            segments: preview.segments,
            samples: samples,
            playback: preview.playback.map {
                var playback = $0
                playback.playsBadges = samples.previewAllAnimations
                return playback
            },
            runnerRGB: preview.runnerRGB,
            dark: darkBackdrop
        )
        .frame(width: width, height: MenuBarRenderer.barHeight)
        .padding(.leading, CGFloat(config.leftPadding))
        .padding(.trailing, CGFloat(config.rightPadding))
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(darkBackdrop ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
        ))
    }

    @inline(never)
    private var previewSystemTray: AnyView {
        AnyView(HStack(spacing: 8) {
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
            Text("12:30").monospacedDigit()
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(darkBackdrop ? Color.white.opacity(0.85) : Color.black.opacity(0.82))
        .padding(.trailing, 10))
    }

    @inline(never)
    private var previewStripBackdrop: AnyView {
        AnyView(ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.89, green: 0.91, blue: 0.95), Color(red: 0.94, green: 0.95, blue: 0.97)], startPoint: .leading, endPoint: .trailing))
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.13, green: 0.15, blue: 0.20), Color(red: 0.17, green: 0.19, blue: 0.24)], startPoint: .leading, endPoint: .trailing))
                .opacity(darkBackdrop ? 1 : 0)
        })
    }

    @inline(never)
    private func backdropButton(isDark: Bool, icon: String, helpText: String) -> AnyView {
        let active = darkBackdrop == isDark
        return AnyView(Button {
            withAnimation(PanelMotion.tactile(reduced: reduced)) { darkBackdrop = isDark }
        } label: {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(active ? .primary : .secondary)
                .frame(width: 22, height: 20)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .shadow(color: .black.opacity(0.08), radius: 1, y: 0.5)
                            .matchedGeometryEffect(id: "preview-backdrop-pill", in: backdropNamespace)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText))
    }

    @inline(never)
    private func alertChip(title: String, icon: String, tint: Color, level: PreviewAlertLevel, help: String) -> AnyView {
        let active = alertLevel == level
        return AnyView(Button {
            withAnimation(PanelMotion.quick(reduced: reduced)) {
                alertLevel = active ? .none : level
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(active ? tint : .secondary)
            .padding(horizontal: 6, vertical: 3.5)
            .background(CapsuleSurface(
                fill: active ? tint.opacity(0.16) : Color.primary.opacity(0.045),
                stroke: active ? tint.opacity(0.45) : Color.primary.opacity(0.08)
            ))
        }
        .buttonStyle(.plain)
        .animation(PanelMotion.quick(reduced: reduced), value: active)
        .help(help))
    }
}
