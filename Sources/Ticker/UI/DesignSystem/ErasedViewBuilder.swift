import SwiftUI

// MARK: - Frozen Scalar Enums (Zero Resilient SwiftUI Type Overhead at Call Sites)

enum UIWeight: UInt8 {
    case light, regular, medium, semibold, bold, heavy

    var swiftUI: Font.Weight {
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

enum UIDesign: UInt8 {
    case `default`, rounded, monospaced

    var swiftUI: Font.Design {
        switch self {
        case .default: return .default
        case .rounded: return .rounded
        case .monospaced: return .monospaced
        }
    }
}

enum UIHierarchyStyle: UInt8 {
    case primary, secondary, tertiary, quaternary

    var swiftUI: HierarchicalShapeStyle {
        switch self {
        case .primary: return .primary
        case .secondary: return .secondary
        case .tertiary: return .tertiary
        case .quaternary: return .quaternary
        }
    }
}

enum UITruncation: UInt8 {
    case tail, middle, head

    var swiftUI: Text.TruncationMode {
        switch self {
        case .tail: return .tail
        case .middle: return .middle
        case .head: return .head
        }
    }
}

enum UIHAlign: UInt8 {
    case center, leading, trailing

    var swiftUI: HorizontalAlignment {
        switch self {
        case .center: return .center
        case .leading: return .leading
        case .trailing: return .trailing
        }
    }
}

enum UIVAlign: UInt8 {
    case center, top, bottom, firstTextBaseline, lastTextBaseline

    var swiftUI: VerticalAlignment {
        switch self {
        case .center: return .center
        case .top: return .top
        case .bottom: return .bottom
        case .firstTextBaseline: return .firstTextBaseline
        case .lastTextBaseline: return .lastTextBaseline
        }
    }
}

enum UIAlign: UInt8 {
    case center, leading, trailing, top, bottom, topLeading, topTrailing, bottomLeading, bottomTrailing

    var swiftUI: Alignment {
        switch self {
        case .center: return .center
        case .leading: return .leading
        case .trailing: return .trailing
        case .top: return .top
        case .bottom: return .bottom
        case .topLeading: return .topLeading
        case .topTrailing: return .topTrailing
        case .bottomLeading: return .bottomLeading
        case .bottomTrailing: return .bottomTrailing
        }
    }
}

enum UIEdgeSet: UInt8 {
    case all, horizontal, vertical, top, bottom, leading, trailing
}

enum UIMotionKind: UInt8 {
    case micro, quick, tactile, snappy, standard, reorder, stage
}

enum UITransitionKind: UInt8 {
    case opacity, badge, card
}

/// Bounds the generic types of cold view groups. SwiftUI still receives a
/// positional tuple and its original conditional branches for layout and identity.
@resultBuilder
enum ErasedViewBuilder {
    static func buildExpression<Content: View>(_ content: Content) -> AnyView { AnyView(content) }
    static func buildExpression(_ content: AnyView) -> AnyView { content }

    static func buildBlock() -> AnyView { AnyView(EmptyView()) }
    static func buildBlock(_ content: AnyView) -> AnyView { content }

    @inline(never)
    static func buildBlock(
        _ a: AnyView, _ b: AnyView
    ) -> AnyView {
        AnyView(TupleView((a, b)))
    }

    @inline(never)
    static func buildBlock(
        _ a: AnyView, _ b: AnyView, _ c: AnyView
    ) -> AnyView {
        AnyView(TupleView((a, b, c)))
    }

    @inline(never)
    static func buildBlock(
        _ a: AnyView, _ b: AnyView, _ c: AnyView, _ d: AnyView
    ) -> AnyView {
        AnyView(TupleView((a, b, c, d)))
    }

    @inline(never)
    static func buildBlock(
        _ a: AnyView, _ b: AnyView, _ c: AnyView, _ d: AnyView, _ e: AnyView
    ) -> AnyView {
        AnyView(TupleView((a, b, c, d, e)))
    }

    @inline(never)
    static func buildBlock(
        _ a: AnyView, _ b: AnyView, _ c: AnyView, _ d: AnyView, _ e: AnyView, _ f: AnyView
    ) -> AnyView {
        AnyView(TupleView((a, b, c, d, e, f)))
    }

    @inline(never)
    static func buildBlock(
        _ a: AnyView, _ b: AnyView, _ c: AnyView, _ d: AnyView, _ e: AnyView, _ f: AnyView, _ g: AnyView
    ) -> AnyView {
        AnyView(TupleView((a, b, c, d, e, f, g)))
    }

    @inline(never)
    static func buildBlock(
        _ a: AnyView, _ b: AnyView, _ c: AnyView, _ d: AnyView, _ e: AnyView, _ f: AnyView, _ g: AnyView, _ h: AnyView
    ) -> AnyView {
        AnyView(TupleView((a, b, c, d, e, f, g, h)))
    }

    @inline(never)
    static func buildBlock(
        _ a: AnyView, _ b: AnyView, _ c: AnyView, _ d: AnyView, _ e: AnyView, _ f: AnyView, _ g: AnyView, _ h: AnyView, _ i: AnyView
    ) -> AnyView {
        AnyView(TupleView((a, b, c, d, e, f, g, h, i)))
    }

    @inline(never)
    static func buildBlock(
        _ a: AnyView, _ b: AnyView, _ c: AnyView, _ d: AnyView, _ e: AnyView, _ f: AnyView, _ g: AnyView, _ h: AnyView, _ i: AnyView, _ j: AnyView
    ) -> AnyView {
        AnyView(TupleView((a, b, c, d, e, f, g, h, i, j)))
    }

    @inline(never)
    static func buildIf(_ content: AnyView?) -> AnyView { AnyView(content) }

    static func buildEither(first: AnyView) -> AnyView { branch(first, isFirst: true) }
    static func buildEither(second: AnyView) -> AnyView { branch(second, isFirst: false) }

    @inline(never)
    private static func branch(_ content: AnyView, isFirst: Bool) -> AnyView {
        AnyView(Group {
            if isFirst { content } else { content }
        })
    }

    static func buildLimitedAvailability(_ content: AnyView) -> AnyView { content }
}

@inline(never)
private func makeErasedVStack(_ align: UInt8, _ spacing: CGFloat, _ body: AnyView) -> AnyView {
    let a = (UIHAlign(rawValue: align) ?? .center).swiftUI
    return AnyView(VStack(alignment: a, spacing: spacing.isNaN ? nil : spacing) { body })
}

@inline(__always)
func erasedVStack(
    alignment: UIHAlign = .center,
    spacing: CGFloat? = nil,
    @ErasedViewBuilder content: () -> AnyView
) -> AnyView {
    makeErasedVStack(alignment.rawValue, spacing ?? .nan, content())
}

@inline(never)
private func makeErasedHStack(_ align: UInt8, _ spacing: CGFloat, _ body: AnyView) -> AnyView {
    let a = (UIVAlign(rawValue: align) ?? .center).swiftUI
    return AnyView(HStack(alignment: a, spacing: spacing.isNaN ? nil : spacing) { body })
}

@inline(__always)
func erasedHStack(
    alignment: UIVAlign = .center,
    spacing: CGFloat? = nil,
    @ErasedViewBuilder content: () -> AnyView
) -> AnyView {
    makeErasedHStack(alignment.rawValue, spacing ?? .nan, content())
}

@inline(never)
private func makeErasedZStack(_ align: UInt8, _ body: AnyView) -> AnyView {
    let a = (UIAlign(rawValue: align) ?? .center).swiftUI
    return AnyView(ZStack(alignment: a) { body })
}

@inline(__always)
func erasedZStack(
    alignment: UIAlign = .center,
    @ErasedViewBuilder content: () -> AnyView
) -> AnyView {
    makeErasedZStack(alignment.rawValue, content())
}

@inline(__always)
func erasedGroup(
    @ErasedViewBuilder content: () -> AnyView
) -> AnyView {
    content()
}

// MARK: - Shared Erased Primitives & Modifiers
// Keep every AnyView wrapper type invariant across dynamic values to preserve SwiftUI identity.

@inline(never)
func _erasedPlainButton(label: AnyView, action: @escaping () -> Void) -> AnyView {
    AnyView(Button(action: action) { label }.buttonStyle(.plain))
}

@inline(__always)
func erasedPlainButton(
    action: @escaping () -> Void,
    @ErasedViewBuilder label: () -> AnyView
) -> AnyView {
    _erasedPlainButton(label: label(), action: action)
}

@inline(never)
func _erasedTactileButton(scale: CGFloat, label: AnyView, action: @escaping () -> Void) -> AnyView {
    AnyView(Button(action: action) { label }.buttonStyle(TactilePressStyle(scale: scale)))
}

@inline(__always)
func erasedTactileButton(
    scale: CGFloat = 0.97,
    action: @escaping () -> Void,
    @ErasedViewBuilder label: () -> AnyView
) -> AnyView {
    _erasedTactileButton(scale: scale, label: label(), action: action)
}

@inline(never)
func _erasedPadding(_ content: AnyView, _ top: CGFloat, _ leading: CGFloat, _ bottom: CGFloat, _ trailing: CGFloat) -> AnyView {
    AnyView(content.padding(EdgeInsets(top: top, leading: leading, bottom: bottom, trailing: trailing)))
}

@inline(never)
func _erasedPaddingHV(_ content: AnyView, _ h: CGFloat, _ v: CGFloat) -> AnyView {
    AnyView(content.padding(EdgeInsets(top: v, leading: h, bottom: v, trailing: h)))
}

@inline(never)
func _erasedPaddingEdge(_ content: AnyView, _ edgeRaw: UInt8, _ length: CGFloat) -> AnyView {
    let insets: EdgeInsets
    switch UIEdgeSet(rawValue: edgeRaw) ?? .all {
    case .all: insets = EdgeInsets(top: length, leading: length, bottom: length, trailing: length)
    case .horizontal: insets = EdgeInsets(top: 0, leading: length, bottom: 0, trailing: length)
    case .vertical: insets = EdgeInsets(top: length, leading: 0, bottom: length, trailing: 0)
    case .top: insets = EdgeInsets(top: length, leading: 0, bottom: 0, trailing: 0)
    case .bottom: insets = EdgeInsets(top: 0, leading: 0, bottom: length, trailing: 0)
    case .leading: insets = EdgeInsets(top: 0, leading: length, bottom: 0, trailing: 0)
    case .trailing: insets = EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: length)
    }
    return AnyView(content.padding(insets))
}

@inline(never)
func _erasedFrame(_ content: AnyView, _ width: CGFloat, _ height: CGFloat, _ align: UInt8) -> AnyView {
    let a = (UIAlign(rawValue: align) ?? .center).swiftUI
    return AnyView(content.frame(width: width.isNaN ? nil : width, height: height.isNaN ? nil : height, alignment: a))
}

@inline(never)
func _erasedFillWidth(_ content: AnyView, _ align: UInt8) -> AnyView {
    let a = (UIAlign(rawValue: align) ?? .center).swiftUI
    return AnyView(content.frame(maxWidth: .infinity, alignment: a))
}

@inline(never)
func _erasedFill(_ content: AnyView, _ align: UInt8) -> AnyView {
    let a = (UIAlign(rawValue: align) ?? .center).swiftUI
    return AnyView(content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: a))
}

