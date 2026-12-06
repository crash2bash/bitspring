import BitSpringCore
import Foundation
import Observation

// The tag editor (TagEditor.svelte): what it edits for one track or a whole album, which album
// fields show "several values", what it sends (`edit_tags`, the engine's tags.rs), and the save
// with its progress and the files that failed.

/// What to change in a file's tags (tags.rs's `TagEdit`): nil leaves a field as it is, ""
/// removes it, anything else sets it.
public struct TagEdit: Codable, Sendable, Hashable {
    public var title: String?
    public var artist: String?
    public var album: String?
    public var albumArtist: String?
    public var genre: String?
    public var year: String?
    public var trackNumber: String?
    public var discNumber: String?

    public init(title: String? = nil, artist: String? = nil, album: String? = nil, albumArtist: String? = nil, genre: String? = nil, year: String? = nil, trackNumber: String? = nil, discNumber: String? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.genre = genre
        self.year = year
        self.trackNumber = trackNumber
        self.discNumber = discNumber
    }

    public var isEmpty: Bool { self == TagEdit() }
}

/// A file whose tags couldn't be written, and why (the core's words); it was left as it was.
public struct TagFailure: Codable, Sendable, Hashable {
    public var path: String
    public var error: String

    public init(path: String, error: String) {
        self.path = path
        self.error = error
    }
}

/// The editor's fields and rows for a set of library tracks, as TagEditor.svelte works them out.
public struct TagDraft: Sendable, Hashable {
    /// The fields one value of which goes into every track.
    public enum AlbumField: String, CaseIterable, Sendable, Hashable {
        case album, albumArtist, artist, year, genre

        /// Its label (`tags.*`).
        public var labelKey: String { "tags.\(rawValue)" }
    }

    /// One track's own fields.
    public struct Row: Sendable, Hashable, Identifiable {
        public var path: String
        public var number: String
        public var title: String
        public var artist: String

        public var id: String { path }
    }

    /// What an album field holds across the tracks: the one value, or "several values".
    public struct Common: Sendable, Hashable {
        public var value: String
        public var mixed: Bool
    }

    /// A track whose tags can be written here: not DSD, not a part of a CUE image or SACD ISO
    /// (TagEditor.svelte's `editable`; the core refuses a few more kinds itself).
    public static func editable(_ path: String) -> Bool {
        let lower = path.lowercased()
        return !path.contains("#cue:") && !path.contains("#sacd:") && !lower.hasSuffix(".dsf") && !lower.hasSuffix(".dff")
    }

    /// The same for a library track, as the core says it (`tagsEditable`); from a core that
    /// doesn't say, by its name and by what it holds: DSD in a container that holds PCM too
    /// (WavPack's .wv) is 1-bit to the library, and the core won't write it.
    public static func editable(_ track: LibTrack) -> Bool {
        track.tagsEditable ?? (editable(track.path) && track.bits != 1)
    }

    /// The tracks that can be written.
    public let writable: [LibTrack]
    /// How many of those given can't be.
    public let readOnly: Int
    /// Each album field as it was.
    public let start: [AlbumField: Common]
    /// Each album field as typed.
    public var album: [AlbumField: String]
    /// The album fields typed into: only those are written.
    public var touched: Set<AlbumField> = []
    public var rows: [Row]
    private let original: [String: Row]

    public init(tracks: [LibTrack]) {
        let writable = tracks.filter { Self.editable($0) }
        self.writable = writable
        readOnly = tracks.count - writable.count
        var start: [AlbumField: Common] = [:]
        for f in AlbumField.allCases {
            let values = Set(writable.map { Self.value(f, of: $0) })
            start[f] = values.count == 1 ? Common(value: values.first!, mixed: false) : Common(value: "", mixed: true)
        }
        self.start = start
        album = start.mapValues(\.value)
        let rows = writable.map { Row(path: $0.path, number: $0.trackNumber.map(String.init) ?? "", title: $0.title, artist: $0.artist ?? "") }
        self.rows = rows
        original = Dictionary(rows.map { ($0.path, $0) }) { a, _ in a }
    }

