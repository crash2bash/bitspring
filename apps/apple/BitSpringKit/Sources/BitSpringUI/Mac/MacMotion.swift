#if os(macOS)
import BitSpringModel
import SwiftUI

// How the Mac's window moves, on top of ``Motion`` (whose rules and timings everything here
// follows): the one button style of the bare keys, the play key's glyph that turns from the
// pause bars into the triangle, the way one screen gives way to the next, a page's parts
// arriving, the nudge of previous and next, and the one arranged moment at launch.

/// The Mac's own sizes of motion (the timings are all ``Motion``'s).
enum MacMotion {
    /// A screen going out under the header's tabs blurs this far as it fades.
    static let screenBlur: CGFloat = 4
    /// A new cover grows from this to its size as it fades in over the last.
    static let coverScale: CGFloat = 0.97
    /// How far previous and next nudge their icon their own way.
    static let nudge: CGFloat = 3
    /// A popover's part coming with a choice grows in from this.
    static let partScale: CGFloat = 0.97
    /// The heart filling: this big at its fullest, then settled.
    static let heartPop: CGFloat = 1.18
    /// A tile on the shelf pressed: it sinks this far.
    static let tileSink: CGFloat = 0.98
    /// An equalizer dot under the pointer, and held.
    static let dotHover: CGFloat = 1.15
    static let dotHeld: CGFloat = 1.3
    /// The seek bar, at rest and under the pointer.
    static let seekThin: CGFloat = 4
    static let seekThick: CGFloat = 6
    /// The seek bar's knob under the pointer, and held.
    static let knobHover: CGFloat = 1.15
    static let knobHeld: CGFloat = 1.35
    /// The signal's lamp at the height of its one pulse when the state changes.
    static let lampPulse: CGFloat = 1.6
    /// Between the chain's lines lighting up one after another.
    static let chainStep: Double = 3 * Motion.stagger
    /// The launch: the record grows from this with the backdrop; all of it done within `launchSpan`.
    static let launchScale: CGFloat = 0.97
    static let launchSpan: Double = 0.6

    /// `animation`, or under Reduce Motion the cross-fade that stands in for it.
    static func or(_ animation: Animation, _ reduceMotion: Bool) -> Animation {
        reduceMotion ? Motion.fade : animation
    }
}

// MARK: - Keys

/// The one style of the bare keys (an icon or words with no glass of their own: the transport,
/// the heart, the lyrics, the Equalizer's tools, a table's keys, the porcelain capsules): pressed,
/// they shrink to ``Motion/pressedScale`` and dim to ``Motion/pressedOpacity`` in ``Motion/press``,
/// and come back the same way, never past their size. Keys of interactive glass answer by
/// themselves and don't take it. Under Reduce Motion they only dim.
struct MacKeyStyle: ButtonStyle {
    var scale: CGFloat = Motion.pressedScale
    /// Whether it dims as well (a tile sinks without dimming).
    var dims = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        configuration.label
            .scaleEffect(down && !reduceMotion ? scale : 1)
            .opacity(down && dims ? Motion.pressedOpacity : 1)
            .animation(MacMotion.or(Motion.press, reduceMotion), value: down)
    }
}

// MARK: - Play and pause

/// The play key's glyph in its 20-point box: the two pause bars (4 wide, radius 1) at 0, the
/// triangle at 1, and in between each bar turning into one half of the triangle (the way Apple's
/// players turn it), so a change is one shape becoming the other rather than a swap.
struct MacPlayGlyph: Shape {
    /// 0: pause, 1: play.
    var t: Double

    var animatableData: Double {
        get { t }
        set { t = newValue }
    }

    // The bars inset by their radius (the radius comes back as a round stroke of twice it), and
    // the triangle M6.2 3.5 V16.5 L17 10 cut down its middle, each as four corners: top leading,
    // top trailing, bottom trailing, bottom leading.
    private static let pause: [[CGPoint]] = [
        [CGPoint(x: 5.2, y: 4), CGPoint(x: 7.2, y: 4), CGPoint(x: 7.2, y: 16), CGPoint(x: 5.2, y: 16)],
        [CGPoint(x: 12.8, y: 4), CGPoint(x: 14.8, y: 4), CGPoint(x: 14.8, y: 16), CGPoint(x: 12.8, y: 16)],
    ]
    private static let play: [[CGPoint]] = [
        [CGPoint(x: 6.2, y: 3.5), CGPoint(x: 11.6, y: 6.75), CGPoint(x: 11.6, y: 13.25), CGPoint(x: 6.2, y: 16.5)],
        [CGPoint(x: 11.6, y: 6.75), CGPoint(x: 17, y: 10), CGPoint(x: 17, y: 10), CGPoint(x: 11.6, y: 13.25)],
    ]

