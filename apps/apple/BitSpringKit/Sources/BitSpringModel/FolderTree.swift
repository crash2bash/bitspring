import Foundation

// The library's Folders section: the tracks by the folders their files are in, from the
// library folders down (Android's FolderTree.kt, rule for rule). Built from the library's own
// list (what the scan found), not from the disk: a folder shows once a scan has found music in
// it, a folder with no music in it (scans, artwork) never shows, and a CD image with a CUE sheet
// shows as its tracks.

/// A folder holding library tracks, itself or somewhere below. Made whole by
/// ``FolderTree/build(tracks:libraryFolders:order:hasCover:)`` and never changed after (so it
/// can be built off the main actor and handed to the screens).
public final class FolderNode: @unchecked Sendable, Identifiable {
    /// The folder's path (the one the files' paths start with).
    public let path: String
    /// Its parent in the tree: nil for a top folder (a library folder). (The tree holds every
    /// folder; a child doesn't keep its parent alive.)
    public private(set) weak var parent: FolderNode?

    public var id: String { path }
    public var name: String { FolderPlace.name(path) }

    /// The folders right inside, in name order.
    public private(set) var folders: [FolderNode] = []
    /// The tracks whose files are right inside, in file name order (a CUE image's in sheet order).
    public private(set) var tracks: [LibTrack] = []

    /// How many tracks there are here and below, and how long they play.
    public private(set) var trackCount = 0
    public private(set) var duration: Double = 0

    /// The best resolution here and below (bits nil for lossy only), and whether any track is hi-res.
    public private(set) var maxBits: Int?
    public private(set) var maxRate = 0
    public private(set) var hiRes = false

    /// The one format of every track here and below ("FLAC"), or nil when they differ.
    public private(set) var format: String?

    /// An album whose cover stands for the folder: the first one with a cover, its own files first.
    public private(set) var coverAlbum: String?

    /// Whether a track right here comes from a CD image cut by a CUE sheet.
    public private(set) var cue = false

    /// The album when every track here and below is from one (its page can open), else nil.
    public private(set) var albumId: String?

    init(path: String, parent: FolderNode?) {
        self.path = path
        self.parent = parent
    }

    /// Keeps the better of the resolution so far and `bits`/`rate`, as a pair from one track
    /// (24/48 and 16/96 make 24/48, not an invented 24/96): more bits first, then the higher
    /// rate; DSD (1 bit) below any PCM.
    private func best(_ bits: Int?, _ rate: Int) {
        let b = bits ?? 0
        let now = maxBits ?? 0
        if maxRate == 0 || b > now || (b == now && rate > maxRate) {
            maxBits = bits
            maxRate = rate
        }
    }

    /// Every track here and below, in the order shown: the folders first, then the files here.
    public func allTracks() -> [LibTrack] {
        allTracks { $0 }
    }

    /// Everything below, each folder's own tracks put in order by `each` (the order chosen for a
    /// folder's tracks); the folders still first, in name order.
    public func allTracks(_ each: ([LibTrack]) -> [LibTrack]) -> [LibTrack] {
        var out: [LibTrack] = []
        out.reserveCapacity(trackCount)
        collect(&out, each)
        return out
    }

    private func collect(_ into: inout [LibTrack], _ each: ([LibTrack]) -> [LibTrack]) {
        for f in folders { f.collect(&into, each) }
        into.append(contentsOf: each(tracks))
    }

    /// The folders from the top down to this one (this one last).
    public func chain() -> [FolderNode] {
        var out: [FolderNode] = []
        var at: FolderNode? = self
        while let f = at {
            out.append(f)
            at = f.parent
        }
        return out.reversed()
    }

    func child(_ path: String) -> FolderNode {
        let c = FolderNode(path: path, parent: self)
        folders.append(c)
        return c
    }

    func add(_ track: LibTrack) {
        tracks.append(track)
    }

