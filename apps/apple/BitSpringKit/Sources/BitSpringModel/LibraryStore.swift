import BitSpringCore
import Foundation
import Observation

/// A page of the library pushed over its lists: an artist's or a genre's albums, an album.
public enum LibraryRoute: Hashable, Sendable {
    case artist(String)
    case genre(String)
    /// "All artists" or "All genres" (Library.svelte's first entry of the index): every album the
    /// lists show, the search and the filters applied.
    case all(byGenre: Bool)
    case album(String)
    /// A playlist's page (its id): pushed over the playlists where there is no room beside them.
    case playlist(String)
}

/// The library's lists whose places are kept (``LibraryStore/places``): a section's own list, or
/// the albums of an artist's, a genre's or every artist's page.
public enum ListPlace {
    public static func of(_ view: LibView) -> String { "section:\(view.rawValue)" }

    public static func of(_ route: LibraryRoute) -> String {
        switch route {
        case .artist(let name): "artist:\(name)"
        case .genre(let name): "genre:\(name)"
        case .all(let byGenre): byGenre ? "all:genres" : "all:artists"
        case .album(let id): "album:\(id)"
        case .playlist(let id): "playlist:\(id)"
        }
    }
}

/// The library as Library.svelte keeps it (Android's LibraryState and LibraryNav): its status
/// (folders, scan progress, counts), the albums and tracks (fetched again only when the
/// library's revision moves), the lists' settings under the web UI's keys (`lib.view`,
/// `lib.albumSort`, `lib.trackSort`, `lib.trackAsc`, `lib.hiResOnly`, `lib.favOnly`), the
/// search, and where the screens are in it (the pages pushed, the album open).
///
/// The lists are worked out off the main actor, the newest request only, and published whole:
/// a search keystroke or a change of order over thirty thousand tracks never holds the main
/// thread. The sort keys are made once per library and language (``LibraryIndex``).
///
/// Asked for every second while a scan runs and every ten seconds at rest, while the app can be
/// seen; a `library` event (a scan starting or ending) asks at once.
@MainActor
@Observable
public final class LibraryStore {
    public private(set) var status: LibraryStatus?
    /// The library with its sort keys; its albums and tracks are the core's lists as they came.
    public private(set) var index = LibraryIndex.empty
    public var albums: [Album] { index.albums }
    public var tracks: [LibTrack] { index.tracks }

    // MARK: The lists' settings

    public var view: LibView {
        didSet {
            guard view != oldValue else { return }
            settings.put("lib.view", view.rawValue)
            // Another section: its own pages, from its top.
            browse = []
            if view == .tracks && tracksStale { computeTracks() }
        }
    }

    public var albumSort: AlbumSort {
        didSet {
            guard albumSort != oldValue else { return }
            settings.put("lib.albumSort", albumSort.rawValue)
            fromTheTop()
            computeAlbums()
        }
    }

    public private(set) var trackSort: TrackSort
    public private(set) var trackAscending: Bool

    public var hiResOnly: Bool {
        didSet {
            guard hiResOnly != oldValue else { return }
            settings.put("lib.hiResOnly", hiResOnly)
            fromTheTop()
            listsChanged()
        }
    }

    /// Only what carries the listener's heart: favourite albums in the grids (or albums with a
    /// favourite track), favourite tracks in the track list.
    public var favOnly: Bool {
        didSet {
            guard favOnly != oldValue else { return }
            settings.put("lib.favOnly", favOnly)
            fromTheTop()
            listsChanged()
        }
    }

    /// The search as typed. Not kept: a new launch starts with the whole library.
    public var query = "" {
        didSet {
            if searchTerm(query) != searchTerm(oldValue) {
                fromTheTop()
                listsChanged()
            }
        }
    }

    /// The stars show in the track lists (Settings › Star ratings, `ratings`). The hearts are
    /// always there.
    public var ratingsShown: Bool {
        get { settings.bool("ratings", false) }
        set { settings.put("ratings", newValue) }
    }

