import AppKit
import Combine
import SwiftUI

// Select the property wrapper explicitly. The macOS 27 SDK also exports a
// State macro whose implementation isn't bundled with Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>

// Both columns always have the same width. Measure their natural heights at
// that width, avoiding HStack's min/max width probes through each chart.
struct EqualColumnLayout: Layout {
    let gap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let width = proposal.width, width.isFinite else {
            var ideal = CGSize.zero
            for subview in subviews {
                let size = subview.sizeThatFits(.unspecified)
                ideal.width = max(ideal.width, size.width)
                ideal.height = max(ideal.height, size.height)
            }
            return CGSize(width: ideal.width * 2 + gap, height: ideal.height)
        }
        let column = ProposedViewSize(width: max(0, width - gap) / 2, height: nil)
        let height = subviews.reduce(CGFloat.zero) { max($0, $1.sizeThatFits(column).height) }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = max(0, bounds.width - gap) / 2
        let column = ProposedViewSize(width: width, height: bounds.height)
        var origin = bounds.origin
        for subview in subviews {
            subview.place(at: origin, proposal: column)
            origin.x += width + gap
        }
    }
}

/// Tracks active AppKit NSMenu sessions (context menus, popups, submenus) so live
/// telemetry ticks buffer instead of re-evaluating SwiftUI trees mid-menu and
/// dismissing an open menu.
@MainActor
final class MenuTrackingMonitor {
    static let shared = MenuTrackingMonitor()

    private static let endSettleDelay: TimeInterval = 0.14

    let isTrackingSubject = CurrentValueSubject<Bool, Never>(false)
    var isTracking: Bool { isTrackingSubject.value }

