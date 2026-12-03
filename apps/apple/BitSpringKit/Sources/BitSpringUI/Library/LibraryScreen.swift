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
        // (The header's wordmark at the leading end: the orders and the folders are on the
        // count's line, under the sections.)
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
            content.searchable(text: $library.query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(s.t("lib.search")))
            #else
            content.searchable(text: $library.query, prompt: Text(s.t("lib.search")))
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
        .toolbar {
            if grouped { LibraryTools() }
        }
        #if os(iOS)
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
        ScrollViewReader { proxy in
            Group {
                switch route {
                case .artist, .genre, .all:
                    AlbumGrid(albums: library.albums(of: route!), bar: false)
                case .album, .playlist, nil:
                    switch library.view {
                    case .albums: AlbumGrid(albums: library.shelf, bar: true)
                    case .artists: GroupList(groups: library.artistGroups, byGenre: false)
                    case .genres: GroupList(groups: library.genreGroups, byGenre: true)
                    case .tracks: TrackList()
                    case .playlists: PlaylistIndex()
                    }
                }
            }
            #if os(iOS)
            // Pulled down from the top: the folders scanned again (the system's own control;
            // the count line then says how far the scan has got).
            .modifier(PullToRescan(on: route == nil))
            #endif
            // The Library's tab tapped again with nothing open: up to the top (``AppModel/tabAgain``).
            .onChange(of: model.libraryHome) {
                guard route == nil else { return }
                withAnimation(Motion.content) { proxy.scrollTo(LibraryBar.top, anchor: .top) }
            }
        }
    }
}

/// Beside the lists: the album open, or what to do to open one.
private struct AlbumPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        if let id = library.openAlbum, let album = library.album(id) {
            AlbumPage(album: album)
                .id(album.id)
        } else {
            EmptyState(symbol: "square.stack", title: "", text: s.t("native.libPickAlbum"))
        }
    }
}

/// The top of each list (Library.svelte's toolbar, as far as it is the lists'): the sections,
/// and under them how much is shown (or how far a scan has got) and, over the tracks, Shuffle.
/// It scrolls away with the list.
struct LibraryBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    /// The top of a list, to scroll back to.
    static let top = "library.top"

    var body: some View {
        @Bindable var library = model.library
        VStack(alignment: .leading, spacing: 10) {
            // The five sections side by side where their names fit, else a menu that shows the
            // one chosen (Russian and German names don't fit a phone's width).
            ViewThatFits(in: .horizontal) {
                #if os(iOS)
                SectionPicker(style: .glass)
                #endif
                SectionPicker(style: .segmented)
                SectionPicker(style: .menu)
            }
            HStack(spacing: 10) {
                LibraryCount()
                Spacer(minLength: 8)
                #if os(iOS)
                // (On the phone the header's wordmark has the bar's leading end: the orders and
                // the folders are here.)
                if library.view != .playlists { SortMenu(iconOnly: true) }
                Button { model.sheet = .folders } label: {
                    PathIcon(layers: DesignIcon.folder, side: 19)
                        .foregroundStyle(Palette.mist)
                        .frame(width: 44, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(s.t("lib.foldersDialog"))
                #endif
                if library.view == .tracks {
                    Button {
                        library.shuffle(library.shownTracks)
                    } label: {
                        Label(s.t("common.shuffle"), systemImage: "shuffle")
                            .font(BrandType.label)
                            .padding(.horizontal, 4)
                            .frame(minHeight: 32)
                    }
                    .glassButton()
                    .disabled(library.shownTracks.isEmpty)
                }
            }
        }
        .padding(.vertical, 4)
        .id(Self.top)
    }
}

/// The library's sections, as segments or as a menu.
private struct SectionPicker: View {
    enum Style { case glass, segmented, menu }
    let style: Style
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    /// The section the glass pill stands on: it flows there first, then the lists change
    /// (each list carries its own bar, so a pill that moved with the lists would only fade).
    @State private var pill: LibView?

    var body: some View {
        @Bindable var library = model.library
        let picker = Picker(s.t("lib.section"), selection: $library.view) {
            ForEach(LibView.allCases, id: \.self) { view in
                Text(s.t("lib.\(view.rawValue)")).tag(view)
            }
        }
        switch style {
        case .glass:
            // The design's switch on the system's glass (design/mock iphone-library.html `.lbar
            // .tabs`: 14, 7 by 13), the five sharing the width.
            GlassSegments(
                label: s.t("lib.section"),
                items: LibView.allCases.map { ($0, s.t("lib.\($0.rawValue)")) },
                selection: Binding(get: { pill ?? library.view }, set: { pill = $0 }),
                fontSize: 14, padV: 7, padH: 13, fill: true,
                arrived: { view in
                    withAnimation(Motion.content) { library.view = view }
                }
            )
        case .segmented:
            picker
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.large)
        case .menu:
            picker
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(Palette.on)
                .font(BrandType.labelLarge)
                .frame(minHeight: 44, alignment: .leading)
                .accessibilityLabel(s.t("lib.section"))
        }
    }
}

