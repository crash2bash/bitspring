// The playlists on the stand-in core, as Playlists.svelte, PlaylistPicker.svelte,
// AddToPlaylist.svelte and SmartEditor.svelte work them; the smart rules against the core's own
// JSON; the editing helpers.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

@MainActor
func makePlaylists(_ scene: DemoScene = .none) async -> (PlaylistStore, PlayerStore, FakeBackend) {
    let (player, backend) = await makeStore(scene)
    let store = PlaylistStore(api: PlayerApi(backend: backend), player: player)
    await store.refresh()
    return (store, player, backend)
}

@MainActor
@Suite struct PlaylistStoreTests {
    @Test func listsTheDemosPlaylists() async {
        let (store, _, _) = await makePlaylists()
        #expect(store.loaded)
        #expect(Set(store.lists.map(\.name)) == ["Late night", "Hi-res jazz", "Road trip"])
        let late = store.lists.first { $0.name == "Late night" }
        #expect(late?.count == 8)
        #expect(late?.smart == false)
        // A smart one counts what its rules pick: the hi-res jazz of the library.
        let smart = store.lists.first { $0.smart }
        #expect(smart?.name == "Hi-res jazz")
        #expect(smart?.count == 8)
    }

    @Test func aMissingFileIsMarkedAndSkippedWhenPlaying() async {
        let (store, player, _) = await makePlaylists()
        store.openId = "pl1"
        await store.detailSettled()
        let d = try! #require(store.detail)
        #expect(d.entries.count == 8)
        #expect(d.missing == 1)
        #expect(d.entries[5].title == "Moved Away")
        #expect(!d.entries[5].available)
        // Play from the missing one: the queue is what can play, from the next that can.
        await store.play(from: 5).value
        #expect(player.queue.count == 7)
        #expect(player.index == 5)
        #expect(player.now?.title == "Long Night")
        #expect(player.label(of: player.queue[0]) == "After Hours")
    }

    @Test func createRenameReorderRemoveUndoDelete() async {
        let (store, _, backend) = await makePlaylists()
        await store.create(name: "New playlist").value
        let id = try! #require(store.openId)
        #expect(store.renaming)
        #expect(store.newName == "New playlist")
        // A second one with the same name is numbered by the core.
        await store.create(name: "New playlist").value
        #expect(store.newName == "New playlist 2")
        store.openId = id
        store.newName = "  Sunday  "
        await store.rename().value
        #expect(store.lists.first { $0.id == id }?.name == "Sunday")

        // Tracks in, through the picker: an album's.
        let album = backend.library.albums.first { $0.title == "Small Hours" }!
        let entries = album.tracks.map { PlaylistEntry(track: backend.library.tracks[$0]) }
        store.pick(entries, title: album.title)
        try? await waitFor { store.pickLists != nil }
        let sunday = try! #require(store.pickLists?.first { $0.id == id })
        await store.pickInto(sunday).value
        #expect(store.picking == nil)
        #expect(store.said == .added("Sunday"))
        store.openId = id
        await store.detailSettled()
        #expect(store.detail?.entries.map(\.title) == ["Blue Lamp", "Midnight Ferry", "Small Hours", "Paper Moon Hotel", "Last Call"])

        // The same album again: nothing new goes in.
        store.pick(entries, title: album.title)
        try? await waitFor { store.pickLists != nil }
        await store.pickInto(store.pickLists!.first { $0.id == id }!).value
        #expect(store.said == .alreadyIn("Sunday"))

        // Dragged: the last to the top.
        await store.move(from: [4], to: 0).value
        #expect(store.detail?.entries.first?.title == "Last Call")
        await store.detailSettled()
        #expect(store.detail?.entries.map(\.title) == ["Last Call", "Blue Lamp", "Midnight Ferry", "Small Hours", "Paper Moon Hotel"])

        // Taken out, then put back where it was.
        await store.remove(at: 2).value
        #expect(store.undo?.entry.title == "Midnight Ferry")
        #expect(store.detail?.entries.count == 4)
        await store.putBack().value
        await store.detailSettled()
        #expect(store.detail?.entries.map(\.title) == ["Last Call", "Blue Lamp", "Midnight Ferry", "Small Hours", "Paper Moon Hotel"])
        #expect(store.undo == nil)

        // Delete asks once.
        await store.delete().value
        #expect(store.confirmDelete)
        #expect(store.lists.contains { $0.id == id })
        await store.delete().value
        #expect(store.openId == nil)
        #expect(!store.lists.contains { $0.id == id })
    }

