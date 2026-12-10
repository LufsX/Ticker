import SwiftUI

// Match ViewBuilder’s TupleView layout without expanding a parameter pack at each call site.
extension ViewBuilder {
    @inline(__always)
    static func buildBlock<A: View, B: View>(
        _ a: A, _ b: B
    ) -> TupleView<(A, B)> {
        TupleView((a, b))
    }

    @inline(__always)
    static func buildBlock<A: View, B: View, C: View>(
        _ a: A, _ b: B, _ c: C
    ) -> TupleView<(A, B, C)> {
        TupleView((a, b, c))
    }

    @inline(__always)
    static func buildBlock<A: View, B: View, C: View, D: View>(
        _ a: A, _ b: B, _ c: C, _ d: D
    ) -> TupleView<(A, B, C, D)> {
        TupleView((a, b, c, d))
    }

    @inline(__always)
    static func buildBlock<A: View, B: View, C: View, D: View, E: View>(
        _ a: A, _ b: B, _ c: C, _ d: D, _ e: E
    ) -> TupleView<(A, B, C, D, E)> {
        TupleView((a, b, c, d, e))
    }

    @inline(__always)
    static func buildBlock<A: View, B: View, C: View, D: View, E: View, F: View>(
        _ a: A, _ b: B, _ c: C, _ d: D, _ e: E, _ f: F
    ) -> TupleView<(A, B, C, D, E, F)> {
        TupleView((a, b, c, d, e, f))
    }

    @inline(__always)
    static func buildBlock<A: View, B: View, C: View, D: View, E: View, F: View, G: View>(
        _ a: A, _ b: B, _ c: C, _ d: D, _ e: E, _ f: F, _ g: G
    ) -> TupleView<(A, B, C, D, E, F, G)> {
        TupleView((a, b, c, d, e, f, g))
    }

    @inline(__always)
    static func buildBlock<A: View, B: View, C: View, D: View, E: View, F: View, G: View, H: View>(
        _ a: A, _ b: B, _ c: C, _ d: D, _ e: E, _ f: F, _ g: G, _ h: H
    ) -> TupleView<(A, B, C, D, E, F, G, H)> {
        TupleView((a, b, c, d, e, f, g, h))
    }

    @inline(__always)
    static func buildBlock<A: View, B: View, C: View, D: View, E: View, F: View, G: View, H: View, I: View>(
        _ a: A, _ b: B, _ c: C, _ d: D, _ e: E, _ f: F, _ g: G, _ h: H, _ i: I
    ) -> TupleView<(A, B, C, D, E, F, G, H, I)> {
        TupleView((a, b, c, d, e, f, g, h, i))
    }

    @inline(__always)
    static func buildBlock<A: View, B: View, C: View, D: View, E: View, F: View, G: View, H: View, I: View, J: View>(
        _ a: A, _ b: B, _ c: C, _ d: D, _ e: E, _ f: F, _ g: G, _ h: H, _ i: I, _ j: J
    ) -> TupleView<(A, B, C, D, E, F, G, H, I, J)> {
        TupleView((a, b, c, d, e, f, g, h, i, j))
    }
}
