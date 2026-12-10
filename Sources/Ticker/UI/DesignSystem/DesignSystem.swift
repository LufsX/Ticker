import AppKit
import SwiftUI

@MainActor
final class ScrollRowHoverTracker {
    private struct HoverSlot {
        let id: AnyHashable
        let isHovered: Binding<Bool>
    }

    private static let settleDelay: TimeInterval = 0.12
    private(set) var isScrolling = false
    var onScrollingChanged: ((Bool) -> Void)?

    private var inLiveScroll = false
    private var settleWorkItem: DispatchWorkItem?
    private var activeHover: HoverSlot?
    private var pendingHover: HoverSlot?

    func scrollWillStartLive() {
        inLiveScroll = true
        markScrolling()
    }

    func scrollDidEndLive() {
        inLiveScroll = false
        scheduleSettle()
    }

    func scrollBoundsDidChange() {
        markScrolling()
    }

    private func markScrolling() {
        settleWorkItem?.cancel()
        settleWorkItem = nil
        if !isScrolling {
            isScrolling = true
            if let current = activeHover {
                activeHover = nil
                pendingHover = current
                setHoveredImmediate(current.isHovered, false)
            }
            onScrollingChanged?(true)
        }
        if !inLiveScroll {
            scheduleSettle()
        }
    }

    private func scheduleSettle() {
        settleWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.inLiveScroll else { return }
                self.settleWorkItem = nil
                if self.isScrolling {
                    self.isScrolling = false
                    self.onScrollingChanged?(false)
                }
                if let pending = self.pendingHover {
                    self.pendingHover = nil
                    self.activeHover = pending
                    if !pending.isHovered.wrappedValue {
                        pending.isHovered.wrappedValue = true
                    }
                }
            }
        }
        settleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
    }

    func rowHover(id: AnyHashable, isHovered: Binding<Bool>, hovering: Bool) {
        if hovering {
            let slot = HoverSlot(id: id, isHovered: isHovered)
            if isScrolling {
                pendingHover = slot
                return
            }
            if let prev = activeHover, prev.id != id {
                if prev.isHovered.wrappedValue { prev.isHovered.wrappedValue = false }
            }
            activeHover = slot
            pendingHover = nil
            if !isHovered.wrappedValue {
                isHovered.wrappedValue = true
            }
        } else {
            if pendingHover?.id == id { pendingHover = nil }
            if activeHover?.id == id { activeHover = nil }
            if isHovered.wrappedValue {
                if isScrolling {
                    setHoveredImmediate(isHovered, false)
                } else {
                    isHovered.wrappedValue = false
                }
            }
        }
    }

    func reset() {
        settleWorkItem?.cancel()
        settleWorkItem = nil
        inLiveScroll = false
        if let active = activeHover {
            activeHover = nil
            setHoveredImmediate(active.isHovered, false)
        }
        pendingHover = nil
        if isScrolling {
            isScrolling = false
            onScrollingChanged?(false)
        }
    }

    private func setHoveredImmediate(_ binding: Binding<Bool>, _ value: Bool) {
        guard binding.wrappedValue != value else { return }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            binding.wrappedValue = value
        }
    }
}

private struct ScrollRowHoverTrackerKey: EnvironmentKey {
    static let defaultValue: ScrollRowHoverTracker? = nil
}

extension EnvironmentValues {
    var scrollRowHoverTracker: ScrollRowHoverTracker? {
        get { self[ScrollRowHoverTrackerKey.self] }
        set { self[ScrollRowHoverTrackerKey.self] = newValue }
    }
}

/// Observes the enclosing vertical `NSScrollView`'s live-scroll and momentum-scroll events once
/// per scroll container, and locks horizontal scrolling/scroller style so scrollbars never nudge
/// content horizontally during scrolling or lazy layout updates.
private struct ScrollActivityMonitor: NSViewRepresentable {
    let tracker: ScrollRowHoverTracker?

    final class ProbeView: NSView {
        weak var tracker: ScrollRowHoverTracker?
        private weak var scrollView: NSScrollView?
        private var startObserver: NSObjectProtocol?
        private var endObserver: NSObjectProtocol?
        private var boundsObserver: NSObjectProtocol?
        private var scrollerStyleObserver: NSObjectProtocol?
        private var lastOrigin: NSPoint = .zero
        private var hasOrigin = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { attachIfNeeded() } else { detach() }
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            if superview != nil { attachIfNeeded() }
        }