    // MARK: What the lists show

    /// The albums of the grid: the search, the filters and the order applied.
    public private(set) var shelf: [Album] = []
    /// The same albums by artist and by genre, the groups in name order, unnamed last.
    public private(set) var artistGroups: [AlbumGroup] = []
    /// The artists by first letter, for the list's sections and index.
    public private(set) var artistSections: [IndexSection] = []
    public private(set) var genreGroups: [AlbumGroup] = []
    /// The track list as it shows: what "Shuffle" over it plays.
    public private(set) var shownTracks: [LibTrack] = []
    /// Move on each time the album lists (the grid, the artists, the genres) or the track list
    /// are made again, whatever they hold: a list's rows ranked in its order (``RowRanks``) go
    /// by them. Not observed: the lists themselves are.
    @ObservationIgnored public private(set) var albumListsRevision = 0
    @ObservationIgnored public private(set) var trackListRevision = 0
    /// The lists have been worked out once (until then nothing is said about them being empty).
    public private(set) var albumsReady = false
    public private(set) var tracksReady = false
    /// How many favourite tracks each album has (only albums that have any): the tiles' hearts.
    public private(set) var favTracksIn: [String: Int] = [:]

    /// A folder change the core refused, worded by the screen.
    public private(set) var error: EngineError?

    // MARK: Dynamics

    /// What was measured of each track's dynamics (DR, loudness range), by path: by the quality
    /// check and by levelling's measurement, fetched only when the core says something new was
    /// measured (`dynamics` with the `rev` last seen, as Library.svelte asks).
    public private(set) var dynamics: [String: Dynamics] = [:]
    /// The albums measured whole, by id: their DR and loudness range.
    public private(set) var albumDynamics: [String: Dynamics] = [:]
    /// Some track has its DR: the figure shows on the rows and the DR order is offered.
    public private(set) var anyDynamics = false

    // MARK: Where the screens are

    /// Where each list was left: the id of the row at its top, by list (``ListPlace``). Each
    /// section keeps its own (Android's LibraryNav keeps a list state per list), so a list built
    /// again (another section and back, a page closed over it) opens where it was. Not observed:
    /// the lists write it as they scroll and read it only when they are built.
    @ObservationIgnored public var places: [String: String] = [:]
    /// Moves on when a search, a filter or an order makes new lists: they start at their top
    /// (as on Android), and the places kept are forgotten.
    public private(set) var listsFromTop = 0

    private func fromTheTop() {
        places.removeAll()
        listsFromTop += 1
    }

    /// The pages pushed over the section's list (an artist's albums, a genre's).
    public var browse: [LibraryRoute] = []
    /// The album open (its id): beside the lists where there is room, pushed over them where not.
    public var openAlbum: String?
    /// A track of the album open whose tags were just written: after the rescan its album may
    /// have a new id (a new title or artist), and the page follows it there.
    public var followPath: String?

    public let player: PlayerStore
    public var marks: MarksStore { player.marks }

    @ObservationIgnored private let api: PlayerApi
    @ObservationIgnored private let settings: UiSettings
    @ObservationIgnored private var order: TextOrder
    @ObservationIgnored private var unknownLabel: String

    public init(api: PlayerApi, settings: UiSettings, player: PlayerStore, strings: Strings) {
        self.api = api
        self.settings = settings
        self.player = player
        order = TextOrder(locale: strings.systemLocale)
        unknownLabel = strings.t("lib.unknownArtist")
        view = LibView(rawValue: settings.string("lib.view", "albums")) ?? .albums
        albumSort = AlbumSort(rawValue: settings.string("lib.albumSort", "artist")) ?? .artist
        trackSort = TrackSort(rawValue: settings.string("lib.trackSort", "artist")) ?? .artist
        trackAscending = settings.bool("lib.trackAsc", true)
        hiResOnly = settings.bool("lib.hiResOnly", false)
        favOnly = settings.bool("lib.favOnly", false)
        // The track waiting to resume is shown as the library knows it.
        player.libraryTrack = { [weak self] path in self?.track(path) }
        // (Music handed over from inside these needs no bookmark of its own kept: the core
        // opens them again.)
        player.libraryFolders = { [weak self] in self?.status?.folders }
    }

