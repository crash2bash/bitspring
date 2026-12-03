import BitSpringCore
import Foundation
import Observation

// A song's words as the `lyrics` command answers them (api.ts's Lyrics; the engine's
// lyrics.rs), Lyrics.svelte's timing (which line is sung at a position, and where the position
// is between two polls), and the lookup with its states. Android's core/Lyrics.kt is the twin.

public struct LyricsLine: Codable, Sendable, Hashable {
    /// Seconds into the track; nil for lyrics not timed to the music.
    public var time: Double?
    /// Empty: an instrumental break.
    public var text: String

    public init(time: Double?, text: String) {
        self.time = time
        self.text = text
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = try c.decodeIfPresent(Double.self, forKey: .time)
        text = try c.value(.text, or: "")
    }
}

public struct Lyrics: Codable, Sendable, Hashable {
    public var lines: [LyricsLine]
    /// Every line has a time.
    public var synced: Bool
    /// "sidecar" (an .lrc beside the track) | "embedded" (the file's tags) | "online" (LRCLIB).
    public var source: String

    public init(lines: [LyricsLine], synced: Bool, source: String) {
        self.lines = lines
        self.synced = synced
        self.source = source
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lines = try c.value(.lines, or: [])
        synced = try c.value(.synced, or: false)
        source = try c.value(.source, or: "embedded")
    }

    /// Where they came from, in words (`lyrics.from*`); untimed ones say so too.
    public func sourceKey() -> String {
        switch source {
        case "online": "lyrics.fromLrclib"
        case "sidecar": "lyrics.fromLrc"
        default: "lyrics.fromFile"
        }
    }
}

public enum LyricsTiming {
    /// A line shows this much before its time: the eye gets there as the voice does.
    public static let lead = 0.15
    /// Between two polls the position runs on from the last one, never more than this: a stall
    /// must not run the words ahead.
    public static let maxRunOn = 0.6
    /// After the listener scrolls, the view leaves them be for this long.
    public static let handsOff: Duration = .seconds(4)
    /// Where the sung line rests: this far down the view (a third, where the eye rests).
    public static let rest = 0.36

    /// The lines to show: a long intro gets the break marker too, so the first words aren't lit
    /// before they're sung.
    public static func rows(_ l: Lyrics) -> [LyricsLine] {
        if l.synced, (l.lines.first?.time ?? 0) > 4 { return [LyricsLine(time: 0, text: "")] + l.lines }
        return l.lines
    }

    /// The line sung at `pos` (seconds): the last whose time has come, `lead` early; -1 before
    /// the first.
    public static func lineAt(_ rows: [LyricsLine], _ pos: Double) -> Int {
        var i = -1
        for (k, row) in rows.enumerated() {
            guard let time = row.time, time <= pos + lead else { break }
            i = k
        }
        return i
    }

    /// The position now: the last report's, run on by the time since it came while the music
    /// runs (never more than ``maxRunOn``).
    public static func position(reported: Double, since: Double, running: Bool) -> Double {
        running ? reported + min(max(since, 0), maxRunOn) : reported
    }

    /// Whether a line reads right to left: by its first letter that has a direction (the web
    /// UI's `dir="auto"`), so an Arabic line in an English song and an English line in an
    /// Arabic UI each run their own way.
    public static func isRightToLeft(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            // Hebrew, Arabic, Syriac, Thaana, NKo, Samaritan, Mandaic, Arabic Extended, the
            // presentation forms.
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF:
                return true
            default:
                if scalar.properties.isAlphabetic { return false }
            }
        }
        return false
    }
}

/// The lookup of the playing track's lyrics (Lyrics.svelte's `lookup`), and those already found
/// this run (path and whether online was allowed): going back to the Lyrics face or to a track
/// shows them at once. "None" is kept too; a failed lookup is not.
@MainActor
@Observable
public final class LyricsStore {
    public enum Phase: Sendable, Hashable {
        case loading
        case done(Lyrics?)
        /// LRCLIB couldn't be reached (only an online lookup fails: the file's own never does).
        case failed
    }

    /// What the lookup is for: the track as it needs it.
    public struct Ask: Sendable, Hashable {
        public var path: String
        public var title: String
        public var artist: String?
        public var album: String?
        public var duration: Double
        public var online: Bool

        public init(path: String, title: String, artist: String?, album: String?, duration: Double, online: Bool) {
            self.path = path
            self.title = title
            self.artist = artist
            self.album = album
            self.duration = duration
            self.online = online
        }

        var key: String { "\(path)\n\(online)" }
    }

    public private(set) var phase: Phase = .loading
    /// Which track ``phase`` is about.
    public private(set) var shown: Ask?
    /// Bumped by "Try again": the face asks again.
    public private(set) var attempt = 0

    @ObservationIgnored private let api: PlayerApi
    @ObservationIgnored private var found: [String: Lyrics?] = [:]

    public init(api: PlayerApi) {
        self.api = api
    }

    public var lyrics: Lyrics? {
        if case .done(let l) = phase { return l }
        return nil
    }

    /// Look the track up (the face's task, again whenever the track, the online switch or the
    /// attempt changes).
    public func look(_ ask: Ask) async {
        shown = ask
        if let done = found[ask.key] {
            phase = .done(done)
            return
        }
        phase = .loading
        do {
            let l = try await api.lyrics(path: ask.path, title: ask.title, artist: ask.artist, album: ask.album, duration: ask.duration > 0 ? ask.duration : nil, online: ask.online)
            found[ask.key] = .some(l)
            if shown == ask { phase = .done(l) }
        } catch {
            if shown == ask, !Task.isCancelled { phase = .failed }
        }
    }

    /// "Try again" after LRCLIB couldn't be reached.
    public func retry() {
        attempt += 1
    }

    /// The lookups kept for these files are stale (their tags were edited).
    public func forget(_ paths: some Sequence<String>) {
        for path in paths {
            found["\(path)\ntrue"] = nil
            found["\(path)\nfalse"] = nil
        }
    }
}
