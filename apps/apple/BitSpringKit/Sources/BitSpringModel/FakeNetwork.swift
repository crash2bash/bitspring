import BitSpringCore
import Foundation

// The stand-in core's network (FakeBackend's `network_*`, network.rs's commands): a media server
// on a NAS with three albums under Music › Albums (art, tags, lengths, the formats as a server
// says them) and all their tracks in Music › All tracks, the same NAS's shares (Music, with an
// artist's folder and an album of files, and its cover.jpg), a computer found on the network that
// wants a user name and password, and a media server saved earlier that isn't on the network now.
// Every build has them, as the core.

struct FakeNetwork: Sendable {
    /// Computers added by hand, by host: (name, user).
    private(set) var saved: [String: (name: String, user: String)] = ["nas.local": ("Music NAS", "")]
    /// The search has run: the computer it finds is listed.
    private(set) var searched = false

    static let mediaServer = "dlna:uuid:4d696e69-6d75-6d53-6572-766572001132"
    static let offlineServer = "dlna:uuid:5f9ec1b3-ed59-49b0-8c8a-000000000777"
    /// The computer the search finds, which wants a sign-in.
    static let studioHost = "192.168.1.40"
    private static let base = "http://192.168.1.20:9790/minimserver/*/Music"
    private static let artBase = "http://192.168.1.20:9790/minimserver/art"

    private struct Album {
        let id: String
        let title: String
        let artist: String
        let year: Int
        let genre: String
        let format: String
        let colors: (UInt32, UInt32)
        let tracks: [(String, Double)]
    }

    private static let albums: [Album] = [
        Album(id: "a1", title: "Nordlys", artist: "Kari Lunde Trio", year: 2021, genre: "Jazz", format: "FLAC 24/96", colors: (0xD8F0E8, 0x163A3A), tracks: [
            ("Aurora Road", 312), ("Kveld", 268), ("Polar Drift", 401), ("The Long Light", 355), ("Fjord Song", 289), ("Nordlys", 446),
        ]),
        Album(id: "a2", title: "Glass Harbour", artist: "The Quiet Ferries", year: 2018, genre: "Indie", format: "FLAC 16/44.1", colors: (0xE0E8F5, 0x1E2C48), tracks: [
            ("Harbour Lights", 214), ("Paper Boats", 198), ("Low Tide", 241), ("Ferry Back", 226), ("Gulls", 187),
        ]),
        Album(id: "a3", title: "Partitas (DSD)", artist: "Elin Brandt", year: 2023, genre: "Classical", format: "DSF", colors: (0xF5EBD8, 0x3A2A50), tracks: [
            ("Partita No. 1: Allemande", 245), ("Partita No. 1: Courante", 168), ("Partita No. 2: Sarabande", 296),
        ]),
    ]

    // MARK: The servers

    func servers() -> [NetServer] {
        var out: [NetServer] = saved.keys.sorted().map { host in
            NetServer(id: "smb://\(host)", kind: "smb", name: saved[host]?.name ?? host, detail: host, saved: true, online: true)
        }
        if searched, saved[Self.studioHost] == nil {
            out.append(NetServer(id: "smb://\(Self.studioHost)", kind: "smb", name: "Studio Mac", detail: Self.studioHost, saved: false, online: true))
        }
        out.append(NetServer(id: Self.mediaServer, kind: "dlna", name: "MinimServer [Music NAS]", detail: "Synology DS220+", saved: true, online: true))
        out.append(NetServer(id: Self.offlineServer, kind: "dlna", name: "Living Room Twonky", detail: "", saved: true, online: false))
        return out
    }

    // MARK: Browsing

    private static func trackId(_ album: Album, _ i: Int) -> String {
        let ext = album.format.hasPrefix("DSF") ? "dsf" : "flac"
        return "\(base)/\(album.artist.replacingOccurrences(of: " ", with: "%20"))/\(album.id)/\(String(format: "%02d", i + 1)).\(ext)"
    }