    // MARK: Start-up and refreshing

    @ObservationIgnored private var events: Task<Void, Never>?

    /// From now on the core's `library` events ask for the library at once, and the marks keep
    /// the lists that depend on them current. Once, at the start.
    public func load() {
        guard events == nil else { return }
        events = Task { [weak self, api] in
            for await event in api.events where event.name == "library" {
                self?.turn()
            }
        }
        watchMarks()
    }

    /// The UI language: the order of names, and the untagged artist's name the search finds.
    public func setLanguage(_ strings: Strings) {
        let next = TextOrder(locale: strings.systemLocale)
        let label = strings.t("lib.unknownArtist")
        guard next.locale.identifier != order.locale.identifier || label != unknownLabel else { return }
        order = next
        unknownLabel = label
        if !index.albums.isEmpty || !index.tracks.isEmpty {
            Task { await adopt(albums: index.albums, tracks: index.tracks) }
        }
    }

    /// The library's revision whose lists are in ``index``: advanced only once both lists of
    /// it are installed (a fetch that failed leaves the one before, and the next look asks again).
    @ObservationIgnored private var revision: Int64 = -1
    @ObservationIgnored private var dynamicsRev: Int64?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var timer: Task<Void, Never>?

    static let refreshScanning: Duration = .seconds(1)
    static let refreshIdle: Duration = .seconds(10)

