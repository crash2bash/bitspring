import BitSpringModel
import SwiftUI

/// The title block's sizes: the phone's (design/mock iphone-signal.html `.pfoot .what`) and the
/// unfolded Duo's (duo-open.html `.duo .what`).
enum TitleStyle: Equatable {
    /// One column: a small cover beside the title on the Signal and Lyrics faces.
    case phone(thumb: Bool)
    /// Beside the record (the unfolded Duo): the lyrics key beside the heart.
    case duo

    var title: CGFloat { self == .duo ? 30 : 26 }
    var artist: CGFloat { self == .duo ? 17 : 15.5 }
    var album: CGFloat { self == .duo ? 15 : 14 }
}

/// What plays (`.what`): the title (Barlow Semi Condensed 600), the artist (porcelain) and
/// "album, year" (mist), each name a link to its page in the library; a small cover beside it
/// where the face isn't the cover (a tap opens the album); the heart at its end, a bare icon.
/// With nothing playing, what to do and Add files; with a track that couldn't start, its name
/// and why.
struct TitleRow: View {
    var style = TitleStyle.phone(thumb: false)
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        let duo = style == .duo
        HStack(alignment: duo ? .top : .center, spacing: duo ? 16 : 13) {
            if case .phone(true) = style, store.now != nil {
                Button { model.goToLibrary(.album) } label: {
                    CoverThumb(image: model.cover, size: 54, corner: 10)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                        .shadow(color: .black.opacity(0.4), radius: 9, y: 8)
                }
                .buttonStyle(.plain)
                .disabled(store.testing)
                .accessibilityLabel(s.t("np.openAlbum"))
            }
            words(store)
                .frame(maxWidth: .infinity, alignment: .leading)
            if store.now != nil {
                HStack(spacing: 0) {
                    if duo {
                        let lyrics = model.settings.bool("lyrics", false)
                        BareKey(icon: DesignIcon.lyrics, side: 44, iconSide: 21, colour: Look.mist, on: lyrics, enabled: !store.testing, label: s.t(lyrics ? "lyrics.hide" : "lyrics.show")) {
                            model.settings.put("lyrics", !lyrics)
                        }
                    }
                    let fav = store.isFavorite
                    BareKey(icon: fav ? DesignIcon.heartOn : DesignIcon.heart, side: 44, iconSide: 21, colour: fav ? Look.porcelain : Look.mist, enabled: store.canMark, label: s.t(fav ? "fav.remove" : "fav.add")) {
                        store.toggleFavorite()
                    }
                    .help(keyHint(s.t(fav ? "fav.remove" : "fav.add"), "F"))
                }
                // (The icons' own edge in line with the column's, as the mock's 21-point heart.)
                .padding(.trailing, -11)
                .padding(.top, duo ? -8 : 0)
            }
        }
    }

    @ViewBuilder private func words(_ store: PlayerStore) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let now = store.now {
                Text(now.title)
                    .font(Look.font(.displaySemibold, style.title, .title))
                    .foregroundStyle(Look.porcelain)
                    .lineLimit(style == .duo ? 3 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                NowLinks(now: now, testing: store.testing, style: style)
                if model.library.ratingsShown && store.canMark {
                    StarsPicker(path: now.path, title: now.title)
                        .padding(.top, 2)
                }
            } else if let error = store.error, store.queue.indices.contains(store.index) {
                Text(store.label(of: store.queue[store.index]))
                    .font(Look.font(.displaySemibold, style.title, .title))
                    .foregroundStyle(Look.porcelain)
                    .lineLimit(2)
                Text(s.errorLine(error))
                    .font(Look.font(.regular, style.album, .subheadline))
                    .foregroundStyle(Look.alarm)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 3)
            } else {
                Text(s.t("np.idle"))
                    .font(Look.font(.displaySemibold, style.title, .title))
                    .foregroundStyle(Look.mist)
                    .lineLimit(2)
                Text(s.sentences(s.t(model.platform == .mac ? "np.hint" : "np.hintIos"), s.t("np.promise")))
                    .font(Look.font(.regular, style.album, .subheadline))
                    .foregroundStyle(Look.mist)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                // Nothing to play at all: the way to some.
                if store.queue.isEmpty {
                    AddFilesButton()
                        .buttonStyle(.plain)
                        .font(Look.font(.semibold, 15, .subheadline))
                        .foregroundStyle(Look.ink)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 40)
                        .background(Capsule().fill(Look.porcelain))
                        .contentShape(Capsule())
                        .padding(.top, 12)
                }
            }
        }
        .accessibilityElement(children: store.now == nil ? .combine : .contain)
        // (Not for the channel test: it is no track of the library.)
        .contextMenu { if store.now != nil && !store.testing { GoToLibrary(openAlbum: "np.openAlbum", openArtist: "np.openArtist") } }
    }
}

