import Foundation

// The library's data, as the `library_*` commands answer it (api.ts's `Album`, `LibTrack`,
// `LibraryStatus`, `LibrarySubfolder`; Android's Types.kt). The core serialises camelCase.

/// The library's name for music without an artist tag (set by the engine).
public let unknownArtist = "Unknown artist"

/// An album of the library (`library_albums`): the engine groups tracks by album artist (or
/// artist) and title; an untagged folder of files is an album named after its folder.
public struct Album: Codable, Sendable, Hashable, Identifiable {
    /// Stable across rescans: worked out from artist and title.
    public var id: String
    public var title: String
    public var artist: String
    public var year: String?
    public var genre: String?
    /// Indices into the track list (`library_tracks`), in play order (disc, number, path).
    public var tracks: [Int]
    public var duration: Double
    /// The best format on the album: its rate (Hz) and bits.
    public var maxRate: Int
    public var maxBits: Int?
    public var format: String
    public var hiRes: Bool
    public var hasCover: Bool
    public var trackCount: Int

    public init(
        id: String, title: String, artist: String, year: String? = nil, genre: String? = nil, tracks: [Int],
        duration: Double, maxRate: Int, maxBits: Int?, format: String, hiRes: Bool, hasCover: Bool
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.year = year
        self.genre = genre
        self.tracks = tracks
        self.duration = duration
        self.maxRate = maxRate
        self.maxBits = maxBits
        self.format = format
        self.hiRes = hiRes
        self.hasCover = hasCover
        trackCount = tracks.count
    }

    /// A lossy format: its badge is dimmed (AlbumTile.svelte).
    public var lossy: Bool { ["MP3", "AAC", "Vorbis", "Opus"].contains(format) }
}

/// A file of the library (`library_tracks`).
public struct LibTrack: Codable, Sendable, Hashable, Identifiable {
    public var path: String
    public var title: String
    public var artist: String?
    public var albumArtist: String?
    public var album: String?
    public var genre: String?
    public var year: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var duration: Double
    public var sampleRate: Int
    public var bits: Int?
    public var channels: Int
    public var format: String
    public var lossless: Bool
    public var hasCover: Bool
    public var size: Int64
    /// When the file last changed (seconds since 1970): the "recently added" order.
    public var mtime: Int64
    public var albumId: String
    public var hiRes: Bool
    /// The core can write its tags (`tagsEditable`, the engine's `can_edit_track`): not DSD
    /// (DSF, DFF, DSD in WavPack), not a part of a CUE image or SACD ISO, a format it writes.
    /// Nil from a core that doesn't say (``TagDraft`` then goes by the name and the bits).
    public var tagsEditable: Bool?

    public var id: String { path }

    public init(
        path: String, title: String, artist: String?, albumArtist: String? = nil, album: String?, genre: String? = nil,
        year: String? = nil, trackNumber: Int?, discNumber: Int? = nil, duration: Double, sampleRate: Int, bits: Int?,
        channels: Int = 2, format: String, lossless: Bool, hasCover: Bool = false, size: Int64 = 0, mtime: Int64 = 0,
        albumId: String, hiRes: Bool, tagsEditable: Bool? = nil
    ) {
        self.tagsEditable = tagsEditable
        self.path = path
        self.title = title
        self.artist = artist
        self.albumArtist = albumArtist
        self.album = album
        self.genre = genre
        self.year = year
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.duration = duration
        self.sampleRate = sampleRate
        self.bits = bits
        self.channels = channels
        self.format = format
        self.lossless = lossless
        self.hasCover = hasCover
        self.size = size
        self.mtime = mtime
        self.albumId = albumId
        self.hiRes = hiRes
    }

    /// Whose music it is: the album artist where there is one, else the track's.
    public var artistOf: String { albumArtist ?? artist ?? "" }
}

/// The library's folders and scan (`library_status`, and the answer of every folder command).
public struct LibraryStatus: Codable, Sendable, Hashable {
    public var folders: [String] = []
    /// Folders the scan leaves out, with everything in them.
    public var skipped: [String] = []
    /// The folders of `folders` a phone always has: they can be skipped, not removed.
    public var fixed: [String] = []
    /// (done, total) while a scan runs; (found so far, 0) while its files are still being looked for.
    public var scanning: [Int]?
    public var albums = 0
    public var tracks = 0
    public var failed = 0
    /// Moves after every scan: the albums and tracks are fetched again only then.
    public var revision: Int64 = 0
    /// Android only: folders whose CUE sheets the system hides.
    public var hidden: [String] = []

