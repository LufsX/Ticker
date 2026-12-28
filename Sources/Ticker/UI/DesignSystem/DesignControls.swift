import AppKit
import QuartzCore
import SwiftUI

func cleanNumberString(_ value: Double, decimals: Int = 3) -> String {
    guard value.isFinite else { return "0" }
    let d = max(0, decimals)
    let scale = d == 3 ? 1000.0 : (d == 2 ? 100.0 : (d == 1 ? 10.0 : pow(10.0, Double(d))))
    let rounded = (value * scale).rounded() / scale
    if let intVal = Int(exactly: rounded) { return String(intVal) }
    var text = String(format: "%.*f", d, rounded)
    if text.contains(".") {
        while text.last == "0" { text.removeLast() }
        if text.last == "." { text.removeLast() }
    }
    return text
}

struct DoubleTextField: View {
    let placeholder: String
    @Binding var value: Double
    var width: CGFloat = 64

    @ViewState private var rawText: String?
    @FocusState private var focused: Bool

    @inline(never)
    var body: AnyView {
        AnyView(TextField(placeholder, text: Binding(
            get: {
                if let rawText {
                    if focused || Double(rawText.trimmingCharacters(in: .whitespaces)) == value {
                        return rawText
                    }
                }
                return cleanNumberString(value)
            },
            set: { next in
                rawText = next
                let trimmed = next.trimmingCharacters(in: .whitespaces)
                if let parsed = Double(trimmed), parsed.isFinite, value != parsed {
                    value = parsed
                }
            }
        ))
        .focused($focused)
        .onChange(of: focused) { _, isFocused in
            if !isFocused { rawText = nil }
        }
        .tickerTextField()
        .frame(width: width)
        .monospacedDigit())
    }
}

struct OptionalDoubleTextField: View {
    let placeholder: String
    @Binding var value: Double?
    var width: CGFloat = 54

    @ViewState private var rawText: String?
    @FocusState private var focused: Bool

    @inline(never)
    var body: AnyView {
        AnyView(TextField(placeholder, text: Binding(
            get: {
                if let rawText, focused { return rawText }
                guard let value, value.isFinite else { return "" }
                return cleanNumberString(value)
            },
            set: { next in
                rawText = next
                let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    if value != nil { value = nil }
                } else if let parsed = Double(trimmed), parsed.isFinite, value != parsed {
                    value = parsed
                }
            }
        ))
        .focused($focused)
        .onChange(of: focused) { _, isFocused in
            if !isFocused { rawText = nil }
        }
        .tickerTextField()
        .frame(width: width)
        .monospacedDigit())
    }
}

struct ChoiceChipStrip: View {
    let choices: [(id: String, title: String)]
    @Binding var selection: String
    var compact: Bool = false
    var animate: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        erasedHStack(spacing: compact ? 4 : 5) {
            ForEach(choices, id: \.id) { choice in
                FilterChipButton(title: choice.title, active: selection == choice.id, compact: compact) {
                    if animate {
                        withAnimation(PanelMotion.quick(reduced: reduced)) { selection = choice.id }
                    } else {
                        selection = choice.id
                    }
                }
            }
        }
        .glassControlGroup()
    }
}

@inline(never)
private func _formRow(
    _ label: String,
    width: CGFloat,
    spacing: CGFloat,
    primary: Bool,
    alignment: UIVAlign,
    labelTopPadding: CGFloat,
    content: AnyView
) -> AnyView {
    erasedHStack(alignment: alignment, spacing: spacing) {
        uiText(label, size: primary ? 12 : 11.5, style: primary ? .primary : .secondary)
            .erasedFrame(width: width, alignment: .leading)
            .erasedPadding(.top, labelTopPadding)
        content
    }
}

@inline(__always)
func FormRow(
    _ label: String,
    width: CGFloat,
    spacing: CGFloat = 8,
    primary: Bool = false,
    alignment: UIVAlign = .center,
    labelTopPadding: CGFloat = 0,
    @ErasedViewBuilder content: () -> AnyView
) -> AnyView {
    _formRow(
        label,
        width: width,
        spacing: spacing,
        primary: primary,
        alignment: alignment,
        labelTopPadding: labelTopPadding,
        content: content()
    )
}