@inline(never)
func _erasedFlexFrame(
    _ content: AnyView,
    _ minW: CGFloat,
    _ maxW: CGFloat,
    _ minH: CGFloat,
    _ maxH: CGFloat,
    _ align: UInt8
) -> AnyView {
    let a = (UIAlign(rawValue: align) ?? .center).swiftUI
    return AnyView(content.frame(
        minWidth: minW.isNaN ? nil : minW,
        maxWidth: maxW.isNaN ? nil : maxW,
        minHeight: minH.isNaN ? nil : minH,
        maxHeight: maxH.isNaN ? nil : maxH,
        alignment: a
    ))
}

@inline(never)
func _erasedTransition(_ content: AnyView, _ transition: AnyTransition) -> AnyView {
    AnyView(content.transition(transition))
}

@inline(never)
func _erasedOpacityTransition(_ content: AnyView) -> AnyView {
    AnyView(content.transition(.opacity))
}

@inline(never)
func _erasedPresetTransition(_ content: AnyView, _ kindRaw: UInt8, _ reduced: Bool) -> AnyView {
    let transition: AnyTransition
    switch UITransitionKind(rawValue: kindRaw) ?? .opacity {
    case .opacity: transition = .opacity
    case .badge: transition = PanelMotion.badge(reduced: reduced)
    case .card: transition = PanelMotion.card(reduced: reduced)
    }
    return AnyView(content.transition(transition))
}