        func enforceVerticalLock() {
            guard let sv = scrollView else { return }
            if sv.scrollerStyle != .overlay { sv.scrollerStyle = .overlay }
            if sv.hasHorizontalScroller { sv.hasHorizontalScroller = false }
            if sv.horizontalScrollElasticity != .none { sv.horizontalScrollElasticity = .none }
            let clip = sv.contentView
            let origin = clip.bounds.origin
            if abs(origin.x) > 0.01 {
                clip.scroll(to: NSPoint(x: 0, y: origin.y))
                sv.reflectScrolledClipView(clip)
            }
        }

        private func attachIfNeeded() {
            guard scrollView == nil else {
                enforceVerticalLock()
                return
            }
            var cursor = superview
            while let current = cursor {
                if let sv = current as? NSScrollView {
                    scrollView = sv
                    enforceVerticalLock()
                    let clip = sv.contentView
                    clip.postsBoundsChangedNotifications = true
                    lastOrigin = clip.bounds.origin
                    hasOrigin = true
                    let nc = NotificationCenter.default
                    scrollerStyleObserver = nc.addObserver(
                        forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                        object: nil,
                        queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.enforceVerticalLock() }
                    }
                    if tracker != nil {
                        startObserver = nc.addObserver(
                            forName: NSScrollView.willStartLiveScrollNotification,
                            object: sv,
                            queue: .main
                        ) { [weak self] _ in
                            MainActor.assumeIsolated {
                                self?.enforceVerticalLock()
                                self?.tracker?.scrollWillStartLive()
                            }
                        }
                        endObserver = nc.addObserver(
                            forName: NSScrollView.didEndLiveScrollNotification,
                            object: sv,
                            queue: .main
                        ) { [weak self] _ in
                            MainActor.assumeIsolated { self?.tracker?.scrollDidEndLive() }
                        }
                    }
                    boundsObserver = nc.addObserver(
                        forName: NSView.boundsDidChangeNotification,
                        object: clip,
                        queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.handleBoundsChanged() }
                    }
                    break
                }
                cursor = current.superview
            }
        }

        private func handleBoundsChanged() {
            guard let sv = scrollView else { return }
            enforceVerticalLock()
            guard let tracker else { return }
            let origin = sv.contentView.bounds.origin
            if hasOrigin, abs(origin.y - lastOrigin.y) < 0.5 {
                return
            }
            lastOrigin = origin
            hasOrigin = true
            tracker.scrollBoundsDidChange()
        }

        func detach() {
            let nc = NotificationCenter.default
            if let obs = startObserver { nc.removeObserver(obs); startObserver = nil }
            if let obs = endObserver { nc.removeObserver(obs); endObserver = nil }
            if let obs = boundsObserver { nc.removeObserver(obs); boundsObserver = nil }
            if let obs = scrollerStyleObserver { nc.removeObserver(obs); scrollerStyleObserver = nil }
            scrollView = nil
            hasOrigin = false
        }

        deinit { detach() }
    }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView(frame: .zero)
        view.tracker = tracker
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.tracker = tracker
        view.enforceVerticalLock()
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
        view.detach()
    }
}

private struct EnvironmentScrollHoverModifier: ViewModifier {
    let id: AnyHashable
    @Binding var isHovered: Bool
    @Environment(\.scrollRowHoverTracker) private var tracker

    func body(content: Content) -> some View {
        content
            .onHover { over in
                if let tracker {
                    tracker.rowHover(id: id, isHovered: $isHovered, hovering: over)
                } else if isHovered != over {
                    isHovered = over
                }
            }
            .onDisappear {
                tracker?.rowHover(id: id, isHovered: $isHovered, hovering: false)
            }
    }
}

extension View {
    func padding(horizontal: CGFloat, vertical: CGFloat) -> some View {
        padding(EdgeInsets(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal))
    }

    @MainActor
    func stabilizeVerticalScroll() -> some View {
        background(
            ScrollActivityMonitor(tracker: nil)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        )
    }

    @MainActor
    func trackScrollActivity(_ tracker: ScrollRowHoverTracker) -> some View {
        background(
            ScrollActivityMonitor(tracker: tracker)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        )
        .environment(\.scrollRowHoverTracker, tracker)
        .onDisappear(perform: tracker.reset)
    }