@inline(never)
func SwitchRow(
    title: String,
    detail: String? = nil,
    isOn: Binding<Bool>,
    mini: Bool = false
) -> AnyView {
    erasedHStack(alignment: .center, spacing: mini ? 8 : 12) {
        erasedVStack(alignment: .leading, spacing: 1) {
            uiText(title, size: mini ? 11.5 : 12)
            if let detail, !detail.isEmpty {
                uiCaption(detail, small: mini, style: .secondary)
            }
        }
        Spacer(minLength: mini ? 4 : 8)
        SettingsSwitch(isOn: isOn, mini: mini, accessibilityLabel: title)
    }
}

struct TickerButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var tint: Color = .accentColor
    var destructive: Bool = false
    var mini: Bool = false

    @inline(never)
    func makeBody(configuration: Configuration) -> AnyView {
        AnyView(BodyView(
            configuration: configuration,
            prominent: prominent,
            tint: destructive ? .red : tint,
            destructive: destructive,
            mini: mini
        ))
    }

    private struct BodyView: View {
        let configuration: Configuration
        let prominent: Bool
        let tint: Color
        let destructive: Bool
        let mini: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduced
        @ViewState private var hovered = false

        @inline(never)
        var body: AnyView {
            let pressed = configuration.isPressed
            let fg: Color = {
                if prominent { return isEnabled ? .white : Color.secondary.opacity(0.6) }
                if !isEnabled { return Color.secondary.opacity(0.5) }
                return destructive ? .red : .primary
            }()
            let bg: Color = {
                if prominent {
                    return isEnabled
                        ? tint.opacity(pressed ? 0.8 : (hovered ? 0.92 : 1.0))
                        : primaryInk(0.065)
                }
                if !isEnabled { return primaryInk(0.04) }
                if destructive { return Color.red.opacity(pressed ? 0.16 : (hovered ? 0.11 : 0.05)) }
                return Color(nsColor: .controlBackgroundColor).opacity(pressed ? 0.72 : (hovered ? 0.96 : 0.82))
            }()
            let stroke: Color = {
                if prominent { return isEnabled ? Color.white.opacity(0.18) : primaryInk(0.08) }
                if !isEnabled { return primaryInk(0.06) }
                if destructive { return Color.red.opacity(hovered ? 0.35 : 0.2) }
                return primaryInk(hovered ? 0.2 : 0.12)
            }()

            return configuration.label
                .font(.system(size: mini ? 10.5 : 11, weight: prominent ? .semibold : .medium))
                .lineLimit(1)
                .erasedFixedSize(horizontal: true, vertical: false)
                .foregroundStyle(fg)
                .erasedPadding(.horizontal, mini ? 7 : 8.5)
                .erasedFrame(height: mini ? 19 : 22)
                .controlSurface(radius: mini ? 5 : 5.5, fill: bg, stroke: stroke,
                                tint: prominent || destructive ? bg : nil)
                .scaleEffect(pressed && isEnabled && !reduced ? 0.97 : 1.0)
                .erasedMotion(.micro, reduced: reduced, value: (hovered ? 2 : 0) | (pressed ? 1 : 0))
                .erasedOnHover { hovered = $0 }
        }
    }
}

@inline(never)
func ActionButton(
    title: String,
    icon: String? = nil,
    prominent: Bool = false,
    mini: Bool = false,
    destructive: Bool = false,
    action: @escaping () -> Void
) -> AnyView {
    let role: ButtonRole? = destructive ? .destructive : nil
    let label = icon.map { AnyView(Label(title, systemImage: $0)) } ?? AnyView(Text(title))
    return AnyView(Button(role: role, action: action) { label }
        .buttonStyle(TickerButtonStyle(prominent: prominent, destructive: destructive, mini: mini)))
}

struct CopyActionButton: View {
    let title: String
    var mini: Bool = false
    let text: () -> String

    @ViewState private var copied = false
    @ViewState private var resetTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        Button(action: performCopy) {
            erasedHStack(spacing: mini ? 3.5 : 4.5) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(copied ? Color.green : Color.primary)
                    .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                Text(copied ? L("已复制") : title)
                    .contentTransition(reduced ? .identity : .numericText())
            }
        }
        .buttonStyle(TickerButtonStyle(mini: mini))
        .erasedMotion(.quick, reduced: reduced, value: copied)
        .erasedOnDisappear { resetTask?.cancel() }
    }

    @inline(never)
    private func performCopy() {
        let value = text()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        withAnimation(PanelMotion.quick(reduced: reduced)) {
            copied = true
        }
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(PanelMotion.quick(reduced: reduced)) {
                copied = false
            }
        }
    }
}