    static func value(_ f: AlbumField, of t: LibTrack) -> String {
        switch f {
        case .album: t.album ?? ""
        case .albumArtist: t.albumArtist ?? ""
        case .artist: t.artist ?? ""
        case .year: t.year ?? ""
        case .genre: t.genre ?? ""
        }
    }

    /// The field shows "several values" as its placeholder: the tracks differ, and nothing has
    /// been typed into it.
    public func isMixed(_ f: AlbumField) -> Bool {
        (start[f]?.mixed ?? false) && !touched.contains(f)
    }

    /// An album field typed into. One artist for the whole album: written into every track's row.
    public mutating func setAlbum(_ f: AlbumField, _ v: String) {
        album[f] = v
        touched.insert(f)
        if f == .artist {
            for i in rows.indices { rows[i].artist = v }
        }
    }

    /// What to write into `row`'s file: the album fields typed into, and its own fields that
    /// changed.
    public func edit(for row: Row) -> TagEdit {
        var e = TagEdit()
        let typed = { (f: AlbumField) in touched.contains(f) ? (album[f] ?? "").trimmingCharacters(in: .whitespaces) : nil }
        e.album = typed(.album)
        e.albumArtist = typed(.albumArtist)
        e.year = typed(.year)
        e.genre = typed(.genre)
        let o = original[row.path]
        let title = row.title.trimmingCharacters(in: .whitespaces)
        if title != o?.title { e.title = title }
        let artist = row.artist.trimmingCharacters(in: .whitespaces)
        if artist != o?.artist { e.artist = artist }
        let number = row.number.trimmingCharacters(in: .whitespaces)
        if number != o?.number { e.trackNumber = number }
        return e
    }

    /// Every file with something to write, in the rows' order.
    public var edits: [(String, TagEdit)] {
        rows.map { ($0.path, edit(for: $0)) }.filter { !$0.1.isEmpty }
    }
}

/// The tag editor open (a sheet): the draft, the save in progress and the files that failed.
/// Held by the app above the screens, so a fold or a resize keeps what has been typed.
@MainActor
@Observable
public final class TagEditor: Identifiable {
    public nonisolated let id = UUID()
    public var draft: TagDraft
    /// Saving: how many files are done of how many.
    public private(set) var saving: (done: Int, total: Int)?
    /// "file.mka: the reason", one per file that failed (or a command's error, worded).
    public private(set) var failures: [String] = []
    /// Saved with nothing failing: the sheet closes.
    public private(set) var finished = false

    @ObservationIgnored private let api: PlayerApi
    @ObservationIgnored private let saved: @MainActor ([(String, TagEdit)]) -> Void

    /// `saved`: what was written (the library follows the files, the player its track).
    public init(tracks: [LibTrack], api: PlayerApi, saved: @escaping @MainActor ([(String, TagEdit)]) -> Void) {
        draft = TagDraft(tracks: tracks)
        self.api = api
        self.saved = saved
    }

    public var isSaving: Bool { saving != nil }

    /// Write the changes, a few files at a time, so the count moves and one bad file doesn't
    /// hold up the rest. `errorText` words a command's own failure.
    public func save(errorText: @escaping @MainActor (EngineError) -> String) async {
        let edits = draft.edits
        guard !edits.isEmpty else {
            finished = true
            return
        }
        failures = []
        saving = (0, edits.count)
        var done: [(String, TagEdit)] = []
        for start in stride(from: 0, to: edits.count, by: 4) {
            let part = Array(edits[start..<min(start + 4, edits.count)])
            do {
                let failed = try await api.editTags(part)
                let bad = Set(failed.map(\.path))
                for f in failed { failures.append("\(URL(filePath: f.path).lastPathComponent): \(f.error)") }
                done += part.filter { !bad.contains($0.0) }
            } catch {
                failures.append(errorText(engineError(error)))
            }
            saving = (min(start + 4, edits.count), edits.count)
        }
        saving = nil
        saved(done)
        if failures.isEmpty { finished = true }
    }
}
