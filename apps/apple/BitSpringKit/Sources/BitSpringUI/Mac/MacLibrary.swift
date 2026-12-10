#if os(macOS)
import BitSpringModel
import SwiftUI

/// The Library on the Mac (design/mock/mac-library.html): one page at a time under the header,
/// each 44 in from the leading edge and 36 from the trailing one. The shelf and the other
/// sections under one bar (the sections' pills, the search, the order, Hi-res only, the count);
/// an artist's or a genre's albums as a shelf with a way back; an album's page and a playlist's
/// in the Now Playing's two columns (MacAlbumPage, MacPlaylistPage). Where the screens are lives
/// in ``LibraryStore`` (the section, the pages pushed, the album open) and ``PlaylistStore``
/// (the playlist open), so a header tab, the mini player and "Go to the album" all lead here.
///
/// A page gives way to the next with a cross-fade in ``Motion/content``; an album opened from its
/// tile grows out of it: its cover is carried from the tile to the page's place (``MacArt``'s
/// `hero`) while the rest of the page fades in around it, and the way back carries it home.
struct MacLibrary: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var hero

    var body: some View {
        let library = model.library
        let playlists = model.playlists
        let album = library.view != .playlists ? library.openAlbum.flatMap(library.album) : nil
        let playlist = album == nil && library.view == .playlists ? playlists.openId : nil
        let route = playlist == nil ? library.browse.last : nil
        ZStack {
            // The section and an artist's or a genre's albums stay under the pages opened over
            // them, unseen, as the iPhone's navigation keeps them: closing a page finds them
            // scrolled where they were (put in the page's place, they were built again from their
            // top).
            MacLibraryRoot()
                .covered(album != nil || playlist != nil || route != nil)
            if let route {
                MacGroupPage(route: route)
                    .id(route)
                    .transition(.opacity)
                    .covered(album != nil)
            }
            if let album {
                MacAlbumPage(album: album)
                    .id(album.id)
                    // (Its parts fade; its cover, carried, stays whole. Over the shelf it leaves.)
                    .transition(MacPageChange())
                    .zIndex(1)
            } else if let playlist {
                MacPlaylistPage()
                    .id(playlist)
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .environment(\.macHero, reduceMotion ? nil : hero)
        .animation(MacMotion.or(Motion.content, reduceMotion), value: pageKey)
        // The album open when the page came up (`-album`, Go to the album): what earlier checks
        // found shows at once.
        .task(id: library.openAlbum) {
            if let id = library.openAlbum, let album = library.album(id) { await model.checks.loadCached(album) }
        }
    }

    /// Which page shows: a new one fades in.
    private var pageKey: String {
        let library = model.library
        if library.view != .playlists, let id = library.openAlbum { return "album:\(id)" }
        if library.view == .playlists, let id = model.playlists.openId { return "playlist:\(id)" }
        return "\(library.view.rawValue):\(library.browse.count)"
    }
}

private extension View {
    /// A page with another open over it: there, scrolled as it was, but not seen, clicked, read
    /// or focused (Escape and the keys are the page's on top).
    func covered(_ covered: Bool) -> some View {
        opacity(covered ? 0 : 1)
            .allowsHitTesting(!covered)
            .accessibilityHidden(covered)
            .disabled(covered)
    }
}

/// The page's margins (mac-library.html `.lib`): 44 in from the leading edge, 36 from the
/// trailing one; the content stops growing at 1500 and stays centred.
struct LibraryMargins: ViewModifier {
    func body(content: Content) -> some View {
        GeometryReader { geo in
            let inner = max(0, geo.size.width - 80)
            let width = min(inner, 1500)
            // (Top-leading: a scroll view reaching into the trailing margin for its scroller
            // never pushes the page off its leading edge.)
            content
                .frame(width: width, alignment: .topLeading)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.leading, 44 + (inner - width) / 2)
                .padding(.trailing, 36 + (inner - width) / 2)
        }
    }
}

/// How far a list's last rows scroll up, past the mini player floating over the foot of the
/// page (62 high, 18 from the bottom) and the fade over it.
let macFootRoom: CGFloat = 100

// MARK: - The sections

/// The bar, and under it the section's own list.
private struct MacLibraryRoot: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let library = model.library
        VStack(alignment: .leading, spacing: 0) {
            MacLibraryBar()
                .padding(.top, 2)
            if let state = LibraryEmptiness(library: library, platform: model.platform), library.view != .playlists {
                MacEmptyLibrary(state: state)
            } else {
                Group {
                    switch library.view {
                    case .albums: MacShelf(albums: library.shelf)
                    case .artists: MacGroupList(groups: library.artistGroups, byGenre: false)
                    case .genres: MacGroupList(groups: library.genreGroups, byGenre: true)
                    case .tracks: MacTrackTable()
                    case .folders: MacFolderList()
                    case .playlists: MacPlaylistIndex()
                    }
                }
                // A section gives way to the next with a cross-fade.
                .id(library.view)
                .transition(.opacity)
                .padding(.top, 8)
            }
        }
        .modifier(LibraryMargins())
    }
}

