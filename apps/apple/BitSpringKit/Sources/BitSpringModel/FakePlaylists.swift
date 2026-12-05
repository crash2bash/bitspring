import BitSpringCore
import Foundation

// The stand-in core's playlists, lyrics and tag editing (FakeBackend's `playlist*`, `lyrics`
// and `edit_tags`): playlists as apps/desktop/src-tauri/src/playlists.rs keeps them, smart ones
// picked by the rules of the engine's smart.rs, a plain M3U and text import and export, lyrics
// for the demo album's tracks, and tags written into the stand-in's library in memory.

struct FakePlaylists: Sendable {
    struct Stored: Sendable {
        var id: String
        var name: String
        var updated: Int64
        var entries: [PlaylistEntry]
        var smart: SmartRules?
    }

    var stored: [Stored] = []
    private var next = 1
    private var clock: Int64 = 1_764_700_000

    init() {}

    /// The demo's playlists over `library`: a plain one with a track whose file is gone, a
    /// smart one, an empty one.
    init(demo library: FakeLibrary) {
        let t = library.tracks
        func entry(_ title: String) -> PlaylistEntry? {
            t.first { $0.title == title }.map(PlaylistEntry.init(track:))
        }
        let late = ["After Hours", "Blue Lamp", "Midnight Ferry", "Northern Lights", "Ice Field"].compactMap(entry)
            + [PlaylistEntry(uri: "\(library.root)/Ada Kerr/Gone/04 Moved Away.flac", title: "Moved Away", artist: "Ada Kerr", album: "Small Hours (Live)", duration: 274)]
            + ["Long Night", "Closing Time"].compactMap(entry)
        add("Late night", late)
        add("Hi-res jazz", [], smart: SmartRules(matchAll: true, rules: [SmartRule(field: "genre", op: "contains", value: "jazz"), SmartRule(field: "hiRes", op: "isTrue")], sort: "album"))
        add("Road trip", [])
    }

    private mutating func tick() -> Int64 {
        clock += 60
        return clock
    }

    @discardableResult
    mutating func add(_ name: String, _ entries: [PlaylistEntry], smart: SmartRules? = nil) -> Stored {
        let p = Stored(id: "pl\(next)", name: uniqueName(name), updated: tick(), entries: smart == nil ? entries : [], smart: smart)
        next += 1
        stored.append(p)
        return p
    }

