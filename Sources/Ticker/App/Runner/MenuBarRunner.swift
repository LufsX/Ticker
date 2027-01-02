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

// Read legacy configurations that predate sortable Runner items.
enum RunnerPosition: String { case leading, trailing }

struct RunnerMetricScale {
    let defaultMin: Double
    let defaultMax: Double
    let uiScale: Double
    let uiUnit: String
    let step: Double
}

struct ResolvedRunner: Equatable {
    let stateName: String?
    let style: String
    let customPath: String?
    let animation: String?
    let template: Bool?
    let color: String?
    let speedMetric: String
    let minValue: Double?
    let maxValue: Double?
    let minSpeed: Double?
    let maxSpeed: Double?
    let pauseBelowMin: Bool?

    static func base(from config: Config.Menu.Runner) -> ResolvedRunner {
        ResolvedRunner(
            stateName: nil,
            style: config.style,
            customPath: config.customPath,
            animation: config.defaultAnimation,
            template: config.template,
            color: config.color,
            speedMetric: config.metric,
            minValue: config.minValue,
            maxValue: config.maxValue,
            minSpeed: config.minSpeed,
            maxSpeed: config.maxSpeed,
            pauseBelowMin: config.pauseBelowMin
        )
    }

    static func applying(_ rule: Config.Menu.Runner.StateRule, to config: Config.Menu.Runner) -> ResolvedRunner {
        let effStyle = rule.style ?? config.style
        let effCustomPath = effStyle == RunnerStyle.custom.rawValue ? (rule.customPath ?? config.customPath) : nil
        let rawAnim = rule.animation?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effAnim: String?
        if let rawAnim, !rawAnim.isEmpty {
            effAnim = rawAnim
        } else if effCustomPath == config.customPath {
            effAnim = config.defaultAnimation
        } else {
            effAnim = nil
        }
        let effTemplate: Bool?
        if let t = rule.template {
            effTemplate = t
        } else if effCustomPath == config.customPath {
            effTemplate = config.template
        } else {
            effTemplate = nil
        }
        let rawSpeedMetric = rule.speedMetric?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effSpeedMetric = (rawSpeedMetric?.isEmpty == false) ? rawSpeedMetric! : config.metric
        let sameSpeedMetric = effSpeedMetric == config.metric
        return ResolvedRunner(
            stateName: rule.name,
            style: effStyle,
            customPath: effCustomPath,
            animation: effAnim,
            template: effTemplate,
            color: rule.color ?? config.color,
            speedMetric: effSpeedMetric,
            minValue: rule.minValue ?? (sameSpeedMetric ? config.minValue : nil),
            maxValue: rule.maxValue ?? (sameSpeedMetric ? config.maxValue : nil),
            minSpeed: rule.minSpeed ?? config.minSpeed,
            maxSpeed: rule.maxSpeed ?? config.maxSpeed,
            pauseBelowMin: rule.pauseBelowMin ?? config.pauseBelowMin
        )
    }
}

struct RunnerStateEvaluator {
    private enum TriggerKind {
        case manual, idle, alert, metric, unknown
    }

    private struct CompiledStateRule {
        let index: Int
        let trigger: TriggerKind
        let metric: String?
        let op: String?
        let target: RuleValue?
        let duration: Double
        let resolved: ResolvedRunner
    }

    private var lastConfig: Config.Menu.Runner?
    private var compiledPinned: ResolvedRunner?
    private var compiledBase: ResolvedRunner = ResolvedRunner.base(from: Config.Menu.Runner())
    private var compiledRules: [CompiledStateRule] = []
    private var pendingSince: [Int: Double] = [:]

    mutating func reset() {
        lastConfig = nil
        compiledPinned = nil
        compiledRules = []
        pendingSince.removeAll(keepingCapacity: true)
    }

    private mutating func compileIfNeeded(_ config: Config.Menu.Runner) {
        if lastConfig == config { return }
        lastConfig = config
        pendingSince.removeAll(keepingCapacity: true)
        compiledBase = ResolvedRunner.base(from: config)
        if let pinned = config.activeState?.trimmingCharacters(in: .whitespacesAndNewlines), !pinned.isEmpty {
            compiledPinned = Self.resolvePinned(config: config, stateName: pinned)
            compiledRules = []
            return
        }
        compiledPinned = nil
        let rules = config.states ?? []
        var out: [CompiledStateRule] = []
        out.reserveCapacity(rules.count)
        for (idx, rule) in rules.enumerated() where rule.isEnabled {
            let trigger: TriggerKind
            switch rule.resolvedTrigger {
            case "manual": trigger = .manual
            case "idle": trigger = .idle
            case "alert": trigger = .alert
            case "metric": trigger = .metric
            default: trigger = .unknown
            }
            if trigger == .manual || trigger == .unknown { continue }
            out.append(CompiledStateRule(
                index: idx,
                trigger: trigger,
                metric: rule.metric,
                op: rule.op,
                target: rule.value,
                duration: rule.duration ?? 0,
                resolved: ResolvedRunner.applying(rule, to: config)
            ))
        }
        compiledRules = out
    }

