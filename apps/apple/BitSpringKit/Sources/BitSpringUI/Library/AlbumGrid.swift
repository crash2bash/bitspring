import BitSpringModel
import SwiftUI

/// Albums as a grid of covers (the web UI's shelf), built as they scroll into sight: as many
/// columns as fit tiles of at least 150 points, two at the least.
struct AlbumGrid: View {
    let albums: [Album]
    var route: LibraryRoute?
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var width: CGFloat = 0

    static let padding: CGFloat = 16
    static let spacing: CGFloat = 14
    static let narrowest: CGFloat = 150

    var body: some View {
        let library = model.library
        let (columns, side) = Self.columns(width)
        ScrollView {
            VStack(alignment: .leading, spacing: TileLook.barGap) {
                Color.clear.frame(height: 0).id(LibraryBar.top)
                if route != nil { GroupAlbumKeys(albums: albums) }
                if albums.isEmpty {
                    // (Nothing said before the first lists are worked out.)
                    if library.albumsReady {
                        Text(nothingText(s, library))
                            .font(BrandType.body)
                            .foregroundStyle(Palette.mist)
                            .padding(.vertical, 16)
                    }
                } else if side > 0 {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: Self.spacing, alignment: .top), count: columns), alignment: .leading, spacing: TileLook.rowGap) {
                        ForEach(albums) { album in
                            AlbumTile(album: album, side: side)
                        }
                    }
                    .scrollTargetLayout()
                }
            }
            // No least width: the tiles are a fixed size, and a scroll view is as wide as its
            // content insists on being. Without this, five columns' worth of tiles kept the
            // whole list five columns wide after the space shrank (the Duo unfolding: full
            // width for a moment, then half of it beside the album), and so the width measured
            // below never came down either.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Self.padding)
            .padding(.bottom, 24)
        }
        // The scroll view's own width, not its content's. (Never none: a moment without a width
        // would take the grid away and the scroll view, left with nothing, back to its top.)
        .onGeometry({ $0.size.width }) { if $0 > 0 { width = $0 } }
        .scrollDismissesKeyboard(.immediately)
        // Its own place (the section's, an artist's, a genre's): kept when it is built again.
        .keepsPlace(route.map(ListPlace.of) ?? ListPlace.of(.albums), in: library)
    }

    /// How many columns fit `width`, and each tile's side (whole points).
    static func columns(_ width: CGFloat) -> (Int, CGFloat) {
        let room = width - 2 * padding
        guard room > 0 else { return (2, 0) }
        let n = max(2, Int((room + spacing) / (narrowest + spacing)))
        return (n, ((room - spacing * CGFloat(n - 1)) / CGFloat(n)).rounded(.down))
    }
}

/// The shelf of an artist or genre and the controls for the displayed records.
struct GroupAlbumShelf: View {
    let route: LibraryRoute
    @Environment(AppModel.self) private var model

    var body: some View {
        AlbumGrid(albums: model.library.albums(of: route), route: route)
    }
}

private struct GroupAlbumKeys: View {
    let albums: [Album]
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        LibraryDetailKeys(
            play: { model.library.play(model.library.tracks(of: albums)) },
            shuffle: { model.library.shuffle(model.library.tracks(of: albums)) },
            canPlay: !albums.isEmpty
        ) {
            Button {
                model.library.enqueue(model.library.tracks(of: albums))
            } label: {
                Label(s.t("lib.enqueue"), systemImage: "text.append")
            }
            .disabled(albums.isEmpty)
            Button { model.sheet = .folders } label: {
                Label(s.t("lib.foldersDialog"), systemImage: "folder")
            }
        }
        .frame(maxWidth: 440, alignment: .leading)
        .padding(.bottom, 6)
    }
}

/// A tile's terms: the phone's design (design/mock iphone-library.html `.tile`: the art's radius
/// 10 with a deep shadow and a hairline, the title 14.5 semibold 10 under it, the artist 13.5,
/// the year and the quality 12; rows 20 apart), the Mac's as they were.
enum TileLook {
    #if os(iOS)
    static let corner: CGFloat = 10
    static let rowGap: CGFloat = 20
    static let title = Look.font(.semibold, 14.5, .subheadline)
    static let artist = Look.font(.regular, 13.5, .footnote)
    static let facts = Look.font(.regular, 12, .caption, num: true)
    static let playing = Look.font(.medium, 12, .caption)
    /// Under the art (the column's spacing of 2 comes on top).
    static let titleGap: CGFloat = 8
    static let shadow = (radius: CGFloat(15), y: CGFloat(14), opacity: 0.42)
    /// The playing album's title in the signal's colour (`.tile.now b`).
    static let titleLive = true
    /// Between the sections' bar and the first tiles.
    static let barGap: CGFloat = 8
    #else
    static let corner: CGFloat = 14
    static let rowGap: CGFloat = 22
    static let title = BrandType.label
    static let artist = BrandType.small
    static let facts = BrandType.figures
    static let playing = BrandType.smallMedium
    static let titleGap: CGFloat = 6
    static let shadow = (radius: CGFloat(10), y: CGFloat(6), opacity: 0.4)
    static let titleLive = false
    static let barGap: CGFloat = 14
    #endif
}

