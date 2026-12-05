// The library's store on the stand-in core: the lists show what Library.svelte's do (search,
// orders, groups, the hearts), the settings are kept under the web UI's keys, and the library
// follows the core's changes.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel


@MainActor
func makeLibrary(_ scene: DemoScene = .none, settings: UiSettings = UiSettings(values: [:]), library: FakeLibrary? = nil) async throws -> (LibraryStore, FakeBackend) {
    let backend = FakeBackend(scene: scene, platform: .iPhone, library: library)
    let api = PlayerApi(backend: backend)
    let player = PlayerStore(api: api, settings: settings)
    player.adoptQueue(backend.sampleQueue, at: backend.startIndex)
    await player.load().value
    let store = LibraryStore(api: api, settings: settings, player: player, strings: english)
    store.load()
    try await store.refresh()
    await store.listsSettled()
    return (store, backend)
}

@MainActor
@Suite struct LibraryStoreTests {
    @Test func loadsTheLibrary() async throws {
        let (store, _) = try await makeLibrary()
        #expect(store.status?.albums == 13)
        #expect(store.albums.count == 13)
        #expect(store.tracks.count == 49)
        #expect(store.shelf.count == 13)
        #expect(store.albumsReady)
        // By artist (the default), names in the UI language's order, years within an artist.
        #expect(store.shelf.prefix(3).map(\.title) == ["Small Hours", "Blue Rooms", "Bach: Cello Suites"])
    }

    @Test func searchFindsAlbumsArtistsAndTracks() async throws {
        let (store, _) = try await makeLibrary()
        store.query = "  NORDLYS "
        await store.listsSettled()
        #expect(store.shelf.map(\.title) == ["Polar Night Suite"])
        store.query = "kerr"
        await store.listsSettled()
        #expect(Set(store.shelf.map(\.title)) == ["Small Hours", "Blue Rooms"])
        // The year and the genre are searched too.
        store.query = "2014"
        await store.listsSettled()
        #expect(store.shelf.map(\.title) == ["Seven Over Eight"])
        store.query = "ambient"
        await store.listsSettled()
        #expect(Set(store.shelf.map(\.title)) == ["Polar Night Suite", "夜の光"])
        // Tracks by title, artist and album.
        store.view = .tracks
        store.query = "ferry"
        await store.listsSettled()
        #expect(store.shownTracks.map(\.title) == ["Midnight Ferry"])
        store.query = "зимние"
        await store.listsSettled()
        #expect(store.shownTracks.count == 3)
        store.query = "odd meter"
        await store.listsSettled()
        // The trio's album, and its track on the compilation.
        #expect(store.shownTracks.count == 4)
        store.query = "nothing like this"
        await store.listsSettled()
        #expect(store.shownTracks.isEmpty)
        #expect(store.tracksReady)
    }

    @Test func albumOrders() async throws {
        let settings = UiSettings(values: [:])
        let (store, _) = try await makeLibrary(settings: settings)
        store.albumSort = .title
        await store.listsSettled()
        #expect(store.shelf.first?.title == "A Very Long Album Title That Keeps Going Well Past the Edge of Any Tile (Deluxe Anniversary Edition)")
        #expect(store.shelf.prefix(3).map(\.title) == [store.shelf[0].title, "Bach: Cello Suites", "Basement Demos"])
        store.albumSort = .year
        await store.listsSettled()
        #expect(store.shelf.first?.year == "2023")
        #expect(store.shelf.last?.year == "2008")
        store.albumSort = .added
        await store.listsSettled()
        // The newest files first (the stand-in adds its albums a day apart, in its list's order).
        #expect(store.shelf.first?.title == "Fjord Light")
        #expect(store.shelf.last?.title == "Strings in Winter")
        store.albumSort = .artist
        await store.listsSettled()
        #expect(settings.string("lib.albumSort", "") == "artist")
    }

