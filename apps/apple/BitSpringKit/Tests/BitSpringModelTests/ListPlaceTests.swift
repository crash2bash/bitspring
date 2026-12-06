// Where the library's lists were left: each keeps its own, and a new search, filter or order
// starts them at their top (as on Android); another section or a refresh of the library doesn't.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

@MainActor
@Suite struct ListPlaceTests {
    @Test func eachListKeepsItsOwnPlace() async throws {
        let (store, _) = try await makeLibrary()
        let albums = ListPlace.of(LibView.albums)
        let tracks = ListPlace.of(LibView.tracks)
        store.places[albums] = store.shelf[5].id
        store.places[tracks] = store.tracks[9].path
        #expect(ListPlace.of(LibraryRoute.artist("Clara Voss")) != ListPlace.of(LibraryRoute.genre("Clara Voss")))
        #expect(ListPlace.of(LibraryRoute.artist("Clara Voss")) != albums)

        let before = store.listsFromTop
        store.view = .tracks
        store.view = .albums
        try await store.refresh()
        #expect(store.places[albums] == store.shelf[5].id)
        #expect(store.places[tracks] == store.tracks[9].path)
        #expect(store.listsFromTop == before)
    }

    @Test func aNewSearchFilterOrOrderStartsAtTheTop() async throws {
        let (store, _) = try await makeLibrary()
        let key = ListPlace.of(LibView.albums)
        var seen = store.listsFromTop
        func startsOver(_ change: () -> Void) {
            store.places[key] = "somewhere"
            change()
            #expect(store.places[key] == nil)
            #expect(store.listsFromTop == seen + 1)
            seen = store.listsFromTop
        }
        startsOver { store.query = "cello" }
        startsOver { store.query = "" }
        startsOver { store.albumSort = .year }
        startsOver { store.hiResOnly = true }
        startsOver { store.favOnly = true }
        startsOver { store.sortTracks(by: .title) }
        // (The same search with a space more: the same lists.)
        store.places[key] = "kept"
        store.query = " "
        #expect(store.places[key] == "kept")
    }
}