    func path(in rect: CGRect) -> Path {
        let k = min(max(t, 0), 1)
        let sx = rect.width / 20, sy = rect.height / 20
        var quads = Path()
        for q in 0..<2 {
            let corners = (0..<4).map { i -> CGPoint in
                let a = Self.pause[q][i], b = Self.play[q][i]
                return CGPoint(x: rect.minX + (a.x + (b.x - a.x) * k) * sx, y: rect.minY + (a.y + (b.y - a.y) * k) * sy)
            }
            quads.addLines(corners)
            quads.closeSubpath()
        }
        // The bars' rounded corners, gone by the time they are the triangle.
        let round = 2 * (1 - k) * min(sx, sy)
        guard round > 0.01 else { return quads }
        return quads.union(quads.strokedPath(StrokeStyle(lineWidth: round, lineCap: .round, lineJoin: .round)))
    }
}

/// The glyph in the signal's colour: morphing in ``Motion/control``, or under Reduce Motion the
/// two cross-fading.
struct MacPlayGlyphView: View {
    let playing: Bool
    let colour: Color
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                ZStack {
                    MacPlayGlyph(t: 0).fill(colour).opacity(playing ? 1 : 0)
                    MacPlayGlyph(t: 1).fill(colour).opacity(playing ? 0 : 1)
                }
                .animation(Motion.fade, value: playing)
            } else {
                MacPlayGlyph(t: playing ? 0 : 1)
                    .fill(colour)
                    .animation(Motion.control, value: playing)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Screens and pages

/// One screen giving way to the next under the header's tabs: the new one fades in, the old one
/// fades out blurring a little; nothing slides. Under Reduce Motion, a plain cross-fade.
///
/// (The new one no longer grows from a hair smaller: scaled, a page's scroll view was nudged
/// sideways a fraction of a point at a time and could be left a point or so off, the first letters
/// of its lines cut off at its edge.)
struct MacScreenChange: Transition {
    let reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .blur(radius: phase == .didDisappear && !reduceMotion ? MacMotion.screenBlur : 0)
    }
}

extension EnvironmentValues {
    /// How far a page that is coming or going is there (1: shown): its parts fade by it, all
    /// but the cover that travels to or from its tile, which stays whole.
    @Entry var macPageShown: Double = 1
}

/// A page of the Library coming or going: its parts fade (each reading ``macPageShown``), its
/// cover stays whole while it travels.
struct MacPageChange: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.environment(\.macPageShown, phase.isIdentity ? 1 : 0)
    }
}

extension View {
    /// A part of a page that fades as the page comes and goes.
    func macPageFade() -> some View {
        modifier(PageFade())
    }
}

private struct PageFade: ViewModifier {
    @Environment(\.macPageShown) private var shown

    func body(content: Content) -> some View {
        content.opacity(shown)
    }
}

extension EnvironmentValues {
    /// Where an album's cover travels from and to: the shelf's tiles and the album's page share it.
    @Entry var macHero: Namespace.ID?
}

// MARK: - Small answers

extension View {
    /// The icon of previous or next: nudged `by` points its own way and back each time `trigger`
    /// moves on (nothing under Reduce Motion).
    func macNudge(_ by: CGFloat, trigger: Int) -> some View {
        modifier(Nudge(by: by, trigger: trigger))
    }
}

private struct Nudge: ViewModifier {
    let by: CGFloat
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.phaseAnimator([false, true], trigger: trigger) { view, out in
                view.offset(x: out ? by : 0)
            } animation: { out in
                out ? Motion.press : Motion.control
            }
        }
    }
}

// MARK: - A new track

/// Which way the last new track came: forward (next, the queue going on, a later row chosen) or
/// back (previous, an earlier row). Kept outside the views' state so a transition reads it as it
/// runs: the words leaving go the right way even when the direction has just turned.
@MainActor
final class MacTrackTravel {
    private var track: Int64?
    private var index = -1
    private(set) var forward = true