    @Test func trackOrders() async throws {
        let settings = UiSettings(values: [:])
        let (store, _) = try await makeLibrary(settings: settings)
        store.view = .tracks
        await store.listsSettled()
        #expect(store.trackSort == .artist)
        #expect(store.shownTracks.first?.artistOf == "Ada Kerr")
        store.sortTracks(by: .title)
        await store.listsSettled()
        #expect(store.shownTracks.first?.title == "After Hours")
        // Numbers in names count as numbers: suite 2 before suite 10.
        let suites = store.shownTracks.map(\.title).filter { $0.hasPrefix("Suite") }
        #expect(suites == ["Suite No. 1: Allemande", "Suite No. 1: Prélude", "Suite No. 2: Prélude", "Suite No. 10: Gigue"])
        // The same column again turns the order round.
        store.sortTracks(by: .title)
        await store.listsSettled()
        #expect(!store.trackAscending)
        #expect(store.shownTracks.last?.title == "After Hours")
        #expect(settings.bool("lib.trackAsc", true) == false)
        // Numbers start from the largest.
        store.sortTracks(by: .duration)
        await store.listsSettled()
        #expect(!store.trackAscending)
        #expect(store.shownTracks.first?.duration == 438)
        store.sortTracks(by: .format)
        await store.listsSettled()
        #expect(store.shownTracks.first?.bits == 24)
        #expect(store.shownTracks.first?.sampleRate == 192000)
        store.sortTracks(by: .number)
        await store.listsSettled()
        #expect(store.trackAscending)
        #expect(store.shownTracks.first?.trackNumber == 1)
        store.sortTracks(by: .album)
        await store.listsSettled()
        #expect(store.shownTracks.first?.album == "A Very Long Album Title That Keeps Going Well Past the Edge of Any Tile (Deluxe Anniversary Edition)")
        store.sortTracks(by: .year)
        await store.listsSettled()
        #expect(store.shownTracks.first?.year == "2008")
        #expect(settings.string("lib.trackSort", "") == "year")
    }

    @Test func marksSortAndFilter() async throws {
        let (store, _) = try await makeLibrary()
        store.view = .tracks
        let ferry = try #require(store.tracks.first { $0.title == "Midnight Ferry" })
        let dawn = try #require(store.tracks.first { $0.title == "Dawn" })
        await store.marks.setFavorite(dawn.path, true).value
        await store.marks.setRating(ferry.path, 4).value
        await store.marks.setRating(dawn.path, 2).value
        #expect(store.marks.rating(ferry.path) == 4)
        store.sortTracks(by: .rating)
        await store.listsSettled()
        #expect(store.shownTracks.prefix(2).map(\.title) == ["Midnight Ferry", "Dawn"])
        store.sortTracks(by: .fav)
        await store.listsSettled()
        #expect(store.shownTracks.first?.title == "Dawn")
        // Favourites only: the tracks with a heart; albums with their own heart or a track's.
        store.favOnly = true
        await store.listsSettled()
        #expect(store.shownTracks.map(\.title) == ["Dawn"])
        let fjord = try #require(store.albums.first { $0.title == "Fjord Light" })
        await store.marks.setAlbumFavorite(fjord.id, true).value
        // (The store hears of the marks on the main actor's next turn.)
        await Task.yield()
        await store.listsSettled()
        #expect(Set(store.shelf.map(\.title)) == ["Polar Night Suite", "Fjord Light"])
        #expect(store.favTracksIn[dawn.albumId] == 1)
        // The heart taken off: the list follows.
        await store.marks.setFavorite(dawn.path, false).value
        await Task.yield()
        await store.listsSettled()
        #expect(store.shownTracks.isEmpty)
        #expect(store.shelf.map(\.title) == ["Fjord Light"])
        // The core kept them.
        await store.marks.load()
        #expect(store.marks.rating(ferry.path) == 4)
        #expect(store.marks.isAlbumFavorite(fjord.id))
    }

    @Test func hiResOnly() async throws {
        let settings = UiSettings(values: [:])
        let (store, _) = try await makeLibrary(settings: settings)
        store.hiResOnly = true
        await store.listsSettled()
        #expect(store.shelf.allSatisfy { $0.hiRes })
        #expect(!store.shelf.contains { $0.title == "Blue Rooms" })
        #expect(settings.bool("lib.hiResOnly", false))
        store.view = .tracks
        await store.listsSettled()
        #expect(store.shownTracks.allSatisfy { $0.hiRes })
    }

    @Test func groups() async throws {
        let (store, _) = try await makeLibrary()
        let artists = store.artistGroups.map(\.name)
        #expect(artists.contains("Ada Kerr"))
        #expect(store.artistGroups.first { $0.name == "Ada Kerr" }?.albums.count == 2)
        // In the UI language's order, accents not counting (Ø files as O).
        #expect(artists.firstIndex(of: "Odd Meter Trio")! < artists.firstIndex(of: "Ørjan Åsheim")!)
        // Albums without a genre: their group last.
        #expect(store.genreGroups.last?.name == noGenre)
        #expect(store.genreGroups.last?.albums.map(\.title) == ["Basement Demos"])
        #expect(store.albums(of: .genre("Jazz")).count == 4)
        // "All artists", "All genres": every album the lists show.
        #expect(store.albums(of: .all(byGenre: false)).map(\.id) == store.shelf.map(\.id))
        #expect(store.albums(of: .all(byGenre: true)).count == store.albums.count)
        // An artist's page from anywhere.
        store.showArtist("Ada Kerr")
        #expect(store.view == .artists)
        #expect(store.browse == [.artist("Ada Kerr")])
    }