@inline(never)
private func _resolveMotion(_ kindRaw: UInt8, _ reduced: Bool) -> Animation? {
    switch UIMotionKind(rawValue: kindRaw) ?? .micro {
    case .micro: return PanelMotion.micro(reduced: reduced)
    case .quick: return PanelMotion.quick(reduced: reduced)
    case .tactile: return PanelMotion.tactile(reduced: reduced)
    case .snappy: return PanelMotion.snappy(reduced: reduced)
    case .standard: return PanelMotion.standard(reduced: reduced)
    case .reorder: return PanelMotion.reorder(reduced: reduced)
    case .stage: return PanelMotion.stage(reduced: reduced)
    }
}

@inline(never)
func _erasedMotion(_ content: AnyView, _ kindRaw: UInt8, _ reduced: Bool, value: Bool) -> AnyView {
    AnyView(content.animation(_resolveMotion(kindRaw, reduced), value: value))
}

@inline(never)
func _erasedMotion(_ content: AnyView, _ kindRaw: UInt8, _ reduced: Bool, value: Int) -> AnyView {
    AnyView(content.animation(_resolveMotion(kindRaw, reduced), value: value))
}

@inline(never)
func _erasedMotion(_ content: AnyView, _ kindRaw: UInt8, _ reduced: Bool, value: String?) -> AnyView {
    AnyView(content.animation(_resolveMotion(kindRaw, reduced), value: value))
}

