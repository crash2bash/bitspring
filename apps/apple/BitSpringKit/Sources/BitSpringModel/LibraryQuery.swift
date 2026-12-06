import Foundation

// What the library lists show, worked out as Library.svelte and TrackTable.svelte do it (and
// Android's LibraryQuery.kt): the search, the hi-res and heart filters, the album and track
// orders, the artist and genre groups. Plain functions over plain data, so they run off the
// main actor and in unit tests.

/// The library's sections (`lib.view` in the UI settings), in the web UI's order.
public enum LibView: String, CaseIterable, Sendable {
    case albums, artists, tracks, genres, folders, playlists
}

/// The album grid's orders (`lib.albumSort`).
public enum AlbumSort: String, CaseIterable, Sendable {
    case artist, title, year, added
}

/// The track list's orders (`lib.trackSort`): TrackTable's columns. (`dr` is offered once
/// something has been measured: the column shows only then.)
public enum TrackSort: String, CaseIterable, Sendable {
    case number, title, artist, album, year, duration, format, dr, rating, fav

    /// The column's name (`col.*`).
    public var labelKey: String { "col.\(rawValue)" }
}

/// Groups without a name (no genre tag): kept apart from any real name, and always last.
public let noGenre = "\u{0}no-genre"

/// An untagged artist or no genre: such groups come last.
public func unnamedGroup(_ s: String) -> Bool { s == unknownArtist || s == noGenre }

/// The order of texts in the UI language, as the web's `Intl.Collator(tag, { numeric: true,
/// sensitivity: "base" })` has it (case and accents don't count, "Track 2" before "Track 10"):
/// every distinct text gets its place once, and from then on a sort compares numbers. Texts the
/// collator holds equal share a place.
public struct TextOrder: Sendable {
    public let locale: Locale

    public init(locale: Locale) {
        self.locale = locale
    }

    static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive, .numeric]

    public func compare(_ a: String, _ b: String) -> ComparisonResult {
        a.compare(b, options: Self.options, range: nil, locale: locale)
    }

    /// Equal in this order: the same text but for case and accents.
    public func same(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return compare(a, b) == .orderedSame
    }

    /// Each text's place among `texts`.
    public func ranks(_ texts: Set<String>) -> [String: Int32] {
        let sorted = texts.sorted { compare($0, $1) == .orderedAscending }
        var out: [String: Int32] = [:]
        out.reserveCapacity(sorted.count)
        var rank: Int32 = 0
        var previous: String?
        for s in sorted {
            if let p = previous, compare(p, s) != .orderedSame { rank += 1 }
            out[s] = rank
            previous = s
        }
        return out
    }
}

/// The library with its sort keys made once (per library and language): each search, filter or
/// order change only compares numbers and looks in lower-case text.
public struct LibraryIndex: Sendable {
    public struct AlbumRow: Sendable {
        public let album: Album
        /// What the search looks in: title, artist (as shown), genre, year; lower case.
        let hay: String
        let artist: Int32
        let title: Int32
        let year: Int32
        /// The group under Genres (`noGenre` for none) and its place.
        let genre: String
        let genreKey: Int32
        /// When its newest file changed (the "recently added" order).
        let added: Int64
        /// Its place in the core's list: equal albums keep it (a stable sort, as the web's).
        let place: Int
    }

    public struct TrackRow: Sendable {
        public let track: LibTrack
        let hay: String
        let title: Int32
        /// The album artist where there is one, else the track's.
        let artistOf: String
        let artist: Int32
        let album: Int32
        let year: Int32
        let place: Int
    }

    public let albums: [Album]
    public let tracks: [LibTrack]
    public let albumRows: [AlbumRow]
    public let trackRows: [TrackRow]
    /// Each track's album, by path.
    public let albumOfPath: [String: String]
    /// Each track's place in ``tracks``, by path.
    public let trackOfPath: [String: Int]
    public let albumById: [String: Album]
    /// The titles of tracks the queue can't name by their files (a CUE sheet's tracks: the
    /// file is the whole album), by path.
    public let cueTitles: [String: String]
    public let order: TextOrder

    public static let empty = LibraryIndex(albums: [], tracks: [], order: TextOrder(locale: Locale(identifier: "en")), unknownLabel: unknownArtist)

