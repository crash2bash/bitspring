import Foundation

// Where listening stopped, kept across a quit, the end of the process, a restart and an update
// (``ResumeStore``), and offered back at the next start without a sound: the queue shows, the
// player shows its track paused at the place, and nothing is loaded in the core until Play.
// Android's Resume.kt, rule for rule; the files are the same JSON. The rules here are pure;
// ``PlayerStore`` applies them.

/// The remembered place as it is kept: the queue in play order (`paths`) with each entry's place
/// in the order it was added in (`straight`, `nextPlace`: what switching shuffle off goes back
/// to, see ``QueueState``), the entry listened to (`index`), how far into it (`position`,
/// seconds) and how long it is (`duration`, 0 when unknown), and when this was saved (`savedAt`,
/// unix ms). `labels`: what the queue calls the entries the library may not know (streaming
/// tracks, playlist lines, CUE tracks); `album` and `cover`: the current track's, when the core
/// said them (a streaming track's cover is an address; embedded art isn't kept).
public struct SavedPlace: Codable, Sendable, Hashable {
    public var paths: [String]
    public var straight: [Int] = []
    public var nextPlace = 0
    public var index = 0
    public var position: Double = 0
    public var duration: Double = 0
    public var savedAt: Int64 = 0
    public var labels: [String: SavedLabel] = [:]
    public var album: String?
    public var cover: String?

    public init(paths: [String], straight: [Int] = [], nextPlace: Int = 0, index: Int = 0, position: Double = 0, duration: Double = 0, savedAt: Int64 = 0, labels: [String: SavedLabel] = [:], album: String? = nil, cover: String? = nil) {
        self.paths = paths
        self.straight = straight
        self.nextPlace = nextPlace
        self.index = index
        self.position = position
        self.duration = duration
        self.savedAt = savedAt
        self.labels = labels
        self.album = album
        self.cover = cover
    }

    // (Every key but the queue may be missing: a file of another version.)
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        paths = try c.decode([String].self, forKey: .paths)
        straight = try c.decodeIfPresent([Int].self, forKey: .straight) ?? []
        nextPlace = try c.decodeIfPresent(Int.self, forKey: .nextPlace) ?? 0
        index = try c.decodeIfPresent(Int.self, forKey: .index) ?? 0
        position = try c.decodeIfPresent(Double.self, forKey: .position) ?? 0
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        savedAt = try c.decodeIfPresent(Int64.self, forKey: .savedAt) ?? 0
        labels = try c.decodeIfPresent([String: SavedLabel].self, forKey: .labels) ?? [:]
        album = try c.decodeIfPresent(String.self, forKey: .album)
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
    }

    public var queue: QueueState {
        var q = QueueState()
        q.paths = paths
        q.index = index
        q.straight = straight
        q.nextPlace = nextPlace
        return q
    }

    /// Something a start can show, or nil: an index inside the queue, an added order as long as
    /// the queue (else the play order is taken for it), a position that is a number and not past
    /// the end. A file is read back as it was written, but it may come from another version.
    public func checked() -> SavedPlace? {
        guard !paths.isEmpty, paths.indices.contains(index) else { return nil }
        let places: [Int]? = straight.count == paths.count && Set(straight).count == straight.count && straight.allSatisfy { $0 >= 0 } ? straight : nil
        let d = duration.isFinite && duration > 0 ? duration : 0
        var p = position.isFinite && position > 0 ? position : 0
        if d > 0 { p = min(p, d) }
        var out = self
        out.straight = places ?? Array(paths.indices)
        out.nextPlace = places.map { max(nextPlace, ($0.max() ?? -1) + 1) } ?? paths.count
        out.position = p
        out.duration = d
        return out
    }
}

extension SavedPlace {
    /// The place with its files found again where iOS moved the app's folder: its data folder
    /// (`…/Data/Application/<id>/`, where the music and the library are) can get another id with
    /// an update, and the paths kept name the old one. A path in another of these folders is
    /// taken to `home` (this run's folder) when the file is there (`exists`); anything else is
    /// left as it is (the Mac's paths, a file that is gone).
    public func relocated(home: String, exists: (String) -> Bool) -> SavedPlace {
        guard let mine = appFolder(home) else { return self }
        var moved: [String: String] = [:]
        for p in paths where moved[p] == nil {
            guard let theirs = appFolder(p), theirs != mine else { continue }
            let next = mine + p.dropFirst(theirs.count)
            if exists(Format.filePath(next)) { moved[p] = next }
        }
        guard !moved.isEmpty else { return self }
        var out = self
        out.paths = paths.map { moved[$0] ?? $0 }
        out.labels = Dictionary(labels.map { (moved[$0.key] ?? $0.key, $0.value) }) { a, _ in a }
        return out
    }
}

