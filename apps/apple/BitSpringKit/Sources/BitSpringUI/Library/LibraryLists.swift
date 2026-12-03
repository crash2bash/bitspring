import BitSpringModel
import SwiftUI

/// The artists (by first letter, with the index beside a long list) or the genres, each with how
/// many albums it has; a tap opens its albums. A long press plays all of them, shuffles or
/// queues them.
struct GroupList: View {
    let groups: [AlbumGroup]
    let byGenre: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        List {
            LibraryBar()
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            if groups.isEmpty {
                if library.albumsReady {
                    Text(nothingText(s, library))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else if byGenre {
                AllRow(byGenre: true)
                ForEach(groups) { group in
                    GroupRow(group: group, route: .genre(group.name))
                }
            } else {
                AllRow(byGenre: false)
                ForEach(library.artistSections) { section in
                    Section {
                        ForEach(section.groups) { group in
                            GroupRow(group: group, route: .artist(group.name))
                        }
                    } header: {
                        Text(section.letter)
                            .font(BrandType.section)
                            .foregroundStyle(Palette.mist)
                            .padding(.top, 4)
                    }
                    .modifier(IndexLabel(letter: section.letter))
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .environment(\.defaultMinListRowHeight, 52)
        .environment(\.defaultMinListHeaderHeight, 26)
        #if os(iOS)
        .listSectionSpacing(0)
        #endif
        .modifier(IndexShown(shown: !byGenre && library.artistSections.count > 8))
    }
}

/// The section's letter in the list's index (iOS 26 and later).
private struct IndexLabel: ViewModifier {
    let letter: String

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26, *) {
            content.sectionIndexLabel(letter)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// The index beside the list, where the list is long enough to need one.
private struct IndexShown: ViewModifier {
    let shown: Bool

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26, *) {
            content.listSectionIndexVisibility(shown ? .visible : .hidden)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// "All artists", "All genres" (the first entry of Library.svelte's index): every album the
/// lists show, and how many.
private struct AllRow: View {
    let byGenre: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let count = model.library.shelf.count
        NavigationLink(value: LibraryRoute.all(byGenre: byGenre)) {
            HStack(spacing: 12) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 17))
                    .foregroundStyle(Palette.mist)
                    .frame(width: 40, height: 40)
                    .background(Palette.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(s.t(byGenre ? "lib.allGenres" : "lib.allArtists"))
                    .font(BrandType.bodyLarge)
                    .foregroundStyle(Palette.on)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(s.num(count))
                    .font(BrandType.figures)
                    .foregroundStyle(Palette.mistDim)
            }
            .frame(minHeight: 48)
        }
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(s.t(byGenre ? "lib.allGenres" : "lib.allArtists"))
        .accessibilityValue(s.tn("lib.nAlbums", Double(count)))
    }
}

/// An artist or a genre: the cover of its first album, its name, how many albums.
private struct GroupRow: View {
    let group: AlbumGroup
    let route: LibraryRoute
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        NavigationLink(value: route) {
            HStack(spacing: 12) {
                if let first = group.albums.first {
                    AlbumCover(album: first, side: 40, corner: 8)
                }
                Text(s.groupLabel(group.name))
                    .font(BrandType.bodyLarge)
                    .foregroundStyle(Palette.on)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(s.num(group.albums.count))
                    .font(BrandType.figures)
                    .foregroundStyle(Palette.mistDim)
            }
            .frame(minHeight: 48)
        }
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(s.groupLabel(group.name))
        .accessibilityValue(s.tn("lib.nAlbums", Double(group.albums.count)))
        .contextMenu {
            Button { library.play(library.tracks(of: group.albums)) } label: {
                Label(s.t("common.play"), systemImage: "play.fill")
            }
            Button { library.shuffle(library.tracks(of: group.albums)) } label: {
                Label(s.t("common.shuffle"), systemImage: "shuffle")
            }
            Button { library.enqueue(library.tracks(of: group.albums)) } label: {
                Label(s.t("lib.enqueue"), systemImage: "text.append")
            }
        }
        .swipeActions(edge: .trailing) {
            Button { library.enqueue(library.tracks(of: group.albums)) } label: {
                Label(s.t("lib.enqueue"), systemImage: "text.append")
            }
            .tint(Palette.raised)
        }
    }
}

/// Every track (or what the search and the filters leave), in the order picked in the menu; a
/// tap plays the list as it shows from that track.
struct TrackList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    /// The list's own width: where the DR figure goes on its rows.
    @State private var width: CGFloat = 400

    var body: some View {
        let library = model.library
        let tracks = library.shownTracks
        TrackListBox { path in
            if let track = library.track(path) { play(track) }
        } actions: { path in
            if let track = library.track(path) {
                TrackActions(track: track, inAlbum: false) { play(track) }
            }
        } content: {
            LibraryBar()
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            if tracks.isEmpty {
                if library.tracksReady {
                    Text(nothingText(s, library))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else {
                ForEach(tracks) { track in
                    TrackRow(track: track, inAlbum: false, showsDr: library.anyDynamics, wide: width >= 520) { play(track) }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .environment(\.defaultMinListRowHeight, 52)
        .onGeometry({ $0.size.width }) { width = $0 }
    }

    /// The list as it shows, from `track` on (found when tapped: thirty thousand rows carry no
    /// index of their own).
    private func play(_ track: LibTrack) {
        let library = model.library
        let tracks = library.shownTracks
        guard let i = tracks.firstIndex(where: { $0.path == track.path }) else { return }
        library.play(tracks, from: i)
    }
}