/// The sections' pills, the search, the section's own keys, and how much it holds. Short of
/// room (beside the queue pane of the layout with the queue at the side), the count gives way
/// first; shorter still, the search and the keys go to a second row under the pills, and the
/// pills scroll where even they alone do not fit.
private struct MacLibraryBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        // (One layout around the same views, choosing one row or two from the width it is
        // offered, measured afresh on every pass: the search keeps its focus, and what is typed
        // in it, when the bar goes to two rows or back.)
        LibraryBarRows(spacing: 12, rowSpacing: 10) {
            ViewThatFits(in: .horizontal) {
                pills
                ScrollView(.horizontal, showsIndicators: false) { pills }
            }
            .frame(height: 35)
            HStack(spacing: 12) {
                MacSearchField()
                SectionKeys()
                    .fixedSize()
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    MacLibraryCount()
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            .frame(height: 35)
        }
        .glassTogether()
    }

    private var pills: some View {
        let library = model.library
        return GlassPills(items: LibView.allCases.map { ($0, s.t("lib.\($0.rawValue)")) }, selection: library.view, label: s.t("lib.section")) { view in
            library.view = view
        }
        .fixedSize()
    }
}

/// The library bar's two parts, the pills and the tools (the search, the keys, the count): on
/// one row where the pills at their own width and the tools at their narrowest fit, the tools
/// taking what the pills leave; otherwise the tools on a row of their own under the pills.
struct LibraryBarRows: Layout {
    var spacing: CGFloat
    var rowSpacing: CGFloat

    /// What doesn't depend on the width offered: the pills at their own width and the tools at
    /// their narrowest, measured once until the parts change (the search and the keys' `Wrap`
    /// were measured over again on every pass, issue #136).
    struct Cache {
        var pills: CGSize?
        var narrowestTools: CGFloat?
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    private func pills(_ subviews: Subviews, _ cache: inout Cache) -> CGSize {
        if let pills = cache.pills { return pills }
        let pills = subviews[0].sizeThatFits(.unspecified)
        cache.pills = pills
        return pills
    }

    private func oneRow(_ width: CGFloat?, _ subviews: Subviews, _ cache: inout Cache) -> Bool {
        guard let width, subviews.count == 2 else { return true }
        let tools = cache.narrowestTools ?? subviews[1].sizeThatFits(ProposedViewSize(width: 0, height: nil)).width
        cache.narrowestTools = tools
        return pills(subviews, &cache).width + spacing + tools <= width + 0.5
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width
        if oneRow(width, subviews, &cache) {
            let pills = pills(subviews, &cache)
            let tools = subviews[1].sizeThatFits(ProposedViewSize(width: width.map { max(0, $0 - pills.width - spacing) }, height: nil))
            return CGSize(width: width ?? pills.width + spacing + tools.width, height: max(pills.height, tools.height))
        }
        let pills = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        let tools = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width ?? max(pills.width, tools.width), height: pills.height + rowSpacing + tools.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard subviews.count == 2 else { return }
        if oneRow(bounds.width, subviews, &cache) {
            let pills = pills(subviews, &cache)
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(pills))
            let rest = max(0, bounds.width - pills.width - spacing)
            subviews[1].place(at: CGPoint(x: bounds.minX + pills.width + spacing, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: rest, height: nil))
        } else {
            let pills = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: pills.height))
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + pills.height + rowSpacing), proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

extension View {
    /// Content scrolled up under the bar fades at the scroll view's top as the system's scroll
    /// views fade it (macOS 26 and later).
    @ViewBuilder
    func softTopEdge() -> some View {
        if #available(macOS 26, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    /// A scroll view's visible width (its scroller, where one takes room, left out), never its
    /// content's: what a grid's columns and a table's cells are worked out from.
    @ViewBuilder
    func visibleWidth(_ width: Binding<CGFloat>) -> some View {
        if #available(macOS 15, *) {
            let scroller = Scroller.width
            onScrollGeometryChange(for: CGFloat.self, of: { ($0.containerSize.width - $0.contentInsets.leading - $0.contentInsets.trailing - scroller).rounded(.down) }) { _, now in
                if now > 0, now != width.wrappedValue { width.wrappedValue = now }
            }
        } else {
            // (Before macOS 15: the scroll view's own width, less a legacy scroller's.)
            let scroller = Scroller.width
            onGeometry({ ($0.size.width - scroller).rounded(.down) }) { now in
                if now > 0, now != width.wrappedValue { width.wrappedValue = now }
            }
        }
    }