    @MainActor
    func onScrollRowHover(_ tracker: ScrollRowHoverTracker, id: AnyHashable, isHovered: Binding<Bool>) -> some View {
        onHover { over in
            tracker.rowHover(id: id, isHovered: isHovered, hovering: over)
        }
        .onDisappear {
            tracker.rowHover(id: id, isHovered: isHovered, hovering: false)
        }
    }

    @MainActor
    func onEnvironmentScrollHover(id: AnyHashable, isHovered: Binding<Bool>) -> some View {
        modifier(EnvironmentScrollHoverModifier(id: id, isHovered: isHovered))
    }
}

// MARK: - Motion Tokens (Unified Apple-Native Fluid Spec)

enum PanelMotion {
    // 4 semantic tiers sharing one cohesive deceleration & spring family:
    // - micro    (0.14s): hover tint, press feedback, copy checkmark, icon color
    // - tactile  (0.28s spring, subtle settle): tab pills, slider snap, chevrons, swatch pop
    // - standard (0.26s smooth, zero overshoot): disclosure drawers, list reorder, state changes
    // - stage    (0.28s smooth): page/category glides, theme crossfade, progress bar interpolation
    static let microDuration: Double = 0.14
    static let standardDuration: Double = 0.26
    static let stageDuration: Double = 0.28
    static let keyboardDuration: Double = 0.20
    static let reducedDuration: Double = 0.14
    static let barDuration: Double = 0.28

    static let caTimingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.82, 0.25, 1.0)
    static let caMicroTiming = CAMediaTimingFunction(name: .easeOut)

    static let reduceMotionFade: Animation = .easeOut(duration: reducedDuration)
    static let microCurve: Animation = .easeOut(duration: microDuration)
    static let tactileCurve: Animation = .spring(duration: 0.28, bounce: 0.08)
    static let standardCurve: Animation = .smooth(duration: standardDuration)
    static let stageCurve: Animation = .smooth(duration: stageDuration)
    static let keyboardCurve: Animation = .smooth(duration: keyboardDuration)
    static let spinCurve: Animation = .timingCurve(0.22, 0.85, 0.30, 1.0, duration: 0.42)

    static func micro(reduced: Bool) -> Animation {
        reduced ? reduceMotionFade : microCurve
    }

    static func tactile(reduced: Bool, keyboard: Bool = false) -> Animation {
        reduced ? reduceMotionFade : (keyboard ? keyboardCurve : tactileCurve)
    }

    static func standard(reduced: Bool, keyboard: Bool = false) -> Animation {
        reduced ? reduceMotionFade : (keyboard ? keyboardCurve : standardCurve)
    }

    static func stage(reduced: Bool, keyboard: Bool = false) -> Animation {
        reduced ? reduceMotionFade : (keyboard ? keyboardCurve : stageCurve)
    }

    static func quick(reduced: Bool) -> Animation { micro(reduced: reduced) }
    static func snappy(reduced: Bool, keyboard: Bool = false) -> Animation { standard(reduced: reduced, keyboard: keyboard) }
    static func smooth(reduced: Bool) -> Animation { stage(reduced: reduced) }
    static func reorder(reduced: Bool) -> Animation { standard(reduced: reduced) }
    static func transition(reduced: Bool) -> Animation { standard(reduced: reduced) }

    static func slide(direction: Int, distance: CGFloat = 14, reduced: Bool) -> AnyTransition {
        guard !reduced else { return .opacity }
        let lead = CGFloat(direction) * distance
        let trail = CGFloat(-direction) * (distance * 0.45)
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: lead)),
            removal: .opacity.combined(with: .offset(x: trail))
        )
    }

    static func card(reduced: Bool) -> AnyTransition {
        guard !reduced else { return .opacity }
        return .opacity.combined(with: .offset(y: -4))
    }

    static func badge(reduced: Bool) -> AnyTransition {
        reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.90))
    }

    static func banner(reduced: Bool) -> AnyTransition {
        guard !reduced else { return .opacity }
        return .opacity.combined(with: .offset(y: 6))
    }
}

// MARK: - Metadata & Semantics

struct MetricGroup: Identifiable {
    let id: String
    let title: String
    let icon: String
    let keys: [String]
}

struct CardMeta: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let tint: Color
}