/// Under the title: the artist on a line of its own (porcelain) and "album, year" under it
/// (mist), each a link to its page in the library (the web UI's `goToLibrary`). The channel
/// test's line as it is, no links.
private struct NowLinks: View {
    let now: NowPlaying
    let testing: Bool
    let style: TitleStyle
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // (The untagged artist in the UI's language.)
        let artist = now.artist.map { testing ? $0 : s.artistLabel($0) }
        Group {
            if let artist {
                link(artist, .artist, "np.openArtist")
                    .font(Look.font(.regular, style.artist, .body))
                    .foregroundStyle(Look.porcelain)
                    .padding(.top, style == .duo ? 5 : 3)
            }
            if let album = now.album {
                // (One text, the year with it: two side by side put the year on the wrong side
                // of the album's name in a right-to-left language.)
                link(now.year.map { $0.isEmpty ? album : album + s.t("list.sep") + $0 } ?? album, .album, "np.openAlbum")
                .font(Look.font(.regular, style.album, .subheadline))
                .foregroundStyle(Look.mist)
                .padding(.top, 1)
            }
        }
        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
    }

    /// A name that opens its page; plain text during the channel test (no track of the library).
    @ViewBuilder private func link(_ text: String, _ kind: LibraryGoto.Kind, _ hint: String) -> some View {
        if testing {
            Text(text)
        } else {
            Button { model.goToLibrary(kind) } label: { Text(text) }
                .buttonStyle(.plain)
                .help(s.t(hint))
                .accessibilityHint(s.t(hint))
        }
    }
}

/// The playing track's rating, five stars to set it (Stars.svelte): a tap on star N gives N, a
/// tap on the star that is the rating takes the stars away. One element to VoiceOver, swiped up
/// and down.
struct StarsPicker: View {
    let path: String
    let title: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let marks = model.library.marks
        let rating = marks.rating(path)
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { n in
                Button { marks.setRating(path, n == rating ? 0 : n) } label: {
                    Image(systemName: "star.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(n <= rating ? Palette.porcelain : Palette.mistDim.opacity(0.45))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(n == rating ? s.t("rate.clear") : s.t("rate.give", ["n": s.num(n)]))
            }
        }
        // (Stars count left to right in every language, as the web UI's.)
        .environment(\.layoutDirection, .leftToRight)
        .padding(.leading, -7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(s.t("rate.of", ["title": title]))
        .accessibilityValue(rating > 0 ? s.t("rate.give", ["n": s.num(rating)]) : "")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if rating < 5 { marks.setRating(path, rating + 1) }
            case .decrement: if rating > 0 { marks.setRating(path, rating - 1) }
            @unknown default: break
            }
        }
    }
}

/// "Open the album", "Open the artist" in the library: what plays, there (the web UI's links on
/// the title line and the mini player). `openAlbum`, `openArtist`: their keys where they are.
struct GoToLibrary: View {
    let openAlbum: String
    let openArtist: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        if model.store.now != nil {
            Button { model.goToLibrary(.album) } label: { Label(s.t(openAlbum), systemImage: "square.stack") }
        }
        if model.store.now?.artist != nil {
            Button { model.goToLibrary(.artist) } label: { Label(s.t(openArtist), systemImage: "music.mic") }
        }
        if let now = model.store.now, !model.store.testing {
            Button {
                model.playlists.pick([PlaylistEntry(uri: now.path, title: now.title, artist: now.artist, album: now.album, duration: now.duration > 0 ? now.duration : nil)], title: now.title, subtitle: now.artist)
            } label: { Label(s.t("pl.add"), systemImage: "text.badge.plus") }
        }
    }
}

/// Where the track is (`.seek`): the bar (4 points, white 14 %), what has played in porcelain
/// and the knob (12) at its end, the times (13, mist) under it on the phone and either side of
/// it beside the record; dragged or tapped anywhere along it to move, the time following the
/// knob. A timeline: it runs left to right in every language (Apple's guidance for playback),
/// its times too.
struct SeekBar: View {
    /// The times either side of the bar (the unfolded Duo), rather than under it.
    var beside = false
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    /// Where the knob is while it is being dragged; nil otherwise.
    @State private var scrub: Double?

    var body: some View {
        let store = model.store
        let duration = store.duration
        let enabled = store.now != nil && !store.testing && duration > 0
        // A quarter of a second while playing moves the knob smoothly enough on any width.
        TimelineView(.periodic(from: .now, by: store.playing && scrub == nil ? 0.25 : 3600)) { _ in
            let position = scrub ?? (store.now == nil ? 0 : store.position())
            let f = duration > 0 ? min(max(position / duration, 0), 1) : 0
            let now = Text(store.now == nil ? "–:––" : Format.clock(position)).foregroundStyle(scrub == nil ? Look.mist : Look.porcelain)
            let total = Text(store.now == nil ? "–:––" : Format.clock(duration)).foregroundStyle(Look.mist)
            Group {
                if beside {
                    HStack(spacing: 12) {
                        now
                        bar(f, enabled: enabled, duration: duration)
                        total
                    }
                } else {
                    VStack(spacing: 8) {
                        bar(f, enabled: enabled, duration: duration)
                        HStack {
                            now
                            Spacer()
                            total
                        }
                    }
                }
            }
            .font(Look.font(.regular, 13, .footnote, num: true))
            .lineLimit(1)
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(s.t("remote.position"))
        .accessibilityValue("\(Format.clock(store.now == nil ? 0 : store.position())) / \(Format.clock(duration))")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            let at = store.position()
            store.seek(direction == .increment ? min(at + 10, duration) : max(at - 10, 0))
        }
    }

