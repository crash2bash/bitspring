import SwiftUI

// Two columns either side of the window's midline: the player and the library, wide and tall on
// the iPhone (the unfolded Duo), where the window may fold down its middle.

enum Midline {
    /// Where the window's midline is, from the leading edge of the view `geo` measures; nil
    /// where that leaves less than `least` on either side, or off the iPhone (the Mac's window
    /// has a sidebar and no fold).
    ///
    /// The system keeps a rail of its own on the far side of the unfolded Duo (the status bar
    /// and the tabs), which reaches a screen as a safe-area inset: centring on the screen's own
    /// middle would put the gutter half that inset away from the fold. So the window's width is
    /// the view's far edge in the window plus the inset beyond it (measuring a view that ignores
    /// safe areas does not see past that rail: this was measured).
    static func split(_ geo: GeometryProxy, direction: LayoutDirection, least: CGFloat) -> CGFloat? {
        #if os(iOS)
        // `.global` is the window's space, in physical left and right whatever the language.
        let frame = geo.frame(in: .global)
        let insets = geo.safeAreaInsets
        let beyond = direction == .leftToRight ? insets.trailing : insets.leading
        let window = frame.maxX + beyond
        let fromLeft = window / 2 - frame.minX
        let fromLeading = direction == .leftToRight ? fromLeft : frame.width - fromLeft
        guard fromLeading >= least, frame.width - fromLeading >= least else { return nil }
        return fromLeading
        #else
        return nil
        #endif
    }
}

/// Two columns either side of a gutter centred on `split` (from the leading edge): the first
/// between the leading inset and the gutter, the second between the gutter and the trailing
/// inset, each as wide as its side allows up to `widest`, centred on its side, at the top.
struct MidlineColumns: Layout {
    let split: CGFloat
    let gap: CGFloat
    let inset: CGFloat
    let widest: [CGFloat]

    /// The narrowest a column may get before the midline is given up.
    static let narrowest: CGFloat = 280

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sides = [
            (from: bounds.minX + inset, to: bounds.minX + split - gap / 2),
            (from: bounds.minX + split + gap / 2, to: bounds.maxX - inset),
        ]
        for (i, subview) in subviews.prefix(2).enumerated() {
            let side = sides[i]
            let room = max(0, side.to - side.from)
            let width = min(room, i < widest.count ? widest[i] : room)
            let x = side.from + (room - width) / 2
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}


extension View {
    /// Runs `action` with what `transform` makes of this view's geometry: when it first
    /// appears, and whenever it changes after. (`onGeometryChange` reports changes only, so a
    /// page pushed at its final size never hears of it.)
    func onGeometry<T: Equatable & Sendable>(_ transform: @escaping @Sendable (GeometryProxy) -> T, action: @escaping (T) -> Void) -> some View {
        background {
            GeometryReader { geo in
                let value = transform(geo)
                Color.clear
                    .onAppear { action(value) }
                    .onChange(of: value) { _, now in action(now) }
            }
        }
    }
}
