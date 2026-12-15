import SwiftUI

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
private func makeErasedVStack(
    alignment: HorizontalAlignment,
    spacing: CGFloat?,
    body: AnyView
) -> AnyView {
    AnyView(VStack(alignment: alignment, spacing: spacing) { body })
}

func erasedVStack(
    alignment: HorizontalAlignment = .center,
    spacing: CGFloat? = nil,
    @ErasedViewBuilder content: () -> AnyView
) -> AnyView {
    makeErasedVStack(alignment: alignment, spacing: spacing, body: content())
}

@inline(never)
private func makeErasedHStack(
    alignment: VerticalAlignment,
    spacing: CGFloat?,
    body: AnyView
) -> AnyView {
    AnyView(HStack(alignment: alignment, spacing: spacing) { body })
}

func erasedHStack(
    alignment: VerticalAlignment = .center,
    spacing: CGFloat? = nil,
    @ErasedViewBuilder content: () -> AnyView
) -> AnyView {
    makeErasedHStack(alignment: alignment, spacing: spacing, body: content())
}

@inline(never)
private func makeErasedZStack(
    alignment: Alignment,
    body: AnyView
) -> AnyView {
    AnyView(ZStack(alignment: alignment) { body })
}

func erasedZStack(
    alignment: Alignment = .center,
    @ErasedViewBuilder content: () -> AnyView
) -> AnyView {
    makeErasedZStack(alignment: alignment, body: content())
}

func erasedGroup(
    @ErasedViewBuilder content: () -> AnyView
) -> AnyView {
    content()
}
