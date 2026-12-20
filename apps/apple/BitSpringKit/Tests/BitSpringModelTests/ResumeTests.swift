// Where listening stopped: the files it is kept in (whole, then the position alone; a file that
// can't be read set aside), the rules for what is kept and what comes back (Android's
// ResumeTest.kt), and the player waiting to resume on the stand-in core: shown paused at the
// place, nothing opened until Play.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

private func tempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "resume-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func place(index: Int = 1, position: Double = 42, savedAt: Int64 = 1000) -> SavedPlace {
    SavedPlace(
        paths: ["/m/a.flac", "/m/b.flac", "qobuz:track:7", "/m/c.cue#cue:2-"],
        straight: [0, 1, 2, 3],
        nextPlace: 4,
        index: index,
        position: position,
        duration: 300,
        savedAt: savedAt,
        labels: ["qobuz:track:7": SavedLabel(title: "Streamed", artist: "Someone"), "/m/c.cue#cue:2-": SavedLabel(title: "Second")],
        album: "An Album",
        cover: "https://example.com/c.jpg"
    )
}

@Suite struct ResumeStoreTests {
    @Test func roundTrip() {
        let dir = tempDir()
        let store = ResumeStore(dir: dir)
        let saved = place()
        store.save(saved)
        store.flush()
        #expect(ResumeStore(dir: dir).load() == saved)
    }

