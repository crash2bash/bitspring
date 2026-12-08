#if os(macOS)
import AppKit
import BitSpringModel
import SwiftUI

/// What plays, floating over the foot of the Library and the Equalizer (mac-library.html
/// `.mini`): a pane of glass 62 high (radius 20), 44 in from the leading edge, 36 from the
/// trailing one, 18 from the bottom, the page fading out under it (`.fade`). The cover (46,
/// radius 9; a click opens its album), the title (14.5 semibold; the player) and the artist (13;
/// the artist's page), the signal in words in its colour, then previous, play (a ring of 40 in
/// the signal's colour), next, a rule, and the queue in a popover; how far the track has got as a
/// 2-point line in the signal's colour along its foot.
struct MacMiniPlayer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var queueOpen = false

    var body: some View {
        let store = model.store
        if let now = store.now {
            let live = Web.live(store.signal)
            let exact = store.signal == .bitPerfect
            HStack(spacing: 14) {
                // The cover: back to where the queue was started; its menu (a right-click) offers
                // its album, artist and folder.
                Button { model.goToSource() } label: {
                    ZStack {
                        Web.slate700
                        if let cover = model.cover {
                            Image(decorative: cover, scale: 1).resizable().interpolation(.high).scaledToFill()
                                .id(ObjectIdentifier(cover))
                                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: MacMotion.coverScale)), removal: .opacity))
                        }
                    }
                    .animation(Motion.content, value: model.cover.map(ObjectIdentifier.init))
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .circular))
                    .boxShadows(RoundedRectangle(cornerRadius: 9, style: .circular), [.outer(0, 0, 0, 1, .white.opacity(0.08))])
                    .contentShape(Rectangle())
                }
                .buttonStyle(MacKeyStyle())
                .disabled(store.testing)
                .help(s.t("np.openSource"))
                .accessibilityLabel(s.t("np.openSource"))
                .accessibilityValue(now.album ?? "")
                .contextMenu { if !store.testing { GoToLibrary(openAlbum: "mini.openAlbum", openArtist: "mini.openArtist") } }
                VStack(alignment: .leading, spacing: 3) {
                    Button { model.tab = .player } label: {
                        Text(now.title)
                            .font(Web.font(.semibold, 14.5))
                            .foregroundStyle(Web.porcelain)
                            .frame(height: 18)
                    }
                    .buttonStyle(.plain)
                    .help(s.t("mini.openPlayer"))
                    if let artist = now.artist {
                        Hovering { over in
                            Button { model.goToLibrary(.artist) } label: {
                                Text(store.testing ? artist : s.artistLabel(artist))
                                    .font(Web.font(.regular, 13))
                                    .foregroundStyle(over && !store.testing ? Web.porcelain : Web.mist)
                                    .frame(height: 16)
                            }
                            .buttonStyle(.plain)
                            .disabled(store.testing)
                        }
                        .help(s.t("mini.openArtist"))
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contextMenu { GoToLibrary(openAlbum: "mini.openAlbum", openArtist: "mini.openArtist") }
                // (Where the pane is short of room, the words give way first.)
                if let live = store.liveNow, store.signal != .none {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(exact ? Web.brass : Web.violet)
                                .frame(width: 7, height: 7)
                                .boxShadows(Circle(), [.outer(0, 0, 8, 0, (exact ? Web.brass : Web.violet).opacity(0.7))])
                            Text(s.miniSignal(live, exact: exact))
                                .font(Web.font(.regular, 13))
                                .foregroundStyle(exact ? Web.brass : Web.violet)
                                .fixedSize()
                        }
                        .padding(.trailing, 10)
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .accessibilityElement(children: .combine)
                    .animation(Motion.signal, value: store.signal)
                }
                HStack(spacing: 6) {
                    QuietKey(icon: WebIcon.Mock.previous, size: 34, iconSize: 17, colour: Web.porcelain, enabled: !store.testing, label: s.t("common.prev"), answer: .nudge(-MacMotion.nudge)) { store.previous() }
                        .help(keyHint(s.t("common.prev"), "⌘←"))
                    MiniPlay(playing: store.playing, enabled: !store.loading, signal: store.signal) { store.togglePause() }
                        .accessibilityLabel(s.t(store.playing ? "common.pause" : "common.play"))
                        .help(keyHint(s.t(store.playing ? "common.pause" : "common.play"), s.t("keys.space")))
                    QuietKey(icon: WebIcon.Mock.next, size: 34, iconSize: 17, colour: Web.porcelain, enabled: store.canNext && !store.testing, label: s.t("common.next"), answer: .nudge(MacMotion.nudge)) { store.next() }
                        .help(keyHint(s.t("common.next"), "⌘→"))
                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(width: 1, height: 22)
                        .padding(.horizontal, 6)
                        .accessibilityHidden(true)
                    QuietKey(icon: WebIcon.Mock.queue, size: 34, iconSize: 17, colour: Web.porcelain, on: queueOpen, label: s.t("nav.queue")) { queueOpen.toggle() }
                        .help(s.t("nav.queue"))
                        .popover(isPresented: $queueOpen, arrowEdge: .top) {
                            MacQueuePopover()
                                .environment(model)
                                .environment(\.strings, s)
                                .environment(\.layoutDirection, s.locale.rtl ? .rightToLeft : .leftToRight)
                        }
                }
                .environment(\.layoutDirection, .leftToRight)
            }
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .frame(height: 60)
            .padding(1)
            .glassSurface(RoundedRectangle(cornerRadius: 20, style: .circular))
            .overlay(alignment: .bottom) {
                MiniProgress(colour: live)
                    .padding(.horizontal, 21)
                    .padding(.bottom, 1)
            }
            .accessibilityElement(children: .contain)
            #if DEBUG
            // `-queuePopover YES` (screenshots): the queue open once the window is up.
            .task {
                guard UserDefaults.standard.bool(forKey: "queuePopover") else { return }
                try? await Task.sleep(for: .seconds(1.5))
                queueOpen = true
            }
            #endif
        }
    }
}