    mutating func evaluate(
        config: Config.Menu.Runner,
        values: [String: Double],
        idle: Bool,
        hasActiveAlert: Bool,
        at now: Double
    ) -> ResolvedRunner {
        compileIfNeeded(config)
        if let pinned = compiledPinned { return pinned }
        guard !compiledRules.isEmpty else { return compiledBase }

        var matchedResolved: ResolvedRunner?
        for rule in compiledRules {
            let matched: Bool
            switch rule.trigger {
            case .idle:
                matched = idle
            case .alert:
                matched = hasActiveAlert
            case .metric:
                if let metric = rule.metric, let op = rule.op, let target = rule.target,
                   let sample = values[metric], sample.isFinite {
                    matched = Rules.matchesMetric(metric: metric, op: op, value: target, sample: sample)
                } else {
                    matched = false
                }
            case .manual, .unknown:
                matched = false
            }
            guard matched else {
                pendingSince.removeValue(forKey: rule.index)
                continue
            }
            if rule.duration > 0 && now.isFinite {
                let start = pendingSince[rule.index] ?? now
                pendingSince[rule.index] = min(start, now)
                if now - start >= rule.duration, matchedResolved == nil {
                    matchedResolved = rule.resolved
                }
            } else if matchedResolved == nil {
                matchedResolved = rule.resolved
            }
        }
        return matchedResolved ?? compiledBase
    }

    static func resolvePinned(config: Config.Menu.Runner, stateName: String?) -> ResolvedRunner {
        guard let name = stateName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return ResolvedRunner.base(from: config)
        }
        if let rule = config.states?.first(where: { $0.name == name }) {
            return ResolvedRunner.applying(rule, to: config)
        }
        return ResolvedRunner(
            stateName: name,
            style: config.style,
            customPath: config.customPath,
            animation: name,
            template: config.template,
            color: config.color,
            speedMetric: config.metric,
            minValue: config.minValue,
            maxValue: config.maxValue,
            minSpeed: config.minSpeed,
            maxSpeed: config.maxSpeed,
            pauseBelowMin: config.pauseBelowMin
        )
    }
}

/// Computes RunCat-style animation cadence and draws built-in vector or custom imported
/// (GIF / APNG / WebP / RunCat RunnerGallery .zip / image folder) sprites without a second timer.
enum MenuBarRunner {
    static let width: CGFloat = 24
    static let height: CGFloat = 18
    static let customHeight: CGFloat = 22
    static let maxCustomFrames = 60
    static let maxCustomWidthPt: CGFloat = 54
    static let minCustomWidthPt: CGFloat = 14