/// `…/Data/Application/<id>` at the start of `path`, if it is in an app's data folder.
private func appFolder(_ path: String) -> String? {
    guard let m = path.firstMatch(of: /^.*?\/Data\/Application\/[0-9A-Fa-f-]{36}/) else { return nil }
    return String(m.output)
}

public struct SavedLabel: Codable, Sendable, Hashable {
    public var title: String
    public var artist: String?

    public init(title: String, artist: String? = nil) {
        self.title = title
        self.artist = artist
    }
}

/// The few numbers that change while music plays, kept apart from the ``SavedPlace`` they go
/// with (`resume-position.json`): written every ten seconds, so a long queue isn't written again
/// each time. `of` is the ``SavedPlace/savedAt`` of the place they belong to; they count only
/// for it.
public struct SavedPosition: Codable, Sendable, Hashable {
    public var of: Int64
    public var index: Int
    public var position: Double
    public var duration: Double = 0
    public var savedAt: Int64 = 0

    public init(of: Int64, index: Int, position: Double, duration: Double = 0, savedAt: Int64 = 0) {
        self.of = of
        self.index = index
        self.position = position
        self.duration = duration
        self.savedAt = savedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        of = try c.decode(Int64.self, forKey: .of)
        index = try c.decode(Int.self, forKey: .index)
        position = try c.decode(Double.self, forKey: .position)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        savedAt = try c.decodeIfPresent(Int64.self, forKey: .savedAt) ?? 0
    }
}

/// The place `place` with the position kept after it, when that one belongs to it.
public func withPosition(_ place: SavedPlace, _ pos: SavedPosition?) -> SavedPlace {
    guard let pos, pos.of == place.savedAt, pos.index == place.index, pos.savedAt >= place.savedAt else { return place }
    var out = place
    out.position = pos.position
    out.duration = pos.duration > 0 ? pos.duration : place.duration
    out.savedAt = pos.savedAt
    return out
}

/// The player waits to resume: the queue's entry ``PlayerStore/index`` is shown as paused at
/// `position` (seconds) and nothing is loaded in the core; Play starts it there. `duration`: as
/// it was known when saved (0: unknown, the library says it). `album` and `cover`: the track's,
/// when the library may not know it (see ``SavedPlace``).
public struct Waiting: Sendable, Hashable {
    public var position: Double
    public var duration: Double = 0
    public var album: String?
    public var cover: String?

    public init(position: Double, duration: Double = 0, album: String? = nil, cover: String? = nil) {
        self.position = position
        self.duration = duration
        self.album = album
        self.cover = cover
    }

    /// Seeking while waiting moves the place, and no more: not past the end of a track `length`
    /// long (0: unknown).
    public func seek(_ seconds: Double, length: Double? = nil) -> Waiting {
        let length = length ?? duration
        var out = self
        out.position = min(max(seconds.isFinite ? seconds : 0, 0), length > 0 ? length : .greatestFiniteMagnitude)
        return out
    }

    /// Another entry of the queue is waiting now: from its start, known only by the library.
    public static let start = Waiting(position: 0)
}

/// Where in the queue listening is, as it is kept: entry `index`, `position` seconds into it.
public struct Spot: Sendable, Hashable {
    public var index: Int
    public var position: Double
    public var duration: Double
}