@inline(never)
func _erasedMotion(_ content: AnyView, _ kindRaw: UInt8, _ reduced: Bool, value: AnyHashable) -> AnyView {
    AnyView(content.animation(_resolveMotion(kindRaw, reduced), value: value))
}

@inline(never)
func _erasedAnimation(_ content: AnyView, _ animation: Animation?, value: Bool) -> AnyView {
    AnyView(content.animation(animation, value: value))
}

@inline(never)
func _erasedAnimation(_ content: AnyView, _ animation: Animation?, value: Int) -> AnyView {
    AnyView(content.animation(animation, value: value))
}

@inline(never)
func _erasedAnimation(_ content: AnyView, _ animation: Animation?, value: String?) -> AnyView {
    AnyView(content.animation(animation, value: value))
}

@inline(never)
func _erasedAnimation(_ content: AnyView, _ animation: Animation?, value: AnyHashable) -> AnyView {
    AnyView(content.animation(animation, value: value))
}

@inline(never)
func _erasedHelp(_ content: AnyView, _ text: String) -> AnyView {
    AnyView(content.help(text))
}

@inline(never)
func _erasedDisabled(_ content: AnyView, _ disabled: Bool) -> AnyView {
    AnyView(content.disabled(disabled))
}

@inline(never)
func _erasedOpacity(_ content: AnyView, _ opacity: Double) -> AnyView {
    AnyView(content.opacity(opacity))
}

@inline(never)
func _erasedContentRect(_ content: AnyView) -> AnyView {
    AnyView(content.contentShape(Rectangle()))
}

@inline(never)
func _erasedFixedSize(_ content: AnyView, _ mask: UInt8) -> AnyView {
    AnyView(content.fixedSize(horizontal: (mask & 1) != 0, vertical: (mask & 2) != 0))
}

@inline(never)
func _erasedRoundedFill(_ content: AnyView, radius: CGFloat, fill: Color) -> AnyView {
    AnyView(content.background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill)))
}

@inline(never)
func primaryInk(_ opacity: Double) -> Color {
    Color.primary.opacity(opacity)
}

@inline(never)
func accentInk(_ opacity: Double) -> Color {
    Color.accentColor.opacity(opacity)
}

@inline(never)
func _erasedCapsuleSurface(_ content: AnyView, fill: Color, stroke: Color?, lineWidth: CGFloat) -> AnyView {
    let shape = Capsule(style: .continuous)
    return AnyView(content.background(
        shape.fill(fill).overlay(shape.strokeBorder(stroke ?? .clear, lineWidth: lineWidth))
    ))
}

@inline(never)
func _erasedOnHover(_ content: AnyView, _ action: @escaping (Bool) -> Void) -> AnyView {
    AnyView(content.onHover(perform: action))
}

@inline(never)
func _erasedOnDisappear(_ content: AnyView, _ action: @escaping () -> Void) -> AnyView {
    AnyView(content.onDisappear(perform: action))
}

@inline(never)
func _erasedAllowsHitTesting(_ content: AnyView, _ enabled: Bool) -> AnyView {
    AnyView(content.allowsHitTesting(enabled))
}

@inline(never)
func _erasedBackground(_ content: AnyView, _ color: Color) -> AnyView {
    AnyView(content.background(color))
}

@inline(never)
func _erasedClipped(_ content: AnyView) -> AnyView {
    AnyView(content.clipped())
}

@inline(never)
func uiDivider(_ opacity: Double) -> AnyView {
    AnyView(Divider().opacity(opacity))
}