    /// Sorts everything below and works the sums out, the deepest folders first.
    func finish(_ order: TextOrder, _ hasCover: (String) -> Bool) {
        for f in folders { f.finish(order, hasCover) }
        folders.sort { a, b in
            let c = order.compare(a.name, b.name)
            return c != .orderedSame ? c == .orderedAscending : a.path < b.path
        }
        // (Each track's file, its name and its place in the file worked out once, not at every
        // comparison.)
        let places = tracks.map(TrackPlace.init)
        tracks = places.sorted { TrackPlace.before($0, $1, order) }.map(\.track)

        var formats = Set<String>()
        var albums = Set<String>()
        var mixed = false
        var anyAlbumless = false
        for t in tracks {
            trackCount += 1
            duration += t.duration
            if t.lossless && t.sampleRate > 0 { best(t.bits, t.sampleRate) }
            if t.hiRes { hiRes = true }
            formats.insert(t.format)
            if t.albumId.isEmpty { anyAlbumless = true } else { albums.insert(t.albumId) }
            if t.path.contains("#cue:") { cue = true }
            // (The album's cover, wherever it comes from: embedded, or cover.jpg beside the files.)
            if coverAlbum == nil && !t.albumId.isEmpty && hasCover(t.albumId) { coverAlbum = t.albumId }
        }
        for f in folders {
            trackCount += f.trackCount
            duration += f.duration
            if f.maxRate > 0 { best(f.maxBits, f.maxRate) }
            if f.hiRes { hiRes = true }
            if let fmt = f.format { formats.insert(fmt) } else { mixed = true }
            if let a = f.albumId { albums.insert(a) } else { anyAlbumless = true }
            if coverAlbum == nil { coverAlbum = f.coverAlbum }
        }
        format = !mixed && formats.count == 1 ? formats.first : nil
        albumId = !anyAlbumless && albums.count == 1 ? albums.first : nil
    }
}

/// The tree: the top folders and every folder by its path.
public final class FolderTree: @unchecked Sendable {
    /// The library folders that hold tracks, in name order.
    public let roots: [FolderNode]
    private let byPath: [String: FolderNode]

    private init(roots: [FolderNode], byPath: [String: FolderNode]) {
        self.roots = roots
        self.byPath = byPath
    }

    /// The folder at `path`, if it holds tracks (itself or below).
    public func find(_ path: String?) -> FolderNode? {
        path.flatMap { byPath[$0] }
    }

    /// Where the section starts: with one library folder, inside it (no list of one to tap
    /// through); with several, the list of them (nil).
    public var start: FolderNode? { roots.count == 1 ? roots[0] : nil }

    /// The folder at `path`, or else the nearest folder above it still in the tree (a filter can
    /// leave a folder empty for a while; a scan can take it away), or else where the section starts.
    public func nearest(_ path: String?) -> FolderNode? {
        guard var p = path else { return start }
        while true {
            if let f = byPath[p] { return f }
            let up = FolderPlace.parent(p)
            if up == p { return start }
            p = up
        }
    }

    /// The folder above `node` as the section shows it: nil for the start.
    public func up(_ node: FolderNode) -> FolderNode? {
        node === start ? nil : node.parent
    }

    /// The folder holding the file of the track at `path` (a CUE track's: its image's), if in the tree.
    public func folderOf(_ path: String) -> FolderNode? {
        byPath[FolderPlace.parent(Format.filePath(path))]
    }

    /// The folder that follows `node` when everything is played in the order shown (a folder's
    /// folders before its own files, so after the last folder inside one come that one's files,
    /// then the folder beside it). Folders with no files of their own are passed. Nil after the
    /// last one.
    public func after(_ node: FolderNode) -> FolderNode? {
        var n = nextInOrder(node)
        while let f = n, f.tracks.isEmpty { n = nextInOrder(f) }
        return n
    }

    private func nextInOrder(_ n: FolderNode) -> FolderNode? {
        let beside = n.parent?.folders ?? roots
        guard let i = beside.firstIndex(where: { $0 === n }) else { return nil }
        guard i + 1 < beside.count else { return n.parent }
        var first = beside[i + 1]
        while let inner = first.folders.first { first = inner }
        return first
    }

    /// The search inside `from` (everywhere for nil): the folders whose names hold `term` (lower
    /// case), and the tracks whose title, artist, album or file name do, each in the order shown.
    public func search(_ from: FolderNode?, _ term: String) -> (folders: [FolderNode], tracks: [LibTrack]) {
        var folders: [FolderNode] = []
        var tracks: [LibTrack] = []
        func walk(_ f: FolderNode) {
            for c in f.folders {
                if c.name.lowercased().contains(term) { folders.append(c) }
                walk(c)
            }
            for t in f.tracks where trackMatches(t, term) { tracks.append(t) }
        }
        if let from {
            walk(from)
        } else {
            for r in roots {
                if r.name.lowercased().contains(term) { folders.append(r) }
                walk(r)
            }
        }
        return (folders, tracks)
    }

