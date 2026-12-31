// Where the queue was started (Android's PlayedFromTest.kt), and the Folders section on the
// stand-in's library: the tree once the section is open, the filters and the search in it,
// "Show in Folders", "go to the folder", and the place the cover leads back to, kept across
// starts.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

private let music = "/storage/emulated/0/Music"

@Suite struct PlayedFromTests {
    @Test func keptAndReadBack() {
        let f = PlayedFrom(.folder, "\(music)/БИ-2")
        #expect(PlayedFrom.decode(f.encoded) == f)
        #expect(f.encoded == "folder\t\(music)/БИ-2")
        #expect(PlayedFrom.decode(PlayedFrom(.tracks).encoded) == PlayedFrom(.tracks))
        #expect(PlayedFrom.decode("") == nil)
        #expect(PlayedFrom.decode("radio\tx") == nil)
        // (As Android writes it.)
        #expect(PlayedFrom.decode("playlist\tp1") == PlayedFrom(.playlist, "p1"))
    }

    @Test func aFolderFollowsTheAppsFolder() {
        // (An update gave the iPhone app's data folder another id: as the queue kept follows it.)
        let old = "/var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555"
        let home = "/var/mobile/Containers/Data/Application/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        let there: Set<String> = ["\(home)/Documents/Ada Kerr"]
        let f = PlayedFrom(.folder, "\(old)/Documents/Ada Kerr")
        #expect(f.relocated(home: home) { there.contains($0) } == PlayedFrom(.folder, "\(home)/Documents/Ada Kerr"))
        // Gone, or not a folder, or the Mac: as it was.
        #expect(PlayedFrom(.folder, "\(old)/Documents/Gone").relocated(home: home) { there.contains($0) } == PlayedFrom(.folder, "\(old)/Documents/Gone"))
        #expect(PlayedFrom(.playlist, "p1").relocated(home: home) { _ in true } == PlayedFrom(.playlist, "p1"))
        #expect(f.relocated(home: "/Users/x") { _ in true } == f)
        #expect(relocatedPath("\(home)/Documents/x", home: home) { _ in true } == nil)
    }

    @Test func theCoverLeadsBackToWhereTheQueueWasStarted() {
        let folder = PlayedFrom(.folder, "\(music)/БИ-2")
        #expect(coverPlace(folder, trackPath: "\(music)/БИ-2/Аллилуйя/01.flac") == .folder)
        // A CUE track: its image's folder.
        #expect(coverPlace(folder, trackPath: "\(music)/БИ-2/2000/Image_CD.flac#cue:0-17266") == .folder)
        // A track added to the queue from elsewhere: its album.
        #expect(coverPlace(folder, trackPath: "\(music)/Kaleo/01.flac") == .album)
        #expect(coverPlace(PlayedFrom(.folder, "\(music)/БИ"), trackPath: "\(music)/БИ-2/01.flac") == .album)
        #expect(coverPlace(PlayedFrom(.tracks), trackPath: "\(music)/x.flac") == .tracks)
        #expect(coverPlace(PlayedFrom(.playlist, "p1"), trackPath: "\(music)/x.flac") == .playlist("p1"))
        #expect(coverPlace(PlayedFrom(.album, "a1"), trackPath: "\(music)/x.flac") == .album)
        // Started elsewhere (streaming, a file opened): the album.
        #expect(coverPlace(nil, trackPath: "\(music)/x.flac") == .album)
        #expect(coverPlace(nil, trackPath: "qobuz:track:7") == .album)
    }

    @Test func aNetworkTracksCoverLeadsToTheNetwork() {
        for path in ["http://192.168.1.5:8200/MediaItems/22.flac", "smb://nas/Music/a.flac", "SMB://nas/Music/a.flac"] {
            #expect(coverPlace(nil, trackPath: path) == .network)
            // Whatever the queue was started from.
            #expect(coverPlace(PlayedFrom(.playlist, "p1"), trackPath: path) == .network)
        }
        #expect(coverPlace(nil, trackPath: "\(music)/http:/x.flac") == .album)
    }
}