@inline(__always)
private func _packTextFlags(
    _ weight: UIWeight,
    _ design: UIDesign,
    _ style: UIHierarchyStyle,
    _ truncation: UITruncation,
    _ monospacedDigit: Bool,
    _ lineLimit: Int?,
    _ minScale: CGFloat
) -> UInt32 {
    let lim = UInt32(clamping: lineLimit ?? 0) & 0x3F
    let pct = UInt32(clamping: Int((minScale * 100).rounded())) & 0x7F
    return UInt32(weight.rawValue)
        | (UInt32(design.rawValue) << 3)
        | (UInt32(style.rawValue) << 5)
        | (UInt32(truncation.rawValue) << 7)
        | (monospacedDigit ? (1 << 9) : 0)
        | (lim << 10)
        | (pct << 16)
}

@inline(never)
private func _makeTextFont(size: CGFloat, flags: UInt32) -> Font {
    let base: Font
    if size == 0 {
        base = .caption
    } else if size < 0 {
        base = .caption2
    } else {
        let w = (UIWeight(rawValue: UInt8(flags & 0x7)) ?? .regular).swiftUI
        let d = (UIDesign(rawValue: UInt8((flags >> 3) & 0x3)) ?? .default).swiftUI
        base = .system(size: size, weight: w, design: d)
    }
    return (flags & (1 << 9)) != 0 ? base.monospacedDigit() : base
}

@inline(never)
private func _uiTextStyle(_ text: String, _ size: CGFloat, _ flags: UInt32) -> AnyView {
    let style = (UIHierarchyStyle(rawValue: UInt8((flags >> 5) & 0x3)) ?? .primary).swiftUI
    let trunc = (UITruncation(rawValue: UInt8((flags >> 7) & 0x3)) ?? .tail).swiftUI
    let limVal = Int((flags >> 10) & 0x3F)
    let pct = (flags >> 16) & 0x7F
    let scale: CGFloat = (pct == 0 || pct >= 100) ? 1 : CGFloat(pct) / 100
    return AnyView(
        Text(verbatim: text)
            .font(_makeTextFont(size: size, flags: flags))
            .foregroundStyle(style)
            .lineLimit(limVal == 0 ? nil : limVal)
            .minimumScaleFactor(scale)
            .truncationMode(trunc)
    )
}

@inline(never)
private func _uiTextColor(_ text: String, _ size: CGFloat, _ flags: UInt32, _ color: Color) -> AnyView {
    let trunc = (UITruncation(rawValue: UInt8((flags >> 7) & 0x3)) ?? .tail).swiftUI
    let limVal = Int((flags >> 10) & 0x3F)
    let pct = (flags >> 16) & 0x7F
    let scale: CGFloat = (pct == 0 || pct >= 100) ? 1 : CGFloat(pct) / 100
    return AnyView(
        Text(verbatim: text)
            .font(_makeTextFont(size: size, flags: flags))
            .foregroundStyle(color)
            .lineLimit(limVal == 0 ? nil : limVal)
            .minimumScaleFactor(scale)
            .truncationMode(trunc)
    )
}

@inline(__always)
func uiText(
    _ text: String,
    size: CGFloat,
    weight: UIWeight = .regular,
    design: UIDesign = .default,
    monospacedDigit: Bool = false,
    lineLimit: Int? = nil,
    minScale: CGFloat = 1,
    truncation: UITruncation = .tail
) -> AnyView {
    _uiTextStyle(text, size, _packTextFlags(weight, design, .primary, truncation, monospacedDigit, lineLimit, minScale))
}

@inline(__always)
func uiText(
    _ text: String,
    size: CGFloat,
    weight: UIWeight = .regular,
    design: UIDesign = .default,
    style: UIHierarchyStyle,
    monospacedDigit: Bool = false,
    lineLimit: Int? = nil,
    minScale: CGFloat = 1,
    truncation: UITruncation = .tail
) -> AnyView {
    _uiTextStyle(text, size, _packTextFlags(weight, design, style, truncation, monospacedDigit, lineLimit, minScale))
}

@inline(__always)
func uiText(
    _ text: String,
    size: CGFloat,
    weight: UIWeight = .regular,
    design: UIDesign = .default,
    color: Color,
    monospacedDigit: Bool = false,
    lineLimit: Int? = nil,
    minScale: CGFloat = 1,
    truncation: UITruncation = .tail
) -> AnyView {
    _uiTextColor(text, size, _packTextFlags(weight, design, .primary, truncation, monospacedDigit, lineLimit, minScale), color)
}

@inline(__always)
func uiCaption(
    _ text: String,
    small: Bool = false,
    style: UIHierarchyStyle = .secondary,
    monospacedDigit: Bool = false,
    lineLimit: Int? = nil
) -> AnyView {
    _uiTextStyle(text, small ? -1 : 0, _packTextFlags(.regular, .default, style, .tail, monospacedDigit, lineLimit, 1))
}

