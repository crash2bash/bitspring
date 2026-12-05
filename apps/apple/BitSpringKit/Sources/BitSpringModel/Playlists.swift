import Foundation

// The playlists as the `playlist*` commands answer them (api.ts's PlaylistEntry,
// PlaylistSummary, PlaylistDetail, Imported; playlists.rs), the smart playlists' rules
// (smart.rs) with SmartEditor.svelte's model of them, and the pure parts of Playlists.svelte's
// editing. Android's core/Playlists.kt and core/SmartRules.kt are the twins.

/// A line of a playlist: a file path or a streaming id, with the tags it had when it was added
/// (a playlist still reads right when a file has moved or a service is signed out).
public struct PlaylistEntry: Codable, Sendable, Hashable {
    /// File path or streaming id (`qobuz:track:…`); nil: not found when imported.
    public var uri: String?
    public var title: String
    public var artist: String?
    public var album: String?
    /// Seconds.
    public var duration: Double?
    public var isrc: String?

    public init(uri: String?, title: String, artist: String? = nil, album: String? = nil, duration: Double? = nil, isrc: String? = nil) {
        self.uri = uri
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.isrc = isrc
    }

    /// A library track as a playlist line (api.ts's `entryFromTrack`).
    public init(track t: LibTrack) {
        self.init(uri: t.path, title: t.title, artist: t.artist ?? t.albumArtist, album: t.album, duration: t.duration > 0 ? t.duration : nil)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        // (null where unknown, as api.ts sends them; the ISRC only when there is one, as the core
        // writes it.)
        try c.encode(uri, forKey: .uri)
        try c.encode(title, forKey: .title)
        try c.encode(artist, forKey: .artist)
        try c.encode(album, forKey: .album)
        try c.encode(duration, forKey: .duration)
        try c.encodeIfPresent(isrc, forKey: .isrc)
    }
}

/// A playlist in the list (`playlists_list`): its size, length, when it changed.
public struct PlaylistSummary: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var count: Int
    /// Seconds, of the entries whose length is known.
    public var duration: Double
    /// Unix seconds: the list comes newest first.
    public var updated: Int64
    /// Its tracks come from rules over the library.
    public var smart: Bool

    public init(id: String, name: String, count: Int, duration: Double, updated: Int64, smart: Bool) {
        self.id = id
        self.name = name
        self.count = count
        self.duration = duration
        self.updated = updated
        self.smart = smart
    }
}

/// An entry as a playlist's page gets it: the entry, and whether it can play now (the file is
/// there; a streaming track in a build with that service, which the Apple builds are not yet).
public struct DetailEntry: Codable, Sendable, Hashable {
    public var uri: String?
    public var title: String
    public var artist: String?
    public var album: String?
    public var duration: Double?
    public var isrc: String?
    public var available: Bool

    public init(_ entry: PlaylistEntry, available: Bool) {
        uri = entry.uri
        title = entry.title
        artist = entry.artist
        album = entry.album
        duration = entry.duration
        isrc = entry.isrc
        self.available = available
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uri = try c.decodeIfPresent(String.self, forKey: .uri)
        title = try c.value(.title, or: "")
        artist = try c.decodeIfPresent(String.self, forKey: .artist)
        album = try c.decodeIfPresent(String.self, forKey: .album)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        isrc = try c.decodeIfPresent(String.self, forKey: .isrc)
        available = try c.value(.available, or: false)
    }

    /// The entry as it is saved (Playlists.svelte's `strip`).
    public var entry: PlaylistEntry {
        PlaylistEntry(uri: uri, title: title, artist: artist, album: album, duration: duration, isrc: isrc)
    }

    /// "Artist — Album", as far as known (the phone list's second line).
    public var byline: String {
        [artist, album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
    }
}

/// A playlist's page (`playlist_get`): its entries, each found or not, and a smart one's rules.
public struct PlaylistDetail: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var entries: [DetailEntry]
    public var smart: SmartRules?

    public init(id: String, name: String, entries: [DetailEntry], smart: SmartRules? = nil) {
        self.id = id
        self.name = name
        self.entries = entries
        self.smart = smart
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.value(.name, or: "")
        entries = try c.value(.entries, or: [])
        smart = try c.decodeIfPresent(SmartRules.self, forKey: .smart)
    }