    /// The tree of `tracks` under `libraryFolders`. A track outside all of them makes its own
    /// folder a top one. `hasCover`: whether the album with this id has a cover to show.
    public static func build(tracks: [LibTrack], libraryFolders: [String], order: TextOrder, hasCover: (String) -> Bool) -> FolderTree {
        // The deepest library folder that holds a path is its top (one folder can sit inside another).
        var seen = Set<String>()
        let tops = libraryFolders
            .map { f -> String in
                var t = f
                while t.count > 1, t.hasSuffix("/") { t.removeLast() }
                return t.isEmpty ? f : t
            }
            .filter { seen.insert($0).inserted }
            .sorted { $0.count > $1.count }
        var byPath: [String: FolderNode] = [:]
        var roots: [FolderNode] = []

        func node(_ dir: String, _ top: String) -> FolderNode {
            if let f = byPath[dir] { return f }
            let up = FolderPlace.parent(dir)
            // (At its top, or a path that never reaches its top: a root of its own rather than a loop.)
            if dir == top || up == dir {
                let f = FolderNode(path: dir, parent: nil)
                byPath[dir] = f
                roots.append(f)
                return f
            }
            let f = node(up, top).child(dir)
            byPath[dir] = f
            return f
        }

        for t in tracks {
            let dir = FolderPlace.parent(Format.filePath(t.path))
            let top = tops.first { FolderPlace.isInside(dir, $0) } ?? dir
            node(dir, top).add(t)
        }
        for r in roots { r.finish(order, hasCover) }
        roots.sort { a, b in
            let c = order.compare(a.name, b.name)
            return c != .orderedSame ? c == .orderedAscending : a.path < b.path
        }
        return FolderTree(roots: roots, byPath: byPath)
    }
}

/// Whether the search `term` (lower case) is in the track's title, artist, album or file name.
private func trackMatches(_ t: LibTrack, _ term: String) -> Bool {
    t.title.lowercased().contains(term)
        || t.artist?.lowercased().contains(term) == true
        || t.albumArtist?.lowercased().contains(term) == true
        || t.album?.lowercased().contains(term) == true
        || FolderPlace.name(Format.filePath(t.path)).lowercased().contains(term)
}

/// A track's place in its folder: its file, that file's name, where it starts in the file.
private struct TrackPlace {
    let track: LibTrack
    let file: String
    let name: String
    let start: Int64

    init(_ track: LibTrack) {
        self.track = track
        file = Format.filePath(track.path)
        name = FolderPlace.name(file)
        start = Self.startInFile(track.path)
    }

    /// Where a track starts in its file: a CUE track's frame, a SACD image's track number; 0 for
    /// a whole file.
    static func startInFile(_ path: String) -> Int64 {
        guard path.contains("#") else { return 0 }
        if let m = path.firstMatch(of: /#cue:(\d+)-/), let n = Int64(m.1) { return n }
        if let m = path.firstMatch(of: /#sacd:(\d+)$/), let n = Int64(m.1) { return n }
        return 0
    }

    /// The files of a folder in name order ("2" before "10"), a CUE or SACD image's tracks in
    /// its own order.
    static func before(_ a: TrackPlace, _ b: TrackPlace, _ order: TextOrder) -> Bool {
        if a.file == b.file {
            return a.start != b.start ? a.start < b.start : a.track.path < b.track.path
        }
        let c = order.compare(a.name, b.name)
        return c != .orderedSame ? c == .orderedAscending : a.file < b.file
    }
}

extension FolderPlace {
    /// The deepest folder all of `paths`' files are in (a CUE track's: its image's); nil for none.
    /// What an album's "Show in Folders" opens.
    public static func common(_ paths: [String]) -> String? {
        guard let first = paths.first else { return nil }
        var common = parent(Format.filePath(first))
        for p in paths {
            let file = Format.filePath(p)
            while !isInside(file, common) && parent(common) != common { common = parent(common) }
        }
        return common
    }
}