/// An album in the grid (AlbumTile.svelte): the cover with "Playing" on the album that plays,
/// the title, the artist, the year and the quality mark, and the hearts (a filled heart: the
/// album is a favourite; a number: that many of its tracks are). A tap opens the album; a long
/// press offers to play it, shuffle it, queue it, mark it, or go to its artist.
struct AlbumTile: View {
    let album: Album
    let side: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live

    var body: some View {
        let _ = BodyCounts.tick("AlbumTile")
        let library = model.library
        let playing = library.playingAlbum == album.id
        let favorite = library.marks.isAlbumFavorite(album.id)
        let favTracks = library.favTracksIn[album.id] ?? 0
        Button { library.open(album) } label: {
            VStack(alignment: .leading, spacing: 2) {
                AlbumCover(album: album, side: side, corner: TileLook.corner)
                    .overlay {
                        #if os(iOS)
                        RoundedRectangle(cornerRadius: TileLook.corner, style: .continuous).strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
                        #endif
                    }
                    .overlay(alignment: .bottomLeading) {
                        if playing {
                            Text(s.t("common.playing"))
                                .font(TileLook.playing)
                                .foregroundStyle(live.text)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Color(hex: 0x090E12, opacity: 0.82), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .padding(8)
                        }
                    }
                    .modifier(ZoomSource(id: album.id))
                    .shadow(color: .black.opacity(TileLook.shadow.opacity), radius: TileLook.shadow.radius, y: TileLook.shadow.y)
                    .padding(.bottom, TileLook.titleGap)
                Text(album.title)
                    .font(TileLook.title)
                    .foregroundStyle(playing && TileLook.titleLive ? live.text : Palette.on)
                    .lineLimit(1)
                Text(s.artistLabel(album.artist))
                    .font(TileLook.artist)
                    .foregroundStyle(Palette.mist)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if let year = album.year {
                        Text(year).foregroundStyle(Palette.mistDim)
                    }
                    Text(s.albumBadge(album))
                        .foregroundStyle(album.hiRes ? Palette.porcelain : album.lossy ? Palette.mistDim : Palette.mist)
                    Spacer(minLength: 0)
                    if favorite || favTracks > 0 {
                        HStack(spacing: 3) {
                            if favTracks > 0 { Text(s.num(favTracks)) }
                            Image(systemName: favorite ? "heart.fill" : "heart").font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(favorite ? Palette.on : Palette.mist)
                        .help(s.sentences(favorite ? s.t("fav.album") : nil, favTracks > 0 ? s.t("fav.tracksIn", ["n": s.num(favTracks)]) : nil))
                    }
                }
                .font(TileLook.facts)
                .lineLimit(1)
                .padding(.top, 1)
            }
            .frame(width: side, alignment: .leading)
            .contentShape(Rectangle())
        }
        #if os(iOS)
        // Pressed, the tile sinks a little; opened, the album grows out of its cover.
        .buttonStyle(SinkPress())
        #else
        .buttonStyle(.plain)
        #endif
        // (AlbumTile.svelte's tooltip: "Artist — Title".)
        .help("\(s.artistLabel(album.artist)) — \(album.title)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(s.list(album.title, s.artistLabel(album.artist)))
        .accessibilityValue(s.list(playing ? s.t("common.playing") : nil, album.year, s.albumBadge(album), favorite ? s.t("fav.album") : nil, favTracks > 0 ? s.t("fav.tracksIn", ["n": s.num(favTracks)]) : nil))
        .accessibilityAddTraits(.isButton)
        .contextMenu { AlbumActions(album: album) }
    }
}

/// What can be done with an album, wherever it shows (a tile's menu, the album's page): play,
/// shuffle, queue, its heart, its artist.
struct AlbumActions: View {
    let album: Album
    var showsArtist = true
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        let favorite = library.marks.isAlbumFavorite(album.id)
        Button { library.play(album) } label: { Label(s.t("common.play"), systemImage: "play.fill") }
        Button { library.shuffle(album) } label: { Label(s.t("common.shuffle"), systemImage: "shuffle") }
        Button { library.enqueue(album) } label: { Label(s.t("lib.enqueue"), systemImage: "text.append") }
        Divider()
        Button { library.marks.setAlbumFavorite(album.id, !favorite) } label: {
            Label(s.t(favorite ? "fav.removeAlbum" : "fav.addAlbum"), systemImage: favorite ? "heart.slash" : "heart")
        }
        if showsArtist {
            Button { library.showArtist(album.artist) } label: {
                Label(s.t("mini.openArtist"), systemImage: "music.mic")
            }
        }
    }
}