/// The place to keep, from the player's state: nil when there is nothing to resume (the queue is
/// empty). `waiting`: the player waits to resume (its place stays the place). `loaded`: the core
/// has a track of the queue loaded (`position` and `duration` are its, the index the queue's).
/// `ended`: the queue played to its end: its first track from the start, not "nothing". Anything
/// else (stopped, a track that didn't start, the playing entry taken out of the queue) keeps the
/// entry Play would start, from its start: the queue's, else its first.
public func spotToKeep(_ q: QueueState, waiting: Waiting?, loaded: Bool, ended: Bool, position: Double, duration: Double) -> Spot? {
    guard !q.paths.isEmpty else { return nil }
    let i: Int? = q.paths.indices.contains(q.index) ? q.index : nil
    if let waiting, let i { return Spot(index: i, position: waiting.position, duration: waiting.duration) }
    if ended { return Spot(index: 0, position: 0, duration: 0) }
    if loaded, let i {
        return Spot(index: i, position: position.isFinite && position > 0 ? position : 0, duration: duration.isFinite && duration > 0 ? duration : 0)
    }
    return Spot(index: i ?? 0, position: 0, duration: 0)
}

/// Whether the remembered entry `path` can still play: a streaming track when the build has
/// streaming and its service is signed in (`signedIn`: the services that are); a file when the
/// library lists it (`known`) or it is still there (`exists`, asked only for the others: the
/// library may be one scan behind, either way).
public func stillThere(_ path: String, known: Set<String>, signedIn: Set<String>, exists: (String) -> Bool) -> Bool {
    if let service = serviceOf(path) { return signedIn.contains(service) }
    return known.contains(path) || exists(Format.filePath(path))
}

/// What is left of a remembered queue after ``dropGone(_:waiting:keep:)``: the queue and the
/// waiting place.
public struct Kept: Sendable, Hashable {
    public var queue: QueueState
    public var waiting: Waiting
}

/// The remembered queue `q` without the entries `keep` says are gone, quietly. The waiting entry
/// still there stays it, at its place; gone, the next one still there takes its place from its
/// start (past the end, the queue's first one left). Nil when nothing is left to resume.
public func dropGone(_ q: QueueState, waiting: Waiting, keep: (String) -> Bool) -> Kept? {
    let left = q.paths.indices.filter { keep(q.paths[$0]) }
    guard !left.isEmpty else { return nil }
    guard left.count != q.paths.count else { return Kept(queue: q, waiting: waiting) }
    var queue = q
    queue.paths = left.map { q.paths[$0] }
    queue.straight = left.map { q.straight.indices.contains($0) ? q.straight[$0] : $0 }
    if let same = left.firstIndex(of: q.index) {
        queue.index = same
        return Kept(queue: queue, waiting: waiting)
    }
    queue.index = left.firstIndex { $0 > q.index } ?? 0
    return Kept(queue: queue, waiting: .start)
}

/// What a key does while the player waits to resume: start entry `index` (through the usual
/// start, with its loading and its errors) `at` seconds in; or, with no `index`, move the place
/// to `at` and no more, without a sound.
public struct WaitingMove: Sendable, Hashable {
    public var index: Int?
    public var at: Double
}

/// Play: the entry waited at, at the place. Nil: no entry to start.
public func waitingPlay(_ q: QueueState, _ waiting: Waiting) -> WaitingMove? {
    q.paths.indices.contains(q.index) ? WaitingMove(index: q.index, at: waiting.position) : nil
}

/// Next: the entry after, from its start (the first after the last one, with the queue on
/// repeat). Nil: none.
public func waitingNext(_ q: QueueState, repeatMode: String) -> WaitingMove? {
    if q.index < q.paths.count - 1 { return WaitingMove(index: q.index + 1, at: 0) }
    if repeatMode == "all" && !q.paths.isEmpty { return WaitingMove(index: 0, at: 0) }
    return nil
}

/// Previous: the entry before, from its start (the last before the first one, with the queue on
/// repeat); at the queue's first, the place goes back to its start.
public func waitingPrevious(_ q: QueueState, repeatMode: String) -> WaitingMove {
    if q.index > 0 { return WaitingMove(index: q.index - 1, at: 0) }
    if repeatMode == "all" && !q.paths.isEmpty { return WaitingMove(index: q.paths.count - 1, at: 0) }
    return WaitingMove(index: nil, at: 0)
}

/// Entry `removed` taken out of the queue while the player waits to resume it: the entry after it
/// waits in its place, from its start (the one before, when it was the last). `rest` is the queue
/// without it (``QueueState/removing(at:)``). Nil when nothing is left.
public func waitingAfterRemoval(_ rest: QueueState, removed: Int) -> QueueState? {
    guard !rest.paths.isEmpty else { return nil }
    var out = rest
    out.index = removed < rest.paths.count ? removed : rest.paths.count - 1
    return out
}