@inline(never)
func StatusPill(
    text: String,
    color: Color = .secondary,
    filled: Bool = false,
    compact: Bool = false
) -> AnyView {
    uiText(text, size: 10, weight: .medium, color: filled ? .white : color, monospacedDigit: true, lineLimit: 1, minScale: compact ? 0.8 : 1)
        .erasedFixedSize(horizontal: !compact, vertical: false)
        .padding(horizontal: 6.5, vertical: 2)
        .erasedCapsuleSurface(
            fill: filled ? color : color.opacity(0.13),
            stroke: color.opacity(filled ? 0 : 0.24),
            lineWidth: 0.5
        )
}

struct TactilePressStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    func makeBody(configuration: Configuration) -> AnyView {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduced ? scale : 1.0)
            .erasedMotion(.micro, reduced: reduced, value: configuration.isPressed)
    }
}

struct FilterChipButton: View {
    let title: String
    var icon: String? = nil
    let active: Bool
    var compact: Bool = false
    let action: () -> Void
    @ViewState private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        let fg: Color = active ? .accentColor : (hovered ? .primary : .secondary)
        return erasedTactileButton(scale: 0.965, action: action) {
            erasedHStack(spacing: compact ? 3 : 4) {
                if let icon {
                    uiIcon(icon, size: compact ? 9.5 : 10, weight: .semibold, color: fg)
                }
                uiText(title, size: compact ? 11 : 11.5, weight: active ? .semibold : .medium, color: fg, lineLimit: 1)
            }
            .erasedFixedSize(horizontal: true, vertical: false)
            .padding(horizontal: compact ? 6.5 : 8, vertical: compact ? 3.5 : 4)
            .controlSurface(
                fill: active ? accentInk(hovered ? 0.19 : 0.14) : primaryInk(hovered ? 0.085 : 0.045),
                stroke: active ? accentInk(0.4) : primaryInk(hovered ? 0.14 : 0.08),
                tint: active ? accentInk(0.18) : nil
            )
            .erasedMotion(.micro, reduced: reduced, value: (active ? 2 : 0) | (hovered ? 1 : 0))
        }
        .erasedOnHover { hovered = $0 }
    }
}

@inline(never)
func EmptyStateView(
    icon: String,
    title: String,
    detail: String? = nil,
    actionTitle: String? = nil,
    action: (() -> Void)? = nil
) -> AnyView {
    let iconBadge = AnyView(uiIcon(icon, size: 20, style: .secondary)
        .erasedFrame(width: 44, height: 44)
        .background(primaryInk(0.05), in: Circle())
        .overlay(Circle().strokeBorder(primaryInk(0.07), lineWidth: 0.75)))
    return erasedVStack(spacing: 8) {
        iconBadge
        uiText(title, size: 13, weight: .medium, color: primaryInk(0.82))
        if let detail, !detail.isEmpty {
            uiCaption(detail, style: .secondary)
                .multilineTextAlignment(.center)
        }
        if let actionTitle, let action {
            ActionButton(title: actionTitle, prominent: true, action: action)
                .erasedPadding(.top, 2)
        }
    }
    .erasedFlexFrame(maxWidth: .infinity)
    .padding(horizontal: 16, vertical: 28)
}

private struct DisclosureClipShape: Shape {
    var animatableData: CGFloat

    func path(in rect: CGRect) -> Path {
        let outset: CGFloat = animatableData >= 1 ? 24 : 0
        return Path(rect.insetBy(dx: -24, dy: -outset))
    }
}

struct StagedDisclosure: View {
    private final class ContentCache {
        var last: AnyView?
    }

    let isExpanded: Bool
    let freezeOnCollapse: Bool
    let content: () -> AnyView
    @ViewState private var mounted: Bool
    @ViewState private var revealed: Bool
    @ViewState private var animationGen = 0
    @ViewState private var cache: ContentCache?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    fileprivate init(erasedIsExpanded isExpanded: Bool, freezeOnCollapse: Bool = false, content: @escaping () -> AnyView) {
        self.isExpanded = isExpanded
        self.freezeOnCollapse = freezeOnCollapse
        self.content = content
        _mounted = State(initialValue: isExpanded)
        _revealed = State(initialValue: isExpanded)
        _cache = State(initialValue: nil)
    }