    /// `unknownLabel`: the untagged artist as shown (in the UI language), for the search.
    public init(albums: [Album], tracks: [LibTrack], order: TextOrder, unknownLabel: String) {
        self.albums = albums
        self.tracks = tracks
        self.order = order
        var texts = Set<String>()
        texts.reserveCapacity(tracks.count * 2 + albums.count)
        var added: [String: Int64] = [:]
        var albumOfPath: [String: String] = [:]
        albumOfPath.reserveCapacity(tracks.count)
        var cueTitles: [String: String] = [:]
        var trackOfPath: [String: Int] = [:]
        trackOfPath.reserveCapacity(tracks.count)
        for (i, t) in tracks.enumerated() {
            added[t.albumId] = max(added[t.albumId] ?? 0, t.mtime)
            albumOfPath[t.path] = t.albumId
            trackOfPath[t.path] = i
            if t.path.contains("#cue:") { cueTitles[t.path] = t.title }
            texts.insert(t.title)
            texts.insert(t.artistOf)
            texts.insert(t.album ?? "")
            texts.insert(t.year ?? "")
        }
        for a in albums {
            texts.insert(a.artist)
            texts.insert(a.title)
            texts.insert(a.year ?? "")
            texts.insert(a.genre ?? noGenre)
        }
        let rank = order.ranks(texts)
        func key(_ s: String) -> Int32 { rank[s] ?? 0 }
        let label = { (artist: String) in artist == unknownArtist ? unknownLabel : artist }
        albumRows = albums.enumerated().map { i, a in
            let genre = a.genre ?? noGenre
            return AlbumRow(
                album: a,
                hay: "\(a.title) \(label(a.artist)) \(a.genre ?? "") \(a.year ?? "")".lowercased(),
                artist: key(a.artist), title: key(a.title), year: key(a.year ?? ""),
                genre: genre, genreKey: key(genre), added: added[a.id] ?? 0, place: i
            )
        }
        trackRows = tracks.enumerated().map { i, t in
            TrackRow(
                track: t,
                hay: "\(t.title) \(t.artist ?? "") \(t.album ?? "")".lowercased(),
                title: key(t.title), artistOf: t.artistOf, artist: key(t.artistOf), album: key(t.album ?? ""),
                year: key(t.year ?? ""), place: i
            )
        }
        self.albumOfPath = albumOfPath
        self.trackOfPath = trackOfPath
        self.cueTitles = cueTitles
        albumById = Dictionary(albums.map { ($0.id, $0) }) { first, _ in first }
    }

    /// The tracks of `album`, in play order.
    public func tracks(of album: Album) -> [LibTrack] {
        album.tracks.compactMap { tracks.indices.contains($0) ? tracks[$0] : nil }
    }
}

/// The search as typed, ready to look for: trimmed, lower case; empty for none.
public func searchTerm(_ query: String) -> String {
    query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
}

/// The filters both lists share.
public struct LibFilter: Sendable, Hashable {
    public var hiResOnly = false
    public var favOnly = false
    public var term = ""

    public init(hiResOnly: Bool = false, favOnly: Bool = false, term: String = "") {
        self.hiResOnly = hiResOnly
        self.favOnly = favOnly
        self.term = term
    }
}

/// What the listener marked, as the lists need it (a copy: the lists are worked out off the
/// main actor).
public struct MarkSnapshot: Sendable, Hashable {
    public var favTracks: Set<String> = []
    public var favAlbums: Set<String> = []
    public var ratings: [String: Int] = [:]

    public init(favTracks: Set<String> = [], favAlbums: Set<String> = [], ratings: [String: Int] = [:]) {
        self.favTracks = favTracks
        self.favAlbums = favAlbums
        self.ratings = ratings
    }

    public func rating(_ path: String) -> Int { ratings[path] ?? 0 }
}

/// How many favourite tracks each album has (only albums that have any).
public func favTracksIn(_ favPaths: Set<String>, albumOfPath: [String: String]) -> [String: Int] {
    var m: [String: Int] = [:]
    for p in favPaths {
        if let a = albumOfPath[p] { m[a, default: 0] += 1 }
    }
    return m
}

/// The albums the grids show: hi-res only, favourites only (an album with its own heart or a
/// heart on any of its tracks: whoever marked a track looks for it under "favourites"), the
/// search; in `sort`'s order.
public func visibleAlbums(_ index: LibraryIndex, _ filter: LibFilter, _ sort: AlbumSort, marks: MarkSnapshot) -> [LibraryIndex.AlbumRow] {
    let favIn = filter.favOnly ? favTracksIn(marks.favTracks, albumOfPath: index.albumOfPath) : [:]
    let list = index.albumRows.filter { r in
        (!filter.hiResOnly || r.album.hiRes)
            && (!filter.favOnly || marks.favAlbums.contains(r.album.id) || favIn[r.album.id] != nil)
            && (filter.term.isEmpty || r.hay.contains(filter.term))
    }
    let by: (LibraryIndex.AlbumRow, LibraryIndex.AlbumRow) -> Int = switch sort {
    case .artist: { a, b in
            let u = byGroup(a.album.artist, a.artist, b.album.artist, b.artist)
            return u != 0 ? u : cmp(a.year, b.year)
        }
    case .title: { a, b in cmp(a.title, b.title) }
    case .year: { a, b in cmp(b.year, a.year) }
    case .added: { a, b in cmp(b.added, a.added) }
    }
    return list.sorted { a, b in
        let c = by(a, b)
        return c != 0 ? c < 0 : a.place < b.place
    }
}

