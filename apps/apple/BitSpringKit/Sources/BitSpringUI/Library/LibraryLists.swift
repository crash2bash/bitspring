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
    @State private var sight = RowsInSight()

    var body: some View {
        let library = model.library
        let key = ListPlace.of(byGenre ? LibView.genres : .artists)
        let _ = sight.order([LibraryBar.top] + groups.map(\.name), count: groups.count, first: groups.first?.name, last: groups.last?.name)
        ScrollViewReader { proxy in
        List {
            if groups.isEmpty {
                if library.albumsReady {
                    Text(nothingText(s, library))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else if byGenre {
                AllRow(byGenre: true).id(LibraryBar.top)
                    .inSight(LibraryBar.top, sight, key: key, library: library)
                ForEach(groups) { group in
                    GroupRow(group: group, route: .genre(group.name))
                        .inSight(group.name, sight, key: key, library: library)
                }
            } else {
                AllRow(byGenre: false).id(LibraryBar.top)
                    .inSight(LibraryBar.top, sight, key: key, library: library)
                ForEach(library.artistSections) { section in
                    Section {
                        ForEach(section.groups) { group in
                            GroupRow(group: group, route: .artist(group.name))
                                .inSight(group.name, sight, key: key, library: library)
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
        // Each of the two lists opens where it was left (another section and back).
        .returnsToPlace(key, sight, library: library, proxy: proxy)
        }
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
        .listRowSeparatorTint(Look.rule)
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
        let _ = BodyCounts.tick("GroupRow")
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
        .listRowSeparatorTint(Look.rule)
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
    @State private var sight = RowsInSight()

    var body: some View {
        let _ = BodyCounts.tick("TrackList")
        let library = model.library
        let tracks = library.shownTracks
        let key = ListPlace.of(LibView.tracks)
        let _ = sight.order(tracks.map(\.path), count: tracks.count, first: tracks.first?.path, last: tracks.last?.path)
        ScrollViewReader { proxy in
        List {
            if tracks.isEmpty {
                if library.tracksReady {
                    Text(nothingText(s, library))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else {
                // (No `.id` of their own: the rows are the ForEach's by path, which is what
                // scrolls to them. An `.id` on each row made the list work out all of them,
                // thousands, at every change, where it otherwise makes those in sight.)
                ForEach(tracks) { track in
                    TrackRow(track: track, inAlbum: false, showsDr: library.anyDynamics, wide: width >= 520) { play(track) }
                        .inSight(track.path, sight, key: key, library: library)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .environment(\.defaultMinListRowHeight, 52)
        .onGeometry({ $0.size.width }) { width = $0 }
        // It opens where it was left (another section and back), as Android's track list does.
        .returnsToPlace(key, sight, library: library, proxy: proxy)
        // Up to its first track: the tab tapped again, or a new search, filter or order.
        .onChange(of: model.libraryHome) {
            if let first = library.shownTracks.first { withAnimation(Motion.content) { proxy.scrollTo(first.path, anchor: .top) } }
        }
        .onChange(of: library.listsFromTop) {
            if let first = library.shownTracks.first { proxy.scrollTo(first.path, anchor: .top) }
        }
        }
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