    /// A name not yet taken ("Jazz", "Jazz 2", …), playlists.rs's `unique_name`.
    func uniqueName(_ name: String, except id: String? = nil) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let base = trimmed.isEmpty ? "New playlist" : trimmed
        var n = 1
        while true {
            let candidate = n == 1 ? base : "\(base) \(n)"
            if !stored.contains(where: { $0.id != id && $0.name.lowercased() == candidate.lowercased() }) { return candidate }
            n += 1
        }
    }

    // MARK: The commands

    static func error(_ code: String, detail: String? = nil) -> CoreError {
        var json: [String: String] = ["code": code]
        if let detail { json["detail"] = detail }
        return CoreError(json: (try? JSONEncoder().encode(json)) ?? Data())
    }

    /// The entries a playlist has now: a smart one's picked from the library.
    func resolved(_ p: Stored, _ library: FakeLibrary, _ marks: Marks) -> [PlaylistEntry] {
        guard let rules = p.smart else { return p.entries }
        return Self.select(library, rules, marks).map { PlaylistEntry(uri: $0.path, title: $0.title, artist: $0.artist, album: $0.album, duration: $0.duration) }
    }

    func summary(_ p: Stored, _ library: FakeLibrary, _ marks: Marks) -> PlaylistSummary {
        let entries = resolved(p, library, marks)
        return PlaylistSummary(id: p.id, name: p.name, count: entries.count, duration: entries.reduce(0) { $0 + ($1.duration ?? 0) }, updated: p.updated, smart: p.smart != nil)
    }

    func list(_ library: FakeLibrary, _ marks: Marks) -> [PlaylistSummary] {
        stored.map { summary($0, library, marks) }.sorted { $0.updated > $1.updated }
    }

    func detail(_ id: String, _ library: FakeLibrary, _ marks: Marks, streaming: Bool = false) throws -> PlaylistDetail {
        guard let p = stored.first(where: { $0.id == id }) else { throw Self.error("playlistNotFound") }
        let known = Set(library.tracks.map(\.path))
        // (A service's track plays where the build has the services: the Mac's, as playlists.rs.)
        let entries = resolved(p, library, marks).map { e in DetailEntry(e, available: e.uri.map { serviceOf($0) != nil ? streaming : known.contains($0) } ?? false) }
        return PlaylistDetail(id: p.id, name: p.name, entries: entries, smart: p.smart)
    }

    /// Entries made from file paths alone (the queue) get the library's tags.
    static func enrich(_ entries: [PlaylistEntry], _ library: FakeLibrary) -> [PlaylistEntry] {
        let byPath = Dictionary(library.tracks.map { ($0.path, $0) }) { a, _ in a }
        return entries.map { e in
            guard let uri = e.uri, let t = byPath[uri] else { return e }
            var out = PlaylistEntry(track: t)
            out.isrc = e.isrc
            return out
        }
    }

    mutating func update(_ id: String, name: String?, entries: [PlaylistEntry]?, smart: SmartRules?) throws -> Stored {
        guard let i = stored.firstIndex(where: { $0.id == id }) else { throw Self.error("playlistNotFound") }
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty, name.trimmingCharacters(in: .whitespaces) != stored[i].name {
            stored[i].name = uniqueName(name, except: id)
        }
        if let entries, stored[i].smart == nil { stored[i].entries = entries }
        if let smart, stored[i].smart != nil { stored[i].smart = smart }
        stored[i].updated = tick()
        return stored[i]
    }

    mutating func addEntries(_ id: String, _ entries: [PlaylistEntry]) throws -> Stored {
        guard let i = stored.firstIndex(where: { $0.id == id }), stored[i].smart == nil else { throw Self.error("playlistNotFound") }
        var seen = Set(stored[i].entries.compactMap(\.uri))
        let added = entries.filter { e in e.uri.map { seen.insert($0).inserted } ?? true }
        if !added.isEmpty {
            stored[i].entries += added
            stored[i].updated = tick()
        }
        return stored[i]
    }

    func holding(_ uri: String) -> [String] {
        stored.filter { $0.smart == nil && $0.entries.contains { $0.uri == uri } }.map(\.id)
    }

    mutating func removeUri(_ id: String, _ uri: String) throws -> Stored {
        guard let i = stored.firstIndex(where: { $0.id == id }), stored[i].smart == nil else { throw Self.error("playlistNotFound") }
        let before = stored[i].entries.count
        stored[i].entries.removeAll { $0.uri == uri }
        if stored[i].entries.count != before { stored[i].updated = tick() }
        return stored[i]
    }

    mutating func delete(_ id: String) {
        stored.removeAll { $0.id == id }
    }

    // MARK: Import and export (a few of the core's formats: enough for the screens)

    /// Lines of text as a playlist: M3U (paths and `#EXTINF`), "Artist - Title", or paths.
    mutating func importText(_ text: String, name: String, _ library: FakeLibrary, base: String? = nil) throws -> [Imported] {
        var entries: [(PlaylistEntry, Bool)] = []
        var listName: String?
        var pending: (artist: String?, title: String, secs: Double?)?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line == "#EXTM3U" { continue }
            if line.hasPrefix("#PLAYLIST:") {
                listName = String(line.dropFirst(10)).trimmingCharacters(in: .whitespaces)
                continue
            }
            if line.hasPrefix("#EXTINF:") {
                let info = line.dropFirst(8)
                let parts = info.split(separator: ",", maxSplits: 1)
                let secs = parts.first.flatMap { Double($0) }
                let words = parts.count > 1 ? String(parts[1]) : ""
                let (artist, title) = Self.artistTitle(words)
                pending = (artist, title, secs.flatMap { $0 > 0 ? $0 : nil })
                continue
            }
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("/") || line.contains(".flac") || line.contains(".mp3") || line.contains(".dsf") {
                let path = line.hasPrefix("/") ? line : "\(base ?? library.root)/\(line)"
                if let t = library.tracks.first(where: { $0.path == path }) {
                    entries.append((PlaylistEntry(track: t), true))
                } else {
                    let title = pending?.title ?? Format.trackName(path)
                    entries.append((PlaylistEntry(uri: nil, title: title, artist: pending?.artist, duration: pending?.secs), false))
                }
                pending = nil
                continue
            }
            let (artist, title) = Self.artistTitle(line)
            if let t = library.tracks.first(where: { $0.title.lowercased() == title.lowercased() && (artist == nil || ($0.artist ?? "").lowercased() == artist!.lowercased()) }) {
                entries.append((PlaylistEntry(track: t), true))
            } else {
                entries.append((PlaylistEntry(uri: nil, title: title, artist: artist), false))
            }
        }
        guard !entries.isEmpty else { throw Self.error("playlistNoTracks") }
        let p = add(listName ?? name, entries.map(\.0))
        let missing = entries.filter { !$0.1 }.prefix(100).map { e in e.0.artist.map { "\($0) – \(e.0.title)" } ?? e.0.title }
        return [Imported(id: p.id, name: p.name, total: entries.count, found: entries.filter(\.1).count, missing: Array(missing))]
    }

    /// "Artist - Title" (or "—", "–"), else the whole line as the title.
    static func artistTitle(_ line: String) -> (String?, String) {
        for sep in [" — ", " – ", " - "] {
            if let r = line.range(of: sep) {
                return (String(line[..<r.lowerBound]).trimmingCharacters(in: .whitespaces), String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces))
            }
        }
        return (nil, line)
    }

    /// The playlist as text in `format`.
    func export(_ id: String, format: PlaylistFormat, _ library: FakeLibrary, _ marks: Marks) throws -> String {
        guard let p = stored.first(where: { $0.id == id }) else { throw Self.error("playlistNotFound") }
        let entries = resolved(p, library, marks)
        let say = { (e: PlaylistEntry) in e.artist.map { "\($0) - \(e.title)" } ?? e.title }
        switch format {
        case .m3u8:
            var out = "#EXTM3U\n#PLAYLIST:\(p.name)\n"
            for e in entries {
                out += "#EXTINF:\(Int((e.duration ?? -1).rounded())),\(say(e))\n\(e.uri ?? "")\n"
            }
            return out
        case .pls:
            var out = "[playlist]\n"
            for (i, e) in entries.enumerated() {
                out += "File\(i + 1)=\(e.uri ?? "")\nTitle\(i + 1)=\(say(e))\nLength\(i + 1)=\(Int((e.duration ?? -1).rounded()))\n"
            }
            return out + "NumberOfEntries=\(entries.count)\nVersion=2\n"
        case .xspf:
            let x = { (s: String) in s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
            var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<playlist version=\"1\" xmlns=\"http://xspf.org/ns/0/\">\n  <title>\(x(p.name))</title>\n  <trackList>\n"
            for e in entries {
                out += "    <track><location>\(x(e.uri ?? ""))</location><title>\(x(e.title))</title><creator>\(x(e.artist ?? ""))</creator></track>\n"
            }
            return out + "  </trackList>\n</playlist>\n"
        case .csv:
            var out = "Title,Artist,Album,Duration\n"
            for e in entries {
                out += [e.title, e.artist ?? "", e.album ?? "", e.duration.map { String(Int($0)) } ?? ""].map { $0.contains(",") ? "\"\($0)\"" : $0 }.joined(separator: ",") + "\n"
            }
            return out
        }
    }

    // MARK: Smart playlists (smart.rs's `select`)

    static func select(_ library: FakeLibrary, _ rules: SmartRules, _ marks: Marks, now: Int64 = Int64(Date().timeIntervalSince1970)) -> [LibTrack] {
        let tracks = library.tracks
        let albumFav = Set(marks.albums.keys)
        var picked = tracks.filter { t in
            guard !rules.rules.isEmpty else { return true }
            let hits = rules.rules.map { matches(t, $0, marks: marks, albumFav: albumFav, now: now) }
            return rules.matchAll ? hits.allSatisfy { $0 } : hits.contains(true)
        }
        let key = { (s: String?) in (s ?? "").lowercased() }
        let albumOrder = { (a: LibTrack, b: LibTrack) -> Bool in
            let x = (key(a.albumArtist ?? a.artist), key(a.album), a.discNumber ?? 0, a.trackNumber ?? 0, a.path)
            let y = (key(b.albumArtist ?? b.artist), key(b.album), b.discNumber ?? 0, b.trackNumber ?? 0, b.path)
            return x < y
        }
        let year = { (t: LibTrack) in t.year.flatMap { Int($0.prefix(4)) } ?? -1 }
        switch rules.sort {
        case "artist": picked.sort { key($0.artist) != key($1.artist) ? key($0.artist) < key($1.artist) : albumOrder($0, $1) }
        case "title": picked.sort { $0.title.lowercased() < $1.title.lowercased() }
        case "year": picked.sort { year($0) != year($1) ? year($0) < year($1) : albumOrder($0, $1) }
        case "added": picked.sort { $0.mtime != $1.mtime ? $0.mtime > $1.mtime : albumOrder($0, $1) }
        case "duration": picked.sort { $0.duration > $1.duration }
        case "rating":
            let r = { (t: LibTrack) in marks.tracks[t.path]?.rating ?? 0 }
            picked.sort { r($0) != r($1) ? r($0) > r($1) : albumOrder($0, $1) }
        case "favorited":
            let at = { (t: LibTrack) in marks.tracks[t.path]?.at ?? 0 }
            picked.sort { at($0) != at($1) ? at($0) > at($1) : albumOrder($0, $1) }
        case "random":
            var random = SeededRandom(seed: UInt64(now))
            picked.shuffle(using: &random)
        default:
            picked.sort(by: albumOrder)
        }
        if let limit = rules.limit { picked = Array(picked.prefix(limit)) }
        return picked
    }

    private static func matches(_ t: LibTrack, _ r: SmartRule, marks: Marks, albumFav: Set<String>, now: Int64) -> Bool {
        let value = r.value.trimmingCharacters(in: .whitespaces)
        func text(_ s: String?) -> Bool {
            let s = (s ?? "").lowercased(), v = value.lowercased()
            switch r.op {
            case "contains": return s.contains(v)
            case "notContains": return !s.contains(v)
            case "is": return s == v
            case "isNot": return s != v
            case "startsWith": return s.hasPrefix(v)
            default: return false
            }
        }
        func number(_ n: Double?) -> Bool {
            guard let n, let v = Double(value.replacingOccurrences(of: ",", with: ".")) else { return false }
            switch r.op {
            case "is": return abs(n - v) < 1e-6
            case "isNot": return abs(n - v) >= 1e-6
            case "greater": return n > v
            case "less": return n < v
            default: return false
            }
        }
        func flag(_ b: Bool) -> Bool {
            r.op == "isTrue" ? b : r.op == "isFalse" ? !b : false
        }
        let mark = marks.tracks[t.path] ?? Mark()
        switch r.field {
        case "title": return text(t.title)
        case "artist": return text(t.artist)
        case "album": return text(t.album)
        case "albumArtist": return text(t.albumArtist ?? t.artist)
        case "genre": return text(t.genre)
        case "format": return text(t.format)
        case "quality": return text("unchecked")
        case "year": return number(t.year.flatMap { Double($0.prefix(4)) })
        case "sampleRate": return number(Double(t.sampleRate) / 1000)
        case "bits": return number(t.bits.map(Double.init))
        case "duration": return number(t.duration / 60)
        case "added": return r.op == "withinDays" && Int64(value).map { now - t.mtime <= $0 * 86_400 } == true
        case "dr", "lra": return false
        case "rating": return number(Double(mark.rating))
        case "favorite": return flag(mark.fav)
        case "albumFavorite": return flag(albumFav.contains(t.albumId))
        case "hiRes": return flag(t.hiRes)
        case "lossless": return flag(t.lossless)
        default: return false
        }
    }
}

