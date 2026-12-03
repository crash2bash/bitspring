import BitSpringModel
import SwiftUI

/// What plays, on every tab but the player: the cover (a tap opens its album), the title (the
/// player) and the artist (the artist's page), as the web UI's mini player has them; on the Mac
/// the signal in words; the keys; and a thin line of how far the track has got, in the signal's
/// colour. In the tab bar's accessory the system draws the glass around it; set above a screen
/// it is a pane of its own.
struct MiniPlayer: View {
    enum Placement { case accessory, inset }

    let placement: Placement

    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live
    /// The accessory sits beside a minimised tab bar: only room for the title and the play key.
    @Environment(\.miniPlayerCompact) private var compact

    var body: some View {
        let store = model.store
        if let now = store.now {
            HStack(spacing: 10) {
                // The cover: the album in the library (not the channel test's).
                Button { model.goToLibrary(.album) } label: {
                    CoverThumb(image: model.cover, size: placement == .accessory ? 32 : 44, corner: placement == .accessory ? 8 : 10)
                }
                .buttonStyle(.plain)
                .disabled(store.testing)
                .help(s.t("mini.openAlbum"))
                .accessibilityLabel(now.album.map { s.t("mini.openAlbumNamed", ["album": $0]) } ?? s.t("mini.openAlbum"))
                VStack(alignment: .leading, spacing: 0) {
                    Button { model.tab = .player } label: {
                        Text(now.title)
                            .font(BrandType.label)
                            .foregroundStyle(Palette.on)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help(s.t("mini.openPlayer"))
                    .accessibilityHint(s.t("mini.openPlayer"))
                    if !compact, let artist = now.artist {
                        if store.testing {
                            Text(artist)
                                .font(BrandType.caption)
                                .foregroundStyle(Palette.mist)
                                .lineLimit(1)
                        } else {
                            Button { model.goToLibrary(.artist) } label: {
                                Text(s.artistLabel(artist))
                                    .font(BrandType.caption)
                                    .foregroundStyle(Palette.mist)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .help(s.t("mini.openArtist"))
                            .accessibilityHint(s.t("mini.openArtist"))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // (Between the names and the keys: the player, a target a thumb finds.)
                .contentShape(Rectangle())
                .onTapGesture { model.tab = .player }
                // The playing track's album or artist in the library.
                .contextMenu { GoToLibrary(openAlbum: "mini.openAlbum", openArtist: "mini.openArtist") }
                #if os(macOS)
                MiniSignal(now: now)
                #endif

                // The keys keep their tape direction in right-to-left languages.
                HStack(spacing: 2) {
                    if !compact {
                        // (While the channel test plays, the keys that move through the queue wait.)
                        MiniKey(symbol: "backward.end.fill", label: s.t("common.prev"), enabled: !store.testing) { store.previous() }
                            .help(keyHint(s.t("common.prev"), "⌘←"))
                    }
                    Button { store.togglePause() } label: {
                        Image(systemName: store.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                            .frame(width: 40, height: 40)
                            .background(live.live, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(s.t(store.playing ? "common.pause" : "common.play"))
                    .help(keyHint(s.t(store.playing ? "common.pause" : "common.play"), s.t("keys.space")))
                    .disabled(store.loading)
                    MiniKey(symbol: "forward.end.fill", label: s.t("common.next"), enabled: store.canNext && !store.testing) { store.next() }
                        .help(keyHint(s.t("common.next"), "⌘→"))
                }
                .environment(\.layoutDirection, .leftToRight)
            }
            .padding(.leading, placement == .accessory ? 8 : 10)
            .padding(.trailing, placement == .accessory ? 4 : 6)
            .padding(.vertical, placement == .accessory ? 0 : 8)
            .overlay(alignment: .bottom) {
                if placement == .inset { Progress(store: store, color: live.live).padding(.horizontal, 18) }
            }
            .modifier(InsetGlass(active: placement == .inset))
        }
    }
}

#if os(macOS)
/// The signal in words beside the keys (the web UI's `mini-sig`, which a desktop window shows):
/// a dot and "Bit-perfect, 192 kHz" in brass, "Processing, …" in violet. Left out where the bar
/// is short of room for it.
private struct MiniSignal: View {
    let now: NowPlaying
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        let exact = store.signal == .bitPerfect
        let colors = LiveColors(exact ? .bitPerfect : .processed)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
                Circle().fill(colors.live).frame(width: 7, height: 7)
                Text(s.miniSignal(now, exact: exact))
                    .font(BrandType.small)
                    .foregroundStyle(colors.text)
                    .lineLimit(1)
                    .fixedSize()
            }
            .accessibilityElement(children: .combine)
            Color.clear.frame(width: 0, height: 0)
        }
    }
}
#endif

extension EnvironmentValues {
    @Entry var miniPlayerCompact = false
}

#if os(iOS)
/// Tells the mini player when the tab bar's accessory is inline (beside a minimised tab bar).
@available(iOS 26, *)
struct AccessoryPlacementReader<Content: View>: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @ViewBuilder let content: Content

    var body: some View {
        content.environment(\.miniPlayerCompact, placement == .inline)
    }
}
#endif

private struct InsetGlass: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content.glassPane(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        } else {
            content
        }
    }
}

private struct MiniKey: View {
    let symbol: String
    let label: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.on)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.38)
        .accessibilityLabel(label)
    }
}

/// How far the track has got, as a 2-point line: a few updates a second are plenty.
private struct Progress: View {
    let store: PlayerStore
    let color: Color

    var body: some View {
        TimelineView(.periodic(from: .now, by: store.playing ? 0.5 : 3600)) { _ in
            let d = store.status.duration
            let f = d > 0 ? min(max(store.position() / d, 0), 1) : 0
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track)
                    Capsule().fill(color).frame(width: geo.size.width * f)
                }
            }
            .frame(height: 2)
        }
        // A timeline: left to right in every language, as the seek bar.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

/// The playing album's artwork, or a note on a slate square when there is none.
struct CoverThumb: View {
    let image: CGImage?
    let size: CGFloat
    var corner: CGFloat = 12

    var body: some View {
        ZStack {
            Palette.well
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.45))
                    .foregroundStyle(Palette.mistDim)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityHidden(true)
    }
}
