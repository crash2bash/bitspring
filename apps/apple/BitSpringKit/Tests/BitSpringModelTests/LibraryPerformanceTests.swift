// A big library (3,000 albums, 30,000 tracks) through the lists, timed: the sort keys made,
// the first grid, a search keystroke, a change of order; and on the store, from the core's
// answer to the first grid, how long the main actor was ever held. The numbers are printed
// (`swift test --filter LibraryPerformance`); the limits only catch something gone badly wrong.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

@MainActor
@Suite struct LibraryPerformanceTests {
    static let big = FakeLibrary.synthetic(albums: 3000, tracksPerAlbum: 10)

    private func ms(_ d: Duration) -> String {
        String(format: "%.1f ms", Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15)
    }

    @Test func listsOverABigLibrary() {
        let big = Self.big
        #expect(big.albums.count == 3000)
        #expect(big.tracks.count == 30000)
        let clock = ContinuousClock()
        let order = TextOrder(locale: Locale(identifier: "en"))
        var index = LibraryIndex.empty
        let made = clock.measure { index = LibraryIndex(albums: big.albums, tracks: big.tracks, order: order, unknownLabel: unknownArtist) }
        let marks = MarkSnapshot()
        var shelf: [LibraryIndex.AlbumRow] = []
        let grid = clock.measure { shelf = visibleAlbums(index, LibFilter(), .artist, marks: marks) }
        let groups = clock.measure { _ = groupAlbums(shelf, byGenre: false) }
        let keystroke = clock.measure { _ = visibleAlbums(index, LibFilter(term: "silver r"), .artist, marks: marks) }
        var found: [LibraryIndex.TrackRow] = []
        let trackKeystroke = clock.measure {
            found = sortTracks(visibleTracks(index, LibFilter(term: "silver r"), marks: marks), .artist, ascending: true, marks: marks)
        }
        let sortAll = clock.measure { _ = sortTracks(visibleTracks(index, LibFilter(), marks: marks), .title, ascending: true, marks: marks) }
        let albumSort = clock.measure { _ = visibleAlbums(index, LibFilter(), .title, marks: marks) }
        print("""
        Library of 3,000 albums / 30,000 tracks (this build's optimisation):
          sort keys made          \(ms(made))
          first grid (by artist)  \(ms(grid)), artist groups \(ms(groups))
          search keystroke        albums \(ms(keystroke)), tracks \(ms(trackKeystroke)) (\(found.count) found)
          change of order         tracks by title \(ms(sortAll)), albums by title \(ms(albumSort))
        """)
        #expect(shelf.count == 3000)
        #expect(made < .seconds(20))
        #expect(sortAll < .seconds(5))
    }

    @Test func theMainActorStaysFree() async throws {
        let clock = ContinuousClock()
        // (The stand-in and its library made first: that is the test's own work.)
        let backend = FakeBackend(scene: .none, platform: .iPhone, library: Self.big)
        let api = PlayerApi(backend: backend)
        let settings = UiSettings(values: [:])
        let player = PlayerStore(api: api, settings: settings)
        await player.load().value
        // A beat on the main actor every 2 ms: the longest gap between two is the longest the
        // main actor was held meanwhile (by the store, or by anything it waited for there).
        let beat = Task { @MainActor in
            var worst = Duration.zero
            var last = clock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2))
                let now = clock.now
                worst = max(worst, now - last - .milliseconds(2))
                last = now
            }
            return worst
        }
        let started = clock.now
        let store = LibraryStore(api: api, settings: settings, player: player, strings: english)
        store.load()
        try await store.refresh()
        await store.listsSettled()
        let firstGrid = clock.now - started
        #expect(store.shelf.count == 3000)
        let typed = clock.now
        store.query = "s"
        store.query = "si"
        store.query = "sil"
        store.query = "silver"
        await store.listsSettled()
        let search = clock.now - typed
        store.view = .tracks
        await store.listsSettled()
        let sorted = clock.now
        store.sortTracks(by: .title)
        await store.listsSettled()
        let sort = clock.now - sorted
        beat.cancel()
        let worst = await beat.value
        print("""
        Store over the big library: first grid \(ms(firstGrid)) (core's answer encoded, decoded, keys made), \
        four keystrokes \(ms(search)), tracks by title \(ms(sort)); the main actor held at most \(ms(worst))
        """)
        #expect(!store.shownTracks.isEmpty)
    }
}
