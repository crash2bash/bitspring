import BitSpringModel
import SwiftUI

// The phone's motion, on top of ``Motion``: the few numbers its timings don't say (how far a
// thing travels or swells), the one style every bare key presses with, and the pieces that
// several screens move with (the play key's glyph, the direction a new track came from).
// Every timing here is one of Motion's.

/// What ``Motion`` leaves to the screens that use it: distances and sizes, no timings.
enum Moves {
    /// How far the heart swells when it is filled, before it settles (in `Motion.control`).
    static let popScale: CGFloat = 1.18
    /// Where a new cover, and the player at launch, grow from.
    static let arriveScale: CGFloat = 0.97
    /// How much a leaving face blurs as it fades.
    static let leaveBlur: CGFloat = 3
    /// How far previous and next nudge their icon their own way.
    static let nudge: CGFloat = 5
    /// The seek bar under the finger: the track's thickness, the knob's side.
    static let seekTrackHeld: CGFloat = 7
    static let seekKnobHeld: CGFloat = 20
    /// A drag that pages: past this share of the width it goes on to the next page (or past
    /// `flick` points a second, however short).
    static let pageCommit: CGFloat = 0.32
    static let flick: CGFloat = 500
    /// How far past the last page a drag may go, as a share of the finger's travel.
    static let edgeGive: CGFloat = 0.25
    /// The play key's glow at the height of its swell, as a share of its glow at rest (more).
    static let swell: Double = 1.9
    /// The shelf's tile under the finger.
    static let tileSink: CGFloat = 0.97
    /// The signal's lamp at the height of its pulse.
    static let lampPulse: CGFloat = 1.45

    /// No animation at all: what a finger moves follows it, and no `animation(_:value:)`
    /// further up may take it over.
    static var still: Transaction {
        var t = Transaction(animation: nil)
        t.disablesAnimations = true
        return t
    }

    /// `change` made under the finger: at once, nothing animating it.
    @MainActor
    static func underFinger(_ change: () -> Void) {
        withTransaction(still, change)
    }
}

extension Motion {
    /// `animation`, or the cross-fade that stands in for it under Reduce Motion.
    static func moving(_ animation: Animation, _ reduceMotion: Bool) -> Animation {
        reduceMotion ? fade : animation
    }

    /// `transition`, or a cross-fade under Reduce Motion.
    static func reducedTransition(_ reduceMotion: Bool, _ transition: AnyTransition) -> AnyTransition {
        reduceMotion ? .opacity : transition
    }
}

/// A picture that changes (the playing cover, wherever it shows): the new one fades in over the
/// old, growing from `Moves.arriveScale`, in `Motion.content`; a cross-fade under Reduce Motion.
struct ArtChange<Content: View>: View {
    let image: CGImage?
    @ViewBuilder let content: (CGImage?) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let key = image.map(ObjectIdentifier.init)
        ZStack {
            content(image)
                .id(key)
                .transition(.asymmetric(insertion: Motion.reducedTransition(reduceMotion, .opacity.combined(with: .scale(scale: Moves.arriveScale))), removal: .opacity))
        }
        .animation(Motion.moving(Motion.content, reduceMotion), value: key)
    }
}

// MARK: - Keys

/// A key that is its icon alone (the transport, the heart, the lyrics key, a row's keys): down
/// under the finger at once, to `Motion.pressedScale` and `Motion.pressedOpacity`, and back up
/// in `Motion.press`. With Reduce Motion it only dims. (Keys of the system's interactive glass
/// answer by themselves and don't take this.)
struct BareKeyPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        configuration.label
            .scaleEffect(down && !reduceMotion ? Motion.pressedScale : 1)
            .opacity(down ? Motion.pressedOpacity : 1)
            // Down within the frame, up with the press's spring.
            .animation(down ? nil : Motion.press, value: down)
    }
}

/// A tile or a row's picture that sinks a little under the finger and comes back up (the
/// shelf's tiles): `Moves.tileSink`, in `Motion.press`.
struct SinkPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        configuration.label
            .scaleEffect(down && !reduceMotion ? Moves.tileSink : 1)
            .opacity(down && reduceMotion ? Motion.pressedOpacity : 1)
            .animation(Motion.press, value: down)
    }
}

// MARK: - The play key's glyph

/// The play triangle and the pause bars as one shape, `pause` from 0 (the triangle) to 1 (the
/// bars): the triangle's two halves become the two bars, so a change morphs rather than swaps.
/// In the design's 20-point box (DesignIcon.play and .pause). The bars' 1-point corners come from
/// a round-joined outline as wide as `pause` makes it (none on the triangle).
struct PlayPauseShape: Shape {
    var pause: CGFloat

    var animatableData: CGFloat {
        get { pause }
        set { pause = newValue }
    }

    // The triangle (6.2,3.5) (6.2,16.5) (17,10) cut at x 11.6; the bars' outlines inset by
    // their corner radius (1) so the round outline brings them back to 4.2–8.2 and 11.8–15.8.
    private static let play: [CGPoint] = [
        CGPoint(x: 6.2, y: 3.5), CGPoint(x: 11.6, y: 6.75), CGPoint(x: 11.6, y: 13.25), CGPoint(x: 6.2, y: 16.5),
        CGPoint(x: 11.6, y: 6.75), CGPoint(x: 17, y: 10), CGPoint(x: 17, y: 10), CGPoint(x: 11.6, y: 13.25),
    ]
    private static let bars: [CGPoint] = [
        CGPoint(x: 5.2, y: 4), CGPoint(x: 7.2, y: 4), CGPoint(x: 7.2, y: 16), CGPoint(x: 5.2, y: 16),
        CGPoint(x: 12.8, y: 4), CGPoint(x: 14.8, y: 4), CGPoint(x: 14.8, y: 16), CGPoint(x: 12.8, y: 16),
    ]