    /// A media server's album as it lists its tracks.
    private static func entries(_ a: Album) -> [NetEntry] {
        a.tracks.enumerated().map { i, t in
            NetEntry(
                kind: "track", id: trackId(a, i), title: t.0, artist: a.artist, album: a.title, albumArtist: a.artist,
                genre: a.genre, year: a.year, trackNumber: i + 1, discNumber: 1, duration: t.1, format: a.format,
                art: "\(artBase)/\(a.id).jpg"
            )
        }
    }

    private static func smbTrack(_ name: String) -> String {
        "smb://nas.local/Music/Kari%20Lunde%20Trio/Nordlys%20(2021)/\(name.replacingOccurrences(of: " ", with: "%20")).flac"
    }

    private static let smbCover = "smb://nas.local/Music/Kari%20Lunde%20Trio/Nordlys%20(2021)/cover.jpg"

    func browse(_ server: String, _ folder: String?) throws -> [NetEntry] {
        if server == Self.offlineServer {
            throw Self.error("networkUnreachable", server: "Living Room Twonky", detail: "no answer from 192.168.1.31:9000 (timed out)")
        }
        if server == Self.mediaServer {
            switch folder ?? "0" {
            case "0":
                return [NetEntry(kind: "folder", id: "music", title: "Music")]
            case "music":
                return ["All tracks", "Albums", "Artists", "Genres", "Folders"].map { NetEntry(kind: "folder", id: "music/\($0.lowercased())", title: $0) }
            case "music/albums":
                return Self.albums.map { a in
                    NetEntry(kind: "folder", id: "album/\(a.id)", title: a.title, artist: a.artist, art: "\(Self.artBase)/\(a.id).jpg")
                }
            case "music/artists":
                return Self.albums.map { NetEntry(kind: "folder", id: "artist/\($0.id)", title: $0.artist) }
            case "music/all tracks":
                return Self.albums.flatMap(Self.entries)
            case "music/genres", "music/folders":
                return []
            case let f where f.hasPrefix("artist/"):
                let id = String(f.dropFirst(7))
                return Self.albums.filter { $0.id == id }.map { a in
                    NetEntry(kind: "folder", id: "album/\(a.id)", title: a.title, artist: a.artist, art: "\(Self.artBase)/\(a.id).jpg")
                }
            case let f where f.hasPrefix("album/"):
                guard let a = Self.albums.first(where: { "album/\($0.id)" == f }) else { throw CoreError.other("no such folder") }
                return Self.entries(a)
            default:
                throw CoreError.other("no such folder")
            }
        }
        guard server.hasPrefix("smb://") else { throw CoreError.other("unknown server \(server)") }
        let host = String(server.dropFirst(6))
        if host == Self.studioHost, saved[host] == nil {
            throw Self.error("networkLogin", server: host)
        }
        if host == Self.studioHost {
            switch folder ?? "" {
            case "": return [NetEntry(kind: "folder", id: "Projects", title: "Projects")]
            default: return []
            }
        }
        guard saved[host] != nil else {
            throw Self.error("networkUnreachable", server: host, detail: "connection refused")
        }
        switch folder ?? "" {
        case "":
            return [NetEntry(kind: "folder", id: "Music", title: "Music"), NetEntry(kind: "folder", id: "Hi-Res", title: "Hi-Res")]
        case "Music":
            return [NetEntry(kind: "folder", id: "Music/Ada Kerr", title: "Ada Kerr"), NetEntry(kind: "folder", id: "Music/Kari Lunde Trio", title: "Kari Lunde Trio")]
        case "Music/Kari Lunde Trio":
            return [NetEntry(kind: "folder", id: "Music/Kari Lunde Trio/Nordlys (2021)", title: "Nordlys (2021)")]
        case "Music/Kari Lunde Trio/Nordlys (2021)":
            return Self.albums[0].tracks.enumerated().map { i, t in
                let name = String(format: "%02d %@", i + 1, t.0)
                return NetEntry(kind: "track", id: Self.smbTrack(name), title: name, format: "FLAC", art: Self.smbCover)
            }
        case "Music/Ada Kerr", "Hi-Res":
            return []
        default:
            throw Self.error("networkUnreachable", server: host, detail: "no such folder")
        }
    }

