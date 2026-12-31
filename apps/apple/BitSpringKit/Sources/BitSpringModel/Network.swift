import Foundation

// Music on the network, browsed and played where it is (docs/network-sources.md): media servers
// (UPnP/DLNA) and computers with shared folders (SMB), as the `network_*` commands answer them
// (apps/desktop/src-tauri/src/network.rs's NetServer and NetEntry). Unlike Qobuz and TIDAL, every
// build has them, the iPhone's and the App Store's too.

/// A media server or a computer with shares.
public struct NetServer: Codable, Sendable, Hashable, Identifiable {
    /// "dlna:<udn>" or "smb://<host>".
    public var id: String
    /// "dlna" or "smb".
    public var kind: String
    public var name: String
    /// The model ("Synology DS220+"), or the host's address.
    public var detail: String
    /// Kept between runs (a computer added by hand; a media server browsed before).
    public var saved: Bool
    /// Seen on the network now (a saved media server may not be).
    public var online: Bool

    public init(id: String, kind: String, name: String, detail: String = "", saved: Bool = false, online: Bool = true) {
        self.id = id
        self.kind = kind
        self.name = name
        self.detail = detail
        self.saved = saved
        self.online = online
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.value(.kind, or: id.hasPrefix("smb://") ? "smb" : "dlna")
        name = try c.value(.name, or: "")
        detail = try c.value(.detail, or: "")
        saved = try c.value(.saved, or: false)
        online = try c.value(.online, or: true)
    }

    /// A computer with shared folders (else a media server).
    public var isShare: Bool { kind == "smb" }

    /// A computer's host, as `network_add_smb` takes it ("nas.local", "192.168.1.20"); nil for a
    /// media server.
    public var host: String? {
        guard isShare else { return nil }
        let rest = id.hasPrefix("smb://") ? String(id.dropFirst(6)) : id
        return detail.isEmpty ? rest : detail
    }

    /// What it is called: its name, else its address.
    public var label: String { name.isEmpty ? (detail.isEmpty ? id : detail) : name }
}

/// An entry of a folder: a folder to open, or a track to play.
public struct NetEntry: Codable, Sendable, Hashable, Identifiable {
    /// "folder" or "track".
    public var kind: String
    /// A folder's: what `network_browse` takes as `folder`. A track's: its address, the path the
    /// queue plays it by (`http://…` on a media server, `smb://host/share/…` on a share).
    public var id: String
    /// A share's file shows its name without the extension.
    public var title: String
    public var artist: String?
    public var album: String?
    public var albumArtist: String?
    public var genre: String?
    public var year: Int?
    public var trackNumber: Int?
    public var discNumber: Int?
    /// Seconds (media servers say; shares don't).
    public var duration: Double?
    /// "FLAC 24/96", "DSF", "MP3".
    public var format: String?
    /// A picture to ask `network_art` for (only for the rows in sight).
    public var art: String?

    public init(kind: String, id: String, title: String, artist: String? = nil, album: String? = nil, albumArtist: String? = nil, genre: String? = nil, year: Int? = nil, trackNumber: Int? = nil, discNumber: Int? = nil, duration: Double? = nil, format: String? = nil, art: String? = nil) {
        self.kind = kind
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.genre = genre
        self.year = year
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.duration = duration
        self.format = format
        self.art = art
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.value(.kind, or: "track")
        id = try c.decode(String.self, forKey: .id)
        title = try c.value(.title, or: "")
        artist = try c.decodeIfPresent(String.self, forKey: .artist)
        album = try c.decodeIfPresent(String.self, forKey: .album)
        albumArtist = try c.decodeIfPresent(String.self, forKey: .albumArtist)
        genre = try c.decodeIfPresent(String.self, forKey: .genre)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber)
        discNumber = try c.decodeIfPresent(Int.self, forKey: .discNumber)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        format = try c.decodeIfPresent(String.self, forKey: .format)
        art = try c.decodeIfPresent(String.self, forKey: .art)
    }

    public var isFolder: Bool { kind == "folder" }

    /// The title, else the address's last part.
    public var label: String { title.isEmpty ? Format.trackName(id) : title }

    /// "24/96" read from the format ("FLAC 24/96"): hi-res when deeper than 16 bits or faster
    /// than 48 kHz; DSD always.
    public var hiRes: Bool {
        guard let format else { return false }
        let upper = format.uppercased()
        if upper.hasPrefix("DS") { return true }
        guard let part = upper.split(separator: " ").last, part.contains("/") else { return false }
        let pair = part.split(separator: "/")
        guard pair.count == 2, let bits = Int(pair[0]), let khz = Double(pair[1]) else { return false }
        return bits > 16 || khz > 48
    }

    /// Lossy formats, as their codec names say them.
    public var lossy: Bool {
        guard let codec = format?.uppercased().split(separator: " ").first else { return false }
        return ["MP3", "AAC", "M4A", "OGG", "OPUS"].contains(String(codec))
    }

    /// As the track lists show it (the format as the server said it, no sample rate to work
    /// out); not one of the library's (no album id), so nothing of the library's applies.
    public var asLibTrack: LibTrack {
        LibTrack(
            path: id, title: label, artist: artist, albumArtist: albumArtist, album: album, genre: genre,
            year: year.map(String.init), trackNumber: trackNumber, discNumber: discNumber, duration: duration ?? 0,
            sampleRate: 0, bits: nil, format: format ?? Format.formatOf(id) ?? "", lossless: !lossy,
            hasCover: art != nil, albumId: "", hiRes: hiRes
        )
    }
}