    @Test func discs() async throws {
        let (store, _) = try await makeLibrary()
        let suite = try #require(store.albums.first { $0.title == "Polar Night Suite" })
        let parts = BitSpringModel.discs(store.tracks(of: suite))
        #expect(parts.map(\.number) == [1, 2])
        #expect(parts.map { $0.tracks.map(\.title) } == [["Dusk", "Aurora", "Drift"], ["Ice Field", "Long Night", "Dawn"]])
        let hours = try #require(store.albums.first { $0.title == "Small Hours" })
        #expect(BitSpringModel.discs(store.tracks(of: hours)).count == 1)
    }

    @Test func followsTheCore() async throws {
        let (store, backend) = try await makeLibrary()
        let visible = Task { await store.whileVisible() }
        defer { visible.cancel() }
        let fetched = backend.albumFetches
        // Nothing changed: the status is read, the lists aren't fetched again.
        try await store.refresh()
        #expect(backend.albumFetches == fetched)
        // A scan found less (files removed): the `library` event brings the new lists.
        var less = backend.library
        less.albums.removeLast()
        backend.setLibrary(less, scanning: nil)
        try await waitFor { store.albums.count == 12 }
        await store.listsSettled()
        #expect(store.shelf.count == 12)
        #expect(!store.shelf.contains { $0.title == "Fjord Light" })
    }

    @Test func openAlbumClosesWhenItGoes() async throws {
        let (store, backend) = try await makeLibrary()
        let fjord = try #require(store.albums.first { $0.title == "Fjord Light" })
        store.open(fjord)
        var less = backend.library
        less.albums.removeLast()
        backend.setLibrary(less, scanning: nil)
        try await store.refresh()
        #expect(store.openAlbum == nil)
    }

    @Test func emptyAndScanning() async throws {
        let (empty, _) = try await makeLibrary(.libraryEmpty)
        #expect(empty.status?.tracks == 0)
        #expect(empty.status?.progress == nil)
        #expect(empty.shelf.isEmpty)
        #expect(empty.albumsReady)
        let (scanning, _) = try await makeLibrary(.scanning)
        #expect(scanning.status?.progress?.done == 57)
        #expect(scanning.status?.progress?.total == 140)
        #expect(scanning.shelf.count == 7)
    }

    @Test func folders() async throws {
        let (store, backend) = try await makeLibrary()
        let root = backend.libraryRoot
        let roots = await store.subfolders(nil)
        #expect(roots.map(\.path) == [root])
        #expect(roots.first?.tracks == 49)
        let inside = await store.subfolders(root)
        #expect(inside.contains { $0.name == "Ada Kerr" && $0.tracks == 9 && $0.hasSubfolders })
        await store.skipFolder("\(root)/Ada Kerr")
        #expect(store.status?.skipped == ["\(root)/Ada Kerr"])
        try await store.refresh()
        await store.listsSettled()
        #expect(store.albums.count == 11)
        await store.unskipFolder("\(root)/Ada Kerr")
        try await store.refresh()
        #expect(store.albums.count == 13)
        // A phone's own folder can't be removed.
        await store.removeFolder(root)
        #expect(store.status?.folders == [root])
    }

    @Test func gotoAlbumArtistOrSearch() async throws {
        let (store, backend) = try await makeLibrary(.bitPerfect)
        store.query = "kerr"
        store.hiResOnly = true
        // The playing file's own album, whatever its name.
        store.show(LibraryGoto(kind: .album, path: backend.sampleQueue[0], artist: nil, album: nil))
        #expect(store.query.isEmpty)
        let open = try #require(store.openAlbum.flatMap(store.album))
        #expect(open.title == "Strings in Winter")
        // A file from outside the library: by name, case and accents not counting.
        store.show(LibraryGoto(kind: .artist, path: "/elsewhere/x.flac", artist: "ORJAN ASHEIM", album: nil))
        #expect(store.view == .artists)
        #expect(store.browse == [.artist("Ørjan Åsheim")])
        #expect(store.openAlbum == nil)
        // Not in the library at all: searched for.
        store.show(LibraryGoto(kind: .album, path: "/elsewhere/y.flac", artist: "Nobody", album: "Lost Album"))
        #expect(store.view == .albums)
        #expect(store.query == "Lost Album")
        // The playing album is known.
        #expect(store.playingAlbum == open.id)
    }

    @Test func settingsKeys() async throws {
        let settings = UiSettings(values: [
            "lib.view": .string("genres"), "lib.albumSort": .string("year"), "lib.trackSort": .string("title"),
            "lib.trackAsc": .bool(false), "lib.hiResOnly": .bool(true), "lib.favOnly": .bool(false),
        ])
        let (store, _) = try await makeLibrary(settings: settings)
        #expect(store.view == .genres)
        #expect(store.albumSort == .year)
        #expect(store.trackSort == .title)
        #expect(!store.trackAscending)
        #expect(store.hiResOnly)
        store.view = .artists
        #expect(settings.string("lib.view", "") == "artists")
        // The web UI's fifth section opens as it was left; one this app doesn't know reads as albums.
        let later = UiSettings(values: ["lib.view": .string("playlists")])
        let (other, _) = try await makeLibrary(settings: later)
        #expect(other.view == .playlists)
        let unknown = UiSettings(values: ["lib.view": .string("streaming")])
        let (third, _) = try await makeLibrary(settings: unknown)
        #expect(third.view == .albums)
    }