enum TickerMeta {
    static let cardIDs = ["cpu", "gpu", "memory", "swap", "network", "thermal", "fan", "disk", "battery", "bluetooth"]

    static func card(_ id: String) -> CardMeta {
        switch id {
        case "cpu": return CardMeta(id: id, title: "CPU", subtitle: L("占用率、簇频率、功耗与核心负载"), icon: "cpu", tint: .blue)
        case "gpu": return CardMeta(id: id, title: "GPU", subtitle: L("图形占用、功耗与神经引擎"), icon: "square.grid.3x3.topleft.filled", tint: .purple)
        case "memory": return CardMeta(id: id, title: L("内存"), subtitle: L("已用、固定、压缩内存与压力状态"), icon: "memorychip", tint: .teal)
        case "swap": return CardMeta(id: id, title: L("交换空间"), subtitle: L("虚拟内存交换占用"), icon: "arrow.left.arrow.right.square", tint: .indigo)
        case "network": return CardMeta(id: id, title: L("网络"), subtitle: L("实时下行与上行速率"), icon: "network", tint: .cyan)
        case "thermal": return CardMeta(id: id, title: L("温度与功耗"), subtitle: L("芯片各传感器温度与总计算功耗"), icon: "thermometer.medium", tint: .orange)
        case "fan": return CardMeta(id: id, title: L("风扇"), subtitle: L("转速与目标值（无风扇机型自动隐藏）"), icon: "fan", tint: .mint)
        case "disk": return CardMeta(id: id, title: L("磁盘"), subtitle: L("可用容量（含可释放）与读写速率"), icon: "internaldrive", tint: .gray)
        case "battery": return CardMeta(id: id, title: L("电池"), subtitle: L("电量、输入功率、整机功耗与健康度"), icon: "battery.75percent", tint: .green)
        case "bluetooth": return CardMeta(id: id, title: L("蓝牙外设"), subtitle: L("已连接蓝牙设备的电量（无设备时自动隐藏）"), icon: "dot.radiowaves.left.and.right", tint: .blue)
        default: return CardMeta(id: id, title: id, subtitle: "", icon: "square.grid.2x2", tint: .accentColor)
        }
    }

    private static func keys(_ list: String) -> [String] {
        list.split(separator: " ").map(String.init)
    }

    private static let groupCacheLock = NSLock()
    private static var cachedGroupsLang: AppLanguage.Resolved?
    private static var cachedGroupsWithCores: [MetricGroup] = []
    private static var cachedGroupsNoCores: [MetricGroup] = []

    static func metricGroups(includeCores: Bool = true) -> [MetricGroup] {
        let lang = L10n.resolved
        groupCacheLock.lock()
        if cachedGroupsLang == lang {
            let hit = includeCores ? cachedGroupsWithCores : cachedGroupsNoCores
            if !hit.isEmpty {
                groupCacheLock.unlock()
                return hit
            }
        } else {
            cachedGroupsLang = lang
            cachedGroupsWithCores = []
            cachedGroupsNoCores = []
        }
        groupCacheLock.unlock()

        var cpuKeys = keys("cpu.usage cpu.usage.s cpu.usage.p cpu.usage.e cpu.user cpu.system cpu.load1 cpu.load5 cpu.load15 cpu.freq cpu.freq.s cpu.freq.p cpu.freq.e cpu.power")
        if includeCores {
            cpuKeys += (0..<ProcessInfo.processInfo.processorCount).map { "cpu.core.\($0)" }
        }
        let built = [
            MetricGroup(id: "cpu", title: "CPU", icon: "cpu", keys: cpuKeys),
            MetricGroup(id: "gpu", title: L("GPU 与神经引擎"), icon: "square.grid.3x3.topleft.filled",
                        keys: keys("gpu.usage gpu.renderer gpu.tiler gpu.freq gpu.mem.inUse gpu.mem.alloc gpu.power ane.power")),
            MetricGroup(id: "memory", title: L("内存与交换"), icon: "memorychip",
                        keys: keys("mem.pct mem.used mem.app mem.physicalUsed mem.wired mem.compressed mem.total mem.pressure swap.used swap.total")),
            MetricGroup(id: "network", title: L("网络"), icon: "network",
                        keys: keys("net.down net.up net.sessionDown net.sessionUp")),
            MetricGroup(id: "thermal", title: L("温度与功耗"), icon: "thermometer.medium",
                        keys: keys("temp.cpu temp.gpu temp.soc temp.ane thermal.state power.total dram.power")),
            MetricGroup(id: "disk", title: L("磁盘"), icon: "internaldrive",
                        keys: keys("disk.free disk.physicalFree disk.purgeable disk.total disk.io disk.read disk.write")),
            MetricGroup(id: "battery", title: L("电池"), icon: "battery.75percent",
                        keys: keys("battery.pct battery.inputPower battery.inputVoltage battery.inputCurrent battery.systemLoad battery.watt battery.adapter battery.state battery.health battery.cycles battery.temp battery.time battery.maxCap battery.designCap")),
            MetricGroup(id: "fan", title: L("风扇"), icon: "fan",
                        keys: keys("fan.rpm fan.target fan.min fan.max")),
        ]
        groupCacheLock.lock()
        if cachedGroupsLang == lang {
            if includeCores { cachedGroupsWithCores = built }
            else { cachedGroupsNoCores = built }
        }
        groupCacheLock.unlock()
        return built
    }