    private func bar(_ f: Double, enabled: Bool, duration: Double) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Look.track).frame(height: 4)
                Capsule().fill(Look.porcelain).frame(width: w * f, height: 4)
                if enabled {
                    Circle()
                        .fill(Look.porcelain)
                        .frame(width: 12, height: 12)
                        .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                        .scaleEffect(scrub == nil ? 1 : 1.3)
                        .offset(x: w * f - 6)
                }
            }
            .frame(width: w, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                guard enabled, w > 0 else { return }
                scrub = min(max(g.location.x / w, 0), 1) * duration
            }.onEnded { _ in
                if let at = scrub { model.store.seek(at) }
                scrub = nil
            })
        }
        // (A touch along the bar finds it: 28 points tall, the bar 4.)
        .frame(height: 28)
        .padding(.vertical, -12)
        .animation(.easeOut(duration: 0.12), value: scrub == nil)
    }
}

/// The transport's sizes: the phone's (`.pfoot .transport`) and beside the record (`.duo`).
struct TransportMetrics: Equatable {
    var quiet: CGFloat
    var quietIcon: CGFloat
    var big: CGFloat
    var bigIcon: CGFloat
    var play: CGFloat
    var playIcon: CGFloat

    static let phone = TransportMetrics(quiet: 44, quietIcon: 19, big: 52, bigIcon: 23, play: 76, playIcon: 24)
    static let duo = TransportMetrics(quiet: 44, quietIcon: 17, big: 50, bigIcon: 21, play: 68, playIcon: 22)
}

/// The five keys under the seek bar (`.transport`): shuffle and repeat bare icons in mist (lit
/// porcelain with a dot under them while on), previous and next bare icons in porcelain, and
/// play: a ring in the signal's colour. Spread across the width; they keep their tape direction
/// in right-to-left languages.
struct Transport: View {
    var metrics = TransportMetrics.phone
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        let m = metrics
        HStack(spacing: 0) {
            // (While the channel test plays, the keys that move through the queue wait.)
            BareKey(icon: DesignIcon.shuffle, side: m.quiet, iconSide: m.quietIcon, colour: Look.mist, on: store.shuffle, enabled: !store.testing, label: s.t("common.shuffle")) { store.toggleShuffle() }
                .help(keyHint(s.t("common.shuffle"), "S"))
            Spacer(minLength: 0)
            BareKey(icon: DesignIcon.previous, side: m.big, iconSide: m.bigIcon, colour: Look.porcelain, enabled: store.now != nil && !store.testing, label: s.t("common.prev")) { store.previous() }
                .help(keyHint(s.t("common.prev"), "⌘←"))
            Spacer(minLength: 0)
            // (A track being started: the key waits for it.)
            SignalPlayKey(playing: store.playing, enabled: !store.loading && (store.now != nil || !store.queue.isEmpty), signal: store.signal, side: m.play, icon: m.playIcon) { store.togglePause() }
                .accessibilityLabel(s.t(store.playing ? "common.pause" : "common.play"))
                .help(keyHint(s.t(store.playing ? "common.pause" : "common.play"), s.t("keys.space")))
                .glowAnchor()
            Spacer(minLength: 0)
            BareKey(icon: DesignIcon.next, side: m.big, iconSide: m.bigIcon, colour: Look.porcelain, enabled: store.canNext && !store.testing, label: s.t("common.next")) { store.next() }
                .help(keyHint(s.t("common.next"), "⌘→"))
            Spacer(minLength: 0)
            BareKey(icon: store.repeatMode == "one" ? DesignIcon.repeatOne : DesignIcon.repeatAll, side: m.quiet, iconSide: m.quietIcon, colour: Look.mist, on: store.repeatMode != "off", enabled: !store.testing, label: s.t("repeat.\(store.repeatMode)")) { store.cycleRepeat() }
                .help(keyHint(s.t("repeat.\(store.repeatMode)"), "R"))
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// A key's name with its shortcut, as the web UI's tooltips say it ("Shuffle (S)"); the key's
/// name alone where there is no keyboard to speak of (the iPhone).
func keyHint(_ label: String, _ keys: String) -> String {
    #if os(macOS)
    "\(label) (\(keys))"
    #else
    label
    #endif
}