    @Test func playsAlbums() async throws {
        let (store, backend) = try await makeLibrary()
        let suite = try #require(store.albums.first { $0.title == "Polar Night Suite" })
        await store.player.playPaths(store.tracks(of: suite).map(\.path), start: 3).value
        #expect(store.player.queue.count == 6)
        #expect(store.player.now?.title == "Ice Field")
        #expect(store.player.now?.signal.sourceRate == 192000)
        #expect(store.playingAlbum == suite.id)
        await store.player.playShuffled(store.tracks(of: suite).map(\.path)).value
        #expect(store.player.shuffle)
        #expect(Set(store.player.queue) == Set(store.tracks(of: suite).map(\.path)))
        #expect(store.player.index == 0)
        #expect(backend.playFileCalls == 2)
    }

    @Test func textOrder() {
        let order = TextOrder(locale: Locale(identifier: "en"))
        let ranks = order.ranks(["abba", "ABBA", "Track 10", "Track 2", "Émile", "emile", "Zed"])
        #expect(ranks["abba"] == ranks["ABBA"])
        #expect(ranks["Émile"] == ranks["emile"])
        #expect(ranks["Track 2"]! < ranks["Track 10"]!)
        #expect(ranks["Zed"]! > ranks["Track 10"]!)
    }

    /// A list's rows are ranked again whenever it is made again: a new order of the same rows
    /// with the same first and last ones is another list.
    @Test func rowRanksFollowTheListsRevision() async throws {
        let (store, _) = try await makeLibrary()
        store.view = .tracks
        await store.listsSettled()
        var ranks = RowRanks()
        let before = store.trackListRevision
        ranks.update(revision: before) { store.shownTracks.map(\.path) }
        let first = store.shownTracks[0].path
        #expect(ranks.rank(first) == 0)
        store.sortTracks(by: .title)
        await store.listsSettled()
        #expect(store.trackListRevision != before)
        let now = store.shownTracks.map(\.path)
        ranks.update(revision: store.trackListRevision) { now }
        #expect(now.indices.allSatisfy { ranks.rank(now[$0]) == $0 })
        #expect(ranks.rank("/nowhere") == .max)
        // The same revision: the ids aren't even asked for.
        ranks.update(revision: store.trackListRevision) { Issue.record("asked again"); return [] }
        let albums = store.albumListsRevision
        store.albumSort = .title
        await store.listsSettled()
        #expect(store.albumListsRevision != albums)
    }
}

/// A look whose lists didn't come (a fetch failed) leaves the revision unseen: the next look at
/// the same revision fetches them again, and the queue waiting to resume is checked against the
/// lists, not an empty index that would take every entry for gone.
@MainActor
@Suite struct LibraryFailedFetchTests {
    @Test func aFailedFetchIsAskedAgain() async throws {
        let paths = FakeBackend(scene: .bitPerfect, platform: .iPhone).sampleQueue
        let dir = FileManager.default.temporaryDirectory.appending(path: "libfetch-\(UUID().uuidString)", directoryHint: .isDirectory)
        ResumeStore(dir: dir).saveNow(SavedPlace(paths: paths + ["/gone/away.flac"], index: 0, position: 10, savedAt: 1000))
        let backend = FakeBackend(scene: .none, platform: .iPhone)
        let api = PlayerApi(backend: backend)
        let player = PlayerStore(api: api, settings: UiSettings(values: [:]), platform: .iPhone, resume: ResumeStore(dir: dir))
        await player.load().value
        #expect(player.queue.count == paths.count + 1)
        let store = LibraryStore(api: api, settings: UiSettings(values: [:]), player: player, strings: english)
        store.load()
        backend.refuse("library_tracks")
        await #expect(throws: (any Error).self) { try await store.refresh() }
        #expect(store.tracks.isEmpty)
        backend.refuse("library_tracks", false)
        try await store.refresh()
        await store.listsSettled()
        #expect(store.tracks.count == 49)
        // (Only the entry that is nowhere leaves.)
        try await waitFor { player.queue.count == paths.count }
        #expect(player.queue == paths)
        #expect(player.waiting != nil)
    }
}

/// Polls `condition` on the main actor until it holds (a second at most).
@MainActor
func waitFor(_ condition: () -> Bool) async throws {
    for _ in 0..<200 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("timed out")
}