    /// The same queue and entry again: only the small position file is written, and the place
    /// read back has the new position.
    @Test func positionOnlyWrite() throws {
        let dir = tempDir()
        let store = ResumeStore(dir: dir)
        store.save(place())
        store.flush()
        let whole = dir.appending(path: ResumeStore.fileName)
        let before = try Data(contentsOf: whole)
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: ResumeStore.positionFileName).path))

        store.save(place(position: 97.5, savedAt: 2000))
        store.flush()
        #expect(try Data(contentsOf: whole) == before)
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: ResumeStore.positionFileName).path))
        let back = ResumeStore(dir: dir).load()
        #expect(back?.position == 97.5)
        #expect(back?.savedAt == 2000)
        #expect(back?.index == 1)

        // Another entry: the place is written whole again, the old position goes.
        store.save(place(index: 2, position: 5, savedAt: 3000))
        store.flush()
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: ResumeStore.positionFileName).path))
        #expect(ResumeStore(dir: dir).load()?.index == 2)
    }

    /// A bookmark renewed at the same path (it went stale) writes the place whole: the position
    /// file alone would leave the old grant in `resume.json` for the next start.
    @Test func aRenewedBookmarkIsWrittenWhole() {
        let dir = tempDir()
        let store = ResumeStore(dir: dir)
        var first = place()
        first.bookmarks = ["/ext/Album": "old"]
        store.save(first)
        store.flush()
        var renewed = place(position: 60, savedAt: 2000)
        renewed.bookmarks = ["/ext/Album": "fresh"]
        #expect(!ResumeStore.samePlace(first, renewed))
        store.save(renewed)
        store.flush()
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: ResumeStore.positionFileName).path))
        #expect(ResumeStore(dir: dir).load()?.bookmarks == ["/ext/Album": "fresh"])
        // As read back at the next start too: the stale one there, the fresh one written whole.
        let next = ResumeStore(dir: tempDir())
        next.saveNow(first)
        _ = next.load()
        next.saveNow(renewed)
        #expect(next.load()?.bookmarks == ["/ext/Album": "fresh"])
    }

    /// A position kept for another place (or another entry) doesn't count.
    @Test func aStrayPositionIsIgnored() {
        let p = place()
        #expect(withPosition(p, SavedPosition(of: 999, index: 1, position: 10, savedAt: 2000)).position == 42)
        #expect(withPosition(p, SavedPosition(of: 1000, index: 2, position: 10, savedAt: 2000)).position == 42)
        #expect(withPosition(p, SavedPosition(of: 1000, index: 1, position: 10, savedAt: 2000)).position == 10)
    }

    @Test func aCorruptFileIsSetAside() throws {
        let dir = tempDir()
        let whole = dir.appending(path: ResumeStore.fileName)
        try Data("{ not json".utf8).write(to: whole)
        let warnings = WarningLog()
        #expect(ResumeStore(dir: dir, warn: { warnings.add($0) }).load() == nil)
        #expect(!FileManager.default.fileExists(atPath: whole.path))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.contains { $0.hasPrefix("\(ResumeStore.fileName).bad-") })
        #expect(warnings.all.contains { $0.contains("kept as") })
        // And the next save starts afresh.
        let store = ResumeStore(dir: dir)
        store.save(place())
        store.flush()
        #expect(ResumeStore(dir: dir).load() == place())
    }

    @Test func nothingToResumeRemovesTheFiles() {
        let dir = tempDir()
        let store = ResumeStore(dir: dir)
        store.save(place())
        store.save(place(position: 50, savedAt: 2000))
        store.save(nil)
        store.flush()
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: ResumeStore.fileName).path))
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: ResumeStore.positionFileName).path))
        #expect(ResumeStore(dir: dir).load() == nil)
    }

    /// iOS gave the app's data folder another id (an update): the files are found in this one.
    @Test func filesFollowTheAppsFolder() {
        let old = "/var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555"
        let home = "/var/mobile/Containers/Data/Application/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        let place = SavedPlace(
            paths: ["\(old)/Documents/a.flac", "\(old)/Documents/b.cue#cue:2-", "\(old)/Documents/gone.flac", "qobuz:track:1", "/Users/x/c.flac"],
            index: 1,
            labels: ["\(old)/Documents/b.cue#cue:2-": SavedLabel(title: "B")]
        )
        let there: Set<String> = ["\(home)/Documents/a.flac", "\(home)/Documents/b.cue"]
        let moved = place.relocated(home: home) { there.contains($0) }
        #expect(moved.paths == ["\(home)/Documents/a.flac", "\(home)/Documents/b.cue#cue:2-", "\(old)/Documents/gone.flac", "qobuz:track:1", "/Users/x/c.flac"])
        #expect(moved.labels["\(home)/Documents/b.cue#cue:2-"]?.title == "B")
        #expect(moved.index == 1)
        // The Mac (a home that is no app data folder): as it was.
        #expect(place.relocated(home: "/Users/x") { _ in true } == place)
    }

    @Test func noFileNoPlace() {
        #expect(ResumeStore(dir: tempDir()).load() == nil)
    }

    /// A file of another version: missing keys take their defaults, nonsense is put right.
    @Test func checkedPutsAFileRight() throws {
        let json = #"{"paths": ["/a", "/b"], "index": 1, "position": -3, "straight": [5, 5]}"#
        let raw = try JSONDecoder().decode(SavedPlace.self, from: Data(json.utf8))
        let p = try #require(raw.checked())
        #expect(p.position == 0)
        #expect(p.straight == [0, 1])
        #expect(p.nextPlace == 2)
        #expect(SavedPlace(paths: ["/a"], index: 3).checked() == nil)
        #expect(SavedPlace(paths: []).checked() == nil)
        #expect(SavedPlace(paths: ["/a"], position: 500, duration: 200).checked()?.position == 200)
    }

    /// Times no track has (a damaged file: past Int.max, they'd trap where they are shown) are
    /// taken as unknown, the position as the start, read through the position file too.
    @Test func implausibleTimesAreLeftOut() throws {
        let p = try #require(SavedPlace(paths: ["/a"], position: 1e300, duration: 1e300).checked())
        #expect(p.position == 0)
        #expect(p.duration == 0)
        let q = try #require(SavedPlace(paths: ["/a"], position: 1e8, duration: 300).checked())
        #expect(q.position == 0)
        #expect(q.duration == 300)
        let r = try #require(SavedPlace(paths: ["/a"], position: 120, duration: .infinity).checked())
        #expect(r.position == 120)
        #expect(r.duration == 0)
        #expect(SavedPlace(paths: ["/a"], position: 9_000_000, duration: 9_500_000).checked()?.position == 9_000_000)
        #expect(Format.clock(p.position) == "0:00")

        let dir = tempDir()
        let store = ResumeStore(dir: dir)
        store.saveNow(place())
        store.saveNow(place(position: 5e18, savedAt: 2000))
        let back = try #require(ResumeStore(dir: dir).load())
        #expect(back.position == 0)
        #expect(back.duration == 300)
    }
}