    static func metricColor(for key: String) -> Color {
        if key == "cpu.system" { return .red }
        if key.hasPrefix("cpu.") { return .blue }
        if key.hasPrefix("gpu.") || key.hasPrefix("ane.") { return .purple }
        if key.hasPrefix("mem.") { return .teal }
        if key.hasPrefix("swap.") { return .indigo }
        if key == "net.down" { return .cyan }
        if key == "net.up" { return .blue }
        if key.hasPrefix("temp.") || key == "power.total" || key == "dram.power" || key == "thermal.state" { return .orange }
        if key.hasPrefix("disk.") { return .secondary }
        if key.hasPrefix("battery.") { return .green }
        if key.hasPrefix("fan.") { return .mint }
        return .accentColor
    }

    static func loadColor(percent: Double, base: Color = .accentColor) -> Color {
        if percent >= 85 { return .red }
        if percent >= 65 { return .orange }
        return base
    }

    static func temperatureColor(_ celsius: Double) -> Color {
        if celsius >= 85 { return .red }
        if celsius >= 70 { return .orange }
        return .green
    }

    static func pressureInfo(_ value: Double) -> (label: String, color: Color) {
        switch value {
        case 1: return (L("正常"), .green)
        case 2: return (L("警告"), .orange)
        case 4: return (L("严重"), .red)
        default: return (L("未知"), .secondary)
        }
    }

    /// Representative fallback values for live menu bar preview when a metric has no live reading yet.
    static var previewSamples: [String: Double] { MetricFormat.previewSamples }
}

// MARK: - Color Hex Helpers

