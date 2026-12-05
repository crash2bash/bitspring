import BitSpringModel
import SwiftUI

// The faces (Cover, Signal, Lyrics) changing on the phone: with the direction of the choice,
// and under the finger.

/// Where the faces are between one and the next: the face shown, the one coming (while a change
/// or a drag is under way) and how far it has come. Shared by the stage and the switch, so the
/// switch's pill follows a drag.
@MainActor
@Observable
final class FaceFlow {
    /// The face drawn as settled.
    var shown: Face
    /// The face coming in, while a change is under way.
    var coming: Face?
    /// 0 … 1: how far `coming` has come.
    var progress: CGFloat = 0
    /// The finger's travel across the face, while it drags (the face shown follows it).
    var drag: CGFloat = 0
    /// A drag moves the switch's pill (a tap lets the switch move it by itself).
    var byFinger = false

    init(_ face: Face) {
        shown = face
    }

    static let order: [Face] = [.cover, .signal, .lyrics]

    static func index(_ face: Face) -> CGFloat {
        CGFloat(order.firstIndex(of: face) ?? 0)
    }

    /// +1 when `coming` sits after `shown` in the switch, -1 before it.
    var direction: CGFloat {
        guard let coming else { return 0 }
        return Self.index(coming) > Self.index(shown) ? 1 : -1
    }

    /// Where the switch's pill stands while a drag moves it; nil otherwise.
    var pill: CGFloat? {
        guard byFinger, let coming else { return nil }
        let a = Self.index(shown), b = Self.index(coming)
        return a + (b - a) * progress
    }
}

/// The face picked, in the space between the switch and the title: changed by the switch (the
/// face leaving a little toward its side of the switch, fading with a touch of blur, the new one
/// arriving from the other side, in `Motion.content`), or paged by a horizontal drag across it
/// (the face following the finger, the next one coming up as it goes; released, it settles on
/// the nearer face). Under Reduce Motion the faces only cross-fade, by the finger too.
struct FaceStage<Content: View>: View {
    let face: Face
    let flow: FaceFlow
    /// Faces that can't be paged to now (the lyrics with nothing playing).
    var unavailable: Set<Face> = []
    let pick: (Face) -> Void
    @ViewBuilder let content: (Face) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    /// The drag's axis, once it is clear (only a horizontal one pages).
    @State private var horizontal: Bool?
    @State private var width: CGFloat = 1

    var body: some View {
        let dir = flow.direction
        let p = flow.progress
        ZStack {
            content(flow.shown)
                .modifier(FaceLeave(at: -dir * p, drag: flow.drag, reduceMotion: reduceMotion))
                .zIndex(0)
            if let coming = flow.coming {
                content(coming)
                    .modifier(FaceLeave(at: dir * (1 - p), drag: 0, reduceMotion: reduceMotion))
                    .zIndex(1)
                    // (Not touched until it has arrived.)
                    .allowsHitTesting(p > 0.99)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        // (On the cover a sideways swipe changes the track: the faces page from the others.)
        .simultaneousGesture(paging, including: flow.shown == .cover && flow.coming == nil ? .subviews : .all)
        .onChange(of: face) { _, now in change(to: now) }
        // (Chosen elsewhere while the faces weren't shown: the Duo unfolded, say.)
        .onAppear {
            if flow.coming == nil, flow.shown != face { flow.shown = face }
        }
    }

    /// The switch (or anything else) chose another face.
    private func change(to face: Face) {
        // A drag let go on this face: it is already on its way.
        if flow.coming == face { return }
        settle()
        guard face != flow.shown else { return }
        withTransaction(Moves.still) {
            flow.coming = face
            flow.progress = 0
            flow.drag = 0
            flow.byFinger = false
        }
        withAnimation(Motion.moving(Motion.content, reduceMotion)) {
            flow.progress = 1
        } completion: {
            if flow.coming == face { settle() }
        }
    }

    /// Whatever is under way, finished at once.
    private func settle() {
        withTransaction(Moves.still) {
            if let coming = flow.coming, flow.progress > 0.5 { flow.shown = coming }
            flow.coming = nil
            flow.progress = 0
            flow.drag = 0
            flow.byFinger = false
        }
    }

    /// The faces paged by a horizontal drag across them.
    private var paging: some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { g in
                let dx = g.translation.width, dy = g.translation.height
                if horizontal == nil {
                    // A drag that starts sideways pages; one that starts up or down is the
                    // face's own (the words scrolling).
                    horizontal = abs(dx) > abs(dy) * 1.2
                    if horizontal == true {
                        settle()
                    }
                }
                guard horizontal == true else { return }
                // (In a right-to-left language the switch's order runs from the right.)
                let ahead = (layoutDirection == .rightToLeft ? dx > 0 : dx < 0)
                let neighbour = self.neighbour(of: flow.shown, ahead: ahead)
                withTransaction(Moves.still) {
                    flow.byFinger = true
                    if let neighbour {
                        flow.coming = neighbour
                        flow.drag = reduceMotion ? 0 : dx
                        flow.progress = min(abs(dx) / width, 1)
                    } else {
                        // The last face: it gives a little and no more.
                        flow.coming = nil
                        flow.progress = 0
                        flow.drag = reduceMotion ? 0 : dx * Moves.edgeGive
                    }
                }
            }
            .onEnded { g in
                defer { horizontal = nil }
                guard horizontal == true else { return }
                let dx = g.translation.width
                let speed = g.velocity.width
                let goes = abs(dx) > width * Moves.pageCommit || (abs(speed) > Moves.flick && speed.sign == dx.sign)
                let animation = Motion.moving(Motion.content, reduceMotion)
                if let coming = flow.coming, goes {
                    pick(coming)
                    withAnimation(animation) {
                        flow.progress = 1
                    } completion: {
                        if flow.coming == coming { settle() }
                    }
                } else {
                    withAnimation(animation) {
                        flow.progress = 0
                        flow.drag = 0
                    } completion: {
                        if flow.progress == 0 {
                            flow.coming = nil
                            flow.byFinger = false
                        }
                    }
                }
            }
    }

    private func neighbour(of face: Face, ahead: Bool) -> Face? {
        let order = FaceFlow.order.filter { !unavailable.contains($0) }
        guard let i = order.firstIndex(of: face) else { return nil }
        let j = ahead ? i + 1 : i - 1
        return order.indices.contains(j) ? order[j] : nil
    }
}

/// A face on its way: `at` -1 … 1 from in place to gone toward the leading or the trailing side
/// (`Motion.travel`), fading and blurring as it goes; `drag` the finger's own travel on top.
/// Under Reduce Motion only the fade.
private struct FaceLeave: ViewModifier {
    let at: CGFloat
    let drag: CGFloat
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .offset(x: reduceMotion ? 0 : at * Motion.travel + drag)
            .blur(radius: reduceMotion ? 0 : abs(at) * Moves.leaveBlur)
            .opacity(1 - abs(at))
    }
}