// MARK: Lyrics

enum FakeLyrics {
    /// The demo album's words: the first track's timed (a line every few seconds, a break in the
    /// middle, one line in Arabic), the second's untimed, the others none; online, none either,
    /// and the third track's lookup can't reach LRCLIB.
    static func of(_ path: String, title: String, online: Bool) throws -> Lyrics? {
        switch title {
        case "I. Allegro":
            var lines: [LyricsLine] = []
            let words = [
                "Snow on the window, the kettle still warm", "Four of us waiting for the first note to form",
                "The cello begins where the evening was still", "And the violins answer from over the hill",
                "", "Count to the downbeat, breathe in and begin", "Every bow lifted, the room pulling in",
                "يا ليل الشتاء، خذ بيدي إلى الفجر", "Strings in the winter, the long way home",
                "", "Hold it, the fermata, a breath in the air", "Then all of us falling, and nobody there",
                "Snow on the window, the kettle gone cold", "Four of us playing the story retold",
            ]
            var t = 8.0
            for w in words + words {
                lines.append(LyricsLine(time: t, text: w))
                t += w.isEmpty ? 9 : 7.5
            }
            while lines.last?.text.isEmpty == true { lines.removeLast() }
            return Lyrics(lines: lines, synced: true, source: "sidecar")
        case "II. Adagio":
            let text = "Slow now, the room is listening\nthe candle leans toward the score\n\nnobody moves, the floor is glistening\nwith what we were before\n\nSlow now, and slower after\nthe last chord fades to grey"
            return Lyrics(lines: text.split(separator: "\n", omittingEmptySubsequences: false).map { LyricsLine(time: nil, text: String($0)) }, synced: false, source: "embedded")
        case "III. Scherzo" where online:
            throw CoreError.other("couldn't reach LRCLIB")
        default:
            return nil
        }
    }
}

