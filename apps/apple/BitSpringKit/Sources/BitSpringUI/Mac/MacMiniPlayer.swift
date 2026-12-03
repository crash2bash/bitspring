#if os(macOS)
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
                Button { model.goToLibrary(.album) } label: {
                    ZStack {
                        Web.slate700
                        if let cover = model.cover { Image(decorative: cover, scale: 1).resizable().interpolation(.high).scaledToFill() }
                    }
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .circular))
                    .boxShadows(RoundedRectangle(cornerRadius: 9, style: .circular), [.outer(0, 0, 0, 1, .white.opacity(0.08))])
                    .contentShape(Rectangle())
                }
                .buttonStyle(WebPressStyle(scale: 0.95))
                .disabled(store.testing)
                .help(s.t("mini.openAlbum"))
                .accessibilityLabel(now.album.map { s.t("mini.openAlbumNamed", ["album": $0]) } ?? s.t("mini.openAlbum"))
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
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(exact ? Web.brass : Web.violet)
                            .frame(width: 7, height: 7)
                            .boxShadows(Circle(), [.outer(0, 0, 8, 0, (exact ? Web.brass : Web.violet).opacity(0.7))])
                        Text(s.miniSignal(now, exact: exact))
                            .font(Web.font(.regular, 13))
                            .foregroundStyle(exact ? Web.brass : Web.violet)
                            .fixedSize()
                    }
                    .padding(.trailing, 10)
                    Color.clear.frame(width: 0, height: 0)
                }
                .accessibilityElement(children: .combine)
                .animation(.easeInOut(duration: 1.6), value: store.signal)
                HStack(spacing: 6) {
                    QuietKey(icon: WebIcon.Mock.previous, size: 34, iconSize: 17, colour: Web.porcelain, enabled: !store.testing, label: s.t("common.prev")) { store.previous() }
                        .help(keyHint(s.t("common.prev"), "⌘←"))
                    MiniPlay(playing: store.playing, enabled: !store.loading, signal: store.signal) { store.togglePause() }
                        .accessibilityLabel(s.t(store.playing ? "common.pause" : "common.play"))
                        .help(keyHint(s.t(store.playing ? "common.pause" : "common.play"), s.t("keys.space")))
                    QuietKey(icon: WebIcon.Mock.next, size: 34, iconSize: 17, colour: Web.porcelain, enabled: store.canNext && !store.testing, label: s.t("common.next")) { store.next() }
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
            .overlay(alignment: .bottom) {
                MiniProgress(colour: live)
                    .padding(.horizontal, 21)
                    .padding(.bottom, 1)
            }
            .glassSurface(RoundedRectangle(cornerRadius: 20, style: .circular))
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
/// signal's colour over a faint fill of it, a glow of it around, the sign (14) in it.
private struct MiniPlay: View {
    let playing: Bool
    let enabled: Bool
    let signal: SignalState
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let live = Web.live(signal)
        Button(action: action) {
            Hovering { over in
                SVGIcon(layers: playing ? WebIcon.Mock.pause : WebIcon.Design.play, box: CGSize(width: 20, height: 20), width: 14)
                    .foregroundStyle(enabled ? live : Color.white.opacity(0.3))
                    .id(playing)
                    .transition(reduceMotion ? .identity : .scale(scale: 0.4).combined(with: .opacity))
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Web.mix(Web.liveRGB(signal), over ? 0.16 : 0.09, (22, 30, 38, 0.5))))
                    .overlay(Circle().strokeBorder(enabled ? live : Web.glassEdge, lineWidth: 1.5))
                    .boxShadows(Circle(), enabled ? [.outer(0, 0, 34, 0, live.opacity(0.28)), .inset(0, 1, 0, 0, .white.opacity(0.12))] : [])
                    .contentShape(Circle())
                    .animation(reduceMotion ? nil : Web.bouncy, value: playing)
                    .animation(.easeInOut(duration: 0.6), value: signal)
            }
        }
        .buttonStyle(WebPressStyle())
        .disabled(!enabled)
    }
}

/// How far the track has got: 2 points along the pane's foot, white 10 % with what has played in
/// the signal's colour.
private struct MiniProgress: View {
    let colour: Color
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        TimelineView(.periodic(from: .now, by: store.playing ? 0.5 : 3600)) { _ in
            let d = store.status.duration
            let f = d > 0 ? min(max(store.position() / d, 0), 1) : 0
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(colour).frame(width: geo.size.width * f)
                }
            }
            .frame(height: 2)
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

/// The page fading out under the mini player (`.fade`): 130 high at the window's foot, clear at
/// its top, the ground at 92 % from 62 % down.
struct MiniFade: View {
    var body: some View {
        LinearGradient(stops: [
            .init(color: Web.ground.opacity(0), location: 0),
            .init(color: Web.ground.opacity(0.92), location: 0.62),
            .init(color: Web.ground.opacity(0.92), location: 1),
        ], startPoint: .top, endPoint: .bottom)
        .frame(height: 130)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
