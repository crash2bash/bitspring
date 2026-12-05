// Lyrics' timing (Lyrics.svelte: which line is sung at a position, the position between two
// polls) and lookup on the stand-in core; the tag editor's fields (TagEditor.svelte) and its
// save, with the library and the player following.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

@Suite struct LyricsTimingTests {
    let timed = Lyrics(lines: [
        LyricsLine(time: 10, text: "One"),
        LyricsLine(time: 20, text: "Two"),
        LyricsLine(time: 30, text: ""),
        LyricsLine(time: 40, text: "Three"),
    ], synced: true, source: "sidecar")

    @Test func aLongIntroGetsABreakFirst() {
        let rows = LyricsTiming.rows(timed)
        #expect(rows.count == 5)
        #expect(rows[0] == LyricsLine(time: 0, text: ""))
        // A short intro doesn't.
        var quick = timed
        quick.lines[0].time = 3
        #expect(LyricsTiming.rows(quick).count == 4)
        // Untimed words are shown as they are.
        let plain = Lyrics(lines: [LyricsLine(time: nil, text: "a")], synced: false, source: "embedded")
        #expect(LyricsTiming.rows(plain) == plain.lines)
    }

    @Test func theLineSungAtAPosition() {
        let rows = timed.lines
        // Before the first: none.
        #expect(LyricsTiming.lineAt(rows, 0) == -1)
        #expect(LyricsTiming.lineAt(rows, 9.8) == -1)
        // A line lights a little before its time (the lead).
        #expect(LyricsTiming.lineAt(rows, 9.85) == 0)
        #expect(LyricsTiming.lineAt(rows, 10) == 0)
        #expect(LyricsTiming.lineAt(rows, 19.9) == 1)
        // The break is a line of its own.
        #expect(LyricsTiming.lineAt(rows, 35) == 2)
        // The last stays lit to the end, and past it.
        #expect(LyricsTiming.lineAt(rows, 40) == 3)
        #expect(LyricsTiming.lineAt(rows, 10_000) == 3)
        #expect(LyricsTiming.lineAt([], 5) == -1)
        // Untimed lines are never lit.
        #expect(LyricsTiming.lineAt([LyricsLine(time: nil, text: "x")], 5) == -1)
    }

    @Test func thePositionRunsOnBetweenPollsAMomentAtMost() {
        #expect(LyricsTiming.position(reported: 10, since: 0.25, running: true) == 10.25)
        #expect(LyricsTiming.position(reported: 10, since: 3, running: true) == 10.6)
        #expect(LyricsTiming.position(reported: 10, since: 3, running: false) == 10)
        #expect(LyricsTiming.position(reported: 10, since: -1, running: true) == 10)
    }

    @Test func eachLineRunsItsOwnWay() {
        #expect(LyricsTiming.isRightToLeft("يا ليل الشتاء"))
        #expect(LyricsTiming.isRightToLeft("  «שלום» world"))
        #expect(!LyricsTiming.isRightToLeft("Snow on the window"))
        #expect(!LyricsTiming.isRightToLeft("123 Snow, then يا ليل"))
        #expect(!LyricsTiming.isRightToLeft("Снег"))
        #expect(!LyricsTiming.isRightToLeft(""))
    }

    @Test func readsTheCoresAnswer() throws {
        let json = #"{"lines":[{"time":9.5,"text":"First"},{"time":null,"text":""}],"synced":true,"source":"online"}"#
        let l = try JSONDecoder().decode(Lyrics.self, from: Data(json.utf8))
        #expect(l.lines[0].time == 9.5)
        #expect(l.lines[1].time == nil)
        #expect(l.sourceKey() == "lyrics.fromLrclib")
    }
}