    private var activeMenus = Set<ObjectIdentifier>()
    private var endSettleWork: DispatchWorkItem?
    private var deferredWork: [@MainActor () -> Void] = []
    private var keyedDeferredWork: [String: @MainActor () -> Void] = [:]

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] note in
            let id = (note.object as? AnyObject).map(ObjectIdentifier.init)
            let handle: @MainActor () -> Void = {
                guard let self else { return }
                self.endSettleWork?.cancel()
                self.endSettleWork = nil
                if let id { self.activeMenus.insert(id) }
                self.setTracking(true)
            }
            if Thread.isMainThread { MainActor.assumeIsolated(handle) }
            else { DispatchQueue.main.async { MainActor.assumeIsolated(handle) } }
        }
        center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { [weak self] note in
            let menu = note.object as? NSMenu
            let id = menu.map(ObjectIdentifier.init)
            let isRoot = menu?.supermenu == nil
            let handle: @MainActor () -> Void = {
                guard let self else { return }
                if let id {
                    self.activeMenus.remove(id)
                }
                if isRoot {
                    self.activeMenus.removeAll()
                }
                if self.activeMenus.isEmpty {
                    self.scheduleTrackingEnd()
                }
            }
            if Thread.isMainThread { MainActor.assumeIsolated(handle) }
            else { DispatchQueue.main.async { MainActor.assumeIsolated(handle) } }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: nil) { [weak self] _ in
            let handle: @MainActor () -> Void = {
                guard let self, !self.activeMenus.isEmpty || self.isTracking else { return }
                self.activeMenus.removeAll()
                self.scheduleTrackingEnd()
            }
            if Thread.isMainThread { MainActor.assumeIsolated(handle) }
            else { DispatchQueue.main.async { MainActor.assumeIsolated(handle) } }
        }
    }

    func performAfterTracking(key: String? = nil, _ work: @escaping @MainActor () -> Void) {
        if !isTracking {
            work()
        } else if let key {
            keyedDeferredWork[key] = work
        } else {
            deferredWork.append(work)
        }
    }

    private func scheduleTrackingEnd() {
        endSettleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.activeMenus.isEmpty else { return }
                self.endSettleWork = nil
                self.setTracking(false)
            }
        }
        endSettleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.endSettleDelay, execute: work)
    }

    private func setTracking(_ next: Bool) {
        guard next != isTrackingSubject.value else { return }
        isTrackingSubject.send(next)
        if !next {
            if !keyedDeferredWork.isEmpty {
                let keyed = keyedDeferredWork
                keyedDeferredWork.removeAll()
                for work in keyed.values { work() }
            }
            if !deferredWork.isEmpty {
                let pending = deferredWork
                deferredWork.removeAll()
                for work in pending { work() }
            }
        }
    }
}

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
    private var lastScrollEventAt: Double = 0
    private var settleWorkItem: DispatchWorkItem?
    private var activeHover: HoverSlot?
    private var pendingHover: HoverSlot?

    func scrollWillStartLive() {
        inLiveScroll = true
        markScrolling()
    }

    func scrollDidEndLive() {
        inLiveScroll = false
        lastScrollEventAt = ProcessInfo.processInfo.systemUptime
        scheduleSettle(after: Self.settleDelay)
    }

    func scrollBoundsDidChange() {
        markScrolling()
    }

    private func markScrolling() {
        lastScrollEventAt = ProcessInfo.processInfo.systemUptime
        if !isScrolling {
            isScrolling = true
            if let current = activeHover {
                activeHover = nil
                pendingHover = current
                setHoveredImmediate(current.isHovered, false)
            }
            onScrollingChanged?(true)
        }
        if !inLiveScroll, settleWorkItem == nil {
            scheduleSettle(after: Self.settleDelay)
        }
    }

    private func scheduleSettle(after delay: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.settleWorkItem = nil
                guard !self.inLiveScroll else { return }
                let remaining = Self.settleDelay - (ProcessInfo.processInfo.systemUptime - self.lastScrollEventAt)
                if remaining > 0.008 {
                    self.scheduleSettle(after: remaining)
                    return
                }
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
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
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
/// per scroll container, locks horizontal scrolling/scroller style, and optionally saves/restores
/// exact pixel scroll offset without re-rendering SwiftUI on scroll.
private struct ScrollActivityMonitor: NSViewRepresentable {
    let tracker: ScrollRowHoverTracker?
    var savedOffset: (() -> CGFloat)? = nil
    var onOffsetChanged: ((CGFloat) -> Void)? = nil

    final class ProbeView: NSView {
        weak var tracker: ScrollRowHoverTracker?
        var savedOffset: (() -> CGFloat)?
        var onOffsetChanged: ((CGFloat) -> Void)?
        private weak var scrollView: NSScrollView?
        private var startObserver: NSObjectProtocol?
        private var endObserver: NSObjectProtocol?
        private var boundsObserver: NSObjectProtocol?
        private var frameObserver: NSObjectProtocol?
        private var scrollerStyleObserver: NSObjectProtocol?
        private var lastOrigin: NSPoint = .zero
        private var hasOrigin = false
        private var restored = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                attachIfNeeded()
                attemptRestore()
            } else {
                detach()
            }
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            if superview != nil {
                attachIfNeeded()
                if window != nil { attemptRestore() }
            }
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
                    if savedOffset != nil, let doc = sv.documentView {
                        doc.postsFrameChangedNotifications = true
                        frameObserver = nc.addObserver(
                            forName: NSView.frameDidChangeNotification,
                            object: doc,
                            queue: .main
                        ) { [weak self] _ in
                            MainActor.assumeIsolated {
                                guard let self, !self.restored else { return }
                                self.attemptRestore()
                            }
                        }
                    }
                    break
                }
                cursor = current.superview
            }
        }

        private func attemptRestore() {
            guard !restored, let sv = scrollView, let savedOffset else { return }
            let target = savedOffset()
            guard target > 0.5 else { restored = true; return }
            guard let doc = sv.documentView else { return }
            let maxY = doc.bounds.height - sv.contentView.bounds.height
            guard maxY > 0 else { return }
            applyScroll(min(target, maxY), in: sv)
            if maxY + 1 >= target {
                restored = true
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.restored, let sv = self.scrollView,
                          let savedOffset = self.savedOffset, let doc = sv.documentView else { return }
                    let finalMax = max(0, doc.bounds.height - sv.contentView.bounds.height)
                    self.applyScroll(min(savedOffset(), finalMax), in: sv)
                    self.restored = true
                }
            }
        }

        private func applyScroll(_ y: CGFloat, in sv: NSScrollView) {
            let clip = sv.contentView
            if abs(clip.bounds.origin.y - y) > 0.5 || abs(clip.bounds.origin.x) > 0.01 {
                clip.scroll(to: NSPoint(x: 0, y: y))
                sv.reflectScrolledClipView(clip)
            }
        }

        private func handleBoundsChanged() {
            guard let sv = scrollView else { return }
            enforceVerticalLock()
            let origin = sv.contentView.bounds.origin
            if restored, let onOffsetChanged {
                onOffsetChanged(max(0, origin.y))
            }
            guard let tracker else { return }
            if hasOrigin, abs(origin.y - lastOrigin.y) < 0.5 { return }
            lastOrigin = origin
            hasOrigin = true
            tracker.scrollBoundsDidChange()
        }

        func detach() {
            let nc = NotificationCenter.default
            if let obs = startObserver { nc.removeObserver(obs); startObserver = nil }
            if let obs = endObserver { nc.removeObserver(obs); endObserver = nil }
            if let obs = boundsObserver { nc.removeObserver(obs); boundsObserver = nil }
            if let obs = frameObserver { nc.removeObserver(obs); frameObserver = nil }
            if let obs = scrollerStyleObserver { nc.removeObserver(obs); scrollerStyleObserver = nil }
            scrollView = nil
            hasOrigin = false
            restored = false
        }

        deinit { detach() }
    }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView(frame: .zero)
        view.tracker = tracker
        view.savedOffset = savedOffset
        view.onOffsetChanged = onOffsetChanged
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.tracker = tracker
        view.savedOffset = savedOffset
        view.onOffsetChanged = onOffsetChanged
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