@inline(never)
private func _uiIconStyle(_ systemName: String, _ size: CGFloat, _ flags: UInt8) -> AnyView {
    let w = (UIWeight(rawValue: flags & 0x7) ?? .regular).swiftUI
    let style = (UIHierarchyStyle(rawValue: (flags >> 3) & 0x3) ?? .primary).swiftUI
    return AnyView(
        Image(systemName: systemName)
            .font(.system(size: size, weight: w))
            .foregroundStyle(style)
    )
}

@inline(never)
private func _uiIconColor(_ systemName: String, _ size: CGFloat, _ weightRaw: UInt8, _ color: Color) -> AnyView {
    let w = (UIWeight(rawValue: weightRaw) ?? .regular).swiftUI
    return AnyView(
        Image(systemName: systemName)
            .font(.system(size: size, weight: w))
            .foregroundStyle(color)
    )
}

@inline(__always)
func uiIcon(
    _ systemName: String,
    size: CGFloat,
    weight: UIWeight = .regular
) -> AnyView {
    _uiIconStyle(systemName, size, weight.rawValue)
}

@inline(__always)
func uiIcon(
    _ systemName: String,
    size: CGFloat,
    weight: UIWeight = .regular,
    style: UIHierarchyStyle
) -> AnyView {
    _uiIconStyle(systemName, size, weight.rawValue | (style.rawValue << 3))
}

@inline(__always)
func uiIcon(
    _ systemName: String,
    size: CGFloat,
    weight: UIWeight = .regular,
    color: Color
) -> AnyView {
    _uiIconColor(systemName, size, weight.rawValue, color)
}

@inline(never)
func uiDot(_ color: Color, size: CGFloat) -> AnyView {
    AnyView(Circle().fill(color).frame(width: size, height: size))
}

extension AnyView {
    @inline(__always)
    func erasedPadding(top: CGFloat = 0, leading: CGFloat = 0, bottom: CGFloat = 0, trailing: CGFloat = 0) -> AnyView {
        _erasedPadding(self, top, leading, bottom, trailing)
    }

    @inline(__always)
    func erasedPadding(_ length: CGFloat) -> AnyView {
        _erasedPaddingEdge(self, UIEdgeSet.all.rawValue, length)
    }

    @inline(__always)
    func erasedPadding(_ edges: UIEdgeSet, _ length: CGFloat) -> AnyView {
        _erasedPaddingEdge(self, edges.rawValue, length)
    }

    @inline(__always)
    func erasedFrame(width: CGFloat? = nil, height: CGFloat? = nil, alignment: UIAlign = .center) -> AnyView {
        _erasedFrame(self, width ?? .nan, height ?? .nan, alignment.rawValue)
    }

    @inline(__always)
    func erasedFlexFrame(
        minWidth: CGFloat? = nil,
        maxWidth: CGFloat? = nil,
        minHeight: CGFloat? = nil,
        maxHeight: CGFloat? = nil,
        alignment: UIAlign = .center
    ) -> AnyView {
        if minWidth == nil && minHeight == nil && maxWidth == .infinity {
            if maxHeight == nil { return _erasedFillWidth(self, alignment.rawValue) }
            if maxHeight == .infinity { return _erasedFill(self, alignment.rawValue) }
        }
        return _erasedFlexFrame(self, minWidth ?? .nan, maxWidth ?? .nan, minHeight ?? .nan, maxHeight ?? .nan, alignment.rawValue)
    }

    @inline(__always)
    func erasedTransition() -> AnyView {
        _erasedOpacityTransition(self)
    }

    @inline(__always)
    func erasedTransition(_ kind: UITransitionKind, reduced: Bool) -> AnyView {
        _erasedPresetTransition(self, kind.rawValue, reduced)
    }

    @inline(__always)
    func erasedTransition(_ transition: AnyTransition) -> AnyView {
        _erasedTransition(self, transition)
    }

    @inline(__always)
    func erasedMotion(_ kind: UIMotionKind, reduced: Bool, value: Bool) -> AnyView {
        _erasedMotion(self, kind.rawValue, reduced, value: value)
    }

    @inline(__always)
    func erasedMotion(_ kind: UIMotionKind, reduced: Bool, value: Int) -> AnyView {
        _erasedMotion(self, kind.rawValue, reduced, value: value)
    }