@MainActor
@Suite struct FoldersSectionTests {
    @Test func theTreeIsMadeOnceTheSectionIsOpen() async throws {
        let settings = UiSettings(values: [:])
        let (store, _) = try await makeLibrary(settings: settings)
        #expect(store.folderTree == nil)
        store.view = .folders
        await store.listsSettled()
        let tree = try #require(store.folderTree)
        #expect(tree.roots.reduce(0) { $0 + $1.trackCount } == store.tracks.count)
        #expect(settings.string("lib.view", "") == "folders")
        // Hi-res only: a folder with nothing left goes.
        store.hiResOnly = true
        await store.listsSettled()
        let hiRes = try #require(store.folderTree)
        #expect(hiRes !== tree)
        let left = hiRes.roots.flatMap { $0.allTracks() }
        #expect(left.allSatisfy { $0.hiRes })
        #expect(hiRes.roots.reduce(0) { $0 + $1.trackCount } == store.tracks.filter(\.hiRes).count)
        // On and off again before the tree is made: the tree shown is the whole library's.
        store.hiResOnly = false
        store.hiResOnly = true
        store.hiResOnly = false
        await store.listsSettled()
        #expect(store.folderTree?.roots.reduce(0) { $0 + $1.trackCount } == store.tracks.count)
    }

    @Test func showInFoldersOpensTheAlbumsFolderAndKeepsIt() async throws {
        let settings = UiSettings(values: [:])
        let (store, _) = try await makeLibrary(settings: settings)
        let suite = try #require(store.albums.first { $0.title == "Polar Night Suite" })
        let paths = store.tracks(of: suite).map(\.path)
        store.open(suite)
        store.query = "nothing like it"
        store.favOnly = true
        store.showInFolders(suite)
        await store.listsSettled()
        #expect(store.view == .folders)
        #expect(store.openAlbum == nil)
        #expect(store.query.isEmpty)
        // (No track of it has a heart: the filter would have left nothing.)
        #expect(!store.favOnly)
        let shown = try #require(store.shownFolder)
        #expect(shown.path == FolderPlace.common(paths))
        #expect(Set(shown.allTracks().map(\.path)) == Set(paths))
        #expect(settings.string("lib.folder", "") == shown.path)
        // Up a level, and back where the section starts.
        let tree = try #require(store.folderTree)
        store.folderUp()
        #expect(store.shownFolder === tree.up(shown))
        store.foldersHome()
        #expect(store.shownFolder === tree.start)
    }

    @Test func aSearchLooksBelowTheOpenFolder() async throws {
        let (store, _) = try await makeLibrary()
        store.view = .folders
        await store.listsSettled()
        store.query = "ice field"
        await store.listsSettled()
        let hits = try #require(store.folderHits)
        #expect(hits.term == "ice field")
        #expect(hits.tracks.map(\.title) == ["Ice Field"])
        // Opening a folder lets the search go.
        let first = try #require(store.shownFolder?.folders.first ?? store.folderTree?.roots.first)
        store.open(folder: first)
        await store.listsSettled()
        #expect(store.query.isEmpty)
        #expect(store.folderHits == nil)
    }

    @Test func goToTheFolderOfWhatPlays() async throws {
        let (store, _) = try await makeLibrary()
        let suite = try #require(store.albums.first { $0.title == "Polar Night Suite" })
        let track = store.tracks(of: suite)[2]
        store.hiResOnly = true
        store.show(LibraryGoto(kind: .folder, path: track.path, artist: track.artist, album: track.album))
        await store.listsSettled()
        #expect(store.view == .folders)
        #expect(store.folder == FolderPlace.parent(track.path))
        #expect(store.shownFolder?.tracks.contains { $0.path == track.path } == true)
        // A file the library doesn't know: its album, by name, as "go to the album".
        store.show(LibraryGoto(kind: .folder, path: "/elsewhere/x.flac", artist: suite.artist, album: suite.title))
        #expect(store.openAlbum == suite.id)
    }

