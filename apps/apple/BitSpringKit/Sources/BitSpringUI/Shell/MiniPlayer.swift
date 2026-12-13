import BitSpringModel
import SwiftUI

/// What plays, on every tab but the player (design/mock iphone-library.html `.pmini`): the cover
/// in a circle (a tap opens its album), the title (the player) and the artist (the artist's
/// page), the play key (the design's ring in the signal's colour) and next; and along its
/// foot a thin line of how far the track has got, in the signal's colour. In the tab bar's
/// accessory the system draws the glass around it; set above a screen it is a pane of its own.
struct MiniPlayer: View {
    enum Placement { case accessory, inset }

    let placement: Placement

    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The accessory sits beside a minimised tab bar: only room for the title and the play key.
    @Environment(\.miniPlayerCompact) private var compact
    @Environment(\.trackTurn) private var turn

    /// To the player, which fades in as it comes.
    private func openPlayer() {
        turn?.arrive()
        model.tab = .player
    }

    var body: some View {
        let store = model.store
        if let now = store.now {
            let art: CGFloat = placement == .accessory ? (compact ? 28 : 36) : 40
            let largeText = placement == .inset && dynamicTypeSize.isAccessibilitySize
            HStack(spacing: 12) {
                // The cover: back to where the queue was started in the library (not the channel
                // test's); a long press offers its album, artist and folder.
                Button { model.goToSource() } label: {
                    CoverThumb(image: model.cover, size: art, corner: art / 2)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(store.testing)
                .help(s.t("np.openSource"))
                .accessibilityLabel(s.t("np.openSource"))
                .accessibilityValue(now.album ?? "")
                .contextMenu { if !store.testing { GoToLibrary(openAlbum: "mini.openAlbum", openArtist: "mini.openArtist") } }
                VStack(alignment: .leading, spacing: 1) {
                    Button { openPlayer() } label: {
                        Text(now.title)
                            .font(Look.font(.semibold, 14.5, .subheadline))
                            .foregroundStyle(Palette.on)
                            .lineLimit(largeText ? 2 : 1)
                    }
                    .buttonStyle(.plain)
                    .help(s.t("mini.openPlayer"))
                    .accessibilityHint(s.t("mini.openPlayer"))
                    if !compact, let artist = now.artist {
                        if store.testing {
                            Text(artist)
                                .font(Look.font(.regular, 12.5, .caption))
                                .foregroundStyle(Palette.mist)
                                .lineLimit(largeText ? 2 : 1)
                        } else {
                            Button { model.goToLibrary(.artist) } label: {
                                Text(s.artistLabel(artist))
                                    .font(Look.font(.regular, 12.5, .caption))
                                    .foregroundStyle(Palette.mist)
                                    .lineLimit(largeText ? 2 : 1)
                            }
                            .buttonStyle(.plain)
                            .help(s.t("mini.openArtist"))
                            .accessibilityHint(s.t("mini.openArtist"))
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: largeText)
                .frame(maxWidth: .infinity, alignment: .leading)
                // (Between the names and the keys: the player, a target a thumb finds.)
                .contentShape(Rectangle())
                .onTapGesture { openPlayer() }
                // The playing track's album or artist in the library.
                .contextMenu { GoToLibrary(openAlbum: "mini.openAlbum", openArtist: "mini.openArtist") }

                // The keys keep their tape direction in right-to-left languages.
                HStack(spacing: 2) {
                    // (The accessory's row is 44 high, the design's pane 56: its ring is smaller,
                    // so the progress line along the foot passes clear under it.)
                    let ring: CGFloat = placement == .inset ? 38 : (compact ? 32 : 34)
                    SignalPlayKey(playing: store.playing, enabled: !store.loading, signal: store.signal, side: ring, icon: ring >= 38 ? 13 : (compact ? 11 : 12)) { store.togglePause() }
                        .frame(width: 44, height: 44)
                        .accessibilityLabel(s.t(store.playing ? "common.pause" : "common.play"))
                        .help(keyHint(s.t(store.playing ? "common.pause" : "common.play"), s.t("keys.space")))
                    if !compact {
                        // (While the channel test plays, the keys that move through the queue wait.)
                        BareKey(icon: DesignIcon.next, side: 44, iconSide: 17, colour: Palette.on, enabled: store.canNext && !store.testing, label: s.t("common.next")) { store.next() }
                            .help(keyHint(s.t("common.next"), "⌘→"))
                    }
                }
                .environment(\.layoutDirection, .leftToRight)
            }
            .padding(.leading, placement == .accessory ? 6 : 8)
            .padding(.trailing, placement == .accessory ? 2 : 4)
            .padding(.vertical, placement == .accessory ? 0 : 6)
            // Along the glass's foot, clear of its round ends, and clipped to its shape: in the
            // tab bar's accessory the system's glass is the content's own capsule.
            .overlay(alignment: .bottom) {
                Progress(store: store, color: live.live)
                    .padding(.horizontal, placement == .accessory ? (compact ? 16 : 22) : 20)
            }
            .clipShape(Capsule())
            .modifier(InsetGlass(active: placement == .inset))
        }
    }
}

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
            content.glassPane(in: Capsule())
        } else {
            content
        }
    }
}

/// How far the track has got, as a 2-point line (Android's mini player's): a white trace, what
/// has played in the signal's colour. Only this line is redrawn as it moves, four times a second
/// while music plays, and each step is eased over the quarter second to the next, so it glides
/// rather than ticks; paused, or waiting to resume, it stands at the place.
private struct Progress: View {
    let store: PlayerStore
    let color: Color

    static let step = 0.25

    var body: some View {
        TimelineView(.periodic(from: .now, by: store.playing ? Self.step : 3600)) { _ in
            let d = store.duration
            let f = d > 0 ? min(max(store.position() / d, 0), 1) : 0
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track)
                    Capsule().fill(color).frame(width: geo.size.width * f)
                        .animation(store.playing ? .linear(duration: Self.step) : nil, value: f)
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
