// The library's tabs as the listener sets them (Android's LibTabsTest.kt, case for case), and the
// section the library is on as they change.

import Foundation
import Testing

@testable import BitSpringModel

@Suite struct LibTabsTests {
    private func shown(_ tabs: [LibTab]) -> [LibView] { tabs.filter(\.shown).map(\.view) }

    @Test func nothingSetIsEveryTabInTheAppsOrder() {
        #expect(shown(libTabs([])) == LibView.allCases)
        #expect(libTabs([]).stored == LibView.allCases.map(\.rawValue))
    }

    @Test func theStoredOrderAndHiddenTabsComeBack() {
        let stored = ["folders", "albums", "-artists", "tracks", "-genres", "playlists"]
        let tabs = libTabs(stored)
        #expect(tabs.map(\.view) == [.folders, .albums, .artists, .tracks, .genres, .playlists])
        #expect(shown(tabs) == [.folders, .albums, .tracks, .playlists])
        #expect(tabs.stored == stored)
    }

    @Test func aListFromAnotherVersionStillGivesEveryTabOnce() {
        // A name no longer known goes, a repeat counts where it is first, a view not named joins at the end.
        let tabs = libTabs(["folders", "radio", "-folders", "albums"])
        #expect(tabs.map(\.view) == [.folders, .albums, .artists, .tracks, .genres, .playlists])
        #expect(shown(tabs) == tabs.map(\.view))
        // All hidden: the first shows.
        #expect(shown(libTabs(["-genres"] + LibView.allCases.map { "-\($0.rawValue)" })) == [.genres])
    }

    @Test func theLastTabShownStays() {
        var tabs = libTabs(LibView.allCases.filter { $0 != .albums }.map { "-\($0.rawValue)" })
        #expect(shown(tabs) == [.albums])
        tabs = tabs.showing(.albums, false)
        #expect(shown(tabs) == [.albums])
        tabs = tabs.showing(.folders, true).showing(.albums, false)
        #expect(shown(tabs) == [.folders])
    }

    @Test func aTabMovesWithinTheList() {
        let tabs = libTabs([])
        #expect(tabs.moving(.tracks, by: -1).map(\.view) == [.albums, .tracks, .artists, .genres, .folders, .playlists])
        #expect(tabs.moving(.albums, by: 1).map(\.view) == [.artists, .albums, .tracks, .genres, .folders, .playlists])
        #expect(tabs.moving(.albums, by: 5).map(\.view).last == .albums)
        // At either end it stays.
        #expect(tabs.moving(.albums, by: -1) == tabs)
        #expect(tabs.moving(.playlists, by: 1) == tabs)
    }

    @Test func aHiddenSectionOpenShowsItsTabWhereItStands() {
        let tabs = libTabs(["albums", "-artists", "folders", "-tracks", "genres", "playlists"])
        #expect(tabs.row(current: .folders) == [.albums, .folders, .genres, .playlists])
        #expect(tabs.row(current: .artists) == [.albums, .artists, .folders, .genres, .playlists])
    }

    @MainActor
    @Test func theLibraryOpensOnATabOfTheRow() async throws {
        let settings = UiSettings(values: ["lib.tabs": .array([.string("folders"), .string("-albums"), .string("-artists")]), "lib.view": .string("albums")])
        let (store, _) = try await makeLibrary(settings: settings)
        #expect(store.view == .folders, "the one kept is hidden: the first shown")
        store.view = .genres
        #expect(settings.string("lib.view", "") == "genres")
        // A hidden section reached from an album: open, on the row, and not where the next launch opens.
        store.showArtist("Ada Kerr")
        #expect(store.view == .artists)
        #expect(store.tabRow.contains(.artists))
        #expect(settings.string("lib.view", "") == "genres")
        // It stays open while other tabs are changed.
        store.move(tab: .genres, by: -1)
        store.show(tab: .tracks, false)
        #expect(store.view == .artists)
        store.view = .genres
        #expect(!store.tabRow.contains(.artists))
        // The tab of the section open hidden: the first shown.
        store.show(tab: .genres, false)
        #expect(store.view == store.tabRow.first)
        #expect(store.view != .genres)
        store.resetTabs()
        #expect(store.tabRow == LibView.allCases)
        // The tabs put in order, and none picked yet.
        let (fresh, _) = try await makeLibrary(settings: UiSettings(values: ["lib.tabs": .array([.string("folders"), .string("albums")])]))
        #expect(fresh.view == .folders)
    }
}