@MainActor @inline(never)
private func _stabilizeVerticalScroll(_ content: AnyView) -> AnyView {
    AnyView(content.background(
        ScrollActivityMonitor(tracker: nil)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
    ))
}

@MainActor @inline(never)
private func _trackScrollActivity(
    _ content: AnyView,
    tracker: ScrollRowHoverTracker,
    savedOffset: (() -> CGFloat)?,
    onOffsetChanged: ((CGFloat) -> Void)?
) -> AnyView {
    AnyView(content
        .background(
            ScrollActivityMonitor(tracker: tracker, savedOffset: savedOffset, onOffsetChanged: onOffsetChanged)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        )
        .environment(\.scrollRowHoverTracker, tracker)
        .onDisappear(perform: tracker.reset))
}

@MainActor @inline(never)
private func _onScrollRowHover(
    _ content: AnyView,
    tracker: ScrollRowHoverTracker,
    id: AnyHashable,
    isHovered: Binding<Bool>
) -> AnyView {
    AnyView(content
        .onHover { over in
            tracker.rowHover(id: id, isHovered: isHovered, hovering: over)
        }
        .onDisappear {
            tracker.rowHover(id: id, isHovered: isHovered, hovering: false)
        })
}

@MainActor @inline(never)
private func _onEnvironmentScrollHover(
    _ content: AnyView,
    id: AnyHashable,
    isHovered: Binding<Bool>
) -> AnyView {
    AnyView(content.modifier(EnvironmentScrollHoverModifier(id: id, isHovered: isHovered)))
}

extension AnyView {
    @inline(__always)
    func padding(horizontal: CGFloat, vertical: CGFloat) -> AnyView {
        _erasedPaddingHV(self, horizontal, vertical)
    }

    @inline(__always)
    func padding(horizontal: CGFloat, top: CGFloat = 0, bottom: CGFloat = 0) -> AnyView {
        _erasedPadding(self, top, horizontal, bottom, horizontal)
    }

    @inline(__always)
    func cardSurface(
        radius: CGFloat = 8,
        fill: Color? = nil,
        stroke: Color? = nil,
        lineWidth: CGFloat = 0.75
    ) -> AnyView {
        _cardSurface(self, radius: radius, fill: fill, stroke: stroke, lineWidth: lineWidth)
    }
}

extension View {
    @inline(__always)
    func padding(horizontal: CGFloat, vertical: CGFloat) -> AnyView {
        _erasedPaddingHV(AnyView(self), horizontal, vertical)
    }

    @inline(__always)
    func padding(horizontal: CGFloat, top: CGFloat = 0, bottom: CGFloat = 0) -> AnyView {
        _erasedPadding(AnyView(self), top, horizontal, bottom, horizontal)
    }

    @MainActor @inline(__always)
    func stabilizeVerticalScroll() -> AnyView {
        _stabilizeVerticalScroll(AnyView(self))
    }

    @MainActor @inline(__always)
    func trackScrollActivity(
        _ tracker: ScrollRowHoverTracker,
        savedOffset: (() -> CGFloat)? = nil,
        onOffsetChanged: ((CGFloat) -> Void)? = nil
    ) -> AnyView {
        _trackScrollActivity(AnyView(self), tracker: tracker, savedOffset: savedOffset, onOffsetChanged: onOffsetChanged)
    }