    init(isExpanded: Bool, freezeOnCollapse: Bool = false, @ErasedViewBuilder content: @escaping () -> AnyView) {
        self.init(erasedIsExpanded: isExpanded, freezeOnCollapse: freezeOnCollapse, content: content)
    }

    private func unmountImmediately() {
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            revealed = false
            mounted = false
            if freezeOnCollapse { cache = nil }
        }
    }

    @inline(never)
    var body: AnyView {
        let activeContent: AnyView?
        if mounted {
            if !freezeOnCollapse {
                activeContent = content()
            } else if isExpanded {
                let next = content()
                cache?.last = next
                activeContent = next
            } else {
                activeContent = cache?.last
            }
        } else {
            activeContent = nil
        }

        return AnyView(VStack(alignment: .leading, spacing: 0) {
            if let activeContent {
                // Lay out the form at its natural height. SwiftUI interpolates the
                // clip and sibling positions without remeasuring it on each frame.
                activeContent
                    .fixedSize(horizontal: false, vertical: true)
                    .geometryGroup()
                    .opacity(revealed ? 1 : 0)
                    .offset(y: (!reduced && !revealed) ? -6 : 0)
                    .frame(height: revealed ? nil : 0, alignment: .topLeading)
                    .clipShape(DisclosureClipShape(animatableData: revealed ? 1 : 0))
                    .allowsHitTesting(revealed)
                    .onAppear {
                        if freezeOnCollapse && isExpanded && cache == nil {
                            let box = ContentCache()
                            box.last = activeContent
                            cache = box
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onChange(of: isExpanded) { _, expanded in
            animationGen &+= 1
            let gen = animationGen
            if expanded {
                func reveal() {
                    guard animationGen == gen else { return }
                    withAnimation(PanelMotion.standard(reduced: reduced)) { revealed = true }
                }
                if mounted {
                    if freezeOnCollapse && cache == nil { cache = ContentCache() }
                    reveal()
                } else {
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        if freezeOnCollapse { cache = ContentCache() }
                        mounted = true
                    }
                    DispatchQueue.main.async { reveal() }
                }
            } else if mounted {
                guard revealed, (!freezeOnCollapse || cache?.last != nil) else {
                    unmountImmediately()
                    return
                }
                withAnimation(PanelMotion.standard(reduced: reduced), completionCriteria: .logicallyComplete) {
                    revealed = false
                } completion: {
                    if animationGen == gen && !revealed {
                        unmountImmediately()
                    }
                }
            }
        })
    }
}

struct SmoothSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    @ViewState private var hovered = false
    @GestureState private var dragging = false
    @Environment(\.usesPanelGlass) private var usesGlass
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(GeometryReader { geo in
            let span = max(0.0001, range.upperBound - range.lowerBound)
            let fraction = min(max((value - range.lowerBound) / span, 0), 1)
            let knob: CGFloat = usesGlass ? 20 : 12
            let travel = max(1, geo.size.width - knob)
            let active = hovered || dragging
            let positionAnimation = dragging || reduced ? nil : PanelMotion.tactile(reduced: reduced)
            let updateValue: (CGFloat) -> Void = { x in
                let progress = min(max((x - knob / 2) / travel, 0), 1)
                let snapped = range.lowerBound + (progress * span / step).rounded() * step
                value = min(range.upperBound, max(range.lowerBound, snapped))
            }
            erasedZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(primaryInk(0.11))
                    .frame(height: 4)
                Capsule(style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: max(4, fraction * travel + knob / 2), height: 4)
                    .animation(positionAnimation, value: fraction)
                thumb(active: active)
                    .frame(width: knob, height: usesGlass ? 14 : knob)
                    .scaleEffect(active && !reduced ? 1.14 : 1.0)
                    .animation(PanelMotion.tactile(reduced: reduced), value: active)
                    .offset(x: fraction * travel)
                    .animation(positionAnimation, value: fraction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragging) { drag, started, _ in
                        if abs(drag.translation.width) > 2 { started = true }
                    }
                    .onChanged { drag in
                        // Wait for a drag before moving the thumb without animation.
                        if dragging || abs(drag.translation.width) > 2 { updateValue(drag.location.x) }
                    }
                    .onEnded { updateValue($0.location.x) }
            )
        }
        .frame(height: 18))
    }

    @ViewBuilder private func thumb(active: Bool) -> some View {
        if usesGlass {
            AnyView(Color.clear)
                .controlSurface(stroke: primaryInk(0.14), lineWidth: 0.5,
                                tint: active ? accentInk(0.20) : Color(nsColor: .controlBackgroundColor).opacity(0.58))
                .allowsHitTesting(false)
        } else {
            Circle()
                .fill(Color.white)
                .shadow(color: .black.opacity(active ? 0.28 : 0.2), radius: active ? 2 : 1.5, y: 0.5)
                .overlay(Circle().strokeBorder(Color.black.opacity(0.14), lineWidth: 0.5))
        }
    }
}