    /// How many can't play now.
    public var missing: Int { entries.filter { !$0.available }.count }
    /// Seconds, of the entries whose length is known.
    public var duration: Double { entries.reduce(0) { $0 + ($1.duration ?? 0) } }
    public var anyPlayable: Bool { entries.contains { $0.available && $0.uri != nil } }
}

/// What an import found: of `total` lines, `found` are there; `missing` names the others
/// ("Artist – Title", the first hundred).
public struct Imported: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var total: Int
    public var found: Int
    public var missing: [String]

    public init(id: String, name: String, total: Int, found: Int, missing: [String] = []) {
        self.id = id
        self.name = name
        self.total = total
        self.found = found
        self.missing = missing
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.value(.name, or: "")
        total = try c.value(.total, or: 0)
        found = try c.value(.found, or: 0)
        missing = try c.value(.missing, or: [])
    }
}

/// The formats a playlist is written in (`playlist_export`), in the web UI's order.
public enum PlaylistFormat: String, CaseIterable, Sendable, Hashable {
    case m3u8, xspf, pls, csv
}

// MARK: Editing (Playlists.svelte's pure parts)

/// Only what can play now, from entry `from` on: the entries, and where in them `from` landed
/// (Playlists.svelte's `playable`; the queue skips nothing it is given).
public func playableFrom(_ entries: [DetailEntry], from: Int = 0) -> (entries: [DetailEntry], start: Int) {
    let ok = entries.enumerated().filter { $0.element.available && $0.element.uri != nil }
    let start = max(0, ok.firstIndex { $0.offset >= from } ?? 0)
    return (ok.map(\.element), start)
}

/// An entry taken out, to be put back by "Undo" where it was (if the playlist is still `id`).
public struct RemovedEntry: Sendable, Hashable {
    public var id: String
    public var at: Int
    public var entry: PlaylistEntry

    public init(id: String, at: Int, entry: PlaylistEntry) {
        self.id = id
        self.at = at
        self.entry = entry
    }

    /// `entries` with the entry back at its place (at the end, if the list got shorter meanwhile).
    public func putBack(into entries: [PlaylistEntry]) -> [PlaylistEntry] {
        var out = entries
        out.insert(entry, at: min(at, out.count))
        return out
    }
}

/// The entries with those at `from` moved to before `to` (a drag in the list, as SwiftUI's
/// `onMove` says it).
public func movedEntries<T>(_ entries: [T], from: IndexSet, to: Int) -> [T] {
    var out = entries
    let moving = from.sorted().map { out[$0] }
    for i in from.sorted(by: >) { out.remove(at: i) }
    let before = from.filter { $0 < to }.count
    out.insert(contentsOf: moving, at: to - before)
    return out
}

// MARK: Smart playlists

/// One rule of a smart playlist: a field, a condition, what to compare with. Kept as the
/// engine's words (smart.rs, camelCase), so a field or condition this app doesn't know yet
/// survives an edit untouched.
public struct SmartRule: Codable, Sendable, Hashable {
    public var field: String
    public var op: String
    public var value: String

    public init(field: String, op: String, value: String = "") {
        self.field = field
        self.op = op
        self.value = value
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        field = try c.decode(String.self, forKey: .field)
        op = try c.decode(String.self, forKey: .op)
        // (`#[serde(default)]` in smart.rs.)
        value = try c.value(.value, or: "")
    }
}

/// A smart playlist's rules (smart.rs's `SmartRules`): its tracks are picked from the library
/// each time it opens.
public struct SmartRules: Codable, Sendable, Hashable {
    /// Every rule must hold (else any one).
    public var matchAll: Bool
    public var rules: [SmartRule]
    /// smart.rs's `Sort`, camelCase.
    public var sort: String
    /// At most this many tracks.
    public var limit: Int?

    public init(matchAll: Bool = true, rules: [SmartRule], sort: String = "album", limit: Int? = nil) {
        self.matchAll = matchAll
        self.rules = rules
        self.sort = sort
        self.limit = limit
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        matchAll = try c.decode(Bool.self, forKey: .matchAll)
        rules = try c.decode([SmartRule].self, forKey: .rules)
        // (Both `#[serde(default)]` in smart.rs: album order, no limit.)
        sort = try c.value(.sort, or: "album")
        limit = try c.decodeIfPresent(Int.self, forKey: .limit)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(matchAll, forKey: .matchAll)
        try c.encode(rules, forKey: .rules)
        try c.encode(sort, forKey: .sort)
        // null, as serde writes `None`.
        try c.encode(limit, forKey: .limit)
    }

