import AppKit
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

    @State private var rawText: String?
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
        .textFieldStyle(.roundedBorder)
        .frame(width: width)
        .monospacedDigit())
    }
}

struct OptionalDoubleTextField: View {
    let placeholder: String
    @Binding var value: Double?
    var width: CGFloat = 54

    @State private var rawText: String?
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
        .textFieldStyle(.roundedBorder)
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
        AnyView(HStack(spacing: compact ? 4 : 5) {
            ForEach(choices, id: \.id) { choice in
                FilterChipButton(title: choice.title, active: selection == choice.id, compact: compact) {
                    if animate {
                        withAnimation(PanelMotion.quick(reduced: reduced)) { selection = choice.id }
                    } else {
                        selection = choice.id
                    }
                }
            }
        })
    }
}

struct FormRow: View {
    let label: String
    let width: CGFloat
    let spacing: CGFloat
    let primary: Bool
    let alignment: VerticalAlignment
    let labelTopPadding: CGFloat
    let content: AnyView

    @inline(never)
    fileprivate init(
        erasedLabel label: String,
        width: CGFloat,
        spacing: CGFloat,
        primary: Bool,
        alignment: VerticalAlignment,
        labelTopPadding: CGFloat,
        content: AnyView
    ) {
        self.label = label
        self.width = width
        self.spacing = spacing
        self.primary = primary
        self.alignment = alignment
        self.labelTopPadding = labelTopPadding
        self.content = content
    }

    @inline(__always)
    init<Content: View>(
        _ label: String,
        width: CGFloat,
        spacing: CGFloat = 8,
        primary: Bool = false,
        alignment: VerticalAlignment = .center,
        labelTopPadding: CGFloat = 0,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            erasedLabel: label,
            width: width,
            spacing: spacing,
            primary: primary,
            alignment: alignment,
            labelTopPadding: labelTopPadding,
            content: AnyView(content())
        )
    }

    @inline(never)
    var body: AnyView {
        AnyView(HStack(alignment: alignment, spacing: spacing) {
            Text(label)
                .font(.system(size: primary ? 12 : 11.5))
                .foregroundStyle(primary ? Color.primary : Color.secondary)
                .frame(width: width, alignment: .leading)
                .padding(.top, labelTopPadding)
            content
        })
    }
}

struct SwitchRow: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool
    var mini: Bool = false

    @inline(never)
    var body: AnyView {
        AnyView(HStack(alignment: .center, spacing: mini ? 8 : 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: mini ? 11.5 : 12))
                if let detail, !detail.isEmpty {
                    Text(detail).font(mini ? .caption2 : .caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: mini ? 4 : 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(mini ? .mini : .small)
                .accessibilityLabel(title)
        })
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
        @State private var hovered = false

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
                        : Color.primary.opacity(0.065)
                }
                if !isEnabled { return Color.primary.opacity(0.04) }
                if destructive { return Color.red.opacity(pressed ? 0.16 : (hovered ? 0.11 : 0.05)) }
                return Color(nsColor: .controlBackgroundColor).opacity(pressed ? 0.72 : (hovered ? 0.96 : 0.82))
            }()
            let stroke: Color = {
                if prominent { return isEnabled ? Color.white.opacity(0.18) : Color.primary.opacity(0.08) }
                if !isEnabled { return Color.primary.opacity(0.06) }
                if destructive { return Color.red.opacity(hovered ? 0.35 : 0.2) }
                return Color.primary.opacity(hovered ? 0.2 : 0.12)
            }()

            return AnyView(configuration.label
                .font(.system(size: mini ? 10.5 : 11, weight: prominent ? .semibold : .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(fg)
                .padding(.horizontal, mini ? 7 : 8.5)
                .frame(height: mini ? 19 : 22)
                .cardSurface(radius: mini ? 5 : 5.5, fill: bg, stroke: stroke)
                .scaleEffect(pressed && isEnabled && !reduced ? 0.97 : 1.0)
                .animation(PanelMotion.micro(reduced: reduced), value: (hovered ? 2 : 0) | (pressed ? 1 : 0))
                .onHover { hovered = $0 })
        }
    }
}

struct ActionButton: View {
    let title: String
    var icon: String? = nil
    var prominent: Bool = false
    var mini: Bool = false
    var destructive: Bool = false
    let action: () -> Void

    @inline(never)
    var body: AnyView {
        let role: ButtonRole? = destructive ? .destructive : nil
        return AnyView(Button(role: role, action: action) { labelView }
            .buttonStyle(TickerButtonStyle(prominent: prominent, destructive: destructive, mini: mini)))
    }

    @inline(never)
    private var labelView: AnyView {
        if let icon {
            return AnyView(Label(title, systemImage: icon))
        }
        return AnyView(Text(title))
    }
}

struct CopyActionButton: View {
    let title: String
    var mini: Bool = false
    let text: () -> String

    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(Button(action: performCopy) {
            HStack(spacing: mini ? 3.5 : 4.5) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(copied ? Color.green : Color.primary)
                    .contentTransition(.symbolEffect(.replace))
                Text(copied ? L("已复制") : title)
                    .contentTransition(.numericText())
            }
        }
        .buttonStyle(TickerButtonStyle(mini: mini))
        .animation(PanelMotion.quick(reduced: reduced), value: copied)
        .onDisappear { resetTask?.cancel() })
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

struct StatusPill: View {
    let text: String
    var color: Color = .secondary
    var filled: Bool = false

