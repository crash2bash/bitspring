import BitSpringModel
import SwiftUI

/// The record and its tracks share a page. With room across the fold, each gets its own column.
struct AlbumPage: View {
    let album: Album
    var spread = false
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.layoutDirection) private var direction
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var hiding: String?

    var body: some View {
        GeometryReader { geo in
            let split = spread ? Midline.split(geo, direction: direction, least: MidlineColumns.narrowest) : nil
            let tracks = model.library.tracks(of: album)
            if let split {
                MidlineColumns(split: split, gap: 32, inset: 20, widest: [420, 620]) {
                    ScrollView {
                        VStack(spacing: 22) {
                            cover(side: min(420, split - 36, max(150, geo.size.height - 190)))
                            keys(tracks: tracks)
                        }
                        .padding(.vertical, 20)
                        .padding(.horizontal, 3)
                        .frame(maxWidth: .infinity)
                    }
                    trackList(tracks, width: geo.size.width - split - 36, coverSide: nil)
                }
            } else {
                let coverShare = geo.size.height < 620 || typeSize.isAccessibilitySize ? 0.36 : 0.48
                let side = max(1, min(340, geo.size.width - 52, max(150, geo.size.height * coverShare)))
                trackList(tracks, width: geo.size.width, coverSide: side)
            }
        }
        .task(id: album.id) { await model.checks.loadCached(album) }
        .confirmationDialog(
            s.t("lib.hideFolderAsk", ["name": hiding.map(FolderPlace.name) ?? ""]),
            isPresented: Binding(get: { hiding != nil }, set: { if !$0 { hiding = nil } }),
            titleVisibility: .visible
        ) {
            Button(s.t("lib.skip"), role: .destructive) {
                guard let folder = hiding else { return }
                hiding = nil
                Task {
                    await model.library.skipFolder(folder)
                    if model.library.openAlbum == album.id { model.library.openAlbum = nil }
                }
            }
            Button(s.t("pl.cancel"), role: .cancel) { hiding = nil }
        }
    }

    private func trackList(_ tracks: [LibTrack], width: CGFloat, coverSide: CGFloat?) -> some View {
        let library = model.library
        let parts = discs(tracks)
        let starts = parts.indices.map { i in parts[..<i].reduce(0) { $0 + $1.tracks.count } }
        let showsDr = tracks.contains { library.dynamics[$0.path]?.dr != nil }
        return ScrollViewReader { proxy in
            List {
                VStack(alignment: .leading, spacing: 18) {
                    if let coverSide {
                        cover(side: coverSide).frame(maxWidth: .infinity)
                    } else {
                        Button {
                            library.openAlbum = nil
                        } label: {
                            Label(s.t("lib.back"), systemImage: "chevron.backward")
                                .font(BrandType.label)
                                .foregroundStyle(Palette.mist)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    AlbumInfo(album: album)
                    if coverSide != nil {
                        keys(tracks: tracks)
                    }
                }
                .frame(maxWidth: 580, alignment: .leading)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 16, trailing: 20))

                ForEach(Array(parts.enumerated()), id: \.element.id) { i, disc in
                    Section {
                        ForEach(Array(disc.tracks.enumerated()), id: \.element.path) { k, track in
                            TrackRow(track: track, inAlbum: true, showsDr: showsDr, marks: (album, starts[i] + k), wide: width >= 520) {
                                library.play(album, from: starts[i] + k)
                            }
                        }
                    } header: {
                        if parts.count > 1 {
                            Text(s.t("native.libDisc", ["n": s.num(disc.number ?? i + 1)]))
                                .font(BrandType.section)
                                .foregroundStyle(Palette.mist)
                                .textCase(nil)
                                .accessibilityAddTraits(.isHeader)
                        }
                    }
                }
            }
            .listStyle(.plain)
            #if os(iOS)
            .listSectionSpacing(.compact)
            #endif
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 48)
            .task(id: album.id) {
                guard model.sheet == nil, model.sheetScroll == "checks", let first = tracks.first else { return }
                do {
                    try await Task.sleep(for: .milliseconds(900))
                    proxy.scrollTo(first.path, anchor: UnitPoint(x: 0.5, y: 0.55))
                } catch {}
            }
        }
    }

    private func cover(side: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return AlbumCover(album: album, side: side, small: false, corner: 14, label: s.t("common.cover", ["album": album.title]))
            .overlay { shape.strokeBorder(.white.opacity(0.08), lineWidth: 1) }
            .shadow(color: .black.opacity(0.5), radius: 20, y: 12)
    }

    private func keys(tracks: [LibTrack]) -> some View {
        let library = model.library
        return LibraryDetailKeys(
            play: { library.play(album) },
            shuffle: { library.shuffle(album) },
            canPlay: !tracks.isEmpty
        ) {
            Button { library.enqueue(album) } label: { Label(s.t("lib.enqueue"), systemImage: "text.append") }
            Button {
                model.playlists.pick(tracks.map(PlaylistEntry.init(track:)), title: album.title, subtitle: s.tn("lib.nTracks", Double(album.trackCount)))
            } label: { Label(s.t("pl.add"), systemImage: "text.badge.plus") }
            Button { model.editTags(tracks) } label: { Label(s.t("tags.edit"), systemImage: "tag") }
            Divider()
            let checks = model.checks
            if !checks.checked(album) {
                Button { checks.checkQuality(album) } label: {
                    Label(s.t("q.check"), systemImage: "waveform.badge.magnifyingglass")
                }
                .disabled(checks.checking != nil)
            }
            if ripOffer(fit: ripFit(tracks), checks.rips[album.id]) {
                Button { checks.ripAsking = album.id } label: { Label(s.t("rip.check"), systemImage: "opticaldisc") }
                    .disabled(checks.ripping != nil || checks.ripAsking == album.id)
            }
            let favorite = library.marks.isAlbumFavorite(album.id)
            Button { library.marks.setAlbumFavorite(album.id, !favorite) } label: {
                Label(s.t(favorite ? "fav.removeAlbum" : "fav.addAlbum"), systemImage: favorite ? "heart.slash" : "heart")
            }
            Button { library.showArtist(album.artist) } label: { Label(s.t("mini.openArtist"), systemImage: "music.mic") }
            let folders = library.status?.folders ?? []
            // "Show in Folders": the folder all its files are in (a library folder itself too).
            if let place = FolderPlace.common(tracks.map(\.path)) {
                Button { withAnimation(Motion.content) { library.showInFolders(album) } } label: {
                    Label(s.t("lib.showInFolders"), systemImage: "folder")
                }
                .help(FolderPlace.label(place, folders: folders, platform: model.platform))
            }
            if let folder = FolderPlace.albumFolder(tracks.map(\.path), folders: folders) {
                Divider()
                Button { hiding = folder } label: { Label(s.t("lib.hideFolder"), systemImage: "eye.slash") }
                    .help(FolderPlace.label(folder, folders: folders, platform: model.platform))
            }
        }
    }
}