    static func metricScale(for metric: String) -> RunnerMetricScale {
        switch metric {
        case "cpu.mPct", "cpu.mPct.s", "cpu.mPct.p", "cpu.mPct.e", "gpu.mPct",
             "cpu.usage", "cpu.usage.s", "cpu.usage.p", "cpu.usage.e", "cpu.user", "cpu.system", "gpu.usage", "gpu.renderer", "gpu.tiler", "mem.pct", "mem.pressurePct", "battery.pct", "battery.health", "disk.smart.wear", "disk.smart.health":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 100, uiScale: 1, uiUnit: "%", step: 5)
        case let k where k.hasPrefix("cpu.core."):
            return RunnerMetricScale(defaultMin: 0, defaultMax: 100, uiScale: 1, uiUnit: "%", step: 5)
        case "cpu.load1", "cpu.load5", "cpu.load15":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 8, uiScale: 1, uiUnit: "", step: 0.5)
        case "wifi.rssi", "wifi.noise":
            return RunnerMetricScale(defaultMin: -110, defaultMax: -20, uiScale: 1, uiUnit: "dBm", step: 5)
        case "wifi.snr":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 60, uiScale: 1, uiUnit: "dB", step: 5)
        case "wifi.rate":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 2400, uiScale: 1, uiUnit: "Mbps", step: 100)
        case "mem.bw":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 160, uiScale: 1, uiUnit: "GB/s", step: 10)
        case "disk.smart.tbw":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 300e12, uiScale: 1e12, uiUnit: "TB", step: 10)
        case "disk.smart.temp":
            return RunnerMetricScale(defaultMin: 20, defaultMax: 80, uiScale: 1, uiUnit: "°C", step: 5)
        case "battery.voltage":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 20, uiScale: 1, uiUnit: "V", step: 1)
        case "battery.temp":
            return RunnerMetricScale(defaultMin: 25, defaultMax: 45, uiScale: 1, uiUnit: "°C", step: 2)
        case let k where k.hasPrefix("temp."):
            return RunnerMetricScale(defaultMin: 35, defaultMax: 90, uiScale: 1, uiUnit: "°C", step: 5)
        case "battery.inputPower":
            return RunnerMetricScale(defaultMin: 5, defaultMax: 65, uiScale: 1, uiUnit: "W", step: 5)
        case "battery.adapter":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 140, uiScale: 1, uiUnit: "W", step: 10)
        case "power.total", "battery.watt", "battery.systemLoad":
            return RunnerMetricScale(defaultMin: 1, defaultMax: 25, uiScale: 1, uiUnit: "W", step: 1)
        case "battery.inputVoltage":
            return RunnerMetricScale(defaultMin: 5, defaultMax: 28, uiScale: 1, uiUnit: "V", step: 1)
        case "battery.inputCurrent":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 5, uiScale: 1, uiUnit: "A", step: 0.5)
        case "cpu.power", "gpu.power", "ane.power", "dram.power":
            return RunnerMetricScale(defaultMin: 500, defaultMax: 15_000, uiScale: 1000, uiUnit: "W", step: 0.5)
        case "gpu.freq", "gpu.busyMHz":
            return RunnerMetricScale(defaultMin: 300, defaultMax: 1400, uiScale: 1, uiUnit: MetricFormat.formatKind(for: metric) == .loadM ? "M" : "MHz", step: 100)
        case let k where k.hasPrefix("cpu.freq") || k.hasPrefix("cpu.busyMHz"):
            return RunnerMetricScale(defaultMin: 600, defaultMax: 3500, uiScale: 1, uiUnit: MetricFormat.formatKind(for: metric) == .loadM ? "M" : "MHz", step: 100)
        case let k where k.hasPrefix("fan."):
            return RunnerMetricScale(defaultMin: 1200, defaultMax: 5500, uiScale: 1, uiUnit: "RPM", step: 200)
        case "net.up", "net.down":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 20_000_000, uiScale: 1_000_000, uiUnit: "MB/s", step: 1)
        case "disk.io", "disk.read", "disk.write":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 500_000_000, uiScale: 1_000_000, uiUnit: "MB/s", step: 10)
        case "mem.pressure":
            return RunnerMetricScale(defaultMin: 1, defaultMax: 4, uiScale: 1, uiUnit: "", step: 1)
        case "battery.state":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 2, uiScale: 1, uiUnit: "", step: 1)
        case "battery.cycles":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 1000, uiScale: 1, uiUnit: L("次"), step: 50)
        case "battery.time":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 600, uiScale: 1, uiUnit: L("分钟"), step: 30)
        case "battery.maxCap", "battery.designCap":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 6000, uiScale: 1, uiUnit: "mAh", step: 500)
        case "disk.free", "disk.physicalFree", "disk.purgeable", "disk.total":
            return RunnerMetricScale(defaultMin: 0, defaultMax: 200_000_000_000, uiScale: 1_000_000_000, uiUnit: "GB", step: 10)
        default:
            return RunnerMetricScale(defaultMin: 0, defaultMax: 16_000_000_000, uiScale: 1_000_000_000, uiUnit: "GB", step: 1)
        }
    }

    static func evaluateLoad(resolved: ResolvedRunner, value: Double?) -> (load: Double, paused: Bool) {
        let scale = metricScale(for: resolved.speedMetric)
        let lo = resolved.minValue ?? scale.defaultMin
        let hi = resolved.maxValue ?? scale.defaultMax
        guard let raw = value, raw.isFinite, lo != hi else {
            return (0, resolved.pauseBelowMin == true)
        }
        let v = (resolved.speedMetric == "battery.watt" && lo >= 0 && hi > 0) ? abs(raw) : raw
        let inverted = hi < lo
        let belowStart = inverted ? (v > lo) : (v < lo)
        if resolved.pauseBelowMin == true && belowStart {
            return (0, true)
        }
        let span = hi - lo
        let normalized = span.isFinite ? (v - lo) / span : (v * 0.5 - lo * 0.5) / (hi * 0.5 - lo * 0.5)
        return (min(max(normalized, 0), 1), false)
    }

    static let defaultMinSpeed = 2.0
    static let defaultMaxSpeed = 4.0
    static let speedRange: ClosedRange<Double> = 0.2...20.0

    static func frameInterval(
        resolved: ResolvedRunner,
        load: Double,
        onBattery: Bool,
        idle: Bool,
        frameDuration: Double? = nil,
        averageFrameDuration: Double? = nil
    ) -> Double {
        let clamped = min(max(load, 0), 1)
        let base: Double
        if resolved.minSpeed != nil || resolved.maxSpeed != nil {
            let minFps = resolved.minSpeed ?? ((idle && clamped < 0.06) ? 1.25 : defaultMinSpeed)
            let maxFps = resolved.maxSpeed ?? (onBattery ? 3.0 : defaultMaxSpeed)
            let fps = minFps + (maxFps - minFps) * pow(clamped, 1.35)
            base = 1.0 / min(speedRange.upperBound, max(speedRange.lowerBound, fps))
        } else {
            // Leave room for an unaligned hardware sample within the five-wakeup budget.
            let fastest = onBattery ? 1.0 / 3.0 : 0.25
            let slowest = (idle && clamped < 0.06) ? 0.80 : 0.48
            base = fastest + (slowest - fastest) * pow(1 - clamped, 1.55)
        }
        if let fd = frameDuration, let avg = averageFrameDuration, fd > 0, avg > 0 {
            let ratio = min(4.0, max(0.25, fd / avg))
            let floorInterval = (resolved.minSpeed != nil || resolved.maxSpeed != nil)
                ? (1.0 / speedRange.upperBound)
                : (onBattery ? 0.16 : 0.10)
            return max(floorInterval, base * ratio)
        }
        return base
    }

    struct FrameTiming: Equatable {
        let count: Int
        var durations: [Double]? = nil
        var average: Double? = nil

        func interval(for resolved: ResolvedRunner, frame: Int, load: Double, onBattery: Bool, idle: Bool) -> Double {
            MenuBarRunner.frameInterval(
                resolved: resolved, load: load, onBattery: onBattery, idle: idle,
                frameDuration: durations?[frame], averageFrameDuration: average
            )
        }
    }

    static func frameTiming(for resolved: ResolvedRunner, asset: CustomAsset?) -> FrameTiming {
        let style = RunnerStyle(rawValue: resolved.style) ?? .cat
        guard style == .custom else { return FrameTiming(count: style.builtinFrameCount) }
        return FrameTiming(count: asset?.frames.count ?? 0, durations: asset?.frameDurations, average: asset?.averageFrameDuration)
    }

    static func frameTiming(for resolved: ResolvedRunner) -> FrameTiming {
        let asset = resolved.style == RunnerStyle.custom.rawValue
            ? loadCustom(path: resolved.customPath, animation: resolved.animation) : nil
        return frameTiming(for: resolved, asset: asset)
    }
}