    public init(folders: [String] = [], skipped: [String] = [], fixed: [String] = [], scanning: [Int]? = nil, albums: Int = 0, tracks: Int = 0, failed: Int = 0, revision: Int64 = 0) {
        self.folders = folders
        self.skipped = skipped
        self.fixed = fixed
        self.scanning = scanning
        self.albums = albums
        self.tracks = tracks
        self.failed = failed
        self.revision = revision
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        folders = try c.value(.folders, or: [])
        skipped = try c.value(.skipped, or: [])
        fixed = try c.value(.fixed, or: [])
        scanning = try c.decodeIfPresent([Int].self, forKey: .scanning)
        albums = try c.value(.albums, or: 0)
        tracks = try c.value(.tracks, or: 0)
        failed = try c.value(.failed, or: 0)
        revision = try c.value(.revision, or: 0)
        hidden = try c.value(.hidden, or: [])
    }

    /// The scan's progress, while one runs. Total 0: the files are still being looked for,
    /// and done is how many have been found so far.
    public var progress: (done: Int, total: Int)? {
        guard let s = scanning, s.count == 2 else { return nil }
        return (s[0], s[1])
    }

    /// How far a scan is, for a bar; nil while the files are still being looked for (a bar
    /// that runs on its own).
    public static func scanFraction(done: Int, total: Int) -> Double? {
        total > 0 ? min(Double(done) / Double(total), 1) : nil
    }
}

/// A folder holding library tracks (`library_subfolders`): what "Skip a folder" walks through.
public struct LibrarySubfolder: Codable, Sendable, Hashable, Identifiable {
    public var path: String
    public var name: String
    /// Tracks in it, at any depth.
    public var tracks: Int
    public var hasSubfolders: Bool

    public var id: String { path }

    public init(path: String, name: String, tracks: Int, hasSubfolders: Bool) {
        self.path = path
        self.name = name
        self.tracks = tracks
        self.hasSubfolders = hasSubfolders
    }
}

/// A request to show something of what plays in the library ("go to this artist / album /
/// folder"), api.ts's `LibraryGoto` (the folder: Android's).
public struct LibraryGoto: Sendable, Hashable {
    /// `folder`: the folder its file is in, in the Folders section (a file the library doesn't
    /// know: its album, as `album`).
    public enum Kind: String, Sendable { case album, artist, folder }

    public var kind: Kind
    /// The playing file: the surest way to find its album in the library.
    public var path: String
    public var artist: String?
    public var album: String?

    public init(kind: Kind, path: String, artist: String?, album: String?) {
        self.kind = kind
        self.path = path
        self.artist = artist
        self.album = album
    }
}

// Folder paths in the user's words (folderPlace.ts). Apple's paths only: "/" is the one
// separator (a backslash is a character a file's name may hold, "Live\Set.flac"), where the web
// UI's helpers also take Windows paths apart.
public enum FolderPlace {
    public static func parts(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    public static func name(_ path: String) -> String { parts(path).last ?? path }

    /// The folder a path is in; a root stays itself.
    public static func parent(_ path: String) -> String {
        guard let cut = path.lastIndex(of: "/") else { return path }
        return cut == path.startIndex ? String(path[cut]) : String(path[..<cut])
    }

    /// The folder all of an album's files are in, when it is one that can be skipped
    /// (Library.svelte's `albumFolder`): inside a library folder, not one itself (those are the
    /// folders panel's business).
    public static func albumFolder(_ paths: [String], folders: [String]) -> String? {
        guard let first = paths.first else { return nil }
        var common = parent(Format.filePath(first))
        for p in paths.map(Format.filePath) {
            while !isInside(p, common) && parent(common) != common { common = parent(common) }
        }
        let inLibrary = folders.contains { $0 != common && isInside(common, $0) }
        return inLibrary && !folders.contains(common) ? common : nil
    }

    /// A folder as the album page names it: the whole path on a computer; on the iPhone, where
    /// the library is the app's own folder, the part inside it.
    public static func label(_ path: String, folders: [String], platform: Platform) -> String {
        guard platform == .iPhone, let root = folders.filter({ isInside(path, $0) && $0 != path }).max(by: { $0.count < $1.count }) else { return path }
        return parts(String(path.dropFirst(root.count))).joined(separator: " / ")
    }

    /// Whether `path` is `folder` or something inside it ("/a/bc" is not inside "/a/b").
    public static func isInside(_ path: String, _ folder: String) -> Bool {
        if path == folder { return true }
        let f = folder.hasSuffix("/") ? folder : folder + "/"
        return path.hasPrefix(f)
    }
}