private struct AlbumInfo: View {
    let album: Album
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        let favorite = library.marks.isAlbumFavorite(album.id)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                Text(album.title)
                    .font(Look.font(.displaySemibold, 36, .largeTitle))
                    .foregroundStyle(Palette.on)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                Button {
                    library.marks.setAlbumFavorite(album.id, !favorite)
                } label: {
                    Image(systemName: favorite ? "heart.fill" : "heart")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(favorite ? Palette.on : Palette.mist)
                .accessibilityLabel(s.t(favorite ? "fav.removeAlbum" : "fav.addAlbum"))
                .accessibilityAddTraits(favorite ? .isSelected : [])
            }
            Button {
                library.showArtist(album.artist)
            } label: {
                Text(s.artistLabel(album.artist))
                    .font(Look.font(.medium, 17, .body))
                    .foregroundStyle(Palette.on)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(s.t("mini.openArtist"))
            Text(s.list(s.albumFacts(album), s.albumFormat(album)))
                .font(Look.font(.regular, 13.5, .footnote))
                .foregroundStyle(Palette.mist)
                .fixedSize(horizontal: false, vertical: true)
            AlbumFileFacts(album: album)
                .padding(.top, 3)
        }
    }
}

/// The common Play, Shuffle and More controls on an album or playlist detail.
struct LibraryDetailKeys<Actions: View>: View {
    let play: () -> Void
    let shuffle: () -> Void
    let canPlay: Bool
    /// The play key's word (a folder's: "Play all"), and the menu's name; Play and More by default.
    var playLabel: String?
    var moreLabel: String?
    @ViewBuilder let actions: Actions
    @Environment(\.strings) private var s
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        GlassGroup(spacing: 10) {
            layout {
                Button(action: play) {
                    Label(playLabel ?? s.t("common.play"), systemImage: "play.fill")
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Palette.porcelain, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(SinkPress())
                .disabled(!canPlay)
                .opacity(canPlay ? 1 : 0.42)
                Button(action: shuffle) {
                    Text(s.t("common.shuffle"))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .modifier(GlassCapsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canPlay)
                .opacity(canPlay ? 1 : 0.42)
                Menu {
                    actions
                } label: {
                    Label(s.t("native.more"), systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .modifier(GlassCapsule())
                        .contentShape(Capsule())
                }
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .accessibilityLabel(moreLabel ?? s.t("native.more"))
            }
            .font(Look.font(.medium, 14.5, .subheadline))
            .foregroundStyle(Palette.on)
        }
    }
}

/// A track with its number, title, figures and favorite control. The row plays on tap.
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
    /// The album's cover in place of the number (the Tracks section, where rows of every album
    /// meet: Android's TrackLine `cover`).
    var cover = false
    let play: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let _ = BodyCounts.tick("TrackRow")
        let library = model.library
        let current = model.store.now?.path == track.path
        let fav = library.marks.isFavorite(track.path)
        let rating = library.ratingsShown ? library.marks.rating(track.path) : 0
        HStack(spacing: 10) {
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
            if wide, !typeSize.isAccessibilitySize, let marks {
                TrackMarks(track: track, place: marks.place, album: marks.album)
            }
            HeartButton(path: track.path, title: track.title)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Look.rule).frame(height: 1).allowsHitTesting(false)
        }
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
        .contextMenu { TrackActions(track: track, inAlbum: inAlbum, play: play) }
    }

    /// The album's cover (where ``cover``), the playing signal or the track's number.
    @ViewBuilder private func lead(current: Bool) -> some View {
        if cover {
            RowCover(track: track, current: current)
        } else {
            number(current: current)
        }
    }

    private func number(current: Bool) -> some View {
        let number = Text(track.trackNumber.map { s.num($0) } ?? "–")
        return Group {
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
                number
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
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                let sub = inAlbum ? (track.artist != nil && track.artist != track.albumArtist ? track.artist : nil) : s.list(track.artist.map(s.artistLabel), track.album)
                let under = (!wide || typeSize.isAccessibilitySize) && (showsDr || marks != nil)
                let hasSub = sub.map { !$0.isEmpty } ?? false
                if hasSub && under {
                    // The figures beside the artist where they fit, else under it.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            subLine(sub)
                            figures()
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
            if wide && !typeSize.isAccessibilitySize {
                Text(s.trackFormat(track))
                    .font(BrandType.figures)
                    .foregroundStyle(track.hiRes ? Palette.porcelain : track.lossless ? Palette.mist : Palette.mistDim)
                    .lineLimit(1)
                    .fixedSize()
            }
            if showsDr && wide && !typeSize.isAccessibilitySize {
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
            HStack(spacing: 6) { figures() }
            VStack(alignment: .leading, spacing: 4) { figures(stacked: true) }
        }
    }

    /// Under a narrow row's title: the DR figure and the checks' badges, whole.
    @ViewBuilder private func figures(stacked: Bool = false) -> some View {
        let dr = showsDr ? model.library.dynamics[track.path]?.dr : nil
        if let dr {
            Text(s.t("dyn.dr", ["n": s.num(Int(dr.rounded()))]))
                .font(BrandType.figures)
                .foregroundStyle(Palette.mist)
                .fixedSize()
        } else if inAlbum {
            Text(s.trackFormat(track))
                .font(BrandType.figures)
                .foregroundStyle(Palette.mist)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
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

/// A row's album cover (the Tracks section's first column): the grid's small copy at the row's
/// size, the album's letter on the ribbed square where it has none. The current track's cover
/// goes dark under a ring in the signal's colour, with the playing or paused mark on it.
struct RowCover: View {
    let track: LibTrack
    let current: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live

    static let side: CGFloat = 42
    private static let corner: CGFloat = 9

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
        ZStack {
            if let album = model.library.album(track.albumId) {
                AlbumCover(album: album, side: Self.side, corner: Self.corner)
            } else {
                shape.fill(Palette.raised)
                Image(systemName: "music.note")
                    .font(.system(size: 17))
                    .foregroundStyle(Palette.mistDim)
            }
            if current {
                shape.fill(Palette.raised.opacity(0.55))
                shape.strokeBorder(live.live, lineWidth: 1.5)
                Image(systemName: model.store.playing ? "waveform" : "pause.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(live.text)
                    #if os(iOS)
                    .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating, isActive: model.store.playing)
                    .contentTransition(.symbolEffect(.replace))
                    #endif
                    .accessibilityLabel(s.t(model.store.playing ? "common.playing" : "common.paused"))
            }
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(shape)
    }
}