/// The queue from the mini player: Now Playing's rows in the system's popover glass.
private struct MacQueuePopover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let rows = CGFloat(max(model.store.queue.count, 1))
        MacQueueList()
            .padding(EdgeInsets(top: 16, leading: 14, bottom: 14, trailing: 14))
            .frame(width: 400, height: min(560, 66 + rows * 38))
    }
}

/// Play and pause in the mini player (mac-library.html `.mkeys .play`): a ring of 40 (1.5) in the
/// signal's colour over a faint fill of it, a glow of it around, the sign (14) in it: the same
/// glyph turning from one sign into the other as Now Playing's, the same swell of the glow.
private struct MiniPlay: View {
    let playing: Bool
    let enabled: Bool
    let signal: SignalState
    let action: () -> Void

    var body: some View {
        let live = Web.live(signal)
        Button(action: action) {
            Hovering { over in
                MacPlayGlyphView(playing: playing, colour: enabled ? live : Color.white.opacity(0.3), size: 14)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Web.mix(Web.liveRGB(signal), over ? 0.16 : 0.09, (22, 30, 38, 0.5))))
                    .overlay(Circle().strokeBorder(enabled ? live : Web.glassEdge, lineWidth: 1.5))
                    .boxShadows(Circle(), enabled ? [.outer(0, 0, 34, 0, live.opacity(0.28)), .inset(0, 1, 0, 0, .white.opacity(0.12))] : [])
                    .background { if enabled { MacRingSwell(colour: live, trigger: playing) } }
                    .contentShape(Circle())
                    .animation(Motion.hover, value: over)
                    .animation(Motion.signal, value: signal)
            }
        }
        .buttonStyle(MacKeyStyle())
        .disabled(!enabled)
    }
}

/// How far the track has got: 2 points along the pane's foot, white 10 % with what has played in
/// the signal's colour. It moves evenly: the line is handed to Core Animation with where it is and
/// how fast the track goes on, and the system draws it going (on its own render thread, not a
/// redraw of the window per step); a seek, a new track or a pause hands it the new start.
private struct MiniProgress: View {
    let colour: Color
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        let d = store.duration
        let f = d > 0 ? min(max(store.position() / d, 0), 1) : 0
        MiniProgressLine(fraction: f, rate: store.playing && d > 0 ? 1 / d : 0, colour: NSColor(colour))
            .frame(height: 2)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
    }
}

private struct MiniProgressLine: NSViewRepresentable {
    let fraction: Double
    /// The share of the track played per second (0: paused).
    let rate: Double
    let colour: NSColor

    func makeNSView(context: Context) -> Line { Line() }

    func updateNSView(_ view: Line, context: Context) {
        view.update(fraction: fraction, rate: rate, colour: colour)
    }

    final class Line: NSView {
        private let track = CALayer()
        private let played = CALayer()
        private var from = 0.0
        private var since = CACurrentMediaTime()
        private var rate = 0.0

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            for l in [track, played] {
                l.cornerRadius = 1
                layer?.addSublayer(l)
            }
            track.backgroundColor = NSColor.white.withAlphaComponent(0.1).cgColor
            played.anchorPoint = CGPoint(x: 0, y: 0.5)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            track.frame = bounds
            CATransaction.commit()
            restart(at: now, rate: rate)
        }

        /// Where the line is by its own going.
        private var now: Double { min(1, from + (CACurrentMediaTime() - since) * rate) }

        func update(fraction: Double, rate: Double, colour: NSColor) {
            if played.backgroundColor != colour.cgColor {
                CATransaction.begin()
                // (The signal's colour, in ``Motion/signal``'s half second.)
                CATransaction.setAnimationDuration(0.5)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
                played.backgroundColor = colour.cgColor
                CATransaction.commit()
            }
            // (Only where it is somewhere else than its own going says: a seek, a new track, a
            // pause; not for each reading of a clock that agrees.)
            if rate != self.rate || abs(now - fraction) * bounds.width > 1 {
                restart(at: fraction, rate: rate)
            }
        }

        private func restart(at fraction: Double, rate: Double) {
            from = fraction
            since = CACurrentMediaTime()
            self.rate = rate
            let w = bounds.width, h = bounds.height
            played.removeAllAnimations()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            played.bounds = CGRect(x: 0, y: 0, width: w * fraction, height: h)
            played.position = CGPoint(x: 0, y: h / 2)
            CATransaction.commit()
            guard rate > 0, fraction < 1, w > 0 else { return }
            let going = CABasicAnimation(keyPath: "bounds.size.width")
            going.fromValue = w * fraction
            going.toValue = w
            going.duration = (1 - fraction) / rate
            going.timingFunction = CAMediaTimingFunction(name: .linear)
            going.fillMode = .forwards
            going.isRemovedOnCompletion = false
            played.add(going, forKey: "going")
        }
    }
}

/// The page fading out under the mini player (`.fade`), as the mask of the page: whole down to
/// 130 above the window's foot, from there fading to 8 % at 62 % of the way down (where the web
/// UI's ground reached 92 %), so the backdrop shows through rather than a ground laid over it.
/// `on`: the mini player shows; without it the page is whole to its foot.
struct MiniFade: View {
    let on: Bool

    var body: some View {
        let rest = on ? 0.08 : 1
        VStack(spacing: 0) {
            Color.black
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black.opacity(rest), location: 0.62),
                .init(color: .black.opacity(rest), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .frame(height: 130)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