@inline(never)
func IssueBanner(
    message: String,
    actionTitle: String? = nil,
    action: (() -> Void)? = nil
) -> AnyView {
    erasedHStack(spacing: 8) {
        uiIcon("exclamationmark.triangle.fill", size: 12, color: .orange)
        uiCaption(message, style: .primary, lineLimit: 2)
        Spacer(minLength: 4)
        if let actionTitle, let action {
            ActionButton(title: actionTitle, mini: true, action: action)
        }
    }
    .padding(horizontal: 10, vertical: 7)
    .cardSurface(radius: 8, fill: Color.orange.opacity(0.11), stroke: Color.orange.opacity(0.28))
}

@inline(never)
func issueBannerDisclosure(
    issue: String?,
    hidden: Bool,
    hPad: CGFloat,
    topPad: CGFloat,
    onOpenSettings: @escaping () -> Void
) -> AnyView {
    let activeIssue = (!hidden && !(issue?.isEmpty ?? true)) ? issue : nil
    return AnyView(StagedDisclosure(isExpanded: activeIssue != nil, freezeOnCollapse: true) {
        if let message = activeIssue {
            IssueBanner(message: message, actionTitle: L("查看设置"), action: onOpenSettings)
                .padding(horizontal: hPad, top: topPad)
        }
    })
}

/// AppKit CALayer-backed page deck that hosts each page in an isolated NSHostingView.
/// Transitions animate pure GPU layer opacity + transform without SwiftUI AttributeGraph
/// re-evaluation or RenderBox re-rasterization across complex ScrollView/Tile hierarchies.
@MainActor
final class LayerSlotDeckView: NSView {
    private final class SlotView: NSView {
        var isInteractive = true
        var lastKey: AnyHashable?
        var pendingEvict: ((AnyHashable) -> Void)?
        let hostingView: NSHostingView<AnyView?>

        override var isFlipped: Bool { true }

        init(frame: NSRect, hostingView: NSHostingView<AnyView?>) {
            self.hostingView = hostingView
            hostingView.frame = NSRect(origin: .zero, size: frame.size)
            hostingView.autoresizingMask = [.width, .height]
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = false
            addSubview(hostingView)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? {
            isInteractive ? super.hitTest(point) : nil
        }

        override func layout() {
            super.layout()
            if hostingView.frame != bounds {
                hostingView.frame = bounds
            }
        }

        func teardown() {
            layer?.removeAllAnimations()
            hostingView.rootView = nil
            hostingView.needsLayout = true
            hostingView.layoutSubtreeIfNeeded()
            hostingView.removeFromSuperview()
            removeFromSuperview()
        }
    }

    private var slots: [AnyHashable: SlotView] = [:]
    private var currentID: AnyHashable?
    private var transitionToken = 0

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityChildren() -> [Any]? {
        guard let currentID, let active = slots[currentID] else { return [] }
        return NSAccessibility.unignoredChildrenForOnlyChild(from: active)
    }

    override func layout() {
        super.layout()
        // Only resize visible slots; hidden pages catch up lazily if revisited.
        for slot in slots.values where !slot.isHidden {
            if slot.frame != bounds {
                slot.frame = bounds
            }
        }
    }