    /// Note the track showing now (called as the view is drawn).
    func follow(track now: Int64?, index at: Int, count: Int) {
        guard now != track else { return }
        if track != nil, now != nil, index >= 0, at >= 0 {
            // (From the last to the first, the queue going round: forward.)
            forward = at >= index || (index == count - 1 && at == 0)
        }
        track = now
        index = at
    }
}

/// A new track's words: they arrive from the side the track comes from, the last ones leave
/// toward the other side (``Motion/travel`` points), both fading: the last quickly
/// (``Motion/press``), so the two are hardly ever seen over each other, the new in
/// ``Motion/content``. Under Reduce Motion they only cross-fade.
struct MacTrackChange: Transition {
    static func both(_ travel: MacTrackTravel, _ reduceMotion: Bool) -> some Transition {
        AsymmetricTransition(
            insertion: MacTrackChange(travel: travel, reduceMotion: reduceMotion).animation(MacMotion.or(Motion.control, reduceMotion).delay(0.12)),
            removal: MacTrackChange(travel: travel, reduceMotion: reduceMotion).animation(.easeOut(duration: 0.12))
        )
    }

    let travel: MacTrackTravel
    let reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        let way: CGFloat = MainActor.assumeIsolated { travel.forward } ? 1 : -1
        let x: CGFloat = reduceMotion ? 0 : phase == .willAppear ? way * Motion.travel : phase == .didDisappear ? -way * Motion.travel : 0
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .offset(x: x)
    }
}

// MARK: - The heart

/// A heart key (the playing track's, an album's, a row's): outlined, and on, filled. Filling, the
/// fill grows out from inside the outline as the heart swells to ``MacMotion/heartPop`` and
/// settles, all in ``Motion/control`` and without a wobble; emptying, the fill shrinks away.
struct MacHeartKey: View {
    let on: Bool
    let size: CGFloat
    let iconSize: CGFloat
    var colour = Web.mist
    var onColour = Web.porcelain
    /// Under the pointer while off (nil: as on).
    var hoverColour: Color?
    var disabledColour = Color.white.opacity(0.3)
    var enabled = true
    /// Set in a round key of glass its own size (``GlassDisc``).
    var glass = false
    let label: String
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Hovering { over in
                let tint = !enabled ? disabledColour : on ? onColour : over ? hoverColour ?? onColour : colour
                ZStack {
                    SVGIcon(layers: WebIcon.Design.heart, box: CGSize(width: 20, height: 20), width: iconSize)
                    SVGIcon(layers: [WebIcon.Layer(d: WebIcon.Design.heartPath, fill: true)], box: CGSize(width: 20, height: 20), width: iconSize)
                        .scaleEffect(on || reduceMotion ? 1 : 0.2)
                        .opacity(on ? 1 : 0)
                }
                .foregroundStyle(tint)
                .phaseAnimator([false, true], trigger: on) { heart, swell in
                    heart.scaleEffect(swell && on && !reduceMotion ? MacMotion.heartPop : 1)
                } animation: { _ in
                    Motion.control
                }
                .animation(MacMotion.or(Motion.control, reduceMotion), value: on)
                .frame(width: size, height: size)
                .background { if glass { GlassDisc(size: size, over: over && enabled) } }
                .contentShape(Circle())
                .animation(Motion.hover, value: over)
            }
        }
        .buttonStyle(MacKeyStyle())
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - The launch

/// The one arranged moment: true until the window's first second has passed, then never again in
/// this run. What takes part reads ``macLaunchIndex`` for its place in the order.
@MainActor
enum MacLaunch {
    /// Whether the launch's moment has been played (once per run).
    static var played = false
}

extension View {
    /// A part of the launch's moment: from nothing (and the record from a little smaller) to
    /// itself, `index` steps of ``Motion/stagger`` after the first. Once per run; nothing moves
    /// under Reduce Motion (it fades).
    func macLaunchPart(_ index: Int, scale: CGFloat = 1) -> some View {
        modifier(LaunchPart(index: index, scale: scale))
    }
}

private struct LaunchPart: ViewModifier {
    let index: Int
    let scale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = MacLaunch.played

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : scale)
            .onAppear {
                guard !shown else { return }
                let delay = Double(index) * Motion.stagger
                withAnimation(MacMotion.or(Motion.content, reduceMotion).delay(delay)) { shown = true }
            }
    }
}
#endif