    /// Keeps the library current for as long as the caller runs it (while the app can be seen).
    public func whileVisible() async {
        visible = true
        turn()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3600))
        }
        visible = false
        timer?.cancel()
    }

    /// Look again now (one at a time: asked for while one runs, another follows it). Out of
    /// sight nothing is fetched: the answer runs to megabytes, and the next look comes when the
    /// app is seen again.
    public func turn() {
        guard visible else { return }
        timer?.cancel()
        if busy {
            again = true
            return
        }
        busy = true
        Task {
            // (A failure is asked again at the next turn.)
            try? await refresh()
            busy = false
            if again {
                again = false
                turn()
            } else if visible {
                let every = status?.scanning != nil ? Self.refreshScanning : Self.refreshIdle
                timer = Task {
                    try? await Task.sleep(for: every)
                    if !Task.isCancelled { turn() }
                }
            }
        }
    }

    /// The status now, and the albums and tracks when the library changed since they were
    /// fetched (tests, and the screens' own changes).
    public func refresh() async throws {
        let s = try await api.libraryStatus()
        status = s
        // (Albums may have regrouped: their figures are worked out again.)
        if s.revision != revision { dynamicsRev = nil }
        // What was measured meanwhile (a background measurement stores a track every moment or
        // so): every few looks while a scan runs, else at every look; only fetched when
        // something changed.
        if s.scanning == nil || ticks % 4 == 0 || dynamicsRev == nil { await loadDynamics() }
        ticks += 1
        guard s.revision != revision else {
            applyGoto()
            lookedAtWhole(s)
            return
        }
        async let albums = api.libraryAlbums()
        async let tracks = api.libraryTracks()
        let (a, t) = try await (albums, tracks)
        await adopt(albums: a, tracks: t)
        revision = s.revision
        lookedAtWhole(s)
    }

    /// The library has been looked at whole once at this start (no scan under way, its lists
    /// in): the queue waiting to resume loses what is gone. Not before: an empty or half-scanned
    /// list would take good tracks with it.
    @ObservationIgnored private var wholeLookDone = false

    private func lookedAtWhole(_ s: LibraryStatus) {
        guard !wholeLookDone, s.scanning == nil, s.revision == revision else { return }
        wholeLookDone = true
        let known = Set(index.tracks.map(\.path))
        Task { await player.dropGoneEntries(known: known) }
    }

    /// New lists from the core: their sort keys made off the main actor, then shown.
    private func adopt(albums: [Album], tracks: [LibTrack]) async {
        let next = await Self.makeIndex(albums: albums, tracks: tracks, order: order, unknownLabel: unknownLabel)
        index = next
        // The queue names tracks by their files; a CUE track's file is its whole album.
        if !next.cueTitles.isEmpty { player.remember(labels: next.cueTitles) }
        player.libraryChanged()
        // Tags just edited on the album open: the page follows its tracks to the album they make
        // now (a new title or artist is another album, with another id). Otherwise an album gone
        // (its files removed) closes.
        if openAlbum != nil, let moved = followPath.flatMap({ next.albumOfPath[$0] }) {
            openAlbum = moved
        } else if let open = openAlbum, next.albumById[open] == nil {
            openAlbum = nil
        }
        followPath = nil
        browse = browse.filter { route in
            switch route {
            case .artist(let name): next.albums.contains { $0.artist == name }
            case .genre(let name): next.albums.contains { ($0.genre ?? noGenre) == name }
            case .album(let id): next.albumById[id] != nil
            case .all, .playlist: true
            }
        }
        favTracksIn = BitSpringModel.favTracksIn(marks.snapshot.favTracks, albumOfPath: next.albumOfPath)
        listsChanged()
        applyGoto()
    }

    @concurrent
    nonisolated private static func makeIndex(albums: [Album], tracks: [LibTrack], order: TextOrder, unknownLabel: String) async -> LibraryIndex {
        LibraryIndex(albums: albums, tracks: tracks, order: order, unknownLabel: unknownLabel)
    }

    /// Fetch the dynamics again if anything new was measured (after a quality check too).
    public func loadDynamics() async {
        // (A core without the command: the figures simply stay away.)
        guard let d = try? await api.dynamics(dynamicsRev) else { return }
        dynamicsRev = d.rev
        guard let tracks = d.tracks else { return }
        dynamics = tracks
        albumDynamics = d.albums ?? [:]
        anyDynamics = tracks.values.contains { $0.dr != nil }
        if trackSort == .dr {
            if view == .tracks { computeTracks() } else { tracksStale = true }
        }
    }

    // MARK: Working out the lists

    @ObservationIgnored private var albumsJob: Task<Void, Never>?
    @ObservationIgnored private var tracksJob: Task<Void, Never>?
    /// The track list's inputs changed while another section showed: worked out when it shows.
    @ObservationIgnored private var tracksStale = true

    /// Waits until the lists asked for so far are worked out (tests).
    func listsSettled() async {
        await albumsJob?.value
        await tracksJob?.value
    }

    private var filter: LibFilter {
        LibFilter(hiResOnly: hiResOnly, favOnly: favOnly, term: searchTerm(query))
    }

    private func listsChanged() {
        computeAlbums()
        if view == .tracks {
            computeTracks()
        } else {
            tracksStale = true
        }
    }

    private func computeAlbums() {
        albumsJob?.cancel()
        let (index, filter, sort, marks) = (index, filter, albumSort, marks.snapshot)
        albumsJob = Task {
            guard let out = await Self.albumLists(index, filter, sort, marks), !Task.isCancelled else { return }
            shelf = out.shelf
            artistGroups = out.artists
            artistSections = out.sections
            genreGroups = out.genres
            albumListsRevision += 1
            albumsReady = true
        }
    }

    private func computeTracks() {
        tracksJob?.cancel()
        tracksStale = false
        let (index, filter, sort, ascending, marks) = (index, filter, trackSort, trackAscending, marks.snapshot)
        let dr = sort == .dr ? dynamics.compactMapValues(\.dr) : [:]
        tracksJob = Task {
            guard let out = await Self.trackList(index, filter, sort, ascending, marks, dr), !Task.isCancelled else { return }
            shownTracks = out
            trackListRevision += 1
            tracksReady = true
        }
    }

    private struct AlbumLists: Sendable {
        let shelf: [Album]
        let artists: [AlbumGroup]
        let sections: [IndexSection]
        let genres: [AlbumGroup]
    }

    @concurrent
    nonisolated private static func albumLists(_ index: LibraryIndex, _ filter: LibFilter, _ sort: AlbumSort, _ marks: MarkSnapshot) async -> AlbumLists? {
        let rows = visibleAlbums(index, filter, sort, marks: marks)
        guard !Task.isCancelled else { return nil }
        let artists = groupAlbums(rows, byGenre: false)
        guard !Task.isCancelled else { return nil }
        return AlbumLists(
            shelf: rows.map(\.album), artists: artists, sections: indexSections(artists, locale: index.order.locale),
            genres: groupAlbums(rows, byGenre: true)
        )
    }

    @concurrent
    nonisolated private static func trackList(_ index: LibraryIndex, _ filter: LibFilter, _ sort: TrackSort, _ ascending: Bool, _ marks: MarkSnapshot, _ dr: [String: Double]) async -> [LibTrack]? {
        let rows = visibleTracks(index, filter, marks: marks)
        guard !Task.isCancelled else { return nil }
        return BitSpringModel.sortTracks(rows, sort, ascending: ascending, marks: marks, dr: dr).map(\.track)
    }

    /// The track list's order, picked: the same again turns it round (TrackTable's headers).
    public func sortTracks(by key: TrackSort) {
        let (next, up) = nextTrackSort(trackSort, ascending: trackAscending, picked: key)
        trackSort = next
        trackAscending = up
        settings.put("lib.trackSort", next.rawValue)
        settings.put("lib.trackAsc", up)
        fromTheTop()
        if view == .tracks { computeTracks() } else { tracksStale = true }
    }

    /// The marks changed (here, or without the screens): the tiles' hearts, and the lists that
    /// filter or sort by them.
    private func watchMarks() {
        withObservationTracking {
            _ = marks.tracks
            _ = marks.albums
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.marksChanged()
                self?.watchMarks()
            }
        }
    }

    private func marksChanged() {
        favTracksIn = BitSpringModel.favTracksIn(marks.snapshot.favTracks, albumOfPath: index.albumOfPath)
        if favOnly { computeAlbums() }
        if favOnly || trackSort == .fav || trackSort == .rating {
            if view == .tracks { computeTracks() } else { tracksStale = true }
        }
    }

    /// Whether an album shows under the heart filter: its own heart, or one on any of its tracks.
    public func isFavoriteAlbum(_ album: Album) -> Bool {
        marks.isAlbumFavorite(album.id) || favTracksIn[album.id] != nil
    }

    // MARK: Pages

    public func album(_ id: String) -> Album? { index.albumById[id] }

    /// The library's track at `path`, if it is one.
    public func track(_ path: String) -> LibTrack? { index.trackOfPath[path].map { index.tracks[$0] } }

    /// The tracks of `album`, in play order.
    public func tracks(of album: Album) -> [LibTrack] { index.tracks(of: album) }

    /// The albums of an artist's or a genre's page, as the grid shows them.
    public func albums(of route: LibraryRoute) -> [Album] {
        switch route {
        case .artist(let name): artistGroups.first { $0.name == name }?.albums ?? []
        case .genre(let name): genreGroups.first { $0.name == name }?.albums ?? []
        case .all: shelf
        case .album, .playlist: []
        }
    }

    /// The album the playing track is on, if it is a library track.
    public var playingAlbum: String? {
        player.now.flatMap { index.albumOfPath[$0.path] }
    }

    public func open(_ album: Album) {
        openAlbum = album.id
    }

    /// An artist's page from anywhere (an album's artist): the Artists section, that artist.
    public func showArtist(_ name: String) {
        openAlbum = nil
        view = .artists
        browse = [.artist(name)]
    }

    // MARK: Playing

    public func play(_ album: Album, from start: Int = 0) { play(tracks(of: album), from: start) }
    public func shuffle(_ album: Album) { shuffle(tracks(of: album)) }
    public func enqueue(_ album: Album) { enqueue(tracks(of: album)) }

    /// The queue becomes `tracks`, playing from `start`. Each is named in the queue by its
    /// tags' title (a file's name says "2-03 Dawn").
    public func play(_ tracks: [LibTrack], from start: Int = 0) {
        name(tracks)
        player.playPaths(tracks.map(\.path), start: start)
    }

    public func shuffle(_ tracks: [LibTrack]) {
        name(tracks)
        player.playShuffled(tracks.map(\.path))
    }

    public func enqueue(_ tracks: [LibTrack]) {
        name(tracks)
        player.enqueue(tracks.map(\.path))
    }

    private func name(_ tracks: [LibTrack]) {
        player.remember(labels: Dictionary(tracks.map { ($0.path, $0.title) }) { _, new in new })
    }

    /// Every track of these albums, in order (an artist's or a genre's).
    public func tracks(of albums: [Album]) -> [LibTrack] {
        albums.flatMap { tracks(of: $0) }
    }

    // MARK: "Go to the album / artist"

    @ObservationIgnored private var pendingGoto: LibraryGoto?

    /// Show the album or artist of what plays (the player's `goToLibrary`): applied once the
    /// library has loaded (it may be only now being fetched). Filters that would hide the album
    /// are switched off.
    public func show(_ g: LibraryGoto) {
        pendingGoto = g
        applyGoto()
    }

    private func applyGoto() {
        guard let g = pendingGoto, let status, !(status.folders.count > 0 && index.tracks.isEmpty) else { return }
        pendingGoto = nil
        query = ""
        let (album, result) = resolveGoto(g, index)
        if let album {
            if !album.hiRes { hiResOnly = false }
            if !isFavoriteAlbum(album) { favOnly = false }
        }
        switch result {
        case .openAlbum(let a):
            // (The playlists' section shows a playlist where an album would be.)
            if view == .playlists { view = .albums }
            browse = []
            openAlbum = a.id
        case .showArtist(let name):
            showArtist(name)
        case .search(let q):
            openAlbum = nil
            view = .albums
            browse = []
            query = q
        case .nothing:
            break
        }
    }

    // MARK: Folders

    /// A change to the library's folders: the status it answers shows at once, and the albums
    /// follow when the scan it starts moves the revision. A refusal is kept in ``error``.
    private func change(_ command: @escaping @Sendable (PlayerApi) async throws -> LibraryStatus?) async {
        error = nil
        do {
            if let s = try await command(api) { status = s }
        } catch {
            self.error = engineError(error)
        }
        turn()
    }

    public func addFolder(_ path: String) async { await change { try await $0.libraryAddFolder(path) } }
    public func removeFolder(_ path: String) async { await change { try await $0.libraryRemoveFolder(path) } }
    public func skipFolder(_ path: String) async { await change { try await $0.librarySkipFolder(path) } }
    public func unskipFolder(_ path: String) async { await change { try await $0.libraryUnskipFolder(path) } }
    public func rescan() async { await change { try await $0.libraryRescan() } }

    /// The folders holding library tracks right inside `path` (the library's own for nil).
    public func subfolders(_ path: String?) async -> [LibrarySubfolder] {
        (try? await api.librarySubfolders(path)) ?? []
    }

    /// iPhone: copies of files picked in Files, kept in the app's music folder (the library),
    /// which the core then scans. Nothing is queued: they are the library's now.
    public func importFiles(_ copies: [String]) async {
        guard !copies.isEmpty else { return }
        await change { api in
            _ = try await api.importFiles(copies)
            return try await api.libraryStatus()
        }
    }

    /// The app could not read what it was handed (a picked file it couldn't copy).
    public func failedToAdd(_ message: String) {
        error = EngineError(code: "other", message: message)
    }
}