    @Test func thePickersTicksFollowTheTrack() async {
        let (store, _, backend) = await makePlaylists()
        let track = backend.library.tracks.first { $0.title == "Blue Lamp" }!
        store.pick([PlaylistEntry(track: track)], title: track.title)
        try? await waitFor { store.pickLists != nil }
        // Not smart ones; the track is in "Late night".
        #expect(store.pickLists?.map(\.name).sorted() == ["Late night", "Road trip"])
        let late = store.pickLists!.first { $0.name == "Late night" }!
        let road = store.pickLists!.first { $0.name == "Road trip" }!
        #expect(store.holds(late))
        #expect(!store.holds(road))
        // A search over the names.
        store.pickQuery = "road"
        #expect(store.pickShown.map(\.name) == ["Road trip"])
        // Its tick takes it out again.
        await store.pickInto(late).value
        #expect(store.said == .removedFrom("Late night"))
        store.pick([PlaylistEntry(track: track)], title: track.title)
        try? await waitFor { store.pickLists != nil }
        #expect(!store.holds(store.pickLists!.first { $0.name == "Late night" }!))
        // A new playlist made of it, named as typed.
        store.pickNaming = true
        store.pickName = "Lamps"
        await store.pickCreate(defaultName: "New playlist").value
        #expect(store.said == .created("Lamps"))
        #expect(store.lists.first { $0.name == "Lamps" }?.count == 1)
    }

    @Test func aSmartPlaylistFollowsTheStars() async {
        let (store, player, backend) = await makePlaylists()
        let rules = SmartRules(matchAll: true, rules: [SmartRule(field: "rating", op: "greater", value: "3"), SmartRule(field: "genre", op: "is", value: "jazz")], sort: "rating")
        store.smartEdit = SmartDraft(id: nil, name: "Starred jazz", rules: rules)
        await store.saveSmart(defaultName: "Smart playlist").value
        await store.detailSettled()
        #expect(store.detail?.name == "Starred jazz")
        #expect(store.detail?.entries.isEmpty == true)
        // Four stars on a jazz track: it shows once the core has the mark.
        let blue = backend.library.tracks.first { $0.title == "Blue Lamp" }!
        await player.marks.setRating(blue.path, 4).value
        await store.refresh()
        #expect(store.detail?.entries.map(\.title) == ["Blue Lamp"])
        await player.marks.setRating(blue.path, 2).value
        await store.refresh()
        #expect(store.detail?.entries.isEmpty == true)
        // Its rules come back as they were saved.
        #expect(store.detail?.smart == rules)
    }