private final class WarningLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.withLock { items.append(s) } }
    var all: [String] { lock.withLock { items } }
}

@Suite struct ResumeRuleTests {
    private func queue(_ paths: [String], at index: Int) -> QueueState {
        var q = QueueState().replacing(with: paths)
        q.index = index
        return q
    }

    @Test func whatIsKept() {
        let q = queue(["/a", "/b", "/c"], at: 1)
        #expect(spotToKeep(QueueState(), waiting: nil, loaded: "/b", ended: false, position: 3, duration: 9) == nil)
        #expect(spotToKeep(q, waiting: Waiting(position: 12, duration: 40), loaded: nil, ended: false, position: 0, duration: 0) == Spot(index: 1, position: 12, duration: 40))
        #expect(spotToKeep(q, waiting: nil, loaded: "/b", ended: false, position: 33, duration: 200) == Spot(index: 1, position: 33, duration: 200))
        #expect(spotToKeep(q, waiting: nil, loaded: nil, ended: true, position: 33, duration: 200) == Spot(index: 0, position: 0, duration: 0))
        #expect(spotToKeep(q, waiting: nil, loaded: nil, ended: false, position: 33, duration: 200) == Spot(index: 1, position: 0, duration: 0))
        #expect(spotToKeep(queue(["/a"], at: -1), waiting: nil, loaded: nil, ended: false, position: 0, duration: 0) == Spot(index: 0, position: 0, duration: 0))
    }

    @Test func goneEntriesLeaveQuietly() {
        let q = queue(["/a", "/b", "/c", "/d"], at: 1)
        let w = Waiting(position: 30)
        // Nothing gone.
        #expect(dropGone(q, waiting: w) { _ in true } == Kept(queue: q, waiting: w))
        // Another entry gone: the one waited at stays it, at its place.
        let k1 = dropGone(q, waiting: w) { $0 != "/a" }
        #expect(k1?.queue.paths == ["/b", "/c", "/d"])
        #expect(k1?.queue.index == 0)
        #expect(k1?.waiting == w)
        // The one waited at gone: the next one still there, from its start.
        let k2 = dropGone(q, waiting: w) { $0 != "/b" && $0 != "/c" }
        #expect(k2?.queue.paths == ["/a", "/d"])
        #expect(k2?.queue.index == 1)
        #expect(k2?.queue.straight == [0, 3])
        #expect(k2?.waiting == .start)
        // None after it: the queue's first.
        let k3 = dropGone(queue(["/a", "/b"], at: 1), waiting: w) { $0 == "/a" }
        #expect(k3?.queue.index == 0)
        // All gone.
        #expect(dropGone(q, waiting: w) { _ in false } == nil)
    }

    @Test func whatIsStillThere() {
        let known: Set<String> = ["/lib/a.flac"]
        #expect(stillThere("/lib/a.flac", known: known, signedIn: []) { _ in false })
        #expect(!stillThere("/lib/b.flac", known: known, signedIn: []) { _ in false })
        #expect(stillThere("/x/b.flac", known: known, signedIn: []) { $0 == "/x/b.flac" })
        // A CUE track is there when its image file is.
        #expect(stillThere("/x/c.flac#cue:3-", known: known, signedIn: []) { $0 == "/x/c.flac" })
        // A track in an archive is there when the archive is.
        #expect(stillThere("/x/Album.zip/CD1/1.flac#cue:3-", known: known, signedIn: []) { $0 == "/x/Album.zip" })
        #expect(stillThere("/x/Old.RAR/1.flac", known: known, signedIn: []) { $0 == "/x/Old.RAR" })
        #expect(!stillThere("/x/Album.zip/1.flac", known: known, signedIn: []) { $0 == "/x/Other.zip" })
        #expect(Format.archivesOf("/a/Box.zip/CD.rar/1.flac") == ["/a/Box.zip", "/a/Box.zip/CD.rar"])
        #expect(Format.archivesOf("/a/Box.zipped/1.flac").isEmpty)
        // A service's track: only while signed in to it.
        #expect(stillThere("qobuz:track:1", known: known, signedIn: ["qobuz"]) { _ in false })
        #expect(!stillThere("tidal:track:1", known: known, signedIn: ["qobuz"]) { _ in true })
    }

