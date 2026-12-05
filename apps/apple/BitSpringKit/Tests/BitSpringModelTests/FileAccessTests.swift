// Music handed over from outside the library keeps its access across a quit: bookmarks kept with
// the listening place for the entries outside the library's folders, opened again before the
// start asks whether the files are there, let go when their entries leave the queue; one that
// doesn't open leaves its entries unknown, not gone.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

/// The system's bookmarks, stood in for: a bookmark is "bm:<path>", and opens at the path
/// `moves` says (unchanged by default; nil there: it doesn't open).
private final class FakeBookmarks: @unchecked Sendable {
    private let lock = NSLock()
    private var _moves: [String: String?] = [:]
    private var _opened: [String] = []
    private var _closed: [String] = []

    var moves: [String: String?] {
        get { lock.withLock { _moves } }
        set { lock.withLock { _moves = newValue } }
    }
    var opened: [String] { lock.withLock { _opened } }
    var closed: [String] { lock.withLock { _closed } }

    var bookmarker: Bookmarker {
        Bookmarker(
            make: { "bm:\($0)" },
            open: { [self] saved in
                guard saved.hasPrefix("bm:") else { return nil }
                let was = String(saved.dropFirst(3))
                let now: String? = lock.withLock { _moves[was] ?? was }
                guard let now else { return nil }
                lock.withLock { _opened.append(now) }
                return Bookmarker.Opened(url: URL(filePath: now), path: now, fresh: now == was ? nil : "bm:\(now)")
            },
            close: { [self] url in lock.withLock { _closed.append(url.path(percentEncoded: false)) } }
        )
    }
}

private func tempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "access-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@MainActor
@Suite struct FileAccessTests {
    @Test func whatAnItemHandedOverCovers() {
        #expect(FileAccess.covers("/ext/Album", "/ext/Album"))
        #expect(FileAccess.covers("/ext/Album", "/ext/Album/1.flac"))
        #expect(!FileAccess.covers("/ext/Album", "/ext/Album 2/1.flac"))
        #expect(FileAccess.covers("/", "/x.flac"))
    }

    /// Only the items that hold an entry outside every library folder are kept; the library's
    /// folders unknown yet, every entry counts.
    @Test func theBookmarksKept() {
        let fake = FakeBookmarks()
        let access = FileAccess(fake.bookmarker)
        access.grant(URL(filePath: "/ext/Album/"))
        access.grant(URL(filePath: "/Music/Lib/Live/x.flac"))
        access.grant(URL(filePath: "/ext/Other"))
        let queue = ["/ext/Album/1.flac", "/ext/Album/2.flac#cue:1-", "/Music/Lib/Live/x.flac", "qobuz:track:1"]
        #expect(access.bookmarks(for: queue, libraryFolders: ["/Music/Lib"]) == ["/ext/Album": "bm:/ext/Album"])
        #expect(access.bookmarks(for: queue, libraryFolders: nil) == ["/ext/Album": "bm:/ext/Album", "/Music/Lib/Live/x.flac": "bm:/Music/Lib/Live/x.flac"])
        #expect(access.bookmarks(for: ["/Music/Lib/a.flac"], libraryFolders: ["/Music/Lib"]) == nil)
        #expect(FileAccess(fake.bookmarker).bookmarks(for: queue, libraryFolders: nil) == nil)
    }

    /// Access is let go once no entry of the queue is in the item any more; not before its
    /// entries reached the queue.
    @Test func accessIsLetGoWhenItsEntriesLeave() async {
        let fake = FakeBookmarks()
        let access = FileAccess(fake.bookmarker)
        _ = await access.restore(["/ext/Album": "bm:/ext/Album", "/ext/B.flac": "bm:/ext/B.flac"])
        access.grant(URL(filePath: "/ext/New"))
        #expect(access.roots == ["/ext/Album", "/ext/B.flac", "/ext/New"])
        access.settle(["/ext/Album/1.flac", "/ext/B.flac"])
        // (Handed over, its files not in the queue yet: it waits.)
        #expect(access.roots == ["/ext/Album", "/ext/B.flac", "/ext/New"])
        access.settle(["/ext/Album/1.flac", "/ext/New/a.flac"])
        #expect(access.roots == ["/ext/Album", "/ext/New"])
        #expect(fake.closed == ["/ext/B.flac"])
        access.settle([])
        #expect(access.roots.isEmpty)
        // (The one handed over is let go too, when the system started its access.)
        #expect(Set(fake.closed).isSuperset(of: ["/ext/B.flac", "/ext/Album"]), "\(fake.closed)")
    }

    /// A folder moved since is found where it is; one that doesn't open stays, unreachable, and
    /// its bookmark is kept for the next start.
    @Test func restoring() async {
        let fake = FakeBookmarks()
        fake.moves = ["/ext/Album": "/ext/Renamed", "/gone/Disk": String?.none]
        let access = FileAccess(fake.bookmarker)
        let moved = await access.restore(["/ext/Album": "bm:/ext/Album", "/gone/Disk": "bm:/gone/Disk", "/ext/Same": "bm:/ext/Same"])
        #expect(moved == ["/ext/Album": "/ext/Renamed"])
        #expect(access.unreachable == ["/gone/Disk"])
        let queue = ["/ext/Renamed/1.flac", "/gone/Disk/2.flac", "/ext/Same/3.flac"]
        #expect(access.bookmarks(for: queue, libraryFolders: []) == ["/ext/Renamed": "bm:/ext/Renamed", "/gone/Disk": "bm:/gone/Disk", "/ext/Same": "bm:/ext/Same"])
    }