// MARK: Tags

extension FakeLibrary {
    /// tags.rs's `can_edit`: the kinds of file whose tags are written.
    static func canEdit(_ path: String) -> Bool {
        guard Format.filePath(path) == path else { return false }
        let ext = URL(filePath: path).pathExtension.lowercased()
        return ["flac", "mp3", "m4a", "mp4", "alac", "aac", "wav", "aif", "aiff", "ogg", "opus", "ape", "wv"].contains(ext)
    }

    /// The library with `edit` written into the track at `path`; its albums grouped anew (a new
    /// title or artist makes another album, with another id).
    func editing(_ path: String, _ edit: TagEdit) -> FakeLibrary {
        guard let i = tracks.firstIndex(where: { $0.path == path }) else { return self }
        var all = tracks
        var t = all[i]
        let set = { (v: String?, old: String?) -> String? in v.map { $0.isEmpty ? nil : $0 } ?? old }
        if let v = edit.title { t.title = v.isEmpty ? Format.trackName(path) : v }
        t.artist = set(edit.artist, t.artist)
        t.album = set(edit.album, t.album)
        t.albumArtist = set(edit.albumArtist, t.albumArtist)
        t.genre = set(edit.genre, t.genre)
        t.year = set(edit.year, t.year)
        if let v = edit.trackNumber { t.trackNumber = Int(v) }
        if let v = edit.discNumber { t.discNumber = Int(v) }
        t.mtime = Int64(Date().timeIntervalSince1970)
        all[i] = t
        return regrouped(all)
    }