    @Test func keysWhileWaiting() {
        let q = queue(["/a", "/b", "/c"], at: 1)
        #expect(waitingPlay(q, Waiting(position: 12)) == WaitingMove(index: 1, at: 12))
        #expect(waitingNext(q, repeatMode: "off") == WaitingMove(index: 2, at: 0))
        #expect(waitingNext(queue(["/a", "/b"], at: 1), repeatMode: "off") == nil)
        #expect(waitingNext(queue(["/a", "/b"], at: 1), repeatMode: "all") == WaitingMove(index: 0, at: 0))
        #expect(waitingPrevious(q, repeatMode: "off") == WaitingMove(index: 0, at: 0))
        #expect(waitingPrevious(queue(["/a", "/b"], at: 0), repeatMode: "off") == WaitingMove(index: nil, at: 0))
        #expect(waitingPrevious(queue(["/a", "/b"], at: 0), repeatMode: "all") == WaitingMove(index: 1, at: 0))
        #expect(Waiting(position: 5, duration: 100).seek(500) == Waiting(position: 100, duration: 100))
        #expect(Waiting(position: 5).seek(-3).position == 0)
    }

    @Test func removingTheEntryWaitedAt() {
        let (rest, _) = queue(["/a", "/b", "/c"], at: 1).removing(at: 1)
        #expect(waitingAfterRemoval(rest, removed: 1)?.index == 1)
        let (last, _) = queue(["/a", "/b"], at: 1).removing(at: 1)
        #expect(waitingAfterRemoval(last, removed: 1)?.index == 0)
        let (none, _) = queue(["/a"], at: 0).removing(at: 0)
        #expect(waitingAfterRemoval(none, removed: 0) == nil)
    }
}

/// The player on the stand-in core, started with a place kept: it waits to resume.
@MainActor
@Suite struct WaitingToResumeTests {
    private func start(index: Int = 1, position: Double = 42) async -> (PlayerStore, FakeBackend, ResumeStore, [String]) {
        let paths = FakeBackend(scene: .bitPerfect, platform: .iPhone).sampleQueue
        let dir = tempDir()
        let resume = ResumeStore(dir: dir)
        resume.save(SavedPlace(paths: paths, straight: Array(paths.indices), nextPlace: paths.count, index: index, position: position, savedAt: 1000))
        resume.flush()
        // (Nothing plays in the `none` scene: the start comes back to the place.)
        let backend = FakeBackend(scene: .none, platform: .iPhone)
        let store = PlayerStore(api: PlayerApi(backend: backend), settings: UiSettings(values: [:]), platform: .iPhone, resume: ResumeStore(dir: dir))
        await store.load().value
        return (store, backend, ResumeStore(dir: dir), paths)
    }

    @Test func comesBackPausedAtThePlace() async {
        let (store, backend, _, paths) = await start()
        #expect(store.waiting != nil)
        #expect(store.queue == paths)
        #expect(store.index == 1)
        #expect(store.now?.path == paths[1])
        #expect(store.now?.title == "II. Adagio")
        #expect(store.position() == 42)
        #expect(!store.playing)
        #expect(!store.status.active)
        #expect(store.signal == .none)
        #expect(backend.playFileCalls == 0)
    }

    @Test func playStartsAtThePlace() async {
        let (store, backend, _, paths) = await start()
        await store.togglePause().value
        #expect(backend.playFileCalls == 1)
        #expect(store.waiting == nil)
        #expect(store.playing)
        #expect(store.now?.path == paths[1])
        #expect(store.position() >= 42 && store.position() < 44)
    }

    @Test func seekingWhileWaitingMovesThePlaceOnly() async {
        let (store, backend, _, _) = await start()
        await store.seek(100).value
        #expect(store.position() == 100)
        #expect(backend.playFileCalls == 0)
        // Previous at the queue's second entry: the first, from its start, playing.
        await store.previous().value
        #expect(store.index == 0)
        #expect(store.waiting == nil)
        #expect(backend.playFileCalls == 1)
    }