    /// The tags a track was listed with (the player shows them for what plays).
    func track(_ path: String) -> NetEntry? {
        for (n, a) in Self.albums.enumerated() {
            for (i, t) in a.tracks.enumerated() where Self.trackId(a, i) == path {
                return NetEntry(kind: "track", id: path, title: t.0, artist: a.artist, album: a.title, year: a.year, trackNumber: i + 1, duration: t.1, format: a.format)
            }
            if n == 0 {
                for (i, t) in a.tracks.enumerated() where Self.smbTrack(String(format: "%02d %@", i + 1, t.0)) == path {
                    return NetEntry(kind: "track", id: path, title: t.0, artist: a.artist, album: a.title, year: a.year, trackNumber: i + 1, duration: t.1, format: "FLAC")
                }
            }
        }
        return nil
    }

    /// A picture an entry named, as a `data:` URL: the albums' made-up artwork.
    func art(_ url: String) -> String? {
        let album: Album? = url == Self.smbCover ? Self.albums[0] : Self.albums.first { url == "\(Self.artBase)/\($0.id).jpg" }
        guard let album, let data = FakeCovers.picture(album.colors, side: 320) else { return nil }
        return "data:image/png;base64," + data.base64EncodedString()
    }

    // MARK: Changes

    mutating func discover() -> [NetServer] {
        searched = true
        return servers()
    }

    /// `network_add_smb`: the studio computer takes any user name (an empty one, a guest, it
    /// refuses); the NAS takes anything; any other address doesn't answer.
    mutating func add(host raw: String, user: String, name: String?) throws -> NetServer {
        let host = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "smb://", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        guard !host.isEmpty, !host.contains(" ") else { throw CoreError.other("bad server address") }
        let lower = host.lowercased()
        if lower == Self.studioHost, user.trimmingCharacters(in: .whitespaces).isEmpty {
            throw Self.error("networkLogin", server: host)
        }
        guard lower == Self.studioHost || lower == "nas.local" else {
            throw Self.error("networkUnreachable", server: host, detail: "no answer on port 445 (timed out)")
        }
        let fallback = lower == Self.studioHost ? "Studio Mac" : saved[lower]?.name ?? host
        let given = name?.trimmingCharacters(in: .whitespaces) ?? ""
        saved[lower] = (given.isEmpty ? fallback : given, user)
        return servers().first { $0.id == "smb://\(lower)" }!
    }

    mutating func forget(_ server: String) {
        if server.hasPrefix("smb://") { saved[String(server.dropFirst(6))] = nil }
    }

    static func error(_ code: String, server: String, detail: String? = nil) -> CoreError {
        var json = ["code": code, "server": server]
        if let detail { json["detail"] = detail }
        return CoreError(json: (try? JSONEncoder().encode(json)) ?? Data())
    }

    // MARK: The commands

    mutating func answer(_ command: String, _ args: [String: JSONValue]) throws -> Data {
        let json = JSONEncoder()
        func string(_ key: String) -> String? {
            if case .string(let v) = args[key] { return v }
            return nil
        }
        switch command {
        case "network_servers":
            return try json.encode(servers())
        case "network_discover":
            return try json.encode(discover())
        case "network_browse":
            return try json.encode(browse(string("server") ?? "", string("folder")))
        case "network_add_smb":
            return try json.encode(add(host: string("host") ?? "", user: string("user") ?? "", name: string("name")))
        case "network_forget":
            forget(string("server") ?? "")
            return Data("null".utf8)
        case "network_found_smb":
            return Data("null".utf8)
        case "network_art":
            return try json.encode(art(string("url") ?? ""))
        default:
            throw CoreError.other("unknown command \(command)")
        }
    }
}