    @inline(never)
    func apply(
        id: AnyHashable,
        key: AnyHashable,
        direction: Int,
        vertical: Bool,
        slideDistance: CGFloat,
        duration: CFTimeInterval,
        keepWarm: @escaping (AnyHashable) -> Bool = { _ in true },
        onEvict: ((AnyHashable) -> Void)? = nil,
        makeContent: () -> AnyView
    ) {
        let nextSlot: SlotView
        if let existing = slots[id] {
            nextSlot = existing
            if existing.lastKey != key {
                existing.lastKey = key
                existing.hostingView.rootView = AnyView(PanelGlassRoot(content: makeContent()))
            }
        } else {
            let host = NSHostingView<AnyView?>(rootView: AnyView(PanelGlassRoot(content: makeContent())))
            host.sizingOptions = []
            let created = SlotView(frame: bounds, hostingView: host)
            created.lastKey = key
            created.layer?.opacity = 0
            addSubview(created)
            slots[id] = created
            nextSlot = created
        }

        activateSlot(
            nextSlot,
            id: id,
            direction: direction,
            vertical: vertical,
            slideDistance: slideDistance,
            duration: duration,
            keepWarm: keepWarm,
            onEvict: onEvict
        )
    }

    @inline(never)
    private func activateSlot(
        _ nextSlot: SlotView,
        id: AnyHashable,
        direction: Int,
        vertical: Bool,
        slideDistance: CGFloat,
        duration: CFTimeInterval,
        keepWarm: @escaping (AnyHashable) -> Bool,
        onEvict: ((AnyHashable) -> Void)?
    ) {
        if nextSlot.frame != bounds {
            nextSlot.frame = bounds
        }

        guard let prev = currentID else {
            currentID = id
            nextSlot.isHidden = false
            nextSlot.isInteractive = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            nextSlot.layer?.zPosition = 1
            nextSlot.layer?.opacity = 1
            nextSlot.layer?.transform = CATransform3DIdentity
            CATransaction.commit()
            return
        }

        guard prev != id else { return }

        let prevSlot = slots[prev]
        if let prevSlot, let fr = window?.firstResponder as? NSView {
            let fieldDelegate = (fr as? NSTextView)?.delegate as? NSView
            if fr.isDescendant(of: prevSlot) || (fieldDelegate?.isDescendant(of: prevSlot) == true) {
                window?.makeFirstResponder(nil)
            }
        }

        currentID = id
        transitionToken &+= 1
        let token = transitionToken

        let wasVisible = !nextSlot.isHidden && nextSlot.layer?.animation(forKey: "layerDeck.opacity") != nil
        nextSlot.pendingEvict = nil
        nextSlot.isHidden = false
        nextSlot.isInteractive = true
        for (otherID, slot) in slots where otherID != id {
            slot.isInteractive = false
        }
        if let prevSlot {
            prevSlot.pendingEvict = keepWarm(prev) ? nil : onEvict
        }
        if NSWorkspace.shared.isVoiceOverEnabled {
            NSAccessibility.post(element: self, notification: .layoutChanged)
        }

        guard window != nil else {
            finishInactiveSlots(active: id, keepWarm: keepWarm, onEvict: onEvict, asyncEvict: true)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            nextSlot.layer?.removeAllAnimations()
            nextSlot.layer?.zPosition = 1
            nextSlot.layer?.opacity = 1
            nextSlot.layer?.transform = CATransform3DIdentity
            CATransaction.commit()
            return
        }

        let dir: CGFloat = direction >= 0 ? 1 : -1
        let inTx: CGFloat = vertical ? 0 : (dir * slideDistance)
        let inTy: CGFloat = vertical ? slideDistance : 0
        let outTx: CGFloat = vertical ? 0 : (-dir * slideDistance * 0.5)
        let outTy: CGFloat = vertical ? -slideDistance : 0

        let inStartTransform = CATransform3DMakeTranslation(inTx, inTy, 0)
        let outEndTransform = CATransform3DMakeTranslation(outTx, outTy, 0)

        let nextPres = wasVisible ? nextSlot.layer?.presentation() : nil
        let nextFromOpacity: Float = nextPres?.opacity ?? 0
        let nextFromTransform = nextPres?.transform ?? inStartTransform

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.transitionToken == token, let active = self.currentID else { return }
                self.finishInactiveSlots(active: active, keepWarm: keepWarm, onEvict: onEvict)
            }
        }