private func cmp<T: Comparable>(_ a: T, _ b: T) -> Int { a < b ? -1 : a > b ? 1 : 0 }

/// Unnamed groups last, then by name.
private func byGroup(_ a: String, _ ak: Int32, _ b: String, _ bk: Int32) -> Int {
    let u = (unnamedGroup(a) ? 1 : 0) - (unnamedGroup(b) ? 1 : 0)
    return u != 0 ? u : cmp(ak, bk)
}

/// A group of the Artists or Genres index: its name (as kept: shown through `groupLabel`) and
/// its albums.
public struct AlbumGroup: Sendable, Hashable, Identifiable {
    public let name: String
    public let albums: [Album]

    public var id: String { name }
}

/// The visible albums by artist (or by genre), the groups in name order, unnamed last.
public func groupAlbums(_ visible: [LibraryIndex.AlbumRow], byGenre: Bool) -> [AlbumGroup] {
    var keys: [String: Int32] = [:]
    var members: [String: [Album]] = [:]
    var names: [String] = []
    for r in visible {
        let name = byGenre ? r.genre : r.album.artist
        if members[name] == nil {
            names.append(name)
            keys[name] = byGenre ? r.genreKey : r.artist
        }
        members[name, default: []].append(r.album)
    }
    return names
        .sorted { byGroup($0, keys[$0]!, $1, keys[$1]!) < 0 }
        .map { AlbumGroup(name: $0, albums: members[$0]!) }
}

/// The tracks the list shows, before sorting: hi-res only, favourites only, the search.
public func visibleTracks(_ index: LibraryIndex, _ filter: LibFilter, marks: MarkSnapshot) -> [LibraryIndex.TrackRow] {
    index.trackRows.filter { r in
        (!filter.hiResOnly || r.track.hiRes)
            && (!filter.favOnly || marks.favTracks.contains(r.track.path))
            && (filter.term.isEmpty || r.hay.contains(filter.term))
    }
}

/// TrackTable's order: by `key`, ascending or not; tracks with nothing in a text column
/// (untagged, or not measured for `dr`) last whichever way; ties in album order (album, disc,
/// number, file). `dr`: each measured track's DR figure, by path.
public func sortTracks(_ rows: [LibraryIndex.TrackRow], _ key: TrackSort, ascending: Bool, marks: MarkSnapshot, dr: [String: Double] = [:]) -> [LibraryIndex.TrackRow] {
    let dir = ascending ? 1 : -1
    let by: (LibraryIndex.TrackRow, LibraryIndex.TrackRow) -> Int = switch key {
    case .number: { a, b in cmp(a.track.trackNumber ?? 999, b.track.trackNumber ?? 999) }
    case .title: { a, b in cmp(a.title, b.title) }
    case .artist: { a, b in
            let c = cmp(a.artist, b.artist)
            return c != 0 ? c : cmp(a.year, b.year)
        }
    case .album: { a, b in cmp(a.album, b.album) }
    case .year: { a, b in cmp(a.year, b.year) }
    case .duration: { a, b in cmp(a.track.duration, b.track.duration) }
    case .format: { a, b in
            let c = cmp(a.track.bits ?? 0, b.track.bits ?? 0)
            return c != 0 ? c : cmp(a.track.sampleRate, b.track.sampleRate)
        }
    case .dr: { a, b in cmp(dr[a.track.path] ?? 0, dr[b.track.path] ?? 0) }
    case .rating: { a, b in cmp(marks.rating(a.track.path), marks.rating(b.track.path)) }
    // (Favourites together, then in album order.)
    case .fav: { _, _ in 0 }
    }
    // Whether a row has a value in the sorted column: those without come last.
    let filled: ((LibraryIndex.TrackRow) -> Bool)? = switch key {
    case .artist: { !$0.artistOf.isEmpty }
    case .album: { !($0.track.album ?? "").isEmpty }
    case .year: { !($0.track.year ?? "").isEmpty }
    case .dr: { dr[$0.track.path] != nil }
    case .rating: { marks.rating($0.track.path) != 0 }
    case .fav: { marks.favTracks.contains($0.track.path) }
    default: nil
    }
    func albumOrder(_ a: LibraryIndex.TrackRow, _ b: LibraryIndex.TrackRow) -> Int {
        var c = cmp(a.album, b.album)
        if c != 0 { return c }
        c = cmp(a.track.discNumber ?? 1, b.track.discNumber ?? 1)
        if c != 0 { return c }
        c = cmp(a.track.trackNumber ?? 999, b.track.trackNumber ?? 999)
        if c != 0 { return c }
        c = cmp(a.track.path, b.track.path)
        return c != 0 ? c : cmp(a.place, b.place)
    }
    return rows.sorted { a, b in
        if let filled {
            let f = (filled(a) ? 0 : 1) - (filled(b) ? 0 : 1)
            if f != 0 { return f < 0 }
        }
        let c = dir * by(a, b)
        return c != 0 ? c < 0 : albumOrder(a, b) < 0
    }
}

