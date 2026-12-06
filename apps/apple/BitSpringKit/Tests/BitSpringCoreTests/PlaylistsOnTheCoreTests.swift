// The playlists, smart rules, lyrics and tag editing of the native screens against the Rust
// core itself: the model's types (BitSpringModel) as the core reads and answers them. A folder
// of digital silence made by ffmpeg (skipped where there is none) is the library: tagged FLAC
// files of a few seconds, an .lrc beside one, lyrics in another's tags, and a Matroska file the
// tag writer refuses. Nothing plays; nothing goes online (`online: false` throughout).

import Foundation
import Testing

@testable import BitSpringCore
import BitSpringModel

private let ffmpeg = "/opt/homebrew/bin/ffmpeg"

/// The silent library, made and scanned once for every test here.
@MainActor
enum SilentMusic {
    static var made: Task<[String: String], any Error>?

    /// The files by name ("synced", "plain", "none", "mka", "spare"), once the core has scanned them.
    static func files() async throws -> [String: String] {
        if let made { return try await made.value }
        let task = Task { try await make() }
        made = task
        return try await task.value
    }

    private static func make() async throws -> [String: String] {
        let folder = Core.root.appending(path: "music/Silent Test", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func silence(_ name: String, title: String, n: Int, genre: String, extra: [String] = [], codec: [String] = []) throws -> String {
            let out = folder.appending(path: name).path(percentEncoded: false)
            let p = Process()
            p.executableURL = URL(filePath: ffmpeg)
            p.arguments = ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo", "-t", "6"] + codec + [
                "-metadata", "title=\(title)", "-metadata", "artist=Silent Quartet", "-metadata", "album=Silent Test",
                "-metadata", "album_artist=Silent Quartet", "-metadata", "genre=\(genre)", "-metadata", "date=2024", "-metadata", "track=\(n)",
            ] + extra + [out]
            try p.run()
            p.waitUntilExit()
            return out
        }
        var files: [String: String] = [:]
        files["synced"] = try silence("01 Synced.flac", title: "Synced", n: 1, genre: "Silence")
        try "[ar:Silent Quartet]\n[ti:Synced]\n[00:01.00]First line\n[00:02.50]Second line\n[00:04.00]\n[00:05.00]Third line\n"
            .write(to: folder.appending(path: "01 Synced.lrc"), atomically: true, encoding: .utf8)
        files["plain"] = try silence("02 Plain.flac", title: "Plain", n: 2, genre: "Silence", extra: ["-metadata", "LYRICS=One\nTwo\n\nThree"])
        files["none"] = try silence("03 None.flac", title: "None", n: 3, genre: "Quiet")
        files["spare"] = try silence("04 Spare.flac", title: "Spare", n: 4, genre: "Quiet")
        files["mka"] = try silence("05 Matroska.mka", title: "Matroska", n: 5, genre: "Quiet", codec: ["-c:a", "flac"])
        let api = PlayerApi(backend: Core.backend)
        _ = try await api.libraryAddFolder(Core.root.appending(path: "music").path(percentEncoded: false))
        try await scanned(api, atLeast: 5)
        return files
    }