    /// `tracks` grouped into albums as the engine does it: by album artist (or artist) and
    /// title, in the order first seen; each album's tracks by disc, number and path.
    func regrouped(_ tracks: [LibTrack]) -> FakeLibrary {
        var out = tracks
        var order: [String] = []
        var members: [String: [Int]] = [:]
        var colours = covers
        for (i, t) in tracks.enumerated() {
            let artist = t.albumArtist ?? t.artist ?? unknownArtist
            let id = Self.albumId(artist: artist, title: t.album ?? "")
            if colours[id] == nil, let c = covers[t.albumId] { colours[id] = c }
            out[i].albumId = id
            if members[id] == nil { order.append(id) }
            members[id, default: []].append(i)
        }
        let albums = order.map { id -> Album in
            let idx = members[id]!.sorted { a, b in
                (out[a].discNumber ?? 0, out[a].trackNumber ?? 0, out[a].path) < (out[b].discNumber ?? 0, out[b].trackNumber ?? 0, out[b].path)
            }
            let own = idx.map { out[$0] }
            let first = own[0]
            let best = own.max { ($0.bits ?? 0, $0.sampleRate) < ($1.bits ?? 0, $1.sampleRate) }
            return Album(
                id: id, title: first.album ?? "", artist: first.albumArtist ?? first.artist ?? unknownArtist, year: first.year, genre: first.genre, tracks: idx,
                duration: own.reduce(0) { $0 + $1.duration }, maxRate: best?.sampleRate ?? 0, maxBits: best?.bits,
                format: best?.format ?? "", hiRes: own.contains(where: \.hiRes), hasCover: colours[id] != nil || art[id] != nil
            )
        }
        return FakeLibrary(albums: albums, tracks: out, covers: colours, art: art, root: root)
    }
}
