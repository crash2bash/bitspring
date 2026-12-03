import BitSpringModel
import SwiftUI

/// An album's page (Library.svelte's open album): the cover large, the title with the album's
/// heart, the artist (to the artist's page), the facts and the format line as the web UI words
/// them, Play, Shuffle and Add to queue; then the tracks, by disc where there are several, the
/// one playing in the signal's colour.
struct AlbumPage: View {
    let album: Album
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    /// The page's own size: the cover leaves room for the tracks on a short screen (the folded
    /// Duo, a phone on its side).
    @State private var size = CGSize(width: 402, height: 800)

    var body: some View {
        let library = model.library
        let tracks = library.tracks(of: album)
        let parts = discs(tracks)
        let starts = parts.indices.map { i in parts[..<i].reduce(0) { $0 + $1.tracks.count } }
        // (The DR figure on the rows once any track of the album is measured, as the web UI's
        // column.)
        let showsDr = tracks.contains { library.dynamics[$0.path]?.dr != nil }
        let flat = parts.flatMap(\.tracks)
        ScrollViewReader { proxy in
        TrackListBox { path in
            if let i = flat.firstIndex(where: { $0.path == path }) { library.play(album, from: i) }
        } actions: { path in
            if let i = flat.firstIndex(where: { $0.path == path }) {
                TrackActions(track: flat[i], inAlbum: true) { library.play(album, from: i) }
            }
        } content: {
            AlbumHead(album: album, cover: max(120, min(300, size.width - 32, size.height * 0.4)).rounded(.down))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
            ForEach(Array(parts.enumerated()), id: \.element.id) { i, disc in
                Section {
                    ForEach(Array(disc.tracks.enumerated()), id: \.element.path) { k, track in
                        TrackRow(track: track, inAlbum: true, showsDr: showsDr, marks: (album, starts[i] + k), wide: size.width >= 520) { library.play(album, from: starts[i] + k) }
                    }
                } header: {
                    if parts.count > 1 {
                        Text(s.t("native.libDisc", ["n": s.num(disc.number ?? i + 1)]))
                            .font(BrandType.section)
                            .foregroundStyle(Palette.mist)
                            .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 48)
        // `-scrollTo checks` (screenshots): the head's foot (the checks' keys and findings) and
        // the first tracks in view.
        .task(id: album.id) {
            guard model.sheet == nil, model.sheetScroll == "checks", let first = tracks.first else { return }
            try? await Task.sleep(for: .milliseconds(900))
            proxy.scrollTo(first.path, anchor: UnitPoint(x: 0.5, y: 0.55))
        }
        }
        .onGeometry({ $0.size }) { size = $0 }
        // What earlier checks found shows as soon as the album opens.
        .task(id: album.id) { await model.checks.loadCached(album) }
    }
}

/// The album's head: cover, title and heart, artist, facts, format, and the three keys.
private struct AlbumHead: View {
    let album: Album
    let cover: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        let favorite = library.marks.isAlbumFavorite(album.id)
        VStack(spacing: 14) {
            AlbumCover(album: album, side: cover, small: false, corner: cover > 200 ? 20 : 14, label: s.t("common.cover", ["album": album.title]))
            .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 4)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(album.title)
                    .font(BrandType.heading)
                    .foregroundStyle(Palette.on)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Button { library.marks.setAlbumFavorite(album.id, !favorite) } label: {
                    Image(systemName: favorite ? "heart.fill" : "heart")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(favorite ? Palette.on : Palette.mist)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .symbolEffect(.bounce, value: favorite)
                }
                .buttonStyle(.plain)
                .help(s.t(favorite ? "fav.removeAlbum" : "fav.addAlbum"))
                .accessibilityLabel(s.t(favorite ? "fav.removeAlbum" : "fav.addAlbum"))
                .accessibilityAddTraits(favorite ? .isSelected : [])
            }
            .frame(maxWidth: .infinity)
            Button { library.showArtist(album.artist) } label: {
                Text(s.artistLabel(album.artist))
                    .font(BrandType.labelLarge)
                    .foregroundStyle(Palette.on.opacity(0.9))
                    .frame(minHeight: 32)
            }
            .buttonStyle(.plain)
            .accessibilityHint(s.t("mini.openArtist"))
            VStack(spacing: 4) {
                Text(s.albumFacts(album))
                    .foregroundStyle(Palette.mist)
                Text(s.albumFormat(album))
                    .foregroundStyle(album.hiRes ? Palette.porcelain : Palette.mist)
            }
            .font(BrandType.small)
            .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                #if os(iOS)
                // The design's main key (design/mock mac-album.html `.btn.main`): porcelain, the
                // words in ink; not glass.
                Button { library.play(album) } label: {
                    Label(s.t("common.play"), systemImage: "play.fill")
                        .foregroundStyle(Look.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Capsule().fill(Look.porcelain))
                        .contentShape(Capsule())
                }
                .buttonStyle(SinkPress())
                #else
                Button { library.play(album) } label: {
                    Label(s.t("common.play"), systemImage: "play.fill")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .glassButton(prominent: true)
                .tint(Palette.porcelain.opacity(0.35))
                #endif
                Button { library.shuffle(album) } label: {
                    Label(s.t("common.shuffle"), systemImage: "shuffle")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .glassButton()
                Button { library.enqueue(album) } label: {
                    Label(s.t("lib.enqueue"), systemImage: "text.append")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 36, minHeight: 36)
                }
                .glassButton()
                .help(s.t("lib.enqueue"))
                .accessibilityLabel(s.t("lib.enqueue"))
                // Add to playlist and Edit tags, in a menu (five keys don't fit a phone).
                Menu {
                    Button {
                        model.playlists.pick(library.tracks(of: album).map(PlaylistEntry.init(track:)), title: album.title, subtitle: s.tn("lib.nTracks", Double(album.trackCount)))
                    } label: {
                        Label(s.t("pl.add"), systemImage: "text.badge.plus")
                    }
                    Button { model.editTags(library.tracks(of: album)) } label: {
                        Label(s.t("tags.edit"), systemImage: "tag")
                    }
                } label: {
                    Label(s.t("native.more"), systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 36, minHeight: 36)
                }
                .menuIndicator(.hidden)
                .glassButton()
                .help(s.t("native.more"))
                .accessibilityLabel(s.t("native.more"))
            }
            .font(BrandType.labelLarge)
            .foregroundStyle(Palette.on)
            // (One line: "Перемешать" shrinks a little rather than break.)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: 440)
            .padding(.top, 4)
            AlbumCheckKeys(album: album)
                .font(BrandType.label)
            AlbumFileFacts(album: album)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A list of tracks as each platform has one. On the Mac, as TrackTable.svelte on a desktop: a
/// click selects a row, a double click or Return plays it (the list around it), the number's key
/// plays at once, and the row's menu comes from the selection. On the iPhone, as the web UI on a
/// touch screen: a tap plays, and each row has its own menu (a long press).
struct TrackListBox<Content: View, Actions: View>: View {
    /// Play the row with this id.
    let play: (String) -> Void
    /// The menu of the row with this id (the Mac's; the iPhone's rows carry their own).
    @ViewBuilder let actions: (String) -> Actions
    /// Take the selected row out (the Mac's Delete key), where rows can be.
    var delete: ((String) -> Void)?
    @ViewBuilder let content: Content
    #if os(macOS)
    @State private var selection: String?
    #endif

    var body: some View {
        #if os(macOS)
        List(selection: $selection) { content }
            .contextMenu(forSelectionType: String.self) { ids in
                if let id = ids.first { actions(id) }
            } primaryAction: { ids in
                if let id = ids.first { play(id) }
            }
            .onDeleteCommand {
                if let id = selection, let delete {
                    selection = nil
                    delete(id)
                }
            }
        #else
        List { content }
        #endif
    }
}

/// What plays a row: on the iPhone a key over the row (a tap plays); on the Mac nothing over it,
/// the list's double click or Return plays it (``TrackListBox``), and VoiceOver's action.
struct RowPlay<Content: View>: View {
    var enabled = true
    let play: () -> Void
    @ViewBuilder let label: Content

    var body: some View {
        #if os(macOS)
        label.accessibilityAction { if enabled { play() } }
        #else
        Button(action: play) { label }
            .buttonStyle(.plain)
            .disabled(!enabled)
        #endif
    }
}

/// A track in a list (the album's page, the track list): its number (or what plays, in the
/// signal's colour), title, (in the track list) artist and album, stars where they are switched
/// on, length, and the heart. A tap plays it with the list around it (on the Mac a double click:
/// see ``TrackListBox``); a swipe marks it (leading) or queues it (trailing); a long press offers
/// all of that, the stars, and its album and artist.
struct TrackRow: View {
    let track: LibTrack
    /// On its album's page: the album doesn't show (it is the page's).
    let inAlbum: Bool
    /// The DR figure shows (some track of the list is measured).
    var showsDr = false
    /// On its album's page: the album and the track's place on it, for the checks' badges.
    var marks: (album: Album, place: Int)?
    /// The list has room: the DR figure and the verdict (a key that opens the report) at the
    /// row's end. Narrow, they go under the title (the report from the row's menu), so the
    /// title keeps its room.
    var wide = true
    let play: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live
    /// The pointer is over the row (the Mac): the number turns into the play key.
    @State private var hovering = false

    var body: some View {
        let library = model.library
        let current = model.store.now?.path == track.path
        let fav = library.marks.isFavorite(track.path)
        let rating = library.ratingsShown ? library.marks.rating(track.path) : 0
        HStack(spacing: 10) {
            #if os(macOS)
            // The number is a key of its own that plays (TrackTable.svelte's `play-row`); the rest
            // of the row selects, and plays on a double click or Return.
            HStack(spacing: 12) {
                lead(current: current)
                texts(current: current, rating: rating)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(s.list(track.title, inAlbum ? nil : track.artist, inAlbum ? nil : track.album))
                    .accessibilityValue(accessibilityValue(current: current, rating: rating))
                    .accessibilityAction { play() }
            }
            .frame(minHeight: 30)
            .contentShape(Rectangle())
            #else
            Button(action: play) {
                HStack(spacing: 12) {
                    lead(current: current)
                    texts(current: current, rating: rating)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(s.list(track.title, inAlbum ? nil : track.artist, inAlbum ? nil : track.album))
            .accessibilityValue(accessibilityValue(current: current, rating: rating))
            .accessibilityHint(s.t("track.play", ["title": track.title]))
            #endif
            if wide, let marks {
                TrackMarks(track: track, place: marks.place, album: marks.album)
            }
            #if os(macOS)
            // Add to playlist, at the row's end (TrackTable.svelte's `actions`: AddToPlaylist's "+").
            Button { model.playlists.pick([PlaylistEntry(track: track)], title: track.title, subtitle: track.artist) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(hovering ? Palette.on : Palette.mist)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(s.t("pl.add"))
            .accessibilityLabel(s.t("pl.add"))
            #endif
            HeartButton(path: track.path, title: track.title)
        }
        #if os(macOS)
        .onHover { hovering = $0 }
        #endif
        .listRowBackground(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(current ? Palette.current : .clear)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
        )
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 6))
        .swipeActions(edge: .leading) {
            Button { library.marks.setFavorite(track.path, !fav) } label: {
                Label(s.t(fav ? "swipe.unfav" : "swipe.fav"), systemImage: fav ? "heart.slash" : "heart")
            }
            .tint(Palette.slate)
            Button { model.playlists.pick([PlaylistEntry(track: track)], title: track.title, subtitle: track.artist) } label: {
                Label(s.t("swipe.playlist"), systemImage: "text.badge.plus")
            }
            .tint(Palette.raised)
        }
        .swipeActions(edge: .trailing) {
            Button { library.enqueue([track]) } label: {
                Label(s.t("lib.enqueue"), systemImage: "text.append")
            }
            .tint(Palette.raised)
        }
        #if os(iOS)
        // (The Mac's from the list's selection: see ``TrackListBox``.)
        .contextMenu { TrackActions(track: track, inAlbum: inAlbum, play: play) }
        #endif
    }

    /// What plays (in the signal's colour), or the track's number on its album. On the Mac the
    /// number is the key that plays the row, a ▶ while the pointer is over the row.
    @ViewBuilder private func lead(current: Bool) -> some View {
        let number = Text(track.trackNumber.map { s.num($0) } ?? "–")
        Group {
            if current {
                // The level moving while music plays, still while it waits.
                Image(systemName: model.store.playing ? "waveform" : "pause.fill")
                    .font(.system(size: 13, weight: .semibold))
                    #if os(iOS)
                    .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating, isActive: model.store.playing)
                    .contentTransition(.symbolEffect(.replace))
                    #endif
                    .accessibilityLabel(s.t("common.playing"))
            } else {
                #if os(macOS)
                Button(action: play) {
                    ZStack {
                        number.opacity(hovering ? 0 : 1)
                        Image(systemName: "play.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Palette.on)
                            .opacity(hovering ? 1 : 0)
                    }
                    .frame(minWidth: 22, minHeight: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(s.t("track.play", ["title": track.title]))
                #else
                number
                #endif
            }
        }
        .font(BrandType.figures)
        .foregroundStyle(current ? live.text : Palette.mist)
        .frame(minWidth: 22, alignment: .center)
    }

    private func accessibilityValue(current: Bool, rating: Int) -> String {
        let library = model.library
        return s.list(
            current ? s.t(model.store.playing ? "common.playing" : "common.pause") : nil, rating > 0 ? s.t("rate.give", ["n": s.num(rating)]) : nil,
            showsDr && library.dynamics[track.path]?.dr != nil ? s.t("dyn.dr", ["n": s.drFigure(library.dynamics[track.path])]) : nil,
            Format.clock(track.duration)
        )
    }

    /// The title, whose and from which album, the stars, the format, the DR figure, the length.
    private func texts(current: Bool, rating: Int) -> some View {
        let library = model.library
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title)
                    .font(BrandType.bodyLarge)
                    .foregroundStyle(current ? live.text : Palette.on)
                    .lineLimit(1)
                let sub = inAlbum ? (track.artist != nil && track.artist != track.albumArtist ? track.artist : nil) : s.list(track.artist.map(s.artistLabel), track.album)
                let under = !wide && (showsDr || marks != nil)
                let hasSub = sub.map { !$0.isEmpty } ?? false
                if hasSub && under {
                    // The figures beside the artist where they fit, else under it.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            subLine(sub)
                            figures(under: under)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            subLine(sub)
                            figureLines
                        }
                    }
                } else if hasSub {
                    subLine(sub)
                } else if under {
                    figureLines
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if rating > 0 {
                StarsShown(rating: rating)
            }
            // The format, where the row has room (TrackTable.svelte's column): hi-res
            // brighter, lossy dimmer.
            if wide {
                Text(s.trackFormat(track))
                    .font(BrandType.figures)
                    .foregroundStyle(track.hiRes ? Palette.porcelain : track.lossless ? Palette.mist : Palette.mistDim)
                    .lineLimit(1)
                    .fixedSize()
            }
            if showsDr && wide {
                let measured = library.dynamics[track.path]
                Text(measured?.dr == nil ? "–" : s.t("dyn.dr", ["n": s.drFigure(measured)]))
                    .font(BrandType.figures)
                    .foregroundStyle(measured?.dr == nil ? Palette.mistDim : Palette.mist)
                    .lineLimit(1)
                    .fixedSize()
                    .help(s.t("dyn.help"))
            }
            Text(Format.clock(track.duration))
                .font(BrandType.figures)
                .foregroundStyle(Palette.mist)
        }
    }
}

extension TrackRow {
    private func subLine(_ text: String?) -> some View {
        Text(text ?? "")
            .font(BrandType.small)
            .foregroundStyle(Palette.mist)
            .lineLimit(1)
    }

    /// The figures on a line of their own, else (a large type size) one under the other.
    private var figureLines: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { figures(under: true) }
            VStack(alignment: .leading, spacing: 4) { figures(under: true, stacked: true) }
        }
    }

    /// Under a narrow row's title: the DR figure and the checks' badges, whole.
    @ViewBuilder private func figures(under: Bool, stacked: Bool = false) -> some View {
        if showsDr, let dr = model.library.dynamics[track.path]?.dr {
            Text(s.t("dyn.dr", ["n": s.num(Int(dr.rounded()))]))
                .font(BrandType.figures)
                .foregroundStyle(Palette.mist)
                .fixedSize()
        }
        if let marks {
            TrackMarks(track: track, place: marks.place, album: marks.album, interactive: false, stacked: stacked)
                .fixedSize()
        }
    }
}

/// What can be done with a track: play it, queue it, its heart, its stars (where they are
/// switched on), its album and artist.
struct TrackActions: View {
    let track: LibTrack
    let inAlbum: Bool
    let play: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        let fav = library.marks.isFavorite(track.path)
        Button(action: play) { Label(s.t("common.play"), systemImage: "play.fill") }
        Button { library.enqueue([track]) } label: { Label(s.t("lib.enqueue"), systemImage: "text.append") }
        Button { model.playlists.pick([PlaylistEntry(track: track)], title: track.title, subtitle: track.artist) } label: {
            Label(s.t("pl.add"), systemImage: "text.badge.plus")
        }
        Divider()
        Button { library.marks.setFavorite(track.path, !fav) } label: {
            Label(s.t(fav ? "fav.remove" : "fav.add"), systemImage: fav ? "heart.slash" : "heart")
        }
        RatingMenu(path: track.path)
        Button { model.editTags([track]) } label: { Label(s.t("tags.edit"), systemImage: "tag") }
        // The report when the track has one; else the check of this one track, then its report.
        let checks = model.checks
        Button { checks.checkTrack(track) } label: {
            Label(s.t(checks.quality[track.path] != nil ? "q.dialog" : "q.check"), systemImage: "waveform.badge.magnifyingglass")
        }
        .disabled(checks.quality[track.path] == nil && checks.checking != nil)
        Divider()
        if !inAlbum, let album = library.album(track.albumId) {
            Button { library.open(album) } label: { Label(s.t("mini.openAlbum"), systemImage: "square.stack") }
        }
        OpenArtistButton(artist: track.artist, albumArtist: library.album(track.albumId)?.artist)
    }
}