/// A column picked: the same one again turns the order round; another starts from the top
/// (numbers from the largest: longest, best, most stars). The heart always puts favourites first.
public func nextTrackSort(_ current: TrackSort, ascending: Bool, picked: TrackSort) -> (TrackSort, Bool) {
    if picked == .fav { return (.fav, true) }
    if picked == current { return (current, !ascending) }
    return (picked, ![.duration, .format, .rating].contains(picked))
}

/// Where a "go to" leads.
public enum GotoResult: Sendable, Hashable {
    /// Open this album's page.
    case openAlbum(Album)
    /// The Artists section, this artist's page.
    case showArtist(String)
    /// Not in the library: the albums, searched for this.
    case search(String)
    case nothing
}

/// Library.svelte's `show`: the playing file's own library entry knows its album; a file played
/// from outside the library falls back to matching by name (`same`: equal in the UI language's
/// order, ignoring case and accents). Also answers the album found, whose filters must let it show.
public func resolveGoto(_ g: LibraryGoto, _ index: LibraryIndex) -> (album: Album?, result: GotoResult) {
    let same = index.order.same
    let album = index.albumOfPath[g.path].flatMap { index.albumById[$0] }
        ?? index.albums.first { same($0.title, g.album) && (g.artist == nil || same($0.artist, g.artist)) }
    let result: GotoResult
    switch g.kind {
    case .album, .folder:
        if let album {
            result = .openAlbum(album)
        } else if let name = g.album {
            result = .search(name)
        } else {
            result = .nothing
        }
    case .artist:
        if let name = album?.artist ?? index.albums.first(where: { same($0.artist, g.artist) })?.artist {
            result = .showArtist(name)
        } else if let name = g.artist {
            result = .search(name)
        } else {
            result = .nothing
        }
    }
    return (album, result)
}

/// One disc of an album: its number (nil: untagged) and tracks, in play order.
public struct Disc: Sendable, Hashable, Identifiable {
    public let number: Int?
    public let tracks: [LibTrack]

    public var id: Int { number ?? 0 }
}

/// An album's tracks by disc, in play order (the core sorts them by disc, then number). One
/// disc where the tags name only one (or none).
public func discs(_ tracks: [LibTrack]) -> [Disc] {
    var out: [Disc] = []
    for t in tracks {
        let n = t.discNumber ?? 1
        if let last = out.last, (last.number ?? 1) == n {
            out[out.count - 1] = Disc(number: last.number, tracks: last.tracks + [t])
        } else {
            out.append(Disc(number: t.discNumber, tracks: [t]))
        }
    }
    return out
}

/// A run of groups filed under one letter: a section of the artists' list, with the index
/// beside it.
public struct IndexSection: Sendable, Hashable, Identifiable {
    public let letter: String
    public let groups: [AlbumGroup]
    /// Its place among the sections (a letter can come twice: the untagged artist goes last).
    public let place: Int

    public var id: Int { place }
}

/// The groups (in their order) by first letter, a section for each run of one letter; unnamed
/// groups under "#".
public func indexSections(_ groups: [AlbumGroup], locale: Locale) -> [IndexSection] {
    var out: [IndexSection] = []
    for g in groups {
        let letter = unnamedGroup(g.name) ? "#" : indexLetter(g.name, locale: locale)
        if let last = out.last, last.letter == letter {
            out[out.count - 1] = IndexSection(letter: letter, groups: last.groups + [g], place: last.place)
        } else {
            out.append(IndexSection(letter: letter, groups: [g], place: out.count))
        }
    }
    return out
}

/// The first letter a name is filed under in an index (A, B, …, # for anything that doesn't
/// start with a letter): an artist list's sections.
public func indexLetter(_ name: String, locale: Locale) -> String {
    guard let first = name.first(where: { !$0.isWhitespace }) else { return "#" }
    guard first.isLetter else { return "#" }
    return String(first).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale).uppercased(with: locale)
}