    /// Glass shapes of a bar sampled and drawn as one (`GlassEffectContainer`).
    func glassTogether(spacing: CGFloat = 12) -> some View {
        GlassTogether(spacing: spacing) { self }
    }
}

/// The search (mac-library.html `.field`): a capsule of glass 220 wide (narrower where the bar
/// is short of room), the lens and the words in 13.5. ⌘F goes to it; Escape empties it.
private struct MacSearchField: View {
    /// The narrowest the field goes.
    static let narrowest: CGFloat = 132
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var library = model.library
        HStack(spacing: 8) {
            SVGIcon(layers: WebIcon.Mock.search, box: CGSize(width: 16, height: 16), width: 14)
                .foregroundStyle(focused ? Web.mist : Web.mockMistDim)
            TextField(s.t("lib.searchLabel"), text: $library.query, prompt: Text(s.t(library.view == .folders ? "lib.searchFolders" : "lib.search")).foregroundStyle(Web.mockMistDim))
                .textFieldStyle(.plain)
                .font(Web.font(.regular, 13.5))
                .foregroundStyle(Web.porcelain)
                .focused($focused)
                .onExitCommand { library.query = "" }
                .accessibilityLabel(s.t("lib.searchLabel"))
            if !library.query.isEmpty {
                Button { library.query = "" } label: {
                    SVGIcon(layers: WebIcon.remove.map { var l = $0; l.cap = .round; return l }, box: CGSize(width: 10, height: 10), width: 8)
                        .foregroundStyle(Web.mist)
                        .frame(width: 16, height: 16)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(s.t("queue.clear"))
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 32)
        .frame(minWidth: Self.narrowest - 2, idealWidth: 220, maxWidth: 220)
        .padding(1)
        .contentShape(Capsule())
        .onTapGesture { focused = true }
        .glassSurface(Capsule())
        .background {
            // ⌘F, as in any Mac app's list.
            Button("") { focused = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
                .accessibilityHidden(true)
        }
    }
}

/// The section's keys: the albums' order (a menu), the order of a folder's tracks (a menu) in
/// the Folders section, Hi-res only and Favourites only over the albums, the artists, the
/// genres, the tracks and the folders; Shuffle over the tracks; over the playlists, New, Import
/// and Paste.
private struct SectionKeys: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        @Bindable var library = model.library
        HStack(spacing: 12) {
            if library.view == .playlists {
                PlaylistKeys()
            } else {
                if library.view == .albums {
                    GlassMenuKey {
                        Picker(s.t("lib.sortLabel"), selection: $library.albumSort) {
                            ForEach(AlbumSort.allCases, id: \.self) { sort in
                                Text(s.t("lib.sort.\(sort.rawValue)")).tag(sort)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        HStack(spacing: 9) {
                            Text(s.t("lib.sort.\(library.albumSort.rawValue)"))
                                .font(Web.font(.regular, 13.5))
                                .foregroundStyle(Web.mist)
                            SVGIcon(layers: WebIcon.Mock.order, box: CGSize(width: 16, height: 16), width: 12)
                                .foregroundStyle(Web.mist)
                        }
                    }
                    .help(s.t("lib.sortLabel"))
                    .accessibilityLabel(s.t("lib.sortLabel"))
                    .accessibilityValue(s.t("lib.sort.\(library.albumSort.rawValue)"))
                }
                if library.view == .folders {
                    FolderSortKey(selection: $library.folderSort, choices: FolderSort.allCases, ownOrder: "lib.trackSort.name")
                }
                if library.view == .tracks {
                    GlassKey(action: { library.shuffle(library.shownTracks, source: PlayedFrom(.tracks)) }) {
                        HStack(spacing: 8) {
                            SVGIcon(layers: WebIcon.Mock.shuffle, box: CGSize(width: 20, height: 20), width: 15)
                            Text(s.t("common.shuffle")).font(Web.font(.regular, 13.5))
                        }
                        .foregroundStyle(Web.mist)
                    }
                    .disabled(library.shownTracks.isEmpty)
                }
                GlassKey(on: library.hiResOnly, action: { library.hiResOnly.toggle() }) {
                    Text(s.t("lib.hiresOnly"))
                        .font(Web.font(.regular, 13.5))
                        .foregroundStyle(library.hiResOnly ? Web.porcelain : Web.mist)
                }
                .accessibilityLabel(s.t("lib.hiresOnly"))
                GlassKey(padding: 8, on: library.favOnly, action: { library.favOnly.toggle() }) {
                    SVGIcon(layers: library.favOnly ? WebIcon.Mock.heartOn : WebIcon.Mock.heart, box: CGSize(width: 20, height: 20), width: 16)
                        .foregroundStyle(library.favOnly ? Web.porcelain : Web.mist)
                }
                .help(s.t("fav.only"))
                .accessibilityLabel(s.t("fav.only"))
            }
        }
    }
}

/// The order of a folder's tracks, as the albums' order is chosen (a menu on glass, the order's
/// name and its sign): in the Folders section and in a folder on a media server. `ownOrder`
/// names ``FolderSort/name`` there: "by file name", "as on the server".
struct FolderSortKey: View {
    @Binding var selection: FolderSort
    let choices: [FolderSort]
    let ownOrder: String
    @Environment(\.strings) private var s

    var body: some View {
        let label = s.t(selection.labelKey(ownOrder: ownOrder))
        GlassMenuKey {
            Picker(s.t("lib.trackSortLabel"), selection: $selection) {
                ForEach(choices, id: \.self) { sort in
                    Text(s.t(sort.labelKey(ownOrder: ownOrder))).tag(sort)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 9) {
                Text(label)
                    .font(Web.font(.regular, 13.5))
                    .foregroundStyle(Web.mist)
                SVGIcon(layers: WebIcon.Mock.order, box: CGSize(width: 16, height: 16), width: 12)
                    .foregroundStyle(Web.mist)
            }
        }
        .help(s.t("lib.trackSortLabel"))
        .accessibilityLabel(s.t("lib.trackSortLabel"))
        .accessibilityValue(label)
    }
}

/// Over the playlists: New (a playlist, a smart one), Import… and Paste a list.
private struct PlaylistKeys: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let playlists = model.playlists
        GlassMenuKey {
            Button(s.t("pl.defaultName")) { playlists.create(name: s.t("pl.defaultName")) }
            Button(s.t("sp.new")) { playlists.newSmart(defaultName: s.t("sp.defaultName")) }
        } label: {
            HStack(spacing: 8) {
                SVGIcon(layers: WebIcon.Mock.plus, box: CGSize(width: 20, height: 20), width: 13)
                Text(s.t("pl.new")).font(Web.font(.regular, 13.5))
            }
            .foregroundStyle(Web.mist)
        }
        .accessibilityLabel(s.t("pl.new"))
        GlassKey(action: { playlists.choosingFiles = true }) {
            Text(s.t("pl.import")).font(Web.font(.regular, 13.5)).foregroundStyle(Web.mist)
        }
        .disabled(playlists.busy)
        GlassKey(action: { playlists.pasting = true }) {
            Text(s.t("pl.paste")).font(Web.font(.regular, 13.5)).foregroundStyle(Web.mist)
        }
    }
}

/// "10 albums", "Scanning 57 of 140": what the section holds, or how far a scan has got; a
/// click opens the folders.
private struct MacLibraryCount: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        Button { model.sheet = .folders } label: {
            Hovering { over in
                HStack(spacing: 7) {
                    if let p = library.status?.progress {
                        ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                            .progressViewStyle(.circular)
                            .controlSize(.mini)
                            .tint(Web.porcelain)
                        Text(s.t("lib.scanning", ["done": s.num(p.done), "total": s.num(p.total)]))
                    } else if library.view == .playlists {
                        Text(s.libraryCount(library.status))
                    } else if library.status != nil {
                        Text(count)
                    }
                }
                .font(Web.font(.regular, 13, num: true))
                .foregroundStyle(over ? Web.mist : Web.mockMistDim)
                .lineLimit(1)
                .fixedSize()
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .help(library.status.map { s.t("lib.foldersTip", ["tracks": s.tn("lib.nTracks", Double($0.tracks)), "folders": s.tn("lib.inFolders", Double($0.folders.count))]) } ?? s.t("lib.foldersDialog"))
        .accessibilityHint(s.t("lib.foldersDialog"))
    }