@MainActor
@Suite struct LyricsStoreTests {
    @Test func looksUpOnceAndKeepsWhatItFound() async {
        let (player, backend) = await makeStore(.lyrics)
        let store = LyricsStore(api: PlayerApi(backend: backend))
        let now = try! #require(player.now)
        let ask = LyricsStore.Ask(path: now.path, title: now.title, artist: now.artist, album: now.album, duration: now.duration, online: false)
        await store.look(ask)
        #expect(store.lyrics?.synced == true)
        #expect(store.lyrics?.source == "sidecar")
        // Untimed, none, and none online.
        let paths = backend.sampleQueue
        var plain = ask
        plain.path = paths[1]
        await store.look(plain)
        #expect(store.lyrics?.synced == false)
        var none = ask
        none.path = paths[3]
        await store.look(none)
        #expect(store.phase == .done(nil))
        // The online switch off: nothing asked online.
        #expect(backend.onlineLookups == 0)
        none.online = true
        await store.look(none)
        #expect(store.phase == .done(nil))
        #expect(backend.onlineLookups == 1)
        // LRCLIB out of reach: said, and asked again on "Try again".
        var offline = ask
        offline.path = paths[2]
        offline.online = true
        await store.look(offline)
        #expect(store.phase == .failed)
        // Found before: no second request.
        await store.look(none)
        #expect(backend.onlineLookups == 2)
        #expect(store.phase == .done(nil))
    }
}

@Suite struct TagDraftTests {
    static func track(_ path: String, _ title: String, artist: String?, album: String? = "A", albumArtist: String? = "Band", year: String? = "2001", genre: String? = "Jazz", n: Int? = 1) -> LibTrack {
        LibTrack(path: path, title: title, artist: artist, albumArtist: albumArtist, album: album, genre: genre, year: year, trackNumber: n, duration: 60, sampleRate: 44100, bits: 16, format: "FLAC", lossless: true, albumId: "a", hiRes: false)
    }

    let album = [
        track("/m/1.flac", "One", artist: "Ann", n: 1),
        track("/m/2.flac", "Two", artist: "Bob", n: 2),
        track("/m/3.flac", "Three", artist: "Ann", genre: nil, n: 3),
        track("/m/4.dsf", "Four", artist: "Ann", n: 4),
        track("/m/Image.flac#cue:0-100", "Five", artist: "Ann", n: 5),
    ]

    @Test func fieldsTheTracksShareAndThoseTheyDont() {
        let d = TagDraft(tracks: album)
        // DSD and a CUE image's track can't be written.
        #expect(d.writable.count == 3)
        #expect(d.readOnly == 2)
        #expect(!d.isMixed(.album) && d.album[.album] == "A")
        #expect(!d.isMixed(.albumArtist) && d.album[.albumArtist] == "Band")
        #expect(!d.isMixed(.year))
        // Ann and Bob; Jazz and nothing: "Several values", the field empty.
        #expect(d.isMixed(.artist) && d.album[.artist] == "")
        #expect(d.isMixed(.genre))
        #expect(d.edits.isEmpty)
        // One track: nothing is mixed.
        let one = TagDraft(tracks: [album[1]])
        #expect(TagDraft.AlbumField.allCases.allSatisfy { !one.isMixed($0) })
        #expect(one.album[.artist] == "Bob")
    }

    @Test func whatIsWritten() {
        var d = TagDraft(tracks: album)
        // Typed into: no longer "several values"; the artist goes into every row.
        d.setAlbum(.artist, "Ann & Bob")
        #expect(!d.isMixed(.artist))
        #expect(d.rows.allSatisfy { $0.artist == "Ann & Bob" })
        d.setAlbum(.genre, "")
        d.setAlbum(.year, " 2002 ")
        d.rows[1].title = "Two (live) "
        d.rows[2].number = "7"
        let edits = Dictionary(uniqueKeysWithValues: d.edits.map { ($0.0, $0.1) })
        #expect(edits.count == 3)
        // Only what was typed into, trimmed; "" removes the genre.
        #expect(edits["/m/1.flac"] == TagEdit(artist: "Ann & Bob", genre: "", year: "2002"))
        #expect(edits["/m/2.flac"] == TagEdit(title: "Two (live)", artist: "Ann & Bob", genre: "", year: "2002"))
        #expect(edits["/m/3.flac"] == TagEdit(artist: "Ann & Bob", genre: "", year: "2002", trackNumber: "7"))
        // The album field left alone isn't written.
        #expect(edits.values.allSatisfy { $0.album == nil && $0.albumArtist == nil })
    }