struct RunnerPreviewPlayback: Equatable {
    let runner: ResolvedRunner
    let timing: MenuBarRunner.FrameTiming
    let firstFrame: ObjectIdentifier?
    var load: Double
    var playsBadges = false

    var isAnimated: Bool { timing.count > 1 || playsBadges }
}

/// Shared Core Animation sprite layer host used by both the live menu bar status item
/// and the Settings preview bar so frame steps swap `CGImage` pointers with zero CPU redraw.
final class RunnerSpriteLayerHost {
    private struct CacheKey: Equatable {
        let style: String
        let template: Bool
        let scale: CGFloat
        let firstAssetFrame: ObjectIdentifier?
    }

    private struct TintKey: Equatable {
        let appearance: NSAppearance.Name
        let rgb: UInt32?
    }

    private static let disabledActions: [String: CAAction] = {
        let null = NSNull()
        return ["contents": null, "bounds": null, "position": null, "frame": null,
                "hidden": null, "contentsScale": null, "backgroundColor": null, "mask": null]
    }()

    let layer: CALayer = {
        let l = CALayer()
        l.contentsGravity = .resize
        l.actions = disabledActions
        l.isHidden = true
        return l
    }()

    private lazy var maskLayer: CALayer = {
        let l = CALayer()
        l.contentsGravity = .resize
        l.actions = Self.disabledActions
        return l
    }()

    private var frames: [CGImage] = []
    private var isTemplate = false
    private var cacheKey: CacheKey?
    private var tintKey: TintKey?
    private(set) var frameIndex = 0