    @MainActor @inline(__always)
    func onScrollRowHover(_ tracker: ScrollRowHoverTracker, id: AnyHashable, isHovered: Binding<Bool>) -> AnyView {
        _onScrollRowHover(AnyView(self), tracker: tracker, id: id, isHovered: isHovered)
    }

    @MainActor @inline(__always)
    func onEnvironmentScrollHover(id: AnyHashable, isHovered: Binding<Bool>) -> AnyView {
        _onEnvironmentScrollHover(AnyView(self), id: id, isHovered: isHovered)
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
    private static let reducedDuration: Double = 0.14
    static let barDuration: Double = 0.28

    static let caTimingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.82, 0.25, 1.0)
    static let caMicroTiming = CAMediaTimingFunction(name: .easeOut)

    private static let reduceMotionFade: Animation = .easeOut(duration: reducedDuration)
    private static let microCurve: Animation = .easeOut(duration: microDuration)
    private static let tactileCurve: Animation = .spring(duration: 0.28, bounce: 0.08)
    private static let standardCurve: Animation = .smooth(duration: standardDuration)
    private static let stageCurve: Animation = .smooth(duration: stageDuration)
    private static let keyboardCurve: Animation = .smooth(duration: keyboardDuration)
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
    static func reorder(reduced: Bool) -> Animation { standard(reduced: reduced) }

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
}

// MARK: - Shared UI State & Cache Helpers

enum CoreKeyExtractor {
    static func sortedCoreIDs(from values: [String: Double]) -> [Int] {
        values.keys.compactMap { key in
            key.hasPrefix("cpu.core.") ? Int(key.dropFirst("cpu.core.".count)) : nil
        }.sorted()
    }
}

struct ScrollSnapshotBuffer {
    static let menuResumeCooldown: TimeInterval = 0.55

    private var isScrolling = false
    private var isMenuTracking = false
    private var isFrozen = false
    private var freezeDeadline: TimeInterval = 0
    private var resumeCooldownUntil: TimeInterval = 0
    private var freezeFlushWork: DispatchWorkItem?
    private var deferred: PanelSnapshot?

    var isLocked: Bool {
        isScrolling || isMenuTracking || (isFrozen && ProcessInfo.processInfo.systemUptime < freezeDeadline)
    }
    var pending: PanelSnapshot? { deferred }

    mutating func setScrolling(_ scrolling: Bool) -> PanelSnapshot? {
        guard isScrolling != scrolling else { return nil }
        isScrolling = scrolling
        return flushIfUnlocked()
    }

    mutating func setMenuTracking(_ tracking: Bool) -> PanelSnapshot? {
        guard isMenuTracking != tracking else { return nil }
        isMenuTracking = tracking
        guard !tracking else { return nil }
        if let flushed = flushIfUnlocked() {
            resumeCooldownUntil = ProcessInfo.processInfo.systemUptime + Self.menuResumeCooldown
            return flushed
        }
        return nil
    }

    mutating func freeze(for duration: TimeInterval, onExpire: @escaping @MainActor () -> Void) {
        guard duration > 0 else { return }
        isFrozen = true
        let now = ProcessInfo.processInfo.systemUptime
        let deadline = now + duration
        if deadline > freezeDeadline { freezeDeadline = deadline }
        let remaining = max(0, freezeDeadline - now)
        freezeFlushWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated { onExpire() }
        }
        freezeFlushWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
    }

    mutating func flushExpiredFreeze() -> PanelSnapshot? {
        guard isFrozen, ProcessInfo.processInfo.systemUptime >= freezeDeadline else { return nil }
        isFrozen = false
        freezeDeadline = 0
        freezeFlushWork?.cancel()
        freezeFlushWork = nil
        return flushIfUnlocked()
    }

    mutating func discardPending() {
        isFrozen = false
        freezeDeadline = 0
        freezeFlushWork?.cancel()
        freezeFlushWork = nil
        deferred = nil
    }

    mutating func patchPending(_ transform: (PanelSnapshot) -> PanelSnapshot?) {
        guard let current = deferred, let updated = transform(current) else { return }
        deferred = updated
    }

    mutating func deliver(_ next: PanelSnapshot) -> PanelSnapshot? {
        if isFrozen && ProcessInfo.processInfo.systemUptime >= freezeDeadline {
            isFrozen = false
            freezeDeadline = 0
            freezeFlushWork?.cancel()
            freezeFlushWork = nil
            deferred = nil
        }
        if isScrolling || isMenuTracking || isFrozen {
            deferred = next
            return nil
        }
        if ProcessInfo.processInfo.systemUptime < resumeCooldownUntil {
            deferred = nil
            return nil
        }
        deferred = nil
        return next
    }

    @MainActor
    mutating func reset() {
        isScrolling = false
        isMenuTracking = MenuTrackingMonitor.shared.isTracking
        isFrozen = false
        freezeDeadline = 0
        resumeCooldownUntil = 0
        freezeFlushWork?.cancel()
        freezeFlushWork = nil
        deferred = nil
    }

    private mutating func flushIfUnlocked() -> PanelSnapshot? {
        guard !isLocked, let pending = deferred else { return nil }
        deferred = nil
        return pending
    }
}