    private var count: String {
        let library = model.library
        switch library.view {
        case .tracks: return s.tn("lib.nTracks", Double(library.shownTracks.count))
        case .folders: return s.foldersCount(library.folderTree, shown: library.shownFolder, hits: searchTerm(library.query).isEmpty ? nil : library.folderHits)
        default: return s.tn("lib.nAlbums", Double(library.shelf.count))
        }
    }
}

// MARK: - The shelf

/// Albums as tiles (mac-library.html `.grid`): as many columns as tiles of at least 170 fit
/// (five at the window's default width), 22 apart, rows 26 apart; built as they scroll into
/// sight. The album that plays says so on its cover and in its title.
struct MacShelf: View {
    let albums: [Album]
    /// Whose place it keeps (``ListPlace``): the section's, or an artist's or a genre's page's.
    var place = ListPlace.of(LibView.albums)
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    /// (Coming back from an album the shelf starts at the width it had, so its tiles are there in
    /// the first frame and the album's cover can be carried home to its tile.)
    @State private var width: CGFloat = MacShelf.lastWidth
    @MainActor private static var lastWidth: CGFloat = 0

    static let gap: CGFloat = 22
    static let rowGap: CGFloat = 26
    static let narrowest: CGFloat = 170

    static func columns(_ width: CGFloat) -> (Int, CGFloat) {
        guard width > 0 else { return (5, 0) }
        let n = max(2, Int((width + gap) / (narrowest + gap)))
        return (n, ((width - gap * CGFloat(n - 1)) / CGFloat(n) * 10).rounded(.down) / 10)
    }

