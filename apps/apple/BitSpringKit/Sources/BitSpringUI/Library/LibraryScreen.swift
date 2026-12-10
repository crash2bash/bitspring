import BitSpringModel
import SwiftUI

/// How the library is laid out in the space its tab is given, never by device or orientation:
/// where there is room (the unfolded Duo, a Mac window) the lists on the leading side and the
/// album open beside them; elsewhere one column, the album pushed over the lists.
enum LibraryLayout {
    static func isWide(_ size: CGSize) -> Bool {
        size.width >= 700 && size.height > 500
    }

    /// The widest the lists and the album get beside each other (a very wide Mac window keeps
    /// them a readable width; the backdrop fills the rest).
    static let listsWidest: CGFloat = 820
    static let albumWidest: CGFloat = 620
    static let gap: CGFloat = 24
}

/// The Library tab (Library.svelte): the sections (albums, artists, tracks, genres), the search
/// and the filters over them, an album's page, and the folders; on an empty library, how to add
/// music on this platform.
struct LibraryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        @Bindable var library = model.library
        #if os(macOS)
        // (The Mac's frame holds the search and the tools over the pages: MacLibraryFrame.)
        LibraryPage(route: nil)
            .navigationDestination(for: LibraryRoute.self) { route in
                LibraryDestination(route: route)
            }
        #else
        LibraryPage(route: nil)
            .navigationDestination(for: LibraryRoute.self) { route in
                LibraryDestination(route: route)
            }
            .modifier(LibrarySearch(shown: [nil, .loading].contains(LibraryEmptiness(library: library, platform: model.platform))))
        #endif
    }
}

/// The system's search over the lists (the web UI searches the albums by title, artist, genre
/// and year, the tracks by title, artist and album); none while there is nothing to search.
private struct LibrarySearch: ViewModifier {
    let shown: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    func body(content: Content) -> some View {
        @Bindable var library = model.library
        if shown {
            #if os(iOS)
            // Always there over the lists, as the web UI's field is.
            content.searchable(text: $library.query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(s.t(library.view == .folders ? "lib.searchFolders" : "lib.search")))
            #else
            content.searchable(text: $library.query, prompt: Text(s.t(library.view == .folders ? "lib.searchFolders" : "lib.search")))
            #endif
        } else {
            content
        }
    }
}

/// A page pushed over the lists: an artist's or a genre's albums, or (no room beside the lists)
/// an album. Each has the tabs' header and backdrop.
private struct LibraryDestination: View {
    let route: LibraryRoute
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        Group {
            switch route {
            case .album(let id):
                if let album = model.library.album(id) {
                    AlbumPage(album: album)
                        .modifier(ZoomDestination(id: id))
                } else {
                    Color.clear
                }
            case .artist, .genre, .all:
                LibraryPage(route: route)
            case .playlist:
                // The library's search over its entries, as beside the list (the web UI's field
                // stays over an open playlist and finds in it).
                PlaylistPage(filter: model.library.query)
                    .modifier(LibrarySearch(shown: true))
            }
        }
        .navigationTitle(title)
        // An artist's or a genre's albums keep the lists' orders and filters (the web UI's
        // toolbar stays over them): a filter on can be seen and taken off there.
        #if os(iOS)
        .toolbar {
            if grouped { LibraryTools() }
        }
        // (An artist's name large over its albums: the header leaves the bar little room.)
        .navigationBarTitleDisplayMode(title.isEmpty ? .inline : .large)
        #endif
        .modifier(TabChrome(tab: .library, wordmark: false))
    }

    /// An artist's or a genre's page.
    private var grouped: Bool {
        switch route {
        case .artist, .genre, .all: true
        case .album, .playlist: false
        }
    }

    private var title: String {
        switch route {
        case .artist(let name): s.artistLabel(name)
        case .genre(let name): s.groupLabel(name)
        case .all(let byGenre): s.t(byGenre ? "lib.allGenres" : "lib.allArtists")
        case .album, .playlist: ""
        }
    }
}

/// The lists (the section's, or an artist's or a genre's albums) and, where there is room, the
/// album open beside them, the gutter on the window's midline on the unfolded Duo. One layout
/// that changes shape: the lists stay the same views (their scroll, a search) when the window
/// folds or is resized.
struct LibraryPage: View {
    let route: LibraryRoute?
    @Environment(AppModel.self) private var model
    @Environment(\.layoutDirection) private var direction
    @State private var split: CGFloat?