/// A track's stars, in a menu (where they are switched on in Settings).
struct RatingMenu: View {
    let path: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        if library.ratingsShown, markable(path) {
            let rating = library.marks.rating(path)
            Menu {
                ForEach(1...5, id: \.self) { n in
                    Button { library.marks.setRating(path, n) } label: {
                        if n == rating {
                            Label(s.t("rate.give", ["n": s.num(n)]), systemImage: "checkmark")
                        } else {
                            Text(s.t("rate.give", ["n": s.num(n)]))
                        }
                    }
                }
                if rating > 0 {
                    Button { library.marks.setRating(path, 0) } label: { Text(s.t("rate.clear")) }
                }
            } label: {
                Label(s.t("col.rating"), systemImage: "star")
            }
        }
    }
}

/// "Open the artist": the track's own artist where the library has albums of theirs (a
/// compilation's track), else its album's.
struct OpenArtistButton: View {
    let artist: String?
    let albumArtist: String?
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        let shown = [artist, albumArtist].compactMap { $0 }.first { name in
            library.albums.contains { $0.artist == name }
        }
        if let shown {
            Button { library.showArtist(shown) } label: {
                Label(s.t("mini.openArtist"), systemImage: "music.mic")
            }
        }
    }
}

/// A track's heart: a key of its own at the end of the row, 44 points to the finger.
struct HeartButton: View {
    let path: String
    let title: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let marks = model.library.marks
        let on = marks.isFavorite(path)
        Button { marks.setFavorite(path, !on) } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(on ? Palette.on : Palette.mistDim)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .symbolEffect(.bounce, value: on)
        }
        .buttonStyle(.plain)
        .help(s.t(on ? "fav.remove" : "fav.add"))
        .accessibilityLabel(s.t(on ? "fav.removeNamed" : "fav.addNamed", ["title": title]))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A rating in a row: as many small stars as it has. (Set from the row's menu: five stars side
/// by side would be too small to hit on a phone.)
struct StarsShown: View {
    let rating: Int

    var body: some View {
        HStack(spacing: 1) {
            ForEach(0..<rating, id: \.self) { _ in
                Image(systemName: "star.fill")
            }
        }
        .font(.system(size: 9))
        .foregroundStyle(Palette.mist)
        .accessibilityHidden(true)
    }
}