    @inline(__always)
    func erasedMotion(_ kind: UIMotionKind, reduced: Bool, value: String?) -> AnyView {
        _erasedMotion(self, kind.rawValue, reduced, value: value)
    }

    @inline(__always)
    func erasedMotion<V: Hashable>(_ kind: UIMotionKind, reduced: Bool, value: V) -> AnyView {
        _erasedMotion(self, kind.rawValue, reduced, value: AnyHashable(value))
    }

    @inline(__always)
    func erasedAnimation(_ animation: Animation?, value: Bool) -> AnyView {
        _erasedAnimation(self, animation, value: value)
    }

    @inline(__always)
    func erasedAnimation(_ animation: Animation?, value: Int) -> AnyView {
        _erasedAnimation(self, animation, value: value)
    }

    @inline(__always)
    func erasedAnimation(_ animation: Animation?, value: String?) -> AnyView {
        _erasedAnimation(self, animation, value: value)
    }

    @inline(__always)
    func erasedAnimation<V: Hashable>(_ animation: Animation?, value: V) -> AnyView {
        _erasedAnimation(self, animation, value: AnyHashable(value))
    }

    @inline(__always)
    func erasedHelp(_ text: String) -> AnyView {
        _erasedHelp(self, text)
    }

    @inline(__always)
    func erasedDisabled(_ disabled: Bool) -> AnyView {
        _erasedDisabled(self, disabled)
    }

    @inline(__always)
    func erasedOpacity(_ opacity: Double) -> AnyView {
        _erasedOpacity(self, opacity)
    }

    @inline(__always)
    func erasedContentRect() -> AnyView {
        _erasedContentRect(self)
    }

    @inline(__always)
    func erasedFixedSize(horizontal: Bool = true, vertical: Bool = true) -> AnyView {
        _erasedFixedSize(self, (horizontal ? 1 : 0) | (vertical ? 2 : 0))
    }

    @inline(__always)
    func erasedRoundedFill(_ fill: Color, radius: CGFloat) -> AnyView {
        _erasedRoundedFill(self, radius: radius, fill: fill)
    }

    @inline(__always)
    func erasedCapsuleSurface(fill: Color, stroke: Color? = nil, lineWidth: CGFloat = 0.75) -> AnyView {
        _erasedCapsuleSurface(self, fill: fill, stroke: stroke, lineWidth: lineWidth)
    }

    @inline(__always)
    func erasedOnHover(_ action: @escaping (Bool) -> Void) -> AnyView {
        _erasedOnHover(self, action)
    }

    @inline(__always)
    func erasedOnDisappear(_ action: @escaping () -> Void) -> AnyView {
        _erasedOnDisappear(self, action)
    }

    @inline(__always)
    func erasedAllowsHitTesting(_ enabled: Bool) -> AnyView {
        _erasedAllowsHitTesting(self, enabled)
    }

    @inline(__always)
    func erasedBackground(_ color: Color) -> AnyView {
        _erasedBackground(self, color)
    }

    @inline(__always)
    func erasedClipped() -> AnyView {
        _erasedClipped(self)
    }
}

extension View {
    @inline(__always)
    func erasedPadding(top: CGFloat = 0, leading: CGFloat = 0, bottom: CGFloat = 0, trailing: CGFloat = 0) -> AnyView {
        _erasedPadding(AnyView(self), top, leading, bottom, trailing)
    }

    @inline(__always)
    func erasedPadding(_ length: CGFloat) -> AnyView {
        _erasedPaddingEdge(AnyView(self), UIEdgeSet.all.rawValue, length)
    }

    @inline(__always)
    func erasedPadding(_ edges: UIEdgeSet, _ length: CGFloat) -> AnyView {
        _erasedPaddingEdge(AnyView(self), edges.rawValue, length)
    }

    @inline(__always)
    func erasedFrame(width: CGFloat? = nil, height: CGFloat? = nil, alignment: UIAlign = .center) -> AnyView {
        _erasedFrame(AnyView(self), width ?? .nan, height ?? .nan, alignment.rawValue)
    }

    @inline(__always)
    func erasedFlexFrame(
        minWidth: CGFloat? = nil,
        maxWidth: CGFloat? = nil,
        minHeight: CGFloat? = nil,
        maxHeight: CGFloat? = nil,
        alignment: UIAlign = .center
    ) -> AnyView {
        if minWidth == nil && minHeight == nil && maxWidth == .infinity {
            if maxHeight == nil { return _erasedFillWidth(AnyView(self), alignment.rawValue) }
            if maxHeight == .infinity { return _erasedFill(AnyView(self), alignment.rawValue) }
        }
        return _erasedFlexFrame(AnyView(self), minWidth ?? .nan, maxWidth ?? .nan, minHeight ?? .nan, maxHeight ?? .nan, alignment.rawValue)
    }

