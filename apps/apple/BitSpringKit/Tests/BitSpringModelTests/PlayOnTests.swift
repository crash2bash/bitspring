// Folders played through (Android's PlayOnTest.kt, case for case), and the queue that goes on by
// itself on the stand-in core.

import Foundation
import Testing

@testable import BitSpringModel

private let m = "/storage/emulated/0/Music"
private let card = "/storage/1234-5678/Music"
private let order = TextOrder(locale: Locale(identifier: "en"))

private func t(_ path: String) -> LibTrack {
    LibTrack(
        path: path, title: FolderPlace.name(path), artist: nil, album: "a", trackNumber: nil, duration: 100, sampleRate: 44100, bits: 16,
        format: "FLAC", lossless: true, hasCover: false, albumId: "a", hiRes: false
    )
}

@Suite struct PlayOnTests {
    // Music/
    //   Artist/
    //     1 First/      a.flac b.flac
    //     2 Second/     a.flac
    //       Bonus/      x.flac          (a folder inside an album)
    //     3 Empty/
    //       CD1/        a.flac          (a folder with only folders in it)
    //     notes.flac                    (the artist folder's own file)
    //   Other/          a.flac
    //   loose.flac
    private let tree = FolderTree.build(
        tracks: [
            t("\(m)/Artist/1 First/b.flac"), t("\(m)/Artist/1 First/a.flac"), t("\(m)/Artist/2 Second/a.flac"),
            t("\(m)/Artist/2 Second/Bonus/x.flac"), t("\(m)/Artist/3 Empty/CD1/a.flac"), t("\(m)/Artist/notes.flac"),
            t("\(m)/Other/a.flac"), t("\(m)/loose.flac"), t("\(card)/Card album/a.flac"),
        ],
        libraryFolders: [m, card], order: order
    ) { _ in false }

    private func next(_ last: String) -> PlayOnNext? { playOnAfter(tree, last: last, sort: .name, order: order) }

    @Test func theNextAlbumBesideFollowsWithItsFilesInOrder() {
        let n = next("\(m)/Artist/1 First/b.flac")
        // The next album's folders first (as "Play all" plays them), so its Bonus before its own files.
        #expect(n?.folder == "\(m)/Artist/2 Second/Bonus")
        #expect(n?.paths == ["\(m)/Artist/2 Second/Bonus/x.flac"])
        #expect(next("\(m)/Artist/2 Second/Bonus/x.flac")?.folder == "\(m)/Artist/2 Second")
    }

    @Test func aFolderWithOnlyFoldersInItIsPassedDownTo() {
        #expect(next("\(m)/Artist/2 Second/a.flac")?.folder == "\(m)/Artist/3 Empty/CD1")
    }

    @Test func afterTheLastFolderInsideComeTheFilesOfTheOneAbove() {
        // 3 Empty has no files of its own: it is passed for the artist folder's.
        let n = next("\(m)/Artist/3 Empty/CD1/a.flac")
        #expect(n?.folder == "\(m)/Artist")
        #expect(n?.paths == ["\(m)/Artist/notes.flac"])
        #expect(next("\(m)/Artist/notes.flac")?.folder == "\(m)/Other")
        #expect(next("\(m)/Other/a.flac")?.folder == m)
    }

    @Test func itGoesOnIntoTheNextLibraryFolderAndStopsAfterTheLast() {
        // Two library folders both named Music: by path, the card's first.
        let n = next("\(card)/Card album/a.flac")
        #expect(n?.folder == "\(m)/Artist/1 First")
        // Its files in the order chosen (by name), not as the scan found them.
        #expect(n?.paths == ["\(m)/Artist/1 First/a.flac", "\(m)/Artist/1 First/b.flac"])
        #expect(next("\(m)/loose.flac") == nil)
        #expect(next("/somewhere/else/a.flac") == nil)
    }

    @Test func onlyAsTheFoldersLastTrackPlaysWithNothingChangedAndNoRepeatOrShuffle() {
        let q = ["a", "b", "c"]
        #expect(playsOn(on: true, index: 2, paths: q, tail: "c", repeatMode: "off", shuffle: false))
        #expect(!playsOn(on: false, index: 2, paths: q, tail: "c", repeatMode: "off", shuffle: false), "switched off")
        #expect(!playsOn(on: true, index: 1, paths: q, tail: "c", repeatMode: "off", shuffle: false), "not the last yet")
        #expect(!playsOn(on: true, index: 2, paths: q, tail: "b", repeatMode: "off", shuffle: false), "added to since")
        #expect(!playsOn(on: true, index: 2, paths: q, tail: nil, repeatMode: "off", shuffle: false), "not from a folder")
        #expect(!playsOn(on: true, index: 2, paths: q, tail: "c", repeatMode: "all", shuffle: false), "repeat all")
        #expect(!playsOn(on: true, index: 2, paths: q, tail: "c", repeatMode: "one", shuffle: false), "repeat one")
        #expect(!playsOn(on: true, index: 2, paths: q, tail: "c", repeatMode: "off", shuffle: true), "shuffle")
        #expect(!playsOn(on: true, index: -1, paths: [], tail: "c", repeatMode: "off", shuffle: false), "empty")
    }
}

@MainActor
@Suite struct FoldersPlayThroughTests {
    /// The first folder with files of its own that another follows, and the one that does.
    private func twoFolders(_ store: LibraryStore) async throws -> (FolderNode, FolderNode) {
        store.view = .folders
        await store.listsSettled()
        let tree = try #require(store.folderTree)
        let paths = Set(store.tracks.map { FolderPlace.parent($0.path) }).sorted()
        for p in paths {
            if let f = tree.find(p), f.folders.isEmpty, let after = tree.after(f) { return (f, after) }
        }
        throw CancellationError()
    }