    var body: some View {
        let library = model.library
        if route == nil, let state = LibraryEmptiness(library: library, platform: model.platform) {
            EmptyLibrary(state: state)
        } else {
            let wide = model.libraryWide
            // One layout for every shape, told which shape to take, so the lists stay the same
            // views (their scroll, a search) when the window folds or is resized.
            let album = wide && library.view != .playlists ? library.openAlbum.flatMap(library.album) : nil
            let playlist = wide && route == nil && library.view == .playlists ? model.playlists.openId : nil
            let showingDetail = album != nil || playlist != nil
            LibraryColumns(wide: wide, split: split) {
                LibraryLists(route: route)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if wide {
                    Group {
                        if route == nil && library.view == .playlists {
                            PlaylistPane()
                        } else {
                            AlbumPane()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityHidden(showingDetail)
            .allowsHitTesting(!showingDetail)
            .opacity(showingDetail ? 0 : 1)
            .overlay {
                if let album {
                    AlbumPage(album: album, spread: true)
                        .id(album.id)
                } else if let playlist {
                    PlaylistPage(filter: library.query, spread: true)
                        .id(playlist)
                }
            }
            .onGeometry({ [direction] geo in
                Midline.split(geo, direction: direction, least: MidlineColumns.narrowest + 8)
            }) { split = $0 }
        }
    }
}

/// The library's columns in every shape. Narrow: the lists alone, filling the space. Wide with
/// a `split` (the unfolded Duo): the lists and the album either side of the window's midline.
/// Wide without one (the Mac): the two sharing the width in proportion to the widest each may
/// get, the pair centred when the window is wider than both need.
private struct LibraryColumns: Layout {
    let wide: Bool
    let split: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let lists = subviews.first else { return }
        guard wide, subviews.count > 1 else {
            lists.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
            return
        }
        let album = subviews[1]
        let widest = (lists: LibraryLayout.listsWidest, album: LibraryLayout.albumWidest)
        let first: (x: CGFloat, width: CGFloat)
        let second: (x: CGFloat, width: CGFloat)
        if let split {
            // Each column as wide as its side of the fold allows, against the gutter.
            let gap: CGFloat = 16
            let left = min(max(0, split - gap / 2), widest.lists)
            let right = min(max(0, bounds.width - split - gap / 2), widest.album)
            first = (bounds.minX + split - gap / 2 - left, left)
            second = (bounds.minX + split + gap / 2, right)
        } else {
            let gap = LibraryLayout.gap
            let total = min(bounds.width, widest.lists + widest.album + gap)
            let share = max(0, total - gap)
            let left = share * widest.lists / (widest.lists + widest.album)
            let x = bounds.minX + (bounds.width - total) / 2
            first = (x, left)
            second = (x + left + gap, share - left)
        }
        lists.place(at: CGPoint(x: first.x, y: bounds.minY), proposal: ProposedViewSize(width: first.width, height: bounds.height))
        album.place(at: CGPoint(x: second.x, y: bounds.minY), proposal: ProposedViewSize(width: second.width, height: bounds.height))
    }
}

/// The section's list, or a pushed page's albums.
private struct LibraryLists: View {
    let route: LibraryRoute?
    @Environment(AppModel.self) private var model

    var body: some View {
        let library = model.library
        VStack(spacing: TileLook.barGap) {
            if route == nil {
                LibraryBar()
                    .padding(.horizontal, AlbumGrid.padding)
            }
            ScrollViewReader { proxy in
                Group {
                    if let route {
                        GroupAlbumShelf(route: route)
                    } else {
                        switch library.view {
                        case .albums: AlbumGrid(albums: library.shelf)
                        case .artists: GroupList(groups: library.artistGroups, byGenre: false)
                        case .genres: GroupList(groups: library.genreGroups, byGenre: true)
                        case .tracks: TrackList()
                        case .folders: FolderList()
                        case .playlists: PlaylistIndex()
                        }
                    }
                }
                #if os(iOS)
                .modifier(PullToRescan(on: route == nil))
                #endif
                .onChange(of: model.libraryHome) {
                    guard route == nil else { return }
                    withAnimation(Motion.content) { proxy.scrollTo(LibraryBar.top, anchor: .top) }
                }
                // Another search, filter or order: the list starts at its top (as on Android).
                .onChange(of: library.listsFromTop) {
                    proxy.scrollTo(LibraryBar.top, anchor: .top)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

/// Beside the lists: the album open, or what to do to open one.
private struct AlbumPane: View {
    @Environment(\.strings) private var s

    var body: some View {
        EmptyState(symbol: "square.stack", title: "", text: s.t("native.libPickAlbum"))
    }
}

/// The section switch and its controls sit above the changing library results.
struct LibraryBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    static let top = "library.top"

    var body: some View {
        let library = model.library
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    #if os(iOS)
                    SectionPicker(style: .glass)
                    SectionPicker(style: .glassCompact)
                    #endif
                    SectionPicker(style: .menu)
                }
                Spacer(minLength: 0)
                SortMenu(includesLibraryTools: true)
            }
            if let progress = library.status?.progress {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
                    Text(s.t("lib.scanning", ["done": s.num(progress.done), "total": s.num(progress.total)]))
                        .font(BrandType.small)
                        .foregroundStyle(Palette.mist)
                }
                .tint(Palette.porcelain)
                .padding(.bottom, 4)
            }
        }
    }
}

/// The library's sections, as segments or as a menu.
private struct SectionPicker: View {
    enum Style { case glass, glassCompact, menu }
    let style: Style
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        let selection = Binding(get: { library.view }, set: { view in
            withAnimation(Motion.content) { library.view = view }
        })
        switch style {
        case .glass, .glassCompact:
            GlassSegments(
                label: s.t("lib.section"),
                items: LibView.allCases.map { ($0, s.t("lib.\($0.rawValue)")) },
                selection: selection,
                fontSize: style == .glass ? 14 : 13, padV: 7, padH: style == .glass ? 10 : 5, fill: true
            )
        case .menu:
            Picker(s.t("lib.section"), selection: selection) {
                ForEach(LibView.allCases, id: \.self) { view in
                    Text(s.t("lib.\(view.rawValue)")).tag(view)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(Palette.on)
            .font(BrandType.labelLarge)
            .frame(minHeight: 44, alignment: .leading)
            .accessibilityLabel(s.t("lib.section"))
        }
    }
}

/// The library's own toolbar items, at the leading end (the header's are at the trailing end):
/// the orders and filters, and the folders.
private struct LibraryTools: ToolbarContent {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some ToolbarContent {
        // (The playlists have no orders or filters of their own, as in the web UI.)
        if model.library.view != .playlists {
            ToolbarItem(placement: .primaryAction) {
                SortMenu()
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { model.sheet = .folders } label: {
                Label(s.t("lib.foldersDialog"), systemImage: "folder")
            }
            .help(s.t("lib.foldersDialog"))
        }
    }
}

/// The orders (the albums', or the tracks' over the track list) and the filters (hi-res only,
/// favourites only), as the web UI's toolbar has them.
struct SortMenu: View {
    var includesLibraryTools = false
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        @Bindable var library = model.library
        let filtered = library.hiResOnly || library.favOnly
        Menu {
            if includesLibraryTools {
                Section {
                    if library.status != nil {
                        let count = library.view == .playlists
                            ? s.libraryCount(library.status)
                            : library.view == .folders
                            ? s.foldersCount(library.folderTree, shown: library.shownFolder, hits: searchTerm(library.query).isEmpty ? nil : library.folderHits)
                            : s.libraryCount(library.view, albums: library.shelf.count, tracks: library.shownTracks.count)
                        Text(count)
                    }
                    Button { model.sheet = .folders } label: {
                        Label(s.t("lib.foldersDialog"), systemImage: "folder")
                    }
                    if library.view == .tracks {
                        Button { library.shuffle(library.shownTracks, source: PlayedFrom(.tracks)) } label: {
                            Label(s.t("common.shuffle"), systemImage: "shuffle")
                        }
                        .disabled(library.shownTracks.isEmpty)
                    }
                }
            }
            if library.view == .tracks {
                Section(s.t("native.libSortTracks")) {
                    // (DR once something is measured: the column shows only then.)
                    ForEach(TrackSort.allCases.filter { ($0 != .rating || library.ratingsShown) && ($0 != .dr || library.anyDynamics || library.trackSort == .dr) }, id: \.self) { key in
                        Button { library.sortTracks(by: key) } label: {
                            if key == library.trackSort {
                                Label(s.t(key.labelKey), systemImage: library.trackAscending ? "chevron.up" : "chevron.down")
                            } else {
                                Text(s.t(key.labelKey))
                            }
                        }
                    }
                }
            } else if library.view == .folders {
                // Each folder's own tracks (the files by name, or as the track list sorts).
                Picker(s.t("lib.trackSortLabel"), selection: $library.folderSort) {
                    ForEach(FolderSort.allCases, id: \.self) { sort in
                        Text(s.t(sort.labelKey(ownOrder: "lib.trackSort.name"))).tag(sort)
                    }
                }
                .pickerStyle(.inline)
            } else if library.view != .playlists {
                Picker(s.t("lib.sortLabel"), selection: $library.albumSort) {
                    ForEach(AlbumSort.allCases, id: \.self) { sort in
                        Text(s.t("lib.sort.\(sort.rawValue)")).tag(sort)
                    }
                }
                .pickerStyle(.inline)
            }
            if library.view != .playlists {
                Section {
                    Toggle(s.t("lib.hiresOnly"), isOn: $library.hiResOnly)
                    Toggle(isOn: $library.favOnly) {
                        Label(s.t("fav.only"), systemImage: "heart")
                    }
                }
            }
        } label: {
            if includesLibraryTools {
                PathIcon(layers: DesignIcon.sort, side: 19)
                    .foregroundStyle(filtered ? Palette.on : Palette.mist)
                    .frame(width: 44, height: 44)
                    .overlay(alignment: .topTrailing) {
                        if filtered { Circle().fill(Palette.on).frame(width: 5, height: 5).padding(.top, 5).padding(.trailing, 9) }
                    }
                    .contentShape(Rectangle())
                    .accessibilityLabel(s.t("native.more"))
            } else {
                Label(s.t("native.libSortFilter"), systemImage: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
        }
        .help(s.t("native.libSortFilter"))
    }
}

/// What "nothing found" says: the search found nothing, nothing carries a heart yet, or nothing
/// at all.
@MainActor
func nothingText(_ s: Strings, _ library: LibraryStore) -> String {
    if !searchTerm(library.query).isEmpty { return s.t("lib.nothingFor", ["q": library.query.trimmingCharacters(in: .whitespaces)]) }
    if library.favOnly { return s.t(library.view == .tracks || library.view == .folders ? "fav.noTracks" : "fav.noAlbums") }
    return s.t("lib.nothing")
}

/// The library has nothing to list yet, and why (Library.svelte's empty states).
enum LibraryEmptiness: Equatable {
    /// Not heard from the core yet.
    case loading
    /// A first scan is finding the music.
    case scanning(done: Int, total: Int)
    /// iPhone: the app's folder holds no music.
    case emptyPhone
    /// Mac: no folder chosen.
    case noFolders

    @MainActor
    init?(library: LibraryStore, platform: Platform) {
        guard let status = library.status else {
            self = .loading
            return
        }
        if status.tracks == 0, let p = status.progress {
            self = .scanning(done: p.done, total: p.total)
        } else if platform == .iPhone && status.tracks == 0 {
            self = .emptyPhone
        } else if platform == .mac && status.folders.isEmpty {
            self = .noFolders
        } else {
            return nil
        }
    }
}

/// An empty library: where the music has to be on this platform, and the way to put it there,
/// right under it; or a first scan's progress.
private struct EmptyLibrary: View {
    let state: LibraryEmptiness
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        switch state {
        case .loading:
            ProgressView().controlSize(.large).tint(Palette.porcelain)
        case .scanning(let done, let total):
            ContentUnavailableView {
                Label {
                    Text(s.t("lib.label")).font(BrandType.section).foregroundStyle(Palette.on)
                } icon: {
                    Image(systemName: "waveform.badge.magnifyingglass").foregroundStyle(Palette.mistDim)
                }
            } description: {
                VStack(spacing: 14) {
                    Text(s.t("lib.scanning", ["done": s.num(done), "total": s.num(total)]))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                    ProgressView(value: Double(done), total: Double(max(total, 1)))
                        .tint(Palette.porcelain)
                        .frame(maxWidth: 240)
                }
            }
        case .emptyPhone, .noFolders:
            let phone = state == .emptyPhone
            ContentUnavailableView {
                Label {
                    Text(s.t("lib.empty")).font(BrandType.section).foregroundStyle(Palette.on)
                } icon: {
                    Image(systemName: AppTab.library.symbol).foregroundStyle(Palette.mistDim)
                }
            } description: {
                Text(s.t(phone ? "lib.emptyIos" : "lib.emptyDesktop"))
                    .font(BrandType.body)
                    .foregroundStyle(Palette.mist)
            } actions: {
                Button {
                    if phone {
                        model.importTarget = .library
                        model.importing = true
                    } else {
                        model.chooseLibraryFolder()
                    }
                } label: {
                    Label(s.t(phone ? "common.addFiles" : "lib.chooseFolder"), systemImage: phone ? "plus" : "folder.badge.plus")
                        .font(BrandType.labelLarge)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 36)
                }
                .glassButton(prominent: true)
                .tint(Palette.porcelain.opacity(0.35))
            }
            .frame(maxWidth: 520)
        }
    }
}