    /// DSD in WavPack is 1-bit to the library, and read-only like a DSF; PCM WavPack is written.
    @Test func dsdInWavPackIsReadOnly() {
        var dsd = Self.track("/m/5.wv", "Five", artist: "Ann", n: 5)
        dsd.bits = 1
        dsd.sampleRate = 2_822_400
        dsd.format = "WavPack"
        var pcm = Self.track("/m/6.wv", "Six", artist: "Ann", n: 6)
        pcm.bits = 24
        pcm.format = "WavPack"
        #expect(!TagDraft.editable(dsd))
        #expect(TagDraft.editable(pcm))
        let d = TagDraft(tracks: [dsd, pcm])
        #expect(d.writable.map(\.path) == ["/m/6.wv"])
        #expect(d.readOnly == 1)
        // The core's word comes first.
        pcm.tagsEditable = false
        dsd.tagsEditable = true
        #expect(!TagDraft.editable(pcm))
        #expect(TagDraft.editable(dsd))
    }

    /// `tagsEditable` as the core sends it; a core that doesn't send it leaves it unknown.
    @Test func theCoreSaysWhatCanBeWritten() throws {
        let base = #""path": "/m/1.wv", "title": "One", "duration": 60, "sampleRate": 2822400, "bits": 1, "channels": 2, "format": "WavPack", "lossless": true, "hasCover": false, "size": 1, "mtime": 1, "albumId": "a", "hiRes": true"#
        let said = try JSONDecoder().decode(LibTrack.self, from: Data("{\(base), \"tagsEditable\": false}".utf8))
        #expect(said.tagsEditable == false)
        let unsaid = try JSONDecoder().decode(LibTrack.self, from: Data("{\(base)}".utf8))
        #expect(unsaid.tagsEditable == nil)
        #expect(!TagDraft.editable(unsaid))
    }
}

@MainActor
@Suite struct TagEditorTests {
    @Test func savedTagsReachTheLibraryAndThePlayer() async throws {
        let (library, backend) = try await makeLibrary(.bitPerfect)
        let player = library.player
        let api = PlayerApi(backend: backend)
        let strings = english
        // The playing track and another of its album, retitled, and the album renamed.
        let album = try #require(library.albums.first { $0.title == "Strings in Winter" })
        library.openAlbum = album.id
        let tracks = library.tracks(of: album)
        var written: [(String, TagEdit)] = []
        let editor = TagEditor(tracks: tracks, api: api) { edits in
            written = edits
            library.followPath = edits.first?.0
            player.followTags(edits)
        }
        // The DSD file is left out.
        #expect(editor.draft.writable.count == 4)
        editor.draft.setAlbum(.album, "Strings in Spring")
        editor.draft.rows[0].title = "Allegro"
        await editor.save { strings.errorText($0) }
        #expect(editor.finished)
        #expect(editor.failures.isEmpty)
        #expect(written.count == 4)
        #expect(player.now?.title == "Allegro")
        #expect(player.now?.album == "Strings in Spring")
        #expect(player.label(of: tracks[0].path) == "Allegro")
        // The rescan: the album has a new id, and its page followed it.
        try await library.refresh()
        let renamed = try #require(library.albums.first { $0.title == "Strings in Spring" })
        #expect(renamed.id != album.id)
        #expect(library.openAlbum == renamed.id)
        #expect(library.tracks(of: renamed).first?.title == "Allegro")
        // The MP3 is in the album's tracks; the DSD isn't touched.
        #expect(library.tracks.first { $0.path.hasSuffix(".dsf") }?.album == "Strings in Winter")
    }

    @Test func aFileTheCoreRefusesIsNamedAndTheSheetStays() async throws {
        let (library, backend) = try await makeLibrary(.none)
        let api = PlayerApi(backend: backend)
        var t = try #require(library.tracks.first { $0.title == "Demo 1" })
        // A kind the library plays and the tag writer doesn't (Matroska).
        t.path = t.path.replacingOccurrences(of: ".flac", with: ".mka")
        let editor = TagEditor(tracks: [t], api: api) { _ in }
        editor.draft.rows[0].title = "Demo one"
        await editor.save { english.errorText($0) }
        #expect(!editor.finished)
        #expect(editor.failures == ["01 Demo 1.mka: not in the library"])
    }
}