    private func settled(_ store: LibraryStore) async {
        for _ in 0..<40 { try? await Task.sleep(for: .milliseconds(5)) }
        await store.listsSettled()
    }

    @Test func theNextFolderFollowsTheLastTrack() async throws {
        let (store, _) = try await makeLibrary()
        let player = store.player
        let (first, after) = try await twoFolders(store)
        let last = first.tracks.count - 1
        store.play(inFolders: first.tracks, from: 0)
        try await waitFor { player.now?.path == first.tracks[0].path }
        await settled(store)
        if last > 0 { #expect(player.queue == first.tracks.map(\.path), "not before the last track") }
        await player.playIndex(last).value
        try await waitFor { player.queue.count > first.tracks.count }
        #expect(player.queue == (first.tracks + after.tracks).map(\.path))
        #expect(player.playedFrom == PlayedFrom(.folder, after.path))
        #expect(player.now?.path == first.tracks[last].path, "what plays goes on")
        #expect(player.label(of: after.tracks[0].path) == after.tracks[0].title)
        // One folder at a time.
        await settled(store)
        #expect(player.queue.count == first.tracks.count + after.tracks.count)
    }

    /// The Folders section never opened (a queue come back at a launch): its tree is made then.
    @Test func withTheSectionNeverOpened() async throws {
        let (store, _) = try await makeLibrary()
        let (first, after) = try await twoFolders(store)
        let (fresh, _) = try await makeLibrary()
        fresh.view = .albums
        #expect(fresh.folderTree == nil)
        let next = await fresh.folderAfter(try #require(first.tracks.last).path)
        #expect(next?.paths == after.tracks.map(\.path))
    }

    /// No folder followed in the lists as they were (a launch's, before its scan): asked again
    /// when they change.
    @Test func anotherLibraryIsAskedAgain() async throws {
        let (store, _) = try await makeLibrary()
        let player = store.player
        let (first, after) = try await twoFolders(store)
        var ready = false
        let next = PlayOnNext(folder: after.path, tracks: after.tracks)
        player.folderAfter = { _ in ready ? next : nil }
        store.play(inFolders: first.tracks, from: first.tracks.count - 1)
        try await waitFor { player.now?.path == first.tracks.last?.path }
        await settled(store)
        #expect(player.queue.count == first.tracks.count)
        ready = true
        player.libraryChanged()
        try await waitFor { player.queue.count > first.tracks.count }
        #expect(player.queue == (first.tracks + after.tracks).map(\.path))
    }

    /// Only the favourites shown, and the queue come back before the marks are fetched.
    @Test func theFavouritesAreWaitedFor() async throws {
        let (store, _) = try await makeLibrary()
        let (first, after) = try await twoFolders(store)
        let last = try #require(first.tracks.last).path, next = after.tracks[0].path
        let backend = FakeBackend(scene: .none, platform: .iPhone)
        let api = PlayerApi(backend: backend)
        for path in [last, next] { _ = try await api.markFavorite(path, on: true) }
        let settings = UiSettings(values: ["lib.favOnly": .bool(true)])
        let fresh = LibraryStore(api: api, settings: settings, player: PlayerStore(api: api, settings: settings), strings: english)
        #expect(fresh.marks.tracks.isEmpty)
        #expect(await fresh.folderAfter(last)?.paths == [next])
    }

    @Test func nothingFollowsWhatIsNoFolder() async throws {
        let settings = UiSettings(values: ["folderPlayOn": .bool(false)])
        let (store, _) = try await makeLibrary(settings: settings)
        let player = store.player
        let (first, _) = try await twoFolders(store)
        let last = first.tracks.count - 1
        let paths = first.tracks.map(\.path)
        // Switched off.
        store.play(inFolders: first.tracks, from: last)
        try await waitFor { player.now?.path == paths[last] }
        await settled(store)
        #expect(player.queue == paths)
        // Switched on while the last track plays: the next folder comes.
        player.switchFolderPlayOn(true)
        try await waitFor { player.queue.count > paths.count }
        // The same tracks as an album's, or a search's finds, stop at their end.
        await player.playPaths(paths, start: last).value
        await settled(store)
        #expect(player.queue == paths)
        store.query = first.tracks[last].title
        store.play(inFolders: first.tracks, from: last)
        await settled(store)
        #expect(player.queue == paths)
        // Something added after the folder ends it there.
        store.query = ""
        player.switchFolderPlayOn(false)
        store.play(inFolders: first.tracks, from: last)
        await settled(store)
        await player.enqueue(["/other.flac"]).value
        player.switchFolderPlayOn(true)
        await player.playIndex(paths.count).value
        await settled(store)
        #expect(player.queue == paths + ["/other.flac"])
    }

    /// With repeat or shuffle the queue stays as it is; repeat off again, it goes on.
    @Test func notWithRepeat() async throws {
        let (store, _) = try await makeLibrary(settings: UiSettings(values: ["repeat": .string("all")]))
        let player = store.player
        let (first, after) = try await twoFolders(store)
        let last = first.tracks.count - 1
        store.play(inFolders: first.tracks, from: last)
        try await waitFor { player.now?.path == first.tracks[last].path }
        await settled(store)
        #expect(player.queue.count == first.tracks.count)
        player.cycleRepeat()
        player.cycleRepeat()
        #expect(player.repeatMode == "off")
        try await waitFor { player.queue.count == first.tracks.count + after.tracks.count }
    }
}