        if let layer = nextSlot.layer {
            layer.removeAllAnimations()
            layer.zPosition = 1
            layer.opacity = 1
            layer.transform = CATransform3DIdentity
            Self.addAnimation(to: layer, keyPath: "opacity", from: nextFromOpacity, to: Float(1), duration: duration)
            if slideDistance > 0 || !CATransform3DEqualToTransform(nextFromTransform, CATransform3DIdentity) {
                Self.addAnimation(to: layer, keyPath: "transform", from: nextFromTransform, to: CATransform3DIdentity, duration: duration)
            }
        }

        if let prevSlot, !prevSlot.isHidden, let layer = prevSlot.layer {
            let prevPres = layer.presentation()
            let prevFromOpacity = prevPres?.opacity ?? layer.opacity
            let prevFromTransform = prevPres?.transform ?? layer.transform
            layer.removeAllAnimations()
            layer.zPosition = 0
            layer.opacity = 0
            layer.transform = outEndTransform
            Self.addAnimation(to: layer, keyPath: "opacity", from: prevFromOpacity, to: Float(0), duration: duration)
            if slideDistance > 0 || !CATransform3DEqualToTransform(prevFromTransform, outEndTransform) {
                Self.addAnimation(to: layer, keyPath: "transform", from: prevFromTransform, to: outEndTransform, duration: duration)
            }
        }

        for (otherID, slot) in slots where otherID != id && otherID != prev {
            if keepWarm(otherID) {
                if !slot.isHidden {
                    slot.layer?.removeAllAnimations()
                    slot.layer?.zPosition = 0
                    slot.layer?.opacity = 0
                    slot.layer?.transform = CATransform3DIdentity
                    slot.isHidden = true
                }
            } else {
                slot.pendingEvict = nil
                slot.teardown()
                slots.removeValue(forKey: otherID)
                if let onEvict {
                    DispatchQueue.main.async { onEvict(otherID) }
                }
            }
        }

        CATransaction.commit()
    }

    private func finishInactiveSlots(
        active: AnyHashable,
        keepWarm: (AnyHashable) -> Bool,
        onEvict: ((AnyHashable) -> Void)?,
        asyncEvict: Bool = false
    ) {
        let inactiveIDs = slots.keys.filter { $0 != active }
        for otherID in inactiveIDs {
            guard let slot = slots[otherID] else { continue }
            if keepWarm(otherID) {
                slot.pendingEvict = nil
                slot.layer?.removeAllAnimations()
                slot.layer?.zPosition = 0
                slot.layer?.opacity = 0
                slot.layer?.transform = CATransform3DIdentity
                slot.isHidden = true
            } else {
                let evict = slot.pendingEvict ?? onEvict
                slot.pendingEvict = nil
                slot.teardown()
                slots.removeValue(forKey: otherID)
                if let evict {
                    if asyncEvict {
                        DispatchQueue.main.async { evict(otherID) }
                    } else {
                        evict(otherID)
                    }
                }
            }
        }
    }

    func evictInactiveSlots(onEvict: ((AnyHashable) -> Void)? = nil) {
        guard let active = currentID else { return }
        finishInactiveSlots(active: active, keepWarm: { _ in false }, onEvict: onEvict, asyncEvict: true)
    }

    private static func addAnimation(to layer: CALayer, keyPath: String, from: Any, to: Any, duration: CFTimeInterval) {
        let anim = CABasicAnimation(keyPath: keyPath)
        anim.fromValue = from
        anim.toValue = to
        anim.duration = duration
        anim.timingFunction = PanelMotion.caTimingFunction
        anim.fillMode = .backwards
        layer.add(anim, forKey: "layerDeck.\(keyPath)")
    }

    func teardownAll() {
        transitionToken &+= 1
        var deferredEvictions: [(AnyHashable, (AnyHashable) -> Void)] = []
        for (id, slot) in slots {
            if let evict = slot.pendingEvict {
                deferredEvictions.append((id, evict))
                slot.pendingEvict = nil
            }
            slot.teardown()
        }
        slots.removeAll()
        currentID = nil
        if !deferredEvictions.isEmpty {
            DispatchQueue.main.async {
                for (id, evict) in deferredEvictions { evict(id) }
            }
        }
    }
}
