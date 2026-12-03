import BitSpringModel
import SwiftUI

/// Albums as a grid of covers (the web UI's shelf), built as they scroll into sight: as many
/// columns as fit tiles of at least 150 points, two at the least. `bar`: the sections and the
/// count over it (the section's own grid; an artist's or a genre's page has none).
struct AlbumGrid: View {
    let albums: [Album]
    let bar: Bool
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
            VStack(alignment: .leading, spacing: 14) {
                if bar { LibraryBar() }
                if albums.isEmpty {
                    // (Nothing said before the first lists are worked out.)
                    if library.albumsReady {
                        Text(nothingText(s, library))
                            .font(BrandType.body)
                            .foregroundStyle(Palette.mist)
                            .padding(.vertical, 16)
                    }
                } else if side > 0 {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: Self.spacing, alignment: .top), count: columns), alignment: .leading, spacing: 22) {
                        ForEach(albums) { album in
                            AlbumTile(album: album, side: side)
                        }
                    }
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
        // The scroll view's own width, not its content's.
        .onGeometry({ $0.size.width }) { width = $0 }
        .scrollDismissesKeyboard(.immediately)
    }

    /// How many columns fit `width`, and each tile's side (whole points).
    static func columns(_ width: CGFloat) -> (Int, CGFloat) {
        let room = width - 2 * padding
        guard room > 0 else { return (2, 0) }
        let n = max(2, Int((room + spacing) / (narrowest + spacing)))
        return (n, ((room - spacing * CGFloat(n - 1)) / CGFloat(n)).rounded(.down))
    }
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
        let library = model.library
        let playing = library.playingAlbum == album.id
        let favorite = library.marks.isAlbumFavorite(album.id)
        let favTracks = library.favTracksIn[album.id] ?? 0
        Button { library.open(album) } label: {
            VStack(alignment: .leading, spacing: 2) {
                AlbumCover(album: album, side: side)
                    .overlay(alignment: .bottomLeading) {
                        if playing {
                            Text(s.t("common.playing"))
                                .font(BrandType.smallMedium)
                                .foregroundStyle(live.text)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Color(hex: 0x0E181C, opacity: 0.85), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .padding(8)
                        }
                    }
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 6)
                    .padding(.bottom, 6)
                Text(album.title)
                    .font(BrandType.label)
                    .foregroundStyle(Palette.on)
                    .lineLimit(1)
                Text(s.artistLabel(album.artist))
                    .font(BrandType.small)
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
                .font(BrandType.figures)
                .lineLimit(1)
                .padding(.top, 1)
            }
            .frame(width: side, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