    var body: some View {
        let library = model.library
        let (n, side) = Self.columns(width)
        ScrollViewReader { proxy in
            ScrollView {
                // (Always something in it: the scroll view reports its width only with content.)
                VStack(alignment: .leading, spacing: 0) {
                if albums.isEmpty {
                    if library.albumsReady {
                        Text(nothingText(s, library))
                            .font(Web.font(.regular, 15))
                            .foregroundStyle(Web.mist)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 16)
                    }
                } else if side > 0 {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: Self.gap, alignment: .top), count: n), alignment: .leading, spacing: Self.rowGap) {
                        ForEach(albums) { album in
                            MacTile(album: album, side: side)
                        }
                    }
                    .frame(width: width, alignment: .leading)
                    .scrollTargetLayout()
                    .id(MacShelf.top)
                }
                }
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 1, alignment: .topLeading)
            }
            .scrollIndicators(.automatic)
            .contentMargins(.bottom, macFootRoom, for: .scrollContent)
            .softTopEdge()
            .visibleWidth($width)
            .onChange(of: width) { _, now in MacShelf.lastWidth = now }
            .scrollerInMargin()
            // (Another section and back: it opens where it was.)
            .keepsPlace(place, in: library)
            // The Library's tab clicked again with nothing open: up to the top.
            .onChange(of: model.libraryHome) {
                withAnimation(Motion.content) { proxy.scrollTo(MacShelf.top, anchor: .top) }
            }
        }
    }

    static let top = "mac.shelf.top"
}

/// An album on the shelf (mac-library.html `.tile`): the cover (radius 10, a deep shadow and a
/// hairline ring), "Playing" on the one that plays; 10 under it the title (14.5 semibold, in the
/// signal's colour while it plays), the artist (13.5, mist), the year and the format (12). A
/// click opens it; its menu plays it, shuffles it, queues it, marks it, goes to its artist.
struct MacTile: View {
    let album: Album
    let side: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = BodyCounts.tick("MacTile")
        let library = model.library
        let playing = library.playingAlbum == album.id
        let live = Web.live(model.store.signal == .none ? .bitPerfect : model.store.signal)
        let favorite = library.marks.isAlbumFavorite(album.id)
        let favTracks = library.favTracksIn[album.id] ?? 0
        // Under the pointer the tile lifts (``Motion/hoverLift``, a deeper shadow) and a play key
        // fades in on its cover; pressed, it sinks.
        Hovering { over in
            ZStack(alignment: .topLeading) {
                Button { library.open(album) } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        // (While its page is open over the shelf, the page has the cover.)
                        MacArt(album: album, side: side, hero: library.openAlbum != album.id)
                            .background { TileShadows(over: over) }
                            .overlay(alignment: .bottomLeading) {
                                if playing {
                                    Text(s.t("common.playing"))
                                        .font(Web.font(.medium, 12))
                                        .foregroundStyle(live)
                                        .frame(height: 14)
                                        .padding(.vertical, 2)
                                        .padding(.horizontal, 8)
                                        .background(RoundedRectangle(cornerRadius: 7, style: .circular).fill(Color(.sRGB, red: 9 / 255, green: 14 / 255, blue: 18 / 255, opacity: 0.82)))
                                        .padding(8)
                                }
                            }
                        Text(album.title)
                            .font(Web.font(.semibold, 14.5))
                            .foregroundStyle(playing ? live : Web.porcelain)
                            .frame(height: 18)
                            .padding(.top, 10)
                        Text(s.artistLabel(album.artist))
                            .font(Web.font(.regular, 13.5))
                            .foregroundStyle(Web.mist)
                            .frame(height: 17)
                        HStack(spacing: 8) {
                            if let year = album.year { Text(year).foregroundStyle(Web.mockMistDim) }
                            Text(s.albumBadge(album))
                                .foregroundStyle(album.hiRes ? Web.porcelain : album.lossy ? Web.mockMistDim : Web.mist)
                            Spacer(minLength: 0)
                            if favorite || favTracks > 0 {
                                HStack(spacing: 3) {
                                    if favTracks > 0 { Text(s.num(favTracks)) }
                                    SVGIcon(layers: favorite ? WebIcon.Mock.heartOn : WebIcon.Mock.heart, box: CGSize(width: 20, height: 20), width: 12)
                                }
                                .foregroundStyle(favorite ? Web.porcelain : Web.mist)
                                .help(s.sentences(favorite ? s.t("fav.album") : nil, favTracks > 0 ? s.t("fav.tracksIn", ["n": s.num(favTracks)]) : nil))
                            }
                        }
                        .font(Web.font(.regular, 12, num: true))
                        .frame(height: 14)
                        .padding(.top, 2)
                    }
                    .lineLimit(1)
                    .frame(width: side, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(MacKeyStyle(scale: MacMotion.tileSink, dims: false))
                .help("\(s.artistLabel(album.artist)) — \(album.title)")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(s.list(album.title, s.artistLabel(album.artist)))
                .accessibilityValue(s.list(playing ? s.t("common.playing") : nil, album.year, s.albumBadge(album), favorite ? s.t("fav.album") : nil, favTracks > 0 ? s.t("fav.tracksIn", ["n": s.num(favTracks)]) : nil))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: Text(s.t("common.play"))) { library.play(album) }
                TilePlayKey { library.play(album) }
                    .opacity(over ? 1 : 0)
                    .padding(10)
                    .frame(width: side, height: side, alignment: .bottomTrailing)
                    .allowsHitTesting(over)
                    .accessibilityHidden(true)
            }
            .scaleEffect(over && !reduceMotion ? Motion.hoverLift : 1)
            .animation(MacMotion.or(Motion.content, reduceMotion), value: over)
        }
        .contextMenu {
            AlbumActions(album: album)
            Button { model.playlists.pick(library.tracks(of: album).map(PlaylistEntry.init(track:)), title: album.title, subtitle: s.tn("lib.nTracks", Double(album.trackCount))) } label: {
                Label(s.t("pl.add"), systemImage: "text.badge.plus")
            }
        }
    }
}