    func path(in rect: CGRect) -> Path {
        let k = min(max(pause, 0), 1)
        let sx = rect.width / 20, sy = rect.height / 20
        var path = Path()
        for piece in 0..<2 {
            let points = (0..<4).map { i -> CGPoint in
                let a = Self.play[piece * 4 + i], b = Self.bars[piece * 4 + i]
                return CGPoint(x: rect.minX + (a.x + (b.x - a.x) * k) * sx, y: rect.minY + (a.y + (b.y - a.y) * k) * sy)
            }
            path.addLines(points)
            path.closeSubpath()
        }
        // The bars' corners: the outline, round-joined, one radius wide each side.
        let width = 2 * k * sx
        guard width > 0.01 else { return path }
        return path.union(path.strokedPath(StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)))
    }
}

/// The glyph in the foreground style, `side` points square, morphing in `Motion.control` (a
/// cross-fade under Reduce Motion).
struct PlayPauseGlyph: View {
    let playing: Bool
    let side: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                ZStack {
                    glyph(0).opacity(playing ? 0 : 1)
                    glyph(1).opacity(playing ? 1 : 0)
                }
                .animation(Motion.fade, value: playing)
            } else {
                glyph(playing ? 1 : 0)
                    .animation(Motion.control, value: playing)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    private func glyph(_ pause: CGFloat) -> some View {
        PlayPauseShape(pause: pause).fill(.foreground)
    }
}

// MARK: - Which way a new track came

/// Which way the playing track last moved through the queue, for the screens that show the
/// change (the cover, the title block): set by the key or the swipe that asks for the move,
/// before the track changes, so what leaves already knows its way out. A track that comes by
/// itself (the end of the last one, the queue) moves forward.
@MainActor
@Observable
final class TrackTurn {
    /// +1: to the next track (the old leaves toward the leading side, the new comes from the
    /// trailing side); -1: back.
    private(set) var direction: CGFloat = 1

    /// The player is being opened from the mini player: it fades in, its face growing into
    /// place. (A tab can't zoom out of another tab's view: the system switches tabs at once, so
    /// this is the plainest honest stand-in for the cover growing out of the mini cover.)
    var arriving = false

    func arrive() {
        Moves.underFinger { arriving = true }
    }

    func heading(_ direction: CGFloat) {
        if self.direction != direction { self.direction = direction }
    }

    /// The way from `from` to `to` in a queue of `count` (with its ends meeting on repeat).
    func heading(from: Int, to: Int, count: Int) {
        guard from != to else { return }
        if from == count - 1 && to == 0 { return heading(1) }
        if from == 0 && to == count - 1 && count > 2 { return heading(-1) }
        heading(to > from ? 1 : -1)
    }
}

extension EnvironmentValues {
    @Entry var trackTurn: TrackTurn?
}

/// The title block and the like, sliding out toward one side and in from the other as a new
/// track comes (`Motion.travel`), fading as they go; a cross-fade under Reduce Motion.
struct TurnSlide: ViewModifier {
    /// -1 … 1: off to the leading side, in place, off to the trailing side.
    let at: CGFloat

    func body(content: Content) -> some View {
        content
            .offset(x: at * Motion.travel)
            .opacity(1 - abs(at))
    }
}

extension AnyTransition {
    /// In from the side `direction` points to, out toward the other (a track's change).
    static func turn(_ direction: CGFloat, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: TurnSlide(at: direction), identity: TurnSlide(at: 0)),
            removal: .modifier(active: TurnSlide(at: -direction), identity: TurnSlide(at: 0))
        )
    }
}

// MARK: - Once per launch

/// The one arranged moment of a launch: the player's parts arriving one after another (the
/// backdrop fading in, the face growing from `Moves.arriveScale` with it, the title, the seek
/// bar and the keys following `Motion.stagger` apart, each in `Motion.content`: all done within
/// 0.6 s), once the core has said what plays (so the moment shows the track, not the empty
/// player a moment before it). Only the first screen a launch shows; never again until the
/// next launch.
@MainActor
@Observable
final class LaunchMoment {
    static let shared = LaunchMoment()
    /// The first screen has been shown: nothing arrives like this again.
    @ObservationIgnored static var done = false
    /// The core has answered (or waited for long enough): the parts may arrive.
    private(set) var ready = false
    /// The moment is over: a change from here on is the listener's (the title block's first
    /// words, there before the moment, don't slide in).
    private(set) var settled = false

    func go() {
        guard !ready else { return }
        ready = true
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            settled = true
        }
    }
}

struct LaunchArrival: ViewModifier {
    enum Way { case fade, grow, rise }

    let order: Int
    var way = Way.rise
    @State private var shown = LaunchMoment.done
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let moving = !shown && !reduceMotion
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(moving && way == .grow ? Moves.arriveScale : 1)
            .offset(y: moving && way == .rise ? Motion.travel / 2 : 0)
            .onChange(of: LaunchMoment.shared.ready, initial: true) { _, ready in
                guard ready, !shown else { return }
                withAnimation(Motion.moving(Motion.content, reduceMotion).delay(Double(order) * Motion.stagger)) { shown = true }
            }
    }
}

extension View {
    /// Arrives with the launch's moment, `order` steps of `Motion.stagger` after the first.
    func arrivesAtLaunch(_ order: Int, _ way: LaunchArrival.Way = .rise) -> some View {
        modifier(LaunchArrival(order: order, way: way))
    }
}