    /// Waits until a scan has ended with at least `n` tracks in the library.
    static func scanned(_ api: PlayerApi, atLeast n: Int = 0, after revision: Int64 = -1) async throws {
        for _ in 0..<400 {
            let s = try await api.libraryStatus()
            if s.scanning == nil, s.tracks >= n, s.revision > revision { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("the scan didn't end")
    }
}

@Suite(.serialized, .enabled(if: FileManager.default.fileExists(atPath: ffmpeg)))
struct PlaylistsOnTheCoreTests {
    @MainActor
    private func api() -> PlayerApi { PlayerApi(backend: Core.backend) }

    /// A smart playlist's rules go into the core and come back exactly as sent, and pick from
    /// the library by them; a star given makes a track match.
    @Test func smartRulesRoundTripAndFollowTheStars() async throws {
        let files = try await SilentMusic.files()
        let api = await api()
        let rules = SmartRules(matchAll: true, rules: [SmartRule(field: "genre", op: "is", value: "quiet"), SmartRule(field: "rating", op: "greater", value: "3")], sort: "rating", limit: 10)
        let made = try await api.playlistCreate("Starred quiet", entries: [], smart: rules)
        #expect(made.smart)
        var detail = try await api.playlist(made.id)
        #expect(detail.smart == rules)
        #expect(detail.entries.isEmpty)
        // Its JSON as the core writes it reads and writes back key for key.
        let raw = try await Core.backend.invoke("playlist_get", argsJSON: #"{"id":"\#(made.id)"}"#)
        let object = try #require(try JSONDecoder().decode([String: JSONValue].self, from: raw)["smart"])
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let sent = try encoder.encode(rules)
        let answered = try encoder.encode(object)
        #expect(sent == answered)
        // Four stars on a quiet track: it is picked.
        _ = try await api.markRating(try #require(files["none"]), rating: 4)
        detail = try await api.playlist(made.id)
        #expect(detail.entries.map(\.title) == ["None"])
        #expect(detail.entries.allSatisfy { $0.available })
        _ = try await api.markRating(files["none"]!, rating: 0)
        #expect(try await api.playlist(made.id).entries.isEmpty)
        // Rules changed; a smart one takes no entries of its own.
        let any = SmartRules(matchAll: false, rules: [SmartRule(field: "title", op: "startsWith", value: "s")], sort: "title")
        try await api.playlistUpdate(made.id, entries: [PlaylistEntry(uri: files["plain"], title: "x")], smart: any)
        detail = try await api.playlist(made.id)
        #expect(detail.smart == any)
        #expect(detail.entries.map(\.title) == ["Spare", "Synced"])
        try await api.playlistDelete(made.id)
    }

    /// A plain playlist from creation to deletion: what is found and what isn't, the picker's
    /// ticks, a rename, a reorder, a removal, adding again, a file gone, export and import.
    @Test func aPlainPlaylistsLife() async throws {
        let files = try await SilentMusic.files()
        let api = await api()
        let spare = Core.root.appending(path: "music/Silent Test/06 Copy.flac").path(percentEncoded: false)
        try? FileManager.default.removeItem(atPath: spare)
        try FileManager.default.copyItem(atPath: files["spare"]!, toPath: spare)
        let entries = [
            PlaylistEntry(uri: files["synced"], title: "Synced"),
            // Made from a path alone (the queue): the core fills in the tags.
            PlaylistEntry(uri: files["plain"], title: "02 Plain"),
            PlaylistEntry(uri: spare, title: "Copy"),
            PlaylistEntry(uri: nil, title: "Never found", artist: "Nobody"),
        ]
        let s = try await api.playlistCreate("Silent", entries: entries)
        #expect(s.count == 4)
        var d = try await api.playlist(s.id)
        #expect(d.entries.map(\.available) == [true, true, true, false])
        #expect(d.entries[1].title == "Plain")
        #expect(d.entries[1].artist == "Silent Quartet")
        // Ticks: the playlists holding a file.
        #expect(try await api.playlistsWith(files["synced"]!).contains(s.id))
        #expect(!(try await api.playlistsWith(files["none"]!).contains(s.id)))
        // A track is in a playlist once.
        #expect(try await api.playlistAdd(s.id, entries: [PlaylistEntry(uri: files["synced"], title: "Synced")]).count == 4)
        #expect(try await api.playlistAdd(s.id, entries: [PlaylistEntry(uri: files["none"], title: "None")]).count == 5)
        #expect(try await api.playlistRemoveUri(s.id, uri: files["none"]!).count == 4)
        // Renamed (made unique by the core), reordered.
        let other = try await api.playlistCreate("Silent", entries: [])
        #expect(other.name == "Silent 2")
        #expect(try await api.playlistUpdate(other.id, name: "Silent").name == "Silent 2")
        d = try await api.playlist(s.id)
        let moved = movedEntries(d.entries.map(\.entry), from: [3], to: 0)
        try await api.playlistUpdate(s.id, entries: moved)
        d = try await api.playlist(s.id)
        #expect(d.entries.map(\.title) == ["Never found", "Synced", "Plain", "Copy"])
        // A file deleted: its entry stays, marked.
        try FileManager.default.removeItem(atPath: spare)
        d = try await api.playlist(s.id)
        #expect(d.entries[3].uri == spare)
        #expect(d.entries.map(\.available) == [false, true, true, false])
        #expect(d.missing == 2)
        // Out and back in: the same entries, the same found and not.
        let out = Core.root.appending(path: "exports/Silent.m3u8").path(percentEncoded: false)
        try FileManager.default.createDirectory(atPath: (out as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        #expect(try await api.playlistExport(s.id, path: out) == out)
        let imported = try await api.playlistImportFile(out)
        #expect(imported.count == 1)
        // (An entry never found has no place to write: a playlist file names files, so it stays
        // behind. Every entry with a file, found or gone, comes back as it was.)
        let kept = d.entries.filter { $0.uri != nil }
        #expect(imported[0].total == kept.count)
        #expect(imported[0].found == 2)
        #expect(imported[0].missing == ["Copy"])
        let back = try await api.playlist(imported[0].id)
        #expect(back.entries.map(\.title) == kept.map(\.title))
        #expect(back.entries.map(\.available) == kept.map(\.available))
        // Each format the screens offer is written; an unknown one is refused in the core's words.
        for f in PlaylistFormat.allCases {
            let path = Core.root.appending(path: "exports/Silent.\(f.rawValue)").path(percentEncoded: false)
            #expect(try await api.playlistExport(s.id, path: path) == path)
        }
        await #expect(throws: CoreError.self) { try await api.playlistExport(s.id, path: Core.root.appending(path: "exports/Silent.doc").path(percentEncoded: false)) }
        // Pasted text.
        let pasted = try await api.playlistImportText("Silent Quartet - Synced\nNobody - Nothing", name: "Pasted")
        #expect(pasted.first?.found == 1)
        #expect(pasted.first?.missing == ["Nobody – Nothing"])
        for id in [s.id, other.id, imported[0].id, pasted[0].id] { try await api.playlistDelete(id) }
        do {
            _ = try await api.playlist(s.id)
            Issue.record("a deleted playlist answered")
        } catch {
            #expect(engineError(error).code == "playlistNotFound")
        }
    }

    /// Lyrics from an .lrc beside the file and from its tags, and none; never online here.
    @Test func lyricsKeptWithTheFiles() async throws {
        let files = try await SilentMusic.files()
        let api = await api()
        let synced = try #require(try await api.lyrics(path: files["synced"]!, title: "Synced", artist: "Silent Quartet", album: nil, duration: 6, online: false))
        #expect(synced.synced)
        #expect(synced.source == "sidecar")
        #expect(synced.lines.map(\.text) == ["First line", "Second line", "", "Third line"])
        #expect(LyricsTiming.lineAt(LyricsTiming.rows(synced), 2.4) == 1)
        let plain = try #require(try await api.lyrics(path: files["plain"]!, title: "Plain", artist: "Silent Quartet", album: nil, duration: 6, online: false))
        #expect(!plain.synced)
        #expect(plain.source == "embedded")
        #expect(plain.lines.map(\.text) == ["One", "Two", "", "Three"])
        #expect(try await api.lyrics(path: files["none"]!, title: "None", artist: "Silent Quartet", album: nil, duration: 6, online: false) == nil)
    }

    /// Tags written into a silent file show in the library after the rescan; a kind of file the
    /// writer refuses is named with the core's reason and left as it was.
    @Test func tagsWrittenAndRefused() async throws {
        let files = try await SilentMusic.files()
        let api = await api()
        let before = try await api.libraryStatus().revision
        let tracks = try await api.libraryTracks()
        let mka = try #require(tracks.first { $0.path == files["mka"] }, "the scanner reads the Matroska file")
        // The library says the Matroska file can't be written: the editor leaves it out.
        #expect(mka.tagsEditable == false)
        #expect(tracks.first { $0.path == files["spare"] }?.tagsEditable == true)
        var draft = TagDraft(tracks: [tracks.first { $0.path == files["spare"] }!, mka])
        #expect(draft.readOnly == 1)
        draft.rows[0].title = "Spare (edited)"
        draft.setAlbum(.genre, "Hush")
        // Sent anyway (as from a core whose library didn't say): refused with its reason.
        let failed = try await api.editTags(draft.edits + [(files["mka"]!, TagEdit(title: "Refused"))])
        #expect(failed.map(\.path) == [files["mka"]!])
        #expect(failed.first?.error.contains("can't be edited") == true)
        try await SilentMusic.scanned(api, after: before)
        let after = try await api.libraryTracks()
        #expect(after.first { $0.path == files["spare"] }?.title == "Spare (edited)")
        #expect(after.first { $0.path == files["spare"] }?.genre == "Hush")
        #expect(after.first { $0.path == files["mka"] }?.title == mka.title)
        // Back as it was, for the other tests.
        _ = try await api.editTags([(files["spare"]!, TagEdit(title: "Spare", genre: "Quiet"))])
        try await SilentMusic.scanned(api, after: before + 1)
    }
}