/// What lies under a tile's cover (mac-library.html `.tile .art`): its shadow
/// (`0 14px 30px rgba(0,0,0,.42)`), a ring of light 1 point round it (white at 7 %, 14 % under
/// the pointer), and under the pointer a deeper shadow (`0 20px 40px rgba(0,0,0,.3)`).
/// The system's shadows, which the GPU draws: ``BoxShadow``'s painted `Canvas`es (three a
/// tile, two of them blurred) made a shelf slow to come in (issue #136). As CSS draws them, none
/// of it is under the cover itself, which can be see-through (an album without a picture, or
/// one whose picture is still loading).
private struct TileShadows: View {
    let over: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .circular)
        ZStack {
            // (A shape under the cover casts each shadow; the mask takes the shape away.)
            shape.fill(.black)
                .shadow(color: .black.opacity(0.3), radius: 20, y: 20)
                .opacity(over ? 1 : 0)
            RoundedRectangle(cornerRadius: 11, style: .circular)
                .fill(Color.white.opacity(over ? 0.14 : 0.07))
                .padding(-1)
            shape.fill(.black)
                .shadow(color: .black.opacity(0.42), radius: 15, y: 14)
        }
        .mask { Outside(shape: shape).fill(style: FillStyle(eoFill: true)) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Everything round `shape` as far as the shadows reach, the shape itself left out.
    private struct Outside<S: Shape>: Shape {
        let shape: S

        func path(in rect: CGRect) -> Path {
            var path = Path(rect.insetBy(dx: -80, dy: -80))
            path.addPath(shape.path(in: rect))
            return path
        }
    }
}

/// The play key that comes up on a tile's cover under the pointer: a porcelain disc of 34, the
/// triangle in ink.
private struct TilePlayKey: View {
    let action: () -> Void
    @Environment(\.strings) private var s

    var body: some View {
        Button(action: action) {
            Hovering { over in
                SVGIcon(layers: WebIcon.Mock.play, box: CGSize(width: 20, height: 20), width: 13)
                    .foregroundStyle(Web.ink)
                    .offset(x: 1)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Web.porcelain.opacity(over ? 1 : 0.92)))
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                    .contentShape(Circle())
                    .animation(Motion.hover, value: over)
            }
        }
        .buttonStyle(MacKeyStyle())
        .help(s.t("common.play"))
    }
}

// MARK: - An artist's or a genre's page