    func clear() {
        layer.isHidden = true
        layer.contents = nil
        layer.mask = nil
        layer.backgroundColor = nil
        maskLayer.contents = nil
        isTemplate = false
        tintKey = nil
        releaseFrames()
    }

    // The layer retains the visible image during the Settings fade-out.
    func releaseFrames() {
        frames = []
        cacheKey = nil
    }

    func layout(in hostView: NSView, renderer: MenuBarRenderer?, leftPadding: CGFloat, barHeight: CGFloat, scale: CGFloat, hidden: Bool = false) {
        guard !hidden, let renderer, renderer.activeRunnerConfig != nil else {
            if !layer.isHidden { layer.isHidden = true }
            return
        }
        let rb = renderer.activeRunnerDrawBounds
        let yBase = (hostView.bounds.height - barHeight) / 2
        let y = (hostView.layer?.isGeometryFlipped == true) ? hostView.bounds.height - (yBase + rb.maxY) : (yBase + rb.minY)
        let targetFrame = CGRect(x: leftPadding + rb.minX, y: y, width: rb.width, height: rb.height)
        if layer.frame != targetFrame { layer.frame = targetFrame }
        if layer.contentsScale != scale { layer.contentsScale = scale }
        if isTemplate {
            let maskFrame = CGRect(origin: .zero, size: targetFrame.size)
            if maskLayer.frame != maskFrame { maskLayer.frame = maskFrame }
            if maskLayer.contentsScale != scale { maskLayer.contentsScale = scale }
        }
        if layer.isHidden && !frames.isEmpty { layer.isHidden = false }
    }

    func sync(in hostView: NSView, renderer: MenuBarRenderer?, leftPadding: CGFloat, scale: CGFloat,
              appearance: NSAppearance, rgb: UInt32?, hidden: Bool = false) {
        guard !hidden, let renderer, let resolved = renderer.activeResolvedRunner else {
            clear()
            return
        }
        let asset = renderer.activeRunnerAsset
        let hasCustom = resolved.style == RunnerStyle.custom.rawValue && asset != nil && !(asset?.frames.isEmpty ?? true)
        let template = hasCustom ? (resolved.template ?? asset!.isMonochrome) : true
        let key = CacheKey(
            style: resolved.style,
            template: template,
            scale: scale,
            firstAssetFrame: asset?.frames.first.map { ObjectIdentifier($0) }
        )
        let framesChanged = cacheKey != key
        if framesChanged {
            cacheKey = key
            isTemplate = template
            if hasCustom {
                // Both template and full-color custom assets reuse `asset.frames` directly with zero duplication.
                // Template tinting uses `maskLayer.contents` alpha channel + `layer.backgroundColor` on the GPU.
                frames = asset!.frames
            } else {
                // Built-in vector styles render alpha masks once per (style, scale); color/appearance changes are O(1).
                frames = MenuBarRunner.renderFrames(style: RunnerStyle(rawValue: resolved.style) ?? .cat, scale: scale)
            }
            if template {
                layer.contents = nil
                layer.mask = maskLayer
            } else {
                layer.mask = nil
                layer.backgroundColor = nil
                maskLayer.contents = nil
                tintKey = nil
            }
        }
        if template {
            let nextTint = TintKey(appearance: appearance.name, rgb: rgb)
            if framesChanged || tintKey != nextTint {
                tintKey = nextTint
                if let rgb {
                    layer.backgroundColor = MenuBarRenderer.cgColor(rgb)
                } else {
                    var resolvedColor: CGColor?
                    appearance.performAsCurrentDrawingAppearance {
                        resolvedColor = NSColor.labelColor.cgColor
                    }
                    layer.backgroundColor = resolvedColor
                }
            }
        }
        if framesChanged { applyFrame() }
        layout(in: hostView, renderer: renderer, leftPadding: leftPadding, barHeight: MenuBarRenderer.barHeight, scale: scale)
    }

    func setFrame(_ next: Int, force: Bool = false) {
        guard force || frameIndex != next else { return }
        frameIndex = next
        applyFrame()
    }

    private func applyFrame() {
        guard !frames.isEmpty else {
            layer.isHidden = true
            return
        }
        let image = frames[abs(frameIndex) % frames.count]
        if isTemplate {
            if (maskLayer.contents as AnyObject?) !== image { maskLayer.contents = image }
        } else {
            if (layer.contents as AnyObject?) !== image { layer.contents = image }
        }
        if layer.isHidden { layer.isHidden = false }
    }
}