    @Test func aPlaceFollowsAMovedFolder() {
        let place = SavedPlace(paths: ["/ext/Album/1.flac", "/ext/Album/i.flac#cue:2-", "/ext/Album 2/x.flac", "/ext/One.flac#cue:1-"], labels: ["/ext/Album/i.flac#cue:2-": SavedLabel(title: "Two")])
        let moved = place.moving(["/ext/Album": "/new/Album", "/ext/One.flac": "/new/One.flac"])
        #expect(moved.paths == ["/new/Album/1.flac", "/new/Album/i.flac#cue:2-", "/ext/Album 2/x.flac", "/new/One.flac#cue:1-"])
        #expect(moved.labels["/new/Album/i.flac#cue:2-"]?.title == "Two")
        #expect(place.moving([:]) == place)
    }

    /// The bookmarks travel in the place's file, an Apple-only key Android's reader ignores;
    /// files without it read as before.
    @Test func theFileKeepsThem() throws {
        let place = SavedPlace(paths: ["/ext/a.flac"], savedAt: 5, bookmarks: ["/ext/a.flac": "AAAA"])
        let json = try JSONEncoder().encode(place)
        #expect(try JSONDecoder().decode(SavedPlace.self, from: json) == place)
        let without = try JSONEncoder().encode(SavedPlace(paths: ["/ext/a.flac"]))
        #expect(!String(decoding: without, as: UTF8.self).contains("bookmarks"))
        let old = try JSONDecoder().decode(SavedPlace.self, from: Data(#"{"paths": ["/a"]}"#.utf8))
        #expect(old.bookmarks == nil)
    }

    #if os(macOS)
    /// The system's own bookmark of a file opens again at the file.
    @Test func theSystemsBookmarks() throws {
        let file = tempDir().appending(path: "a.flac")
        try Data([1, 2, 3]).write(to: file)
        let path = file.path(percentEncoded: false)
        let saved = try #require(Bookmarker.system.make(path))
        let opened = try #require(Bookmarker.system.open(saved))
        #expect(URL(filePath: opened.path).resolvingSymlinksInPath() == file.resolvingSymlinksInPath())
        Bookmarker.system.close(opened.url)
    }
    #endif
}

/// The player keeps the bookmarks with the place and opens them at the next start.
@MainActor
@Suite struct HandedOverMusicResumeTests {
    private let paths = ["/ext/Album/1.flac", "/ext/Album/2.flac"]

    private func start(_ fake: FakeBookmarks, dir: URL) async -> PlayerStore {
        let backend = FakeBackend(scene: .none, platform: .iPhone)
        let store = PlayerStore(api: PlayerApi(backend: backend), settings: UiSettings(values: [:]), platform: .iPhone, resume: ResumeStore(dir: dir), access: FileAccess(fake.bookmarker))
        await store.load().value
        return store
    }

    @Test func theBookmarkComesBackWithThePlace() async {
        let dir = tempDir()
        let fake = FakeBookmarks()
        ResumeStore(dir: dir).saveNow(SavedPlace(paths: paths, index: 1, position: 20, savedAt: 1000, bookmarks: ["/ext/Album": "bm:/ext/Album"]))
        let store = await start(fake, dir: dir)
        #expect(fake.opened == ["/ext/Album"])
        #expect(store.queue == paths)
        #expect(store.waiting != nil)
        store.keepNow()
        #expect(ResumeStore(dir: dir).load()?.bookmarks == ["/ext/Album": "bm:/ext/Album"])
        // The queue cleared: the access goes, and so does the place.
        store.clearQueue()
        #expect(fake.closed == ["/ext/Album"])
        store.keepNow()
        #expect(ResumeStore(dir: dir).load() == nil)
    }

    /// A folder renamed since: the entries are found in it.
    @Test func aMovedFolderIsFollowed() async {
        let dir = tempDir()
        let fake = FakeBookmarks()
        fake.moves = ["/ext/Album": "/ext/Renamed"]
        ResumeStore(dir: dir).saveNow(SavedPlace(paths: paths, index: 0, savedAt: 1000, bookmarks: ["/ext/Album": "bm:/ext/Album"]))
        let store = await start(fake, dir: dir)
        #expect(store.queue == ["/ext/Renamed/1.flac", "/ext/Renamed/2.flac"])
    }

    /// A bookmark that doesn't open (a disk not there): its entries aren't taken for gone.
    @Test func unreachableEntriesStay() async {
        let dir = tempDir()
        let fake = FakeBookmarks()
        fake.moves = ["/ext/Album": String?.none]
        ResumeStore(dir: dir).saveNow(SavedPlace(paths: paths + ["/elsewhere/gone.flac"], index: 0, savedAt: 1000, bookmarks: ["/ext/Album": "bm:/ext/Album"]))
        let store = await start(fake, dir: dir)
        await store.dropGoneEntries(known: [])
        #expect(store.queue == paths)
        store.keepNow()
        #expect(ResumeStore(dir: dir).load()?.bookmarks == ["/ext/Album": "bm:/ext/Album"])
    }
}