    @Test func nextWhileWaitingPlaysTheNextFromItsStart() async {
        let (store, backend, _, paths) = await start()
        await store.next().value
        #expect(store.index == 2)
        #expect(store.now?.path == paths[2])
        #expect(store.position() < 2)
        #expect(backend.playFileCalls == 1)
    }

    /// The place is kept as it changes: the next start finds the new one.
    @Test func thePlaceIsKept() async {
        let (store, _, resume, _) = await start()
        await store.seek(120).value
        store.keepNow()
        #expect(resume.load()?.position == 120)
        await store.next().value
        // (The poll the start set off may answer from before the seek: a look after it.)
        try? await Task.sleep(for: .milliseconds(100))
        await store.seek(30).value
        await store.refresh()
        store.keepNow()
        let kept = resume.load()
        #expect(kept?.index == 2)
        #expect(kept.map { $0.position >= 30 && $0.position < 32 } == true, "\(String(describing: kept))")
    }

    /// Entries whose files are gone leave the queue once the library has been looked at; the
    /// entry waited at gone, the next one waits from its start.
    @Test func goneEntriesLeave() async {
        let (store, _, _, paths) = await start()
        // (The stand-in's paths are no files: the library's list is all that keeps them.)
        await store.dropGoneEntries(known: Set(paths).subtracting([paths[1]]))
        #expect(store.queue == paths.filter { $0 != paths[1] })
        #expect(store.index == 1)
        #expect(store.now?.path == paths[2])
        #expect(store.position() == 0)
        await store.dropGoneEntries(known: [])
        #expect(store.queue.isEmpty)
        #expect(store.now == nil)
        #expect(store.waiting == nil)
    }

    /// Something added while waiting waits behind the track; clearing the queue forgets the place.
    @Test func addingAndClearing() async {
        let (store, backend, resume, paths) = await start()
        await store.enqueue([paths[0]]).value
        #expect(store.queue.count == paths.count + 1)
        #expect(backend.playFileCalls == 0)
        #expect(store.waiting != nil)
        store.clearQueue()
        #expect(store.waiting == nil)
        #expect(store.now == nil)
        store.keepNow()
        #expect(resume.load() == nil)
    }

    /// The track waited at taken out of the queue: the next one waits in its place.
    @Test func removingTheTrackWaitedAt() async {
        let (store, backend, _, paths) = await start()
        store.remove(at: 1)
        #expect(store.index == 1)
        #expect(store.now?.path == paths[2])
        #expect(store.position() == 0)
        #expect(backend.playFileCalls == 0)
    }
}

/// What a review of the first version found: a place saved against the wrong track, a position
/// run on through a stalled stream, streamed entries dropped when the services couldn't be
/// asked, a damaged file's numbers.
@Suite struct ResumeEdgeTests {
    private func queue(_ paths: [String], at index: Int) -> QueueState {
        var q = QueueState().replacing(with: paths)
        q.index = index
        return q
    }

    /// B didn't open: the core still has A loaded; B is kept from its own start, not at A's
    /// place.
    @Test func aTrackThatDidntStartIsKeptFromItsStart() {
        let q = queue(["/a", "/b"], at: 1)
        #expect(spotToKeep(q, waiting: nil, loaded: "/a", ended: false, position: 95, duration: 200) == Spot(index: 1, position: 0, duration: 0))
    }

    @Test func servicesThatCouldntBeAskedKeepTheirTracks() {
        #expect(stillThere("qobuz:track:1", known: [], signedIn: nil) { _ in false })
        #expect(!stillThere("qobuz:track:1", known: [], signedIn: []) { _ in true })
    }

    @Test func filesWhoseAccessDidntComeBackStay() {
        #expect(stillThere("/ext/Album/1.flac", known: [], signedIn: [], unreachable: ["/ext/Album"]) { _ in false })
        #expect(stillThere("/ext/Album/i.flac#cue:2-", known: [], signedIn: [], unreachable: ["/ext/Album/i.flac"]) { _ in false })
        #expect(!stillThere("/ext/Album 2/1.flac", known: [], signedIn: [], unreachable: ["/ext/Album"]) { _ in false })
    }