/// "13 albums", "Scanning 57 of 140": what the lists hold, or how far a scan has got. A tap
/// opens the folders.
private struct LibraryCount: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        Button { model.sheet = .folders } label: {
            HStack(spacing: 8) {
                if let p = library.status?.progress {
                    ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                        .tint(Palette.porcelain)
                    Text(s.t("lib.scanning", ["done": s.num(p.done), "total": s.num(p.total)]))
                } else if library.view == .playlists {
                    Text(s.libraryCount(library.status))
                } else if library.status != nil {
                    Text(s.libraryCount(library.view, albums: library.shelf.count, tracks: library.shownTracks.count))
                }
            }
            .font(BrandType.small)
            .foregroundStyle(Palette.mist)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(s.t("lib.foldersDialog"))
        // How many tracks in how many folders (the web UI's tooltip on its folders key).
        .help(library.status.map { s.t("lib.foldersTip", ["tracks": s.tn("lib.nTracks", Double($0.tracks)), "folders": s.tn("lib.inFolders", Double($0.folders.count))]) } ?? "")
    }
}

/// The library's own toolbar items, at the leading end (the header's are at the trailing end):
/// the orders and filters, and the folders.
private struct LibraryTools: ToolbarContent {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    private static var placement: ToolbarItemPlacement {
        #if os(macOS)
        .navigation
        #else
        .topBarLeading
        #endif
    }

    var body: some ToolbarContent {
        // (The playlists have no orders or filters of their own, as in the web UI.)
        if model.library.view != .playlists {
            ToolbarItem(placement: Self.placement) {
                SortMenu()
            }
        }
        ToolbarItem(placement: Self.placement) {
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
    /// The design's lines alone, quiet (on the phone's count line), rather than the toolbar's
    /// labelled symbol.
    var iconOnly = false
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        @Bindable var library = model.library
        let filtered = library.hiResOnly || library.favOnly
        Menu {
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
            } else {
                Picker(s.t("lib.sortLabel"), selection: $library.albumSort) {
                    ForEach(AlbumSort.allCases, id: \.self) { sort in
                        Text(s.t("lib.sort.\(sort.rawValue)")).tag(sort)
                    }
                }
                .pickerStyle(.inline)
            }
            Section {
                Toggle(s.t("lib.hiresOnly"), isOn: $library.hiResOnly)
                Toggle(isOn: $library.favOnly) {
                    Label(s.t("fav.only"), systemImage: "heart")
                }
            }
        } label: {
            if iconOnly {
                PathIcon(layers: DesignIcon.sort, side: 19)
                    .foregroundStyle(filtered ? Palette.on : Palette.mist)
                    .frame(width: 44, height: 32)
                    .overlay(alignment: .topTrailing) {
                        if filtered { Circle().fill(Palette.on).frame(width: 5, height: 5).padding(.top, 5).padding(.trailing, 9) }
                    }
                    .contentShape(Rectangle())
                    .accessibilityLabel(s.t("native.libSortFilter"))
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
    if library.favOnly { return s.t(library.view == .tracks ? "fav.noTracks" : "fav.noAlbums") }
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