    @inline(never)
    var body: AnyView {
        AnyView(Text(text)
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(filled ? .white : color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(horizontal: 6.5, vertical: 2)
            .background(CapsuleSurface(
                fill: filled ? color : color.opacity(0.13),
                stroke: color.opacity(filled ? 0 : 0.24),
                lineWidth: 0.5
            )))
    }
}

struct TactilePressStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    func makeBody(configuration: Configuration) -> AnyView {
        AnyView(configuration.label
            .scaleEffect(configuration.isPressed && !reduced ? scale : 1.0)
            .animation(PanelMotion.micro(reduced: reduced), value: configuration.isPressed))
    }
}

struct FilterChipButton: View {
    let title: String
    var icon: String? = nil
    let active: Bool
    var compact: Bool = false
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(Button(action: action) {
            AnyView(HStack(spacing: compact ? 3 : 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: compact ? 9.5 : 10, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: compact ? 11 : 11.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
            })
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(active ? Color.accentColor : (hovered ? Color.primary : Color.secondary))
            .padding(horizontal: compact ? 6.5 : 8, vertical: compact ? 3.5 : 4)
            .background(CapsuleSurface(
                fill: active ? Color.accentColor.opacity(hovered ? 0.19 : 0.14) : Color.primary.opacity(hovered ? 0.085 : 0.045),
                stroke: active ? Color.accentColor.opacity(0.4) : Color.primary.opacity(hovered ? 0.14 : 0.08)
            ))
            .animation(PanelMotion.micro(reduced: reduced), value: (active ? 2 : 0) | (hovered ? 1 : 0))
        }
        .buttonStyle(TactilePressStyle(scale: 0.965))
        .onHover { hovered = $0 })
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    var detail: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    @inline(never)
    private var iconBadge: AnyView {
        AnyView(Image(systemName: icon)
            .font(.system(size: 20, weight: .regular))
            .foregroundStyle(.secondary)
            .frame(width: 44, height: 44)
            .background(Color.primary.opacity(0.05), in: Circle())
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)))
    }

    @inline(never)
    var body: AnyView {
        AnyView(VStack(spacing: 8) {
            iconBadge
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary.opacity(0.82))
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(TickerButtonStyle(prominent: true))
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(horizontal: 16, vertical: 28))
    }
}

private struct VerticalRevealLayout: Layout, Animatable {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    struct Cache {
        var width: CGFloat?
        var fullSize: CGSize = .zero
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.width = nil
    }

    private func measuredSize(for subview: LayoutSubview, width: CGFloat?, cache: inout Cache) -> CGSize {
        if let cachedWidth = cache.width, cachedWidth == width {
            return cache.fullSize
        }
        let full = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
        cache.width = width
        cache.fullSize = full
        return full
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let first = subviews.first else { return .zero }
        if progress >= 1 { return first.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        let full = measuredSize(for: first, width: proposal.width, cache: &cache)
        return CGSize(width: full.width, height: max(0, (full.height * progress).rounded()))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard let first = subviews.first else { return }
        if progress >= 1 {
            first.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
            return
        }
        let full = measuredSize(for: first, width: bounds.width, cache: &cache)
        first.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: full.height)
        )
    }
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
    @State private var mounted: Bool
    @State private var revealed: Bool
    @State private var animationGen = 0
    @State private var cache: ContentCache?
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

    @inline(__always)
    init<Content: View>(isExpanded: Bool, freezeOnCollapse: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.init(erasedIsExpanded: isExpanded, freezeOnCollapse: freezeOnCollapse, content: { AnyView(content()) })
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
                VerticalRevealLayout(progress: revealed ? 1 : 0) {
                    activeContent
                        .opacity(revealed ? 1 : 0)
                        .offset(y: (!reduced && !revealed) ? -6 : 0)
                }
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
    @State private var hovered = false
    @State private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    @inline(never)
    var body: AnyView {
        AnyView(GeometryReader { geo in
            let span = max(0.0001, range.upperBound - range.lowerBound)
            let fraction = min(max((value - range.lowerBound) / span, 0), 1)
            let knob: CGFloat = 12
            let travel = max(1, geo.size.width - knob)
            let active = hovered || dragging
            AnyView(ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.11))
                    .frame(height: 4)
                Capsule(style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: max(4, fraction * travel + knob / 2), height: 4)
                    .animation(dragging || reduced ? nil : PanelMotion.tactile(reduced: false), value: fraction)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(active ? 0.28 : 0.2), radius: active ? 2 : 1.5, y: 0.5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.14), lineWidth: 0.5))
                    .frame(width: knob, height: knob)
                    .scaleEffect(active && !reduced ? 1.14 : 1.0)
                    .offset(x: fraction * travel)
                    .animation(PanelMotion.tactile(reduced: reduced), value: active)
                    .animation(dragging || reduced ? nil : PanelMotion.tactile(reduced: false), value: fraction)
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !dragging { dragging = true }
                        let raw = range.lowerBound + min(max(Double((drag.location.x - knob / 2) / travel), 0), 1) * span
                        let snapped = (raw / step).rounded() * step
                        value = min(range.upperBound, max(range.lowerBound, snapped))
                    }
                    .onEnded { _ in dragging = false }
            )
        }
        .frame(height: 18))
    }
}

struct IssueBanner: View {
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    @inline(never)
    var body: AnyView {
        AnyView(HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(TickerButtonStyle(mini: true))
            }
        }
        .padding(horizontal: 10, vertical: 7)
        .cardSurface(radius: 8, fill: Color.orange.opacity(0.11), stroke: Color.orange.opacity(0.28)))
    }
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
                .padding(.horizontal, hPad)
                .padding(.top, topPad)
        }
    })
}