/// An artist's or a genre's albums (or all of them), as a shelf under the way back, the name
/// and how many, with Play and Shuffle at the end of its line.
private struct MacGroupPage: View {
    let route: LibraryRoute
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        let albums = library.albums(of: route)
        VStack(alignment: .leading, spacing: 0) {
            BackCrumb(title: s.t(byGenre ? "lib.genres" : "lib.artists")) { back() }
                .padding(.top, 20)
            HStack(alignment: .lastTextBaseline, spacing: 14) {
                Text(title)
                    .font(Web.font(.displaySemibold, 36))
                    .tracking(0.005 * 36)
                    .foregroundStyle(Web.porcelain)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(s.tn("lib.nAlbums", Double(albums.count)))
                    .font(Web.font(.regular, 15, num: true))
                    .foregroundStyle(Web.mist)
                    .fixedSize()
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    PlayCapsule(height: 34) { library.play(library.tracks(of: albums)) }
                    GlassKey(action: { library.shuffle(library.tracks(of: albums)) }) {
                        Text(s.t("common.shuffle")).font(Web.font(.medium, 14)).foregroundStyle(Web.porcelain)
                    }
                    GlassKey(padding: 10, action: { library.enqueue(library.tracks(of: albums)) }) {
                        SVGIcon(layers: WebIcon.Mock.plus, box: CGSize(width: 20, height: 20), width: 14).foregroundStyle(Web.porcelain)
                    }
                    .help(s.t("lib.enqueue"))
                    .accessibilityLabel(s.t("lib.enqueue"))
                }
                .glassTogether(spacing: 10)
                .disabled(albums.isEmpty)
                .alignmentGuide(.lastTextBaseline) { $0[VerticalAlignment.center] + 6 }
            }
            .padding(.top, 10)
            MacShelf(albums: albums, place: ListPlace.of(route))
                .padding(.top, 20)
        }
        .modifier(LibraryMargins())
        .onExitCommand { back() }
    }

    private var byGenre: Bool {
        switch route {
        case .genre: true
        case .all(let g): g
        default: false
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

    private func back() {
        model.library.browse.removeLast()
    }
}

/// Play: a porcelain capsule, the triangle and the word in ink (mac-album.html `.btn.main`).
struct PlayCapsule: View {
    var height: CGFloat = 40
    var grows = false
    /// Its word: Play, or a folder's "Play all".
    var label: String?
    let action: () -> Void
    @Environment(\.strings) private var s
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Hovering { over in
                HStack(spacing: 9) {
                    SVGIcon(layers: WebIcon.Mock.play, box: CGSize(width: 20, height: 20), width: 13)
                    Text(label ?? s.t("common.play"))
                        .font(Web.font(.medium, 14.5))
                }
                .foregroundStyle(Web.ink)
                .lineLimit(1)
                .frame(maxWidth: grows ? .infinity : nil)
                .frame(height: height)
                .padding(.horizontal, 20)
                .background(Capsule().fill(Web.porcelain.opacity(enabled ? (over ? 1 : 0.94) : 0.4)))
                .contentShape(Capsule())
            }
        }
        .buttonStyle(MacKeyStyle())
        .fixedSize(horizontal: !grows, vertical: false)
    }
}

// MARK: - The artists and the genres

/// The artists (by first letter) or the genres, as plain rows with hairlines: the cover of the
/// first album, the name, how many albums. A click opens its albums; the menu plays them all.
private struct MacGroupList: View {
    let groups: [AlbumGroup]
    let byGenre: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var width: CGFloat = 0

    var body: some View {
        let library = model.library
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                    if groups.isEmpty {
                        if library.albumsReady {
                            Text(nothingText(s, library))
                                .font(Web.font(.regular, 15))
                                .foregroundStyle(Web.mist)
                                .padding(.vertical, 16)
                        }
                    } else {
                        GroupRow(name: s.t(byGenre ? "lib.allGenres" : "lib.allArtists"), albums: library.shelf, route: .all(byGenre: byGenre), first: true)
                            .id(MacShelf.top)
                        if byGenre {
                            ForEach(groups) { g in
                                GroupRow(name: s.groupLabel(g.name), albums: g.albums, route: .genre(g.name), first: false)
                            }
                        } else {
                            ForEach(library.artistSections) { section in
                                Text(section.letter)
                                    .font(Web.font(.displaySemibold, 15))
                                    .foregroundStyle(Web.mockMistDim)
                                    .frame(height: 18)
                                    .padding(.top, 16)
                                    .padding(.bottom, 4)
                                    .padding(.leading, 10)
                                    .accessibilityAddTraits(.isHeader)
                                    // (An id of the place's kind: a letter at the top is a place too.)
                                    .id("letter:\(section.place)")
                                ForEach(Array(section.groups.enumerated()), id: \.element.id) { i, g in
                                    GroupRow(name: s.artistLabel(g.name), albums: g.albums, route: .artist(g.name), first: i == 0)
                                }
                            }
                        }
                    }
                }
                .scrollTargetLayout()
                .frame(width: width > 0 ? width : nil, alignment: .leading)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .contentMargins(.bottom, macFootRoom, for: .scrollContent)
            .softTopEdge()
            .visibleWidth($width)
            .scrollerInMargin()
            // (Another section and back: it opens where it was.)
            .keepsPlace(ListPlace.of(byGenre ? LibView.genres : .artists), in: library)
            .onChange(of: model.libraryHome) {
                withAnimation(Motion.content) { proxy.scrollTo(MacShelf.top, anchor: .top) }
            }
        }
    }
}