    enum CodingKeys: String, CodingKey { case matchAll, rules, sort, limit }
}

/// SmartEditor.svelte's model of the rules: which conditions each field takes, what a field
/// starts with when picked, and what is kept when saved.
public enum Smart {
    /// What a field's value is: it picks the field's conditions and its editor.
    public enum Kind: Sendable, Hashable {
        case text, number, days, flag, quality
    }

    /// The fields in the editor's order.
    public static let fields: [(String, Kind)] = [
        ("genre", .text),
        ("artist", .text),
        ("albumArtist", .text),
        ("album", .text),
        ("title", .text),
        ("year", .number),
        ("added", .days),
        ("favorite", .flag),
        ("albumFavorite", .flag),
        ("rating", .number),
        ("hiRes", .flag),
        ("lossless", .flag),
        ("format", .text),
        ("sampleRate", .number),
        ("bits", .number),
        ("duration", .number),
        ("quality", .quality),
        ("dr", .number),
        ("lra", .number),
    ]

    public static func ops(_ kind: Kind) -> [String] {
        switch kind {
        case .text: ["contains", "notContains", "is", "isNot", "startsWith"]
        case .number: ["is", "greater", "less", "isNot"]
        case .days: ["withinDays"]
        case .flag: ["isTrue", "isFalse"]
        case .quality: ["is", "isNot"]
        }
    }

    /// The quality check's words.
    public static let quality = ["genuine", "suspect", "unclear", "unchecked"]

    public static let sorts = ["album", "artist", "title", "year", "added", "duration", "favorited", "rating", "random"]

    /// A field the editor doesn't know (a newer app's) is taken as text: its value stays editable.
    public static func kind(of field: String) -> Kind {
        fields.first { $0.0 == field }?.1 ?? .text
    }

    /// A new rule, and the one a new smart playlist starts with.
    public static let newRule = SmartRule(field: "genre", op: "contains", value: "")

    /// The stars are offered where the listener has them switched on, or already uses them here.
    public static func fields(ratings: Bool, rules: [SmartRule]) -> [String] {
        fields.map(\.0).filter { $0 != "rating" || ratings || rules.contains { $0.field == "rating" } }
    }

    public static func sorts(ratings: Bool, sort: String) -> [String] {
        sorts.filter { $0 != "rating" || ratings || sort == "rating" }
    }

    /// `rule` with its field changed to `field`: a condition that field takes, and a value that fits.
    public static func withField(_ rule: SmartRule, _ field: String) -> SmartRule {
        let k = kind(of: field)
        let allowed = ops(k)
        var r = SmartRule(field: field, op: allowed.contains(rule.op) ? rule.op : allowed[0], value: rule.value)
        switch k {
        case .quality:
            r.value = "suspect"
        case .days:
            if r.value.isEmpty || !r.value.allSatisfy(\.isASCIIDigit) { r.value = "30" }
        case .flag:
            r.value = ""
        case .number where field == "rating":
            // "Rating" starts as "more than 3 stars": the list people come here for.
            if !(r.value.count == 1 && "012345".contains(r.value)) {
                r.op = "greater"
                r.value = "3"
            }
        default:
            break
        }
        return r
    }

    /// The rules as saved: a rule with nothing to compare with is left out (a yes or no needs
    /// none); the limit at least one, whole.
    public static func toSave(matchAll: Bool, rules: [SmartRule], sort: String, limited: Bool, limit: Double?) -> SmartRules {
        SmartRules(
            matchAll: matchAll,
            rules: rules.filter { kind(of: $0.field) == .flag || !$0.value.trimmingCharacters(in: .whitespaces).isEmpty },
            sort: sort,
            limit: limited ? max(1, Int((limit ?? 100).rounded())) : nil
        )
    }
}

extension Character {
    /// 0 to 9 (not the other scripts' digits: the engine parses ASCII).
    var isASCIIDigit: Bool { isASCII && isNumber }
}