    @Test func exportThenImportGivesTheSamePlaylist() async throws {
        let (store, _, _) = await makePlaylists()
        store.openId = "pl1"
        await store.detailSettled()
        let before = try #require(store.detail)
        let folder = FileManager.default.temporaryDirectory.appending(path: "playlist-test-\(UUID().uuidString)")
        let file = try await store.exportFile(.m3u8, into: folder)
        #expect(file.lastPathComponent == "Late night.m3u8")
        await store.importFiles([file.path(percentEncoded: false)])
        #expect(store.report?.first?.total == 8)
        #expect(store.report?.first?.found == 7)
        #expect(store.report?.first?.missing == ["Ada Kerr – Moved Away"])
        let after = try #require(store.detail)
        #expect(after.name == "Late night 2")
        #expect(after.entries.map(\.title) == before.entries.map(\.title))
        #expect(after.entries.map(\.available) == before.entries.map(\.available))
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func pastedText() async {
        let (store, _, _) = await makePlaylists()
        store.pasteText = "Ada Kerr — Blue Lamp\nNobody - Nothing"
        store.pasting = true
        await store.importText(defaultName: "Imported playlist")
        #expect(!store.pasting)
        #expect(store.report?.first?.name == "Imported playlist")
        #expect(store.report?.first?.found == 1)
        #expect(store.detail?.entries.map(\.available) == [true, false])
        // Nothing in it: the core's refusal.
        store.pasteText = "   "
        await store.importText(defaultName: "x")
        #expect(store.error?.code == "playlistNoTracks")
    }
}

@Suite struct PlaylistModelTests {
    /// The rules as smart.rs writes them read back and written again the same, key for key
    /// (`limit` null included, as serde writes `None`).
    @Test func smartRulesRoundTripTheCoresJSON() throws {
        let core = #"{"matchAll":true,"rules":[{"field":"albumArtist","op":"notContains","value":"various"},{"field":"albumFavorite","op":"isTrue","value":""},{"field":"rating","op":"greater","value":"3"}],"sort":"favorited","limit":null}"#
        let rules = try JSONDecoder().decode(SmartRules.self, from: Data(core.utf8))
        #expect(rules.rules.count == 3)
        #expect(rules.limit == nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let again = String(decoding: try encoder.encode(rules), as: UTF8.self)
        let canonical = String(decoding: try encoder.encode(try JSONDecoder().decode(JSONValue.self, from: Data(core.utf8))), as: UTF8.self)
        #expect(again == canonical)
        // With a limit, and a field this app doesn't know (a newer core's): kept as it is.
        let newer = #"{"matchAll":false,"rules":[{"field":"composer","op":"contains","value":"bach"}],"sort":"random","limit":25}"#
        let n = try JSONDecoder().decode(SmartRules.self, from: Data(newer.utf8))
        #expect(n.limit == 25)
        #expect(String(decoding: try encoder.encode(n), as: UTF8.self) == String(decoding: try encoder.encode(try JSONDecoder().decode(JSONValue.self, from: Data(newer.utf8))), as: UTF8.self))
        #expect(Smart.kind(of: "composer") == .text)
        // smart.rs's defaults: a rule without a value, rules without a sort or a limit.
        let bare = try JSONDecoder().decode(SmartRules.self, from: Data(#"{"matchAll":true,"rules":[{"field":"hiRes","op":"isTrue"}]}"#.utf8))
        #expect(bare.sort == "album")
        #expect(bare.limit == nil)
        #expect(bare.rules[0].value == "")
    }

    @Test func aFieldPickedTakesConditionsAndValuesThatFit() {
        let r = SmartRule(field: "genre", op: "notContains", value: "jazz")
        #expect(Smart.withField(r, "artist") == SmartRule(field: "artist", op: "notContains", value: "jazz"))
        #expect(Smart.withField(r, "year") == SmartRule(field: "year", op: "is", value: "jazz"))
        #expect(Smart.withField(r, "added") == SmartRule(field: "added", op: "withinDays", value: "30"))
        #expect(Smart.withField(SmartRule(field: "added", op: "withinDays", value: "7"), "added").value == "7")
        #expect(Smart.withField(r, "hiRes") == SmartRule(field: "hiRes", op: "isTrue", value: ""))
        #expect(Smart.withField(r, "quality") == SmartRule(field: "quality", op: "is", value: "suspect"))
        // Stars start as "more than 3".
        #expect(Smart.withField(r, "rating") == SmartRule(field: "rating", op: "greater", value: "3"))
        #expect(Smart.withField(SmartRule(field: "year", op: "less", value: "4"), "rating") == SmartRule(field: "rating", op: "less", value: "4"))
        // The stars are offered where they are switched on, or used already.
        #expect(!Smart.fields(ratings: false, rules: [r]).contains("rating"))
        #expect(Smart.fields(ratings: false, rules: [SmartRule(field: "rating", op: "is", value: "5")]).contains("rating"))
        #expect(Smart.sorts(ratings: false, sort: "album") == ["album", "artist", "title", "year", "added", "duration", "favorited", "random"])
    }

    @Test func savedRulesLeaveOutEmptyValuesAndRoundTheLimit() {
        let rows = [SmartRule(field: "genre", op: "contains", value: "  "), SmartRule(field: "lossless", op: "isTrue"), SmartRule(field: "year", op: "less", value: "1970")]
        let saved = Smart.toSave(matchAll: false, rules: rows, sort: "year", limited: true, limit: 0.4)
        #expect(saved.rules.map(\.field) == ["lossless", "year"])
        #expect(saved.limit == 1)
        #expect(Smart.toSave(matchAll: true, rules: rows, sort: "year", limited: false, limit: 30).limit == nil)
        #expect(Smart.toSave(matchAll: true, rules: rows, sort: "year", limited: true, limit: nil).limit == 100)
        var draft = SmartDraft(id: nil, name: "x", rules: nil)
        #expect(draft.rows.map(\.rule) == [Smart.newRule])
        draft.limited = true
        draft.limit = " 25 "
        #expect(draft.rules.limit == 25)
    }

    @Test func editingHelpers() {
        let e = (0..<5).map { DetailEntry(PlaylistEntry(uri: "/m/\($0).flac", title: "T\($0)"), available: $0 != 1) }
        #expect(movedEntries(e, from: [4], to: 0).map(\.title) == ["T4", "T0", "T1", "T2", "T3"])
        #expect(movedEntries(e, from: [0], to: 5).map(\.title) == ["T1", "T2", "T3", "T4", "T0"])
        #expect(movedEntries(e, from: [1, 3], to: 0).map(\.title) == ["T1", "T3", "T0", "T2", "T4"])
        let (ok, start) = playableFrom(e, from: 1)
        #expect(ok.map(\.title) == ["T0", "T2", "T3", "T4"])
        #expect(start == 1)
        let removed = RemovedEntry(id: "p", at: 9, entry: PlaylistEntry(uri: nil, title: "Lost"))
        #expect(removed.putBack(into: e.map(\.entry)).last?.title == "Lost")
        // An entry as the core reads it: nulls where unknown, no ISRC unless there is one.
        let json = String(decoding: try! JSONEncoder().encode(PlaylistEntry(uri: nil, title: "A")), as: UTF8.self)
        #expect(json.contains(#""uri":null"#) && !json.contains("isrc"))
    }
}