    /// Numbers too big to add to: the same order, counted again from 0 (no trap).
    @Test func hugePlacesAreCountedAgain() throws {
        let json = #"{"paths": ["/a", "/b", "/c"], "index": 0, "straight": [9223372036854775807, 3, 7], "nextPlace": 9223372036854775807}"#
        let p = try #require(try JSONDecoder().decode(SavedPlace.self, from: Data(json.utf8)).checked())
        #expect(p.straight == [2, 0, 1])
        #expect(p.nextPlace == 3)
        // The queue grows from there.
        #expect(p.queue.appending(["/d"]).straight == [2, 0, 1, 3])
        let next = try #require(SavedPlace(paths: ["/a", "/b"], straight: [1, 0], nextPlace: .max).checked())
        #expect(next.straight == [1, 0])
        #expect(next.nextPlace == 2)
        // Sane numbers stay as they were.
        #expect(SavedPlace(paths: ["/a", "/b"], straight: [10, 4], nextPlace: 12).checked()?.straight == [10, 4])
        #expect(SavedPlace(paths: ["/a", "/b"], straight: [10, 4], nextPlace: 12).checked()?.nextPlace == 12)
    }
}

/// The same, on the player.
@MainActor
@Suite struct ResumeEdgePlayerTests {
    private func player() async -> (PlayerStore, FakeBackend, URL, [String]) {
        let paths = FakeBackend(scene: .bitPerfect, platform: .iPhone).sampleQueue
        let dir = tempDir()
        let backend = FakeBackend(scene: .none, platform: .iPhone)
        backend.quick = true
        let store = PlayerStore(api: PlayerApi(backend: backend), settings: UiSettings(values: [:]), platform: .iPhone, resume: ResumeStore(dir: dir))
        await store.load().value
        return (store, backend, dir, paths)
    }

    /// A plays, B fails to open: B is kept from its start, not at A's place.
    @Test func aFailedStartKeepsTheNewEntryFromItsStart() async {
        let (store, _, dir, paths) = await player()
        await store.playPaths([paths[0], "/m/broken.flac"], start: 0).value
        await store.seek(95).value
        await store.playIndex(1).value
        #expect(store.index == 1)
        #expect(store.error != nil)
        store.keepNow()
        let kept = ResumeStore(dir: dir).load()
        #expect(kept?.index == 1)
        #expect(kept?.position == 0)
    }

    /// A stream stalls: the core buffers, its position stands still, and so does the one kept,
    /// whether the last poll was a moment ago or long before (the app out of sight).
    @Test func aStalledStreamIsntCountedAsHeard() async throws {
        let (store, backend, dir, paths) = await player()
        await store.playPaths(paths, start: 0).value
        await store.seek(50).value
        await store.refresh()
        // Stalled after the last poll: the position kept is the core's, read again.
        backend.stall()
        try await Task.sleep(for: .milliseconds(400))
        #expect(store.position() > 50.3)
        await store.keepGoingAway().value
        let kept = try #require(ResumeStore(dir: dir).load())
        #expect(kept.position >= 50 && kept.position < 50.2, "\(kept.position)")
        // Seen buffering: the position doesn't run on between polls either.
        let at = store.position()
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.position() == at)
        store.keepNow()
        #expect(ResumeStore(dir: dir).load()?.position == at)
    }

    /// The services couldn't be asked: the streamed entries stay.
    @Test func streamedEntriesStayWhenTheServicesCantBeAsked() async {
        let dir = tempDir()
        let paths = ["/m/a.flac", "tidal:track:7", "/m/b.flac"]
        ResumeStore(dir: dir).saveNow(SavedPlace(paths: paths, index: 0, savedAt: 1000))
        let backend = FakeBackend(scene: .none, platform: .mac)
        backend.refuse("streaming_status")
        let store = PlayerStore(api: PlayerApi(backend: backend), settings: UiSettings(values: [:]), platform: .mac, resume: ResumeStore(dir: dir))
        await store.load().value
        await store.dropGoneEntries(known: ["/m/a.flac", "/m/b.flac"])
        #expect(store.queue == paths)
        // Asked, and signed out of TIDAL: it goes.
        backend.refuse("streaming_status", false)
        await store.dropGoneEntries(known: ["/m/a.flac", "/m/b.flac"])
        #expect(store.queue == ["/m/a.flac", "/m/b.flac"])
    }
}