/// An artist or a genre in the list: 52 high, its first album's cover (38), its name (15), how
/// many albums (13, mist-dim) and a chevron.
private struct GroupRow: View {
    let name: String
    let albums: [Album]
    let route: LibraryRoute
    let first: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        Button { library.browse.append(route) } label: {
            Hovering { over in
                HStack(spacing: 14) {
                    if case .all = route {
                        SVGIcon(layers: [WebIcon.Layer(d: "M3 3h6v6H3zM11 3h6v6h-6zM3 11h6v6H3zM11 11h6v6h-6z", stroke: 1.4, join: .round)], box: CGSize(width: 20, height: 20), width: 17)
                            .foregroundStyle(Web.mist)
                            .frame(width: 38, height: 38)
                            .background(RoundedRectangle(cornerRadius: 7, style: .circular).fill(Web.glassQuiet))
                    } else if let album = albums.first {
                        MacArt(album: album, side: 38, corner: 7)
                    }
                    Text(name)
                        .font(Web.font(.regular, 15))
                        .foregroundStyle(Web.porcelain)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(s.num(albums.count))
                        .font(Web.font(.regular, 13, num: true))
                        .foregroundStyle(Web.mockMistDim)
                    SVGIcon(layers: WebIcon.Mock.chevronRight, box: CGSize(width: 16, height: 16), width: 12)
                        .foregroundStyle(over ? Web.mist : Web.mockMistDim)
                }
                .lineLimit(1)
                .padding(.leading, 10)
                .padding(.trailing, 12)
                .frame(height: 52)
                .background(RoundedRectangle(cornerRadius: 9, style: .circular).fill(Color.white.opacity(over ? 0.035 : 0)))
                .overlay(alignment: .top) {
                    if !first { Rectangle().fill(Web.hairline).frame(height: 1) }
                }
                .contentShape(Rectangle())
                .animation(Motion.hover, value: over)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(name)
        .accessibilityValue(s.tn("lib.nAlbums", Double(albums.count)))
        .accessibilityAddTraits(.isButton)
        .contextMenu {
            Button { library.play(library.tracks(of: albums)) } label: { Label(s.t("common.play"), systemImage: "play.fill") }
            Button { library.shuffle(library.tracks(of: albums)) } label: { Label(s.t("common.shuffle"), systemImage: "shuffle") }
            Button { library.enqueue(library.tracks(of: albums)) } label: { Label(s.t("lib.enqueue"), systemImage: "text.append") }
        }
    }
}

// MARK: - An empty library

/// Nothing to list yet: the first answer awaited, a first scan's progress, or (no folder chosen)
/// where the music has to be and the key that chooses it.
private struct MacEmptyLibrary: View {
    let state: LibraryEmptiness
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch state {
            case .loading:
                ProgressView().controlSize(.regular).tint(Web.porcelain)
            case .scanning(let done, let total):
                Text(s.t("lib.label"))
                    .font(Web.font(.displaySemibold, 28))
                    .foregroundStyle(Web.porcelain)
                Text(s.t("lib.scanning", ["done": s.num(done), "total": s.num(total)]))
                    .font(Web.font(.regular, 15, num: true))
                    .foregroundStyle(Web.mist)
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .tint(Web.porcelain)
                    .frame(maxWidth: 320)
                    .environment(\.layoutDirection, .leftToRight)
            case .emptyPhone, .noFolders:
                Text(s.t("lib.empty"))
                    .font(Web.font(.displaySemibold, 28))
                    .foregroundStyle(Web.porcelain)
                    .accessibilityAddTraits(.isHeader)
                Text(s.t("lib.emptyDesktop"))
                    .font(Web.font(.regular, 15))
                    .foregroundStyle(Web.mist)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 520, alignment: .leading)
                Button { model.chooseLibraryFolder() } label: {
                    Text(s.t("lib.chooseFolder"))
                        .font(Web.font(.semibold, 15))
                        .foregroundStyle(Web.ink)
                        .frame(height: 18)
                        .padding(.vertical, 9)
                        .padding(.horizontal, 20)
                        .background(Capsule().fill(Web.porcelain))
                        .contentShape(Capsule())
                }
                .buttonStyle(MacKeyStyle())
                .padding(.top, 6)
            }
        }
        .padding(.top, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
#endif