/// AppKit NSScrollView hosting an isolated NSHostingView document so wheel/momentum scrolling
/// moves only the clip rect without triggering SwiftUI layout, hit-testing, or LazyVStack churn.
struct NativeDocumentScrollView: NSViewRepresentable {
    let content: AnyView

    private final class FlippedClipView: NSClipView {
        override var isFlipped: Bool { true }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.contentView = FlippedClipView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.horizontalScrollElasticity = .none
        let document = NSHostingView<AnyView?>(rootView: nil)
        document.sizingOptions = []
        scroll.documentView = document
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let document = scroll.documentView as? NSHostingView<AnyView?> else { return }
        document.rootView = AnyView(PanelGlassRoot(content: content).onGeometryChange(for: CGSize.self) { $0.size } action: { [weak document] size in
            guard let document, document.frame.size != size else { return }
            document.setFrameSize(size)
        })
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        if let document = scroll.documentView as? NSHostingView<AnyView?> {
            document.rootView = nil
            document.needsLayout = true
            document.layoutSubtreeIfNeeded()
        }
        scroll.documentView = nil
    }
}

@MainActor
func releaseTransientUICaches(relieveMemory: Bool = false) {
    ProcessIconCache.shared.clear()
    HistoryTextMetrics.clearCache()
    FontFamilyPicker.releaseTransientCaches()
    TilePreviewFixture.release()
    Killer.clearProtectedCache()
    MenuBarRunner.trimCache(clearThumbnails: true, relieveMemory: relieveMemory)
    CATransaction.flush()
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
    static let cardIDs = ["cpu", "gpu", "memory", "power", "swap", "network", "thermal", "fan", "disk", "battery", "bluetooth"]

    static func card(_ id: String) -> CardMeta {
        switch id {
        case "cpu": return CardMeta(id: id, title: "CPU", subtitle: L("占用率、频率、功耗与单核负载"), icon: "cpu", tint: .blue)
        case "gpu": return CardMeta(id: id, title: "GPU", subtitle: L("占用率、显存、功耗与神经引擎"), icon: "square.grid.3x3.topleft.filled", tint: .purple)
        case "memory": return CardMeta(id: id, title: L("内存"), subtitle: L("已用、固定、压缩内存与压力"), icon: "memorychip", tint: .teal)
        case "swap": return CardMeta(id: id, title: L("交换空间"), subtitle: L("虚拟内存交换"), icon: "arrow.left.arrow.right.square", tint: .indigo)
        case "network": return CardMeta(id: id, title: L("网络"), subtitle: L("上传与下载速率"), icon: "network", tint: .cyan)
        case "thermal": return CardMeta(id: id, title: L("温度与功耗"), subtitle: L("传感器温度与计算功耗"), icon: "thermometer.medium", tint: .orange)
        case "fan": return CardMeta(id: id, title: L("风扇"), subtitle: L("转速（无风扇机型隐藏）"), icon: "fan", tint: .mint)
        case "disk": return CardMeta(id: id, title: L("磁盘"), subtitle: L("可用空间与读写速率"), icon: "internaldrive", tint: .gray)
        case "battery": return CardMeta(id: id, title: L("电池"), subtitle: L("电量、功率与健康度"), icon: "battery.75percent", tint: .green)
        case "bluetooth": return CardMeta(id: id, title: L("蓝牙外设"), subtitle: L("已连接设备电量（无设备时隐藏）"), icon: "dot.radiowaves.left.and.right", tint: .blue)
        case "system": return CardMeta(id: id, title: L("系统摘要"), subtitle: L("芯片、内存、系统版本与运行时间"), icon: "desktopcomputer", tint: .accentColor)
        case "processes": return CardMeta(id: id, title: L("高占用进程"), subtitle: L("占用最高的前 5 个进程"), icon: "list.bullet.rectangle.portrait", tint: .indigo)
        case "ports": return CardMeta(id: id, title: L("本地服务"), subtitle: L("开发监听端口"), icon: "point.3.connected.trianglepath.dotted", tint: .green)
        case "load": return CardMeta(id: id, title: L("负载概览"), subtitle: "", icon: "gauge.with.dots.needle.50percent", tint: .blue)
        case "cooling": return CardMeta(id: id, title: L("散热状态"), subtitle: "", icon: "fan", tint: .mint)
        case "pressure": return CardMeta(id: id, title: L("系统压力"), subtitle: "", icon: "waveform.path.ecg", tint: .orange)
        case "energy": return CardMeta(id: id, title: L("累计耗电"), subtitle: "", icon: "bolt.circle", tint: .green)
        case _ where Config.Panel.Tile.isCustomID(id): return CardMeta(id: id, title: L("自定义指标"), subtitle: "", icon: "square.grid.2x2", tint: .accentColor)
        case "power": return CardMeta(id: id, title: L("功耗"), subtitle: L("适配器输入、整机与计算功耗"), icon: "bolt.fill", tint: .yellow)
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

        var cpuKeys = keys("cpu.usage cpu.usage.s cpu.usage.p cpu.usage.e cpu.user cpu.system cpu.load1 cpu.load5 cpu.load15 cpu.freq cpu.freq.s cpu.freq.p cpu.freq.e cpu.busyMHz cpu.busyMHz.s cpu.busyMHz.p cpu.busyMHz.e cpu.mPct cpu.mPct.s cpu.mPct.p cpu.mPct.e cpu.power")
        if includeCores {
            cpuKeys += (0..<ProcessInfo.processInfo.processorCount).map { "cpu.core.\($0)" }
        }
        let built = [
            MetricGroup(id: "cpu", title: "CPU", icon: "cpu", keys: cpuKeys),
            MetricGroup(id: "gpu", title: L("GPU 与神经引擎"), icon: "square.grid.3x3.topleft.filled",
                        keys: keys("gpu.usage gpu.renderer gpu.tiler gpu.freq gpu.busyMHz gpu.mPct gpu.mem.inUse gpu.mem.alloc gpu.power ane.power")),
            MetricGroup(id: "memory", title: L("内存与交换"), icon: "memorychip",
                        keys: keys("mem.pct mem.used mem.app mem.physicalUsed mem.wired mem.compressed mem.total mem.pressure mem.pressurePct mem.bw swap.used swap.total")),
            MetricGroup(id: "network", title: L("网络"), icon: "network",
                        keys: keys("net.down net.up net.sessionDown net.sessionUp wifi.rate wifi.rssi wifi.snr wifi.noise")),
            MetricGroup(id: "thermal", title: L("温度与功耗"), icon: "thermometer.medium",
                        keys: keys("temp.cpu temp.gpu temp.soc temp.ane thermal.state power.total dram.power")),
            MetricGroup(id: "disk", title: L("磁盘"), icon: "internaldrive",
                        keys: keys("disk.free disk.physicalFree disk.purgeable disk.total disk.io disk.read disk.write disk.smart.health disk.smart.wear disk.smart.temp disk.smart.tbw")),
            MetricGroup(id: "battery", title: L("电池"), icon: "battery.75percent",
                        keys: keys("battery.pct battery.inputPower battery.inputVoltage battery.inputCurrent battery.systemLoad battery.watt battery.voltage battery.adapter battery.state battery.health battery.cycles battery.temp battery.time battery.maxCap battery.designCap")),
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

    static func filteredMetricGroups(
        includeCores: Bool = true,
        allowedKeys: Set<String>? = nil,
        alwaysInclude: String? = nil,
        excluding excludedKey: String? = nil,
        excludeStaticMetadata: Bool = false,
        matching predicate: ((String) -> Bool)? = nil
    ) -> [MetricGroup] {
        func eligible(_ key: String) -> Bool {
            if key.isEmpty || key == excludedKey { return false }
            if !includeCores && key.hasPrefix("cpu.core.") { return false }
            if excludeStaticMetadata && MetricsStore.isStaticMetadataKey(key) { return false }
            return predicate?(key) ?? true
        }
        var groups: [MetricGroup] = []
        var groupedKeys = Set<String>()
        for g in metricGroups(includeCores: includeCores) {
            var keys: [String] = []
            for key in g.keys {
                guard allowedKeys == nil || allowedKeys!.contains(key) || key == alwaysInclude else { continue }
                groupedKeys.insert(key)
                if eligible(key) { keys.append(key) }
            }
            if !keys.isEmpty {
                groups.append(MetricGroup(id: g.id, title: g.title, icon: g.icon, keys: keys))
            }
        }
        var extras: [String] = []
        if let allowedKeys {
            for key in allowedKeys.sorted() where !groupedKeys.contains(key) && eligible(key) {
                extras.append(key)
            }
        }
        if let alwaysInclude, !groupedKeys.contains(alwaysInclude), !extras.contains(alwaysInclude), eligible(alwaysInclude) {
            extras.append(alwaysInclude)
        }
        if !extras.isEmpty {
            groups.append(MetricGroup(id: "other", title: L("其他"), icon: "ellipsis.circle", keys: extras))
        }
        return groups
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

    static func batteryColor(percent: Double) -> Color {
        percent <= 20 ? .red : (percent <= 40 ? .orange : .green)
    }

    static func diskUsageColor(fraction: Double) -> Color {
        fraction >= 0.90 ? .red : (fraction >= 0.80 ? .orange : .secondary)
    }

    static func batteryStateInfo(_ state: Int) -> (label: String, color: Color) {
        switch state {
        case 1: return (L("充电中"), .green)
        case 2: return (L("电源供电"), .blue)
        default: return (L("使用电池"), .orange)
        }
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
    var uiWeight: UIWeight {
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

@inline(never)
func RoundedCardSurface(
    radius: CGFloat,
    fill: Color,
    stroke: Color? = nil,
    lineWidth: CGFloat = 0.75
) -> AnyView {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return AnyView(shape.fill(fill).overlay(shape.strokeBorder(stroke ?? .clear, lineWidth: lineWidth)))
}

@inline(never)
private func _cardSurface(
    _ content: AnyView,
    radius: CGFloat,
    fill: Color?,
    stroke: Color?,
    lineWidth: CGFloat
) -> AnyView {
    let f = fill ?? primaryInk(0.035)
    let s = stroke ?? primaryInk(0.07)
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return AnyView(content.background(shape.fill(f).overlay(shape.strokeBorder(s, lineWidth: lineWidth))))
}

extension View {
    @inline(__always)
    func cardSurface(
        radius: CGFloat = 8,
        fill: Color? = nil,
        stroke: Color? = nil,
        lineWidth: CGFloat = 0.75
    ) -> AnyView {
        _cardSurface(AnyView(self), radius: radius, fill: fill, stroke: stroke, lineWidth: lineWidth)
    }
}

@inline(never)
func CapsuleSurface(
    fill: Color,
    stroke: Color? = nil,
    lineWidth: CGFloat = 0.75
) -> AnyView {
    let shape = Capsule(style: .continuous)
    return AnyView(shape.fill(fill).overlay(shape.strokeBorder(stroke ?? .clear, lineWidth: lineWidth)))
}

/// The tab bars and their selection indicators share the same fill and hairline.
struct SegmentSurface: View {
    let radius: CGFloat
    var selected = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.usesPanelGlass) private var usesGlass

    var body: some View {
        let isLight = colorScheme == .light
        if usesGlass {
            AnyView(Color.clear)
                .controlSurface(radius: radius, tint: selected ? accentInk(0.20) : nil, interactive: false)
                .allowsHitTesting(false)
        } else {
            original(isLight: isLight)
        }
    }

    private func original(isLight: Bool) -> AnyView {
        RoundedCardSurface(
            radius: radius,
            fill: selected
                ? Color(nsColor: .controlBackgroundColor).opacity(isLight ? 0.88 : 0.85)
                : (isLight ? Color.black.opacity(0.06) : primaryInk(0.055)),
            stroke: isLight
                ? Color.black.opacity(selected ? 0.11 : 0.07)
                : primaryInk(selected ? 0.10 : 0.06),
            lineWidth: 0.5
        )
    }
}

@inline(never)
func SectionIconBadge(icon: String, tint: Color = .accentColor, size: CGFloat = 20) -> AnyView {
    uiIcon(icon, size: size * 0.54, weight: .semibold, color: tint)
        .erasedFrame(width: size, height: size)
        .cardSurface(radius: size * 0.29, fill: tint.opacity(0.13), stroke: tint.opacity(0.22), lineWidth: 0.5)
}

@inline(never)
func CardBox(
    erasedRadius radius: CGFloat = 8,
    fill: Color? = nil,
    stroke: Color? = nil,
    lineWidth: CGFloat = 0.75,
    hPad: CGFloat = 0,
    vPad: CGFloat = 0,
    expandWidth: Bool = false,
    content: AnyView
) -> AnyView {
    let sized = expandWidth ? content.erasedFlexFrame(maxWidth: .infinity, alignment: .leading) : content
    let padded = (hPad == 0 && vPad == 0) ? sized : sized.padding(horizontal: hPad, vertical: vPad)
    return AnyView(padded.background(GlassCardBackground(
        radius: radius, fill: fill ?? primaryInk(0.035), stroke: stroke ?? primaryInk(0.07), lineWidth: lineWidth
    )))
}

@inline(__always)
func CardBox(
    radius: CGFloat = 8,
    fill: Color? = nil,
    stroke: Color? = nil,
    lineWidth: CGFloat = 0.75,
    hPad: CGFloat = 0,
    vPad: CGFloat = 0,
    expandWidth: Bool = false,
    @ErasedViewBuilder content: () -> AnyView
) -> AnyView {
    CardBox(
        erasedRadius: radius,
        fill: fill,
        stroke: stroke,
        lineWidth: lineWidth,
        hPad: hPad,
        vPad: vPad,
        expandWidth: expandWidth,
        content: content()
    )
}

struct SurfaceCard: View {
    let padding: CGFloat
    let cornerRadius: CGFloat
    let highlighted: Bool
    let content: AnyView
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.usesPanelGlass) private var usesGlass

    // Stretch the straight edges of the standard card instead of rasterizing
    // a full-height gradient for every intermediate disclosure height.
    private static let lightBorder = renderBorder(isLight: true)
    private static let darkBorder = renderBorder(isLight: false)

    private static func borderStyle(isLight: Bool) -> LinearGradient {
        LinearGradient(
            colors: isLight
                ? [Color.black.opacity(0.08), Color.black.opacity(0.12)]
                : [Color.white.opacity(0.13), Color.white.opacity(0.06)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private static func renderBorder(isLight: Bool) -> Image? {
        let renderer = ImageRenderer(content:
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(borderStyle(isLight: isLight), lineWidth: 0.75)
                .frame(width: 40, height: 160)
        )
        renderer.scale = 2
        guard let image = renderer.cgImage else { return nil }
        return Image(decorative: image, scale: renderer.scale)
            .resizable(capInsets: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
    }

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

    init(
        padding: CGFloat = 10,
        cornerRadius: CGFloat = 10,
        highlighted: Bool = false,
        @ErasedViewBuilder content: () -> AnyView
    ) {
        self.init(erasedPadding: padding, cornerRadius: cornerRadius, highlighted: highlighted, content: content())
    }

    @inline(never)
    var body: AnyView {
        let isLight = colorScheme == .light
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let base = content.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
        let fill = Color(nsColor: .controlBackgroundColor).opacity(isLight ? 0.78 : 0.62)
        if usesGlass {
            return AnyView(base.background(GlassCardBackground(
                radius: cornerRadius, fill: fill,
                stroke: highlighted ? accentInk(0.46) : primaryInk(0.08), lineWidth: highlighted ? 1 : 0.5
            )))
        }
        return AnyView(base.background(
            shape.fill(fill).overlay {
                if highlighted {
                    shape.strokeBorder(accentInk(0.46), lineWidth: 1)
                } else if cornerRadius == 10, let border = isLight ? Self.lightBorder : Self.darkBorder {
                    border
                } else {
                    shape.strokeBorder(Self.borderStyle(isLight: isLight), lineWidth: 0.75)
                }
            }
        ))
    }
}