    @inline(__always)
    func erasedTransition() -> AnyView {
        _erasedOpacityTransition(AnyView(self))
    }

    @inline(__always)
    func erasedTransition(_ kind: UITransitionKind, reduced: Bool) -> AnyView {
        _erasedPresetTransition(AnyView(self), kind.rawValue, reduced)
    }

    @inline(__always)
    func erasedTransition(_ transition: AnyTransition) -> AnyView {
        _erasedTransition(AnyView(self), transition)
    }

    @inline(__always)
    func erasedMotion(_ kind: UIMotionKind, reduced: Bool, value: Bool) -> AnyView {
        _erasedMotion(AnyView(self), kind.rawValue, reduced, value: value)
    }

    @inline(__always)
    func erasedMotion(_ kind: UIMotionKind, reduced: Bool, value: Int) -> AnyView {
        _erasedMotion(AnyView(self), kind.rawValue, reduced, value: value)
    }

    @inline(__always)
    func erasedMotion(_ kind: UIMotionKind, reduced: Bool, value: String?) -> AnyView {
        _erasedMotion(AnyView(self), kind.rawValue, reduced, value: value)
    }

    @inline(__always)
    func erasedMotion<V: Hashable>(_ kind: UIMotionKind, reduced: Bool, value: V) -> AnyView {
        _erasedMotion(AnyView(self), kind.rawValue, reduced, value: AnyHashable(value))
    }

    @inline(__always)
    func erasedAnimation(_ animation: Animation?, value: Bool) -> AnyView {
        _erasedAnimation(AnyView(self), animation, value: value)
    }

    @inline(__always)
    func erasedAnimation(_ animation: Animation?, value: Int) -> AnyView {
        _erasedAnimation(AnyView(self), animation, value: value)
    }

    @inline(__always)
    func erasedAnimation(_ animation: Animation?, value: String?) -> AnyView {
        _erasedAnimation(AnyView(self), animation, value: value)
    }

    @inline(__always)
    func erasedAnimation<V: Hashable>(_ animation: Animation?, value: V) -> AnyView {
        _erasedAnimation(AnyView(self), animation, value: AnyHashable(value))
    }

    @inline(__always)
    func erasedHelp(_ text: String) -> AnyView {
        _erasedHelp(AnyView(self), text)
    }

    @inline(__always)
    func erasedDisabled(_ disabled: Bool) -> AnyView {
        _erasedDisabled(AnyView(self), disabled)
    }

    @inline(__always)
    func erasedOpacity(_ opacity: Double) -> AnyView {
        _erasedOpacity(AnyView(self), opacity)
    }

    @inline(__always)
    func erasedContentRect() -> AnyView {
        _erasedContentRect(AnyView(self))
    }

    @inline(__always)
    func erasedFixedSize(horizontal: Bool = true, vertical: Bool = true) -> AnyView {
        _erasedFixedSize(AnyView(self), (horizontal ? 1 : 0) | (vertical ? 2 : 0))
    }

    @inline(__always)
    func erasedRoundedFill(_ fill: Color, radius: CGFloat) -> AnyView {
        _erasedRoundedFill(AnyView(self), radius: radius, fill: fill)
    }

    @inline(__always)
    func erasedCapsuleSurface(fill: Color, stroke: Color? = nil, lineWidth: CGFloat = 0.75) -> AnyView {
        _erasedCapsuleSurface(AnyView(self), fill: fill, stroke: stroke, lineWidth: lineWidth)
    }

    @inline(__always)
    func erasedOnHover(_ action: @escaping (Bool) -> Void) -> AnyView {
        _erasedOnHover(AnyView(self), action)
    }

    @inline(__always)
    func erasedOnDisappear(_ action: @escaping () -> Void) -> AnyView {
        _erasedOnDisappear(AnyView(self), action)
    }

    @inline(__always)
    func erasedAllowsHitTesting(_ enabled: Bool) -> AnyView {
        _erasedAllowsHitTesting(AnyView(self), enabled)
    }

    @inline(__always)
    func erasedBackground(_ color: Color) -> AnyView {
        _erasedBackground(AnyView(self), color)
    }

    @inline(__always)
    func erasedClipped() -> AnyView {
        _erasedClipped(AnyView(self))
    }
}