    @Test func theFolderOpenAndWhereTheQueueWasStartedFollowTheAppsFolder() async throws {
        // Two app data folders as iOS names them, the earlier run's and this one's.
        let base = FileManager.default.temporaryDirectory.appending(path: "folders-\(UUID().uuidString)/Data/Application", directoryHint: .isDirectory)
        let old = base.appending(path: UUID().uuidString).path(percentEncoded: false)
        let home = base.appending(path: UUID().uuidString).path(percentEncoded: false)
        let oldHome = old.hasSuffix("/") ? String(old.dropLast()) : old
        let newHome = home.hasSuffix("/") ? String(home.dropLast()) : home
        try FileManager.default.createDirectory(atPath: "\(newHome)/Documents/Ada Kerr/Small Hours", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base.deletingLastPathComponent().deletingLastPathComponent()) }
        let settings = UiSettings(values: [
            "lib.folder": .string("\(oldHome)/Documents/Ada Kerr/Small Hours"),
            "playedFrom": .string("folder\t\(oldHome)/Documents/Ada Kerr"),
        ])
        let backend = FakeBackend(scene: .none, platform: .iPhone)
        let api = PlayerApi(backend: backend)
        let player = PlayerStore(api: api, settings: settings, home: newHome)
        #expect(player.playedFrom == PlayedFrom(.folder, "\(newHome)/Documents/Ada Kerr"))
        #expect(settings.string("playedFrom", "") == "folder\t\(newHome)/Documents/Ada Kerr")
        let library = LibraryStore(api: api, settings: settings, player: player, strings: english)
        #expect(library.folder == "\(newHome)/Documents/Ada Kerr/Small Hours")
        #expect(settings.string("lib.folder", "") == "\(newHome)/Documents/Ada Kerr/Small Hours")
        // A folder that isn't there any more stays as it was (the section shows the nearest one above).
        let gone = UiSettings(values: ["lib.folder": .string("\(oldHome)/Documents/Gone")])
        let other = LibraryStore(api: api, settings: gone, player: PlayerStore(api: api, settings: gone, home: newHome), strings: english)
        #expect(other.folder == "\(oldHome)/Documents/Gone")
    }

    @Test func whereTheQueueWasStartedIsKeptAcrossStarts() async throws {
        let settings = UiSettings(values: [:])
        let (store, _) = try await makeLibrary(settings: settings)
        let suite = try #require(store.albums.first { $0.title == "Polar Night Suite" })
        store.play(suite, from: 1)
        #expect(store.player.playedFrom == PlayedFrom(.album, suite.id))
        store.view = .folders
        await store.listsSettled()
        let folder = try #require(store.folderTree?.folderOf(store.tracks(of: suite)[0].path))
        store.play(folder: folder)
        #expect(store.player.playedFrom == PlayedFrom(.folder, folder.path))
        #expect(settings.string("playedFrom", "") == "folder\t\(folder.path)")
        store.shuffle(store.tracks, source: PlayedFrom(.tracks))
        #expect(settings.string("playedFrom", "") == "tracks\t")
        // The next start reads it back.
        let again = PlayerStore(api: PlayerApi(backend: FakeBackend(scene: .none, platform: .iPhone)), settings: settings)
        #expect(again.playedFrom == PlayedFrom(.tracks))
        // Added to the queue still there: where it was started stays.
        store.play(store.tracks(of: suite), from: 0, source: PlayedFrom(.playlist, "p1"))
        await store.player.enqueue([store.tracks[0].path]).value
        #expect(store.player.playedFrom == PlayedFrom(.playlist, "p1"))
        // The queue emptied entry by entry: what is dropped in next starts a queue from nowhere.
        while !store.player.queue.isEmpty { store.player.remove(at: 0) }
        #expect(store.player.playedFrom == nil)
        store.play(store.tracks(of: suite), from: 0, source: PlayedFrom(.playlist, "p1"))
        await store.player.addPaths([store.tracks[1].path]).value
        #expect(store.player.playedFrom == PlayedFrom(.playlist, "p1"))
        // (A stale place kept from an earlier start, with no queue now: let go at the first add.)
        let stale = UiSettings(values: ["playedFrom": .string("playlist\tp1")])
        let fresh = PlayerStore(api: PlayerApi(backend: FakeBackend(scene: .none, platform: .iPhone)), settings: stale)
        #expect(fresh.playedFrom == PlayedFrom(.playlist, "p1"))
        await fresh.enqueue([store.tracks[2].path]).value
        #expect(fresh.playedFrom == nil)
        // A queue started from elsewhere leads to the album.
        await store.player.playPaths(store.tracks(of: suite).map(\.path), start: 0).value
        #expect(store.player.playedFrom == nil)
        #expect(settings.string("playedFrom", "x").isEmpty)
    }
}