extension Color {
    init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count == 7, cleaned.first == "#",
              let value = UInt32(cleaned.dropFirst(), radix: 16) else { return nil }
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }

    func toHex() -> String? {
        guard let cg = NSColor(self).usingColorSpace(.sRGB)?.cgColor,
              let components = cg.components, components.count >= 3 else { return nil }
        let r = Int((min(max(components[0], 0), 1) * 255).rounded())
        let g = Int((min(max(components[1], 0), 1) * 255).rounded())
        let b = Int((min(max(components[2], 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

// MARK: - Font Weight SwiftUI Bridge

extension MenuBarFontWeight {
    var swiftUIWeight: Font.Weight {
        switch self {
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        }
    }
}

// MARK: - Reusable Surface & Pill Components

/// Reusable rounded fill + border background that avoids repeating generic shape/overlay trees.
struct RoundedCardSurface: View {
    let radius: CGFloat
    let fill: Color
    var stroke: Color = .clear
    var lineWidth: CGFloat = 0.75

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(fill)
            .overlay(shape.strokeBorder(stroke, lineWidth: lineWidth))
    }
}

extension View {
    func cardSurface(
        radius: CGFloat = 8,
        fill: Color = Color.primary.opacity(0.035),
        stroke: Color = Color.primary.opacity(0.07),
        lineWidth: CGFloat = 0.75
    ) -> some View {
        background(RoundedCardSurface(radius: radius, fill: fill, stroke: stroke, lineWidth: lineWidth))
    }
}

struct CapsuleSurface: View {
    let fill: Color
    var stroke: Color = .clear
    var lineWidth: CGFloat = 0.75

    var body: some View {
        let shape = Capsule(style: .continuous)
        shape.fill(fill).overlay(shape.strokeBorder(stroke, lineWidth: lineWidth))
    }
}

/// The tab bars and their selection indicators share the same fill and hairline.
struct SegmentSurface: View {
    let radius: CGFloat
    var selected = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isLight = colorScheme == .light
        RoundedCardSurface(
            radius: radius,
            fill: selected
                ? Color(nsColor: .controlBackgroundColor).opacity(isLight ? 0.88 : 0.85)
                : (isLight ? Color.black.opacity(0.06) : Color.primary.opacity(0.055)),
            stroke: isLight
                ? Color.black.opacity(selected ? 0.11 : 0.07)
                : Color.primary.opacity(selected ? 0.10 : 0.06),
            lineWidth: 0.5
        )
    }
}

struct SectionIconBadge: View {
    let icon: String
    var tint: Color = .accentColor
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.54, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .cardSurface(radius: size * 0.29, fill: tint.opacity(0.13), stroke: tint.opacity(0.22), lineWidth: 0.5)
    }
}

/// Concrete card container that seals nested SwiftUI generic view trees before modifiers like `.draggable` / `.transition`.
struct CardBox: View {
    let radius: CGFloat
    let fill: Color
    let stroke: Color
    let lineWidth: CGFloat
    let hPad: CGFloat
    let vPad: CGFloat
    let expandWidth: Bool
    let content: AnyView

    @inline(never)
    init(
        erasedRadius radius: CGFloat = 8,
        fill: Color = Color.primary.opacity(0.035),
        stroke: Color = Color.primary.opacity(0.07),
        lineWidth: CGFloat = 0.75,
        hPad: CGFloat = 0,
        vPad: CGFloat = 0,
        expandWidth: Bool = false,
        content: AnyView
    ) {
        self.radius = radius
        self.fill = fill
        self.stroke = stroke
        self.lineWidth = lineWidth
        self.hPad = hPad
        self.vPad = vPad
        self.expandWidth = expandWidth
        self.content = content
    }

    @inline(__always)
    init<Content: View>(
        radius: CGFloat = 8,
        fill: Color = Color.primary.opacity(0.035),
        stroke: Color = Color.primary.opacity(0.07),
        lineWidth: CGFloat = 0.75,
        hPad: CGFloat = 0,
        vPad: CGFloat = 0,
        expandWidth: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            erasedRadius: radius,
            fill: fill,
            stroke: stroke,
            lineWidth: lineWidth,
            hPad: hPad,
            vPad: vPad,
            expandWidth: expandWidth,
            content: AnyView(content())
        )
    }

    @inline(never)
    var body: some View {
        content
            .frame(maxWidth: expandWidth ? .infinity : nil, alignment: .leading)
            .padding(horizontal: hPad, vertical: vPad)
            .background(RoundedCardSurface(radius: radius, fill: fill, stroke: stroke, lineWidth: lineWidth))
    }
}

struct SurfaceCard: View {
    let padding: CGFloat
    let cornerRadius: CGFloat
    let highlighted: Bool
    let content: AnyView
    @Environment(\.colorScheme) private var colorScheme

    @inline(never)
    fileprivate init(
        erasedPadding padding: CGFloat,
        cornerRadius: CGFloat,
        highlighted: Bool,
        content: AnyView
    ) {
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.highlighted = highlighted
        self.content = content
    }

    @inline(__always)
    init<Content: View>(
        padding: CGFloat = 10,
        cornerRadius: CGFloat = 10,
        highlighted: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.init(erasedPadding: padding, cornerRadius: cornerRadius, highlighted: highlighted, content: AnyView(content()))
    }

    @inline(never)
    var body: some View {
        let isLight = colorScheme == .light
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let strokeStyle: AnyShapeStyle = highlighted
            ? AnyShapeStyle(Color.accentColor.opacity(0.46))
            : AnyShapeStyle(LinearGradient(
                colors: isLight
                    ? [Color.black.opacity(0.08), Color.black.opacity(0.12)]
                    : [Color.white.opacity(0.13), Color.white.opacity(0.06)],
                startPoint: .top,
                endPoint: .bottom
            ))
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                shape.fill(Color(nsColor: .controlBackgroundColor).opacity(isLight ? 0.78 : 0.62))
                    .overlay(shape.strokeBorder(strokeStyle, lineWidth: highlighted ? 1 : 0.75))
            )
    }
}
