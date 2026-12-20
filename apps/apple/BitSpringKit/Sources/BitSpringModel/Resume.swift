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
/// said them (a streaming track's cover is an address; embedded art isn't kept). `bookmarks`
/// (Apple only, which Android ignores): the Mac App Store sandbox's security-scoped bookmarks
/// (base64) of the files and folders handed over from outside the library that queue entries
/// are in, by the path each was handed over at: without them a sandboxed app can't open those
/// files again after a quit (see ``FileAccess``). Nil when there are none.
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
    public var bookmarks: [String: String]?

    public init(paths: [String], straight: [Int] = [], nextPlace: Int = 0, index: Int = 0, position: Double = 0, duration: Double = 0, savedAt: Int64 = 0, labels: [String: SavedLabel] = [:], album: String? = nil, cover: String? = nil, bookmarks: [String: String]? = nil) {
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
        self.bookmarks = bookmarks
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
        bookmarks = try c.decodeIfPresent([String: String].self, forKey: .bookmarks)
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
    /// Places in the added order too big to count on from (a damaged file: adding to the queue
    /// would overflow) are taken as the same order counted again from 0.
    public func checked() -> SavedPlace? {
        guard !paths.isEmpty, paths.indices.contains(index) else { return nil }
        var places: [Int]? = straight.count == paths.count && Set(straight).count == straight.count && straight.allSatisfy { $0 >= 0 } ? straight : nil
        var next = nextPlace
        if let given = places, next >= Self.placeLimit || given.contains(where: { $0 >= Self.placeLimit }) {
            places = compactOrder(given)
            next = given.count
        }
        let d = Self.plausible(duration) ? duration : 0
        var p = Self.plausible(position) ? position : 0
        if d > 0 { p = min(p, d) }
        var out = self
        out.straight = places ?? Array(paths.indices)
        out.nextPlace = places.map { max(next, ($0.max() ?? -1) + 1) } ?? paths.count
        out.position = p
        out.duration = d
        return out
    }

    /// More places than any queue is ever given (one a second for millions of years): past it a
    /// file is damaged.
    static let placeLimit = 1 << 48

    /// Longer than any track (almost four months): a time past it is from a damaged file, and
    /// a number that big would trap where it is turned into whole seconds (``Format/clock(_:)``).
    static let timeLimit: Double = 1e7

    /// A time (seconds) a track can be at: a number, above 0, within ``timeLimit``.
    static func plausible(_ seconds: Double) -> Bool {
        seconds.isFinite && seconds > 0 && seconds <= timeLimit
    }
}

/// `places` (distinct) as 0, 1, 2… in the same order.
private func compactOrder(_ places: [Int]) -> [Int] {
    var out = [Int](repeating: 0, count: places.count)
    for (rank, i) in places.indices.sorted(by: { places[$0] < places[$1] }).enumerated() {
        out[i] = rank
    }
    return out
}

extension SavedPlace {
    /// The place with the entries in a folder (or a file) handed over that has moved since
    /// (`roots`: where it was → where it is now, as its bookmark found it) found there. Items
    /// handed over may overlap (a folder and a file in it, both moved): an entry follows its own
    /// file's bookmark first, else the innermost folder it is in.
    public func moving(_ roots: [String: String]) -> SavedPlace {
        let roots = roots.filter { $0.key != $0.value }
        guard !roots.isEmpty else { return self }
        // (Longest first: the file itself is longer than any folder it is in, an inner folder
        // than an outer one.)
        let order = roots.sorted { $0.key.count != $1.key.count ? $0.key.count > $1.key.count : $0.key < $1.key }
        func moved(_ p: String) -> String {
            for (from, to) in order {
                if p == from { return to }
                if p.hasPrefix(from.hasSuffix("/") ? from : from + "/") || p.hasPrefix(from + "#") {
                    return to + p.dropFirst(from.count)
                }
            }
            return p
        }
        var out = self
        out.paths = paths.map(moved)
        out.labels = Dictionary(labels.map { (moved($0.key), $0.value) }) { a, _ in a }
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
        guard appFolder(home) != nil else { return self }
        var moved: [String: String] = [:]
        for p in paths where moved[p] == nil {
            if let next = relocatedPath(p, home: home, exists: exists) { moved[p] = next }
        }
        guard !moved.isEmpty else { return self }
        var out = self
        out.paths = paths.map { moved[$0] ?? $0 }
        out.labels = Dictionary(labels.map { (moved[$0.key] ?? $0.key, $0.value) }) { a, _ in a }
        return out
    }
}

/// `path` (a file, a CUE track, a folder) in another of iOS's app data folders, taken to `home`'s
/// (this run's) when it is there (`exists`, asked of the file or folder itself); nil otherwise
/// (the Mac's paths, this run's own, something gone). What follows the app's folder after an
/// update: the queue kept, the folder open in Folders, the folder a queue was started from.
public func relocatedPath(_ path: String, home: String, exists: (String) -> Bool) -> String? {
    guard let mine = appFolder(home), let theirs = appFolder(path), theirs != mine else { return nil }
    let next = mine + path.dropFirst(theirs.count)
    // (A file in an archive is there when the archive is.)
    return exists(Format.filePath(next)) || Format.archivesOf(next).contains(where: exists) ? next : nil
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
/// empty). `waiting`: the player waits to resume (its place stays the place). `loaded`: the path
/// of the track the core has loaded (`position` and `duration` are its), nil when none; they
/// count only when it is the queue's entry (a track that didn't start leaves the one before
/// loaded, and its place isn't the new entry's). `ended`: the queue played to its end: its
/// first track from the start, not "nothing". Anything else (stopped, a track that didn't
/// start, the playing entry taken out of the queue) keeps the entry Play would start, from its
/// start: the queue's, else its first.
public func spotToKeep(_ q: QueueState, waiting: Waiting?, loaded: String?, ended: Bool, position: Double, duration: Double) -> Spot? {
    guard !q.paths.isEmpty else { return nil }
    let i: Int? = q.paths.indices.contains(q.index) ? q.index : nil
    if let waiting, let i { return Spot(index: i, position: waiting.position, duration: waiting.duration) }
    if ended { return Spot(index: 0, position: 0, duration: 0) }
    if let loaded, let i, q.paths[i] == loaded {
        return Spot(index: i, position: position.isFinite && position > 0 ? position : 0, duration: duration.isFinite && duration > 0 ? duration : 0)
    }
    return Spot(index: i ?? 0, position: 0, duration: 0)
}

/// Whether the remembered entry `path` can still play: a streaming track when the build has
/// streaming and its service is signed in (`signedIn`: the services that are; nil when that
/// couldn't be asked: kept, not knowing); a file when the library lists it (`known`) or it is
/// still there (`exists`: a file at that path, asked only for the others: the library may be one
/// scan behind, either way; a track in an archive: when the archive is), or when it is in a file or folder handed over whose access didn't come back
/// (`unreachable`, see ``FileAccess``): not knowing, it stays, and says so if it is played.
public func stillThere(_ path: String, known: Set<String>, signedIn: Set<String>?, unreachable: [String] = [], exists: (String) -> Bool) -> Bool {
    if let service = serviceOf(path) { return signedIn.map { $0.contains(service) } ?? true }
    // (A track on the network: whether its server is there can't be told now. Kept; if it isn't,
    // playing it says so.)
    if isNetworkPath(path) { return true }
    if known.contains(path) { return true }
    let file = Format.filePath(path)
    if unreachable.contains(where: { FileAccess.covers($0, file) }) { return true }
    return exists(file) || Format.archivesOf(path).contains(where: exists)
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