extension Sequence<NetEntry> {
    /// The tracks among them are of several albums (a server's "All tracks", a mixed folder):
    /// more than one picture is named. Their rows show the pictures then; one album's show their
    /// numbers, its picture being on the folder that led there.
    public var ofSeveralAlbums: Bool {
        var first: String?
        for entry in self where !entry.isFolder {
            guard let art = entry.art else { continue }
            if let first, first != art { return true }
            first = art
        }
        return false
    }
}

/// A queue entry on the network: a media server's file (`http://…`) or a share's (`smb://…`).
/// Not a file of this device: nothing of a file's applies to it (the tag editor, Show in
/// Finder, a heart or a rating, the checks, the blind test), as for a streaming track.
public func isNetworkPath(_ path: String?) -> Bool {
    guard let path else { return false }
    let lower = path.prefix(8).lowercased()
    return lower.hasPrefix("http://") || lower.hasPrefix("smb://")
}

/// A queue entry that is no file of this device: a streaming service's track or one on the
/// network.
public func isRemotePath(_ path: String?) -> Bool {
    serviceOf(path) != nil || isNetworkPath(path)
}

// MARK: The commands

extension PlayerApi {
    /// The servers known now (saved ones, and those found lately): no search, at once.
    public func networkServers() async throws -> [NetServer] { try await backend.call("network_servers") }
    /// Looks for media servers and shares on the network (about three seconds).
    public func networkDiscover() async throws -> [NetServer] { try await backend.call("network_discover") }
    /// A folder's entries (`folder` nil: the server's top).
    public func networkBrowse(_ server: String, folder: String?) async throws -> [NetEntry] {
        var args = ["server": server]
        if let folder { args["folder"] = folder }
        return try await backend.call("network_browse", args)
    }
    /// A computer added (or its sign-in changed): checked, then kept. An empty `user` is a guest.
    public func networkAddSmb(host: String, user: String, password: String, name: String?, share: String?) async throws -> NetServer {
        try await backend.call("network_add_smb", AddSmb(host: host, user: user, password: password, name: name, share: share))
    }
    /// The computers the app found itself (Bonjour), for the core to know them as its own finds:
    /// a playlist's tracks on them play.
    public func networkFoundSmb(_ found: [FoundShare]) async throws {
        try await backend.call("network_found_smb", FoundSmb(found: found.map { .init(host: $0.host, name: $0.name) }))
    }
    /// A saved server forgotten (its password with it).
    public func networkForget(_ server: String) async throws { try await backend.call("network_forget", ["server": server]) }
    /// A picture an entry named, as a `data:` URL (nil: there is none).
    public func networkArt(_ url: String) async throws -> String? { try await backend.call("network_art", ["url": url]) }

    private struct FoundSmb: Encodable {
        struct Server: Encodable {
            let host: String
            let name: String
        }
        let found: [Server]
    }

    private struct AddSmb: Encodable {
        let host: String
        let user: String
        let password: String
        let name: String?
        let share: String?
    }
}
