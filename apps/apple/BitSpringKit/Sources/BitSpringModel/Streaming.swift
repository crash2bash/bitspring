import Foundation

// Qobuz and TIDAL as the `streaming_*` commands answer them (api.ts's StreamingStatus, Account,
// STrack, SAlbum, SPlaylist; crates/streaming), the shapes the lists take them in (api.ts's
// streamToLib, entryFromStream), the words for their quality, and the sign-in page's rule
// (native.rs). Android's core/Streaming.kt is the twin. Only the Mac build from the website has
// the services (cargo feature `streaming`, never iOS, never the App Store): every other build's
// core answers `available: false` (stream_off.rs) and the screens show none of it.

/// The services, in the switch's order.
public let streamingServices = ["qobuz", "tidal"]

/// A service's name as it writes it (api.ts's SERVICE_NAME).
public func serviceName(_ service: String) -> String {
    ["qobuz": "Qobuz", "tidal": "TIDAL"][service] ?? service
}

/// The stream qualities, best first (Streaming.svelte's select), with their words (`stream.q.*`).
public let streamQualities = ["max", "hires96", "cd"]

/// A signed-in (or not) account of a service.
public struct StreamingAccount: Codable, Sendable, Hashable {
    public var service: String
    public var signedIn: Bool
    public var user: String?
    /// Something the service said about the account (`noLossless`): `stream.note.*`.
    public var note: String?

    public init(service: String, signedIn: Bool, user: String? = nil, note: String? = nil) {
        self.service = service
        self.signedIn = signedIn
        self.user = user
        self.note = note
    }
}

/// Whether this build has the services at all, who is signed in, the quality asked for.
public struct StreamingStatus: Codable, Sendable, Hashable {
    public var available: Bool
    public var accounts: [StreamingAccount]
    public var quality: String

    public init(available: Bool, accounts: [StreamingAccount] = [], quality: String = "max") {
        self.available = available
        self.accounts = accounts
        self.quality = quality
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        available = try c.value(.available, or: false)
        accounts = try c.value(.accounts, or: [])
        quality = try c.value(.quality, or: "max")
    }
}

/// A track of a service.
public struct STrack: Codable, Sendable, Hashable, Identifiable {
    /// What the queue and the playlists know it by: `qobuz:track:123`.
    public var uri: String
    public var service: String?
    public var id: String
    public var title: String
    public var artist: String?
    public var album: String?
    public var albumId: String?
    public var albumArtist: String?
    public var year: String?
    public var duration: Double
    public var trackNumber: Int?
    public var discNumber: Int?
    /// The cover's address on the service.
    public var cover: String?
    public var isrc: String?
    public var bits: Int?
    public var rate: Int?
    public var hiRes: Bool
    public var streamable: Bool

    public init(uri: String, service: String? = nil, id: String = "", title: String, artist: String? = nil, album: String? = nil, albumId: String? = nil, albumArtist: String? = nil, year: String? = nil, duration: Double = 0, trackNumber: Int? = nil, discNumber: Int? = nil, cover: String? = nil, isrc: String? = nil, bits: Int? = nil, rate: Int? = nil, hiRes: Bool = false, streamable: Bool = true) {
        self.uri = uri
        self.service = service
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.albumId = albumId
        self.albumArtist = albumArtist
        self.year = year
        self.duration = duration
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.cover = cover
        self.isrc = isrc
        self.bits = bits
        self.rate = rate
        self.hiRes = hiRes
        self.streamable = streamable
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uri = try c.decode(String.self, forKey: .uri)
        service = try c.decodeIfPresent(String.self, forKey: .service)
        id = try c.value(.id, or: "")
        title = try c.value(.title, or: "")
        artist = try c.decodeIfPresent(String.self, forKey: .artist)
        album = try c.decodeIfPresent(String.self, forKey: .album)
        albumId = try c.decodeIfPresent(String.self, forKey: .albumId)
        albumArtist = try c.decodeIfPresent(String.self, forKey: .albumArtist)
        year = try c.decodeIfPresent(String.self, forKey: .year)
        duration = try c.value(.duration, or: 0)
        trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber)
        discNumber = try c.decodeIfPresent(Int.self, forKey: .discNumber)
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
        isrc = try c.decodeIfPresent(String.self, forKey: .isrc)
        bits = try c.decodeIfPresent(Int.self, forKey: .bits)
        rate = try c.decodeIfPresent(Int.self, forKey: .rate)
        hiRes = try c.value(.hiRes, or: false)
        streamable = try c.value(.streamable, or: true)
    }

    /// As the track lists show it (api.ts's streamToLib).
    public var asLibTrack: LibTrack {
        LibTrack(
            path: uri, title: title, artist: artist, albumArtist: albumArtist, album: album, year: year,
            trackNumber: trackNumber, discNumber: discNumber, duration: duration, sampleRate: rate ?? 0, bits: bits,
            format: rate != nil ? "FLAC" : hiRes ? "FLAC hi-res" : "FLAC", lossless: true, hasCover: cover != nil,
            albumId: albumId ?? "", hiRes: hiRes
        )
    }

    /// As a playlist line (api.ts's entryFromStream): the recording code goes along, which finds
    /// it again elsewhere.
    public var entry: PlaylistEntry {
        PlaylistEntry(uri: uri, title: title, artist: artist, album: album, duration: duration > 0 ? duration : nil, isrc: isrc)
    }
}

/// An album of a service.
public struct SAlbum: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var service: String?
    public var title: String
    public var artist: String
    public var year: String?
    public var genre: String?
    public var cover: String?
    public var trackCount: Int
    public var duration: Double
    public var bits: Int?
    public var rate: Int?
    public var hiRes: Bool

    public init(id: String, service: String? = nil, title: String, artist: String, year: String? = nil, genre: String? = nil, cover: String? = nil, trackCount: Int = 0, duration: Double = 0, bits: Int? = nil, rate: Int? = nil, hiRes: Bool = false) {
        self.id = id
        self.service = service
        self.title = title
        self.artist = artist
        self.year = year
        self.genre = genre
        self.cover = cover
        self.trackCount = trackCount
        self.duration = duration
        self.bits = bits
        self.rate = rate
        self.hiRes = hiRes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        service = try c.decodeIfPresent(String.self, forKey: .service)
        title = try c.value(.title, or: "")
        artist = try c.value(.artist, or: "")
        year = try c.decodeIfPresent(String.self, forKey: .year)
        genre = try c.decodeIfPresent(String.self, forKey: .genre)
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
        trackCount = try c.value(.trackCount, or: 0)
        duration = try c.value(.duration, or: 0)
        bits = try c.decodeIfPresent(Int.self, forKey: .bits)
        rate = try c.decodeIfPresent(Int.self, forKey: .rate)
        hiRes = try c.value(.hiRes, or: false)
    }
}

/// A playlist of a service.
public struct SPlaylist: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var service: String?
    public var name: String
    public var trackCount: Int
    public var cover: String?
    public var owner: String?

    public init(id: String, service: String? = nil, name: String, trackCount: Int = 0, cover: String? = nil, owner: String? = nil) {
        self.id = id
        self.service = service
        self.name = name
        self.trackCount = trackCount
        self.cover = cover
        self.owner = owner
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        service = try c.decodeIfPresent(String.self, forKey: .service)
        name = try c.value(.name, or: "")
        trackCount = try c.value(.trackCount, or: 0)
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
        owner = try c.decodeIfPresent(String.self, forKey: .owner)
    }
}

public struct StreamSearch: Codable, Sendable, Hashable {
    public var albums: [SAlbum]
    public var tracks: [STrack]

    public init(albums: [SAlbum] = [], tracks: [STrack] = []) {
        self.albums = albums
        self.tracks = tracks
    }
}

public struct StreamAlbumPage: Codable, Sendable, Hashable {
    public var album: SAlbum
    public var tracks: [STrack]
}

public struct StreamPlaylistPage: Codable, Sendable, Hashable {
    public var playlist: SPlaylist
    public var tracks: [STrack]
}

/// The `streaming-login` event: the sign-in page to show, and the address it ends at.
public struct LoginPage: Codable, Sendable, Hashable, Identifiable {
    public var url: String
    public var redirect: String

    public var id: String { url + "\n" + redirect }

    public init(url: String, redirect: String) {
        self.url = url
        self.redirect = redirect
    }
}

/// The sign-in page's rule (native.rs): the page shows only the service's own pages; when it is
/// sent to an address that starts with the event's `redirect`, that navigation is cancelled and
/// the address goes back to the core (`streaming_login_result {url}`); closing the page sends
/// `url: null`. One answer per page: a redirect seen as a navigation and again as a load is one.
public struct SignInRule: Sendable {
    public let page: LoginPage
    public private(set) var answered = false

    public init(_ page: LoginPage) {
        self.page = page
    }

    /// Whether `url` is the address the sign-in waits for: it starts with `redirect`, exactly as
    /// native.rs compares them (a plain prefix, case and all). An empty `redirect` never matches,
    /// so a page can't end a sign-in by itself.
    public static func isRedirect(_ url: String?, _ redirect: String) -> Bool {
        guard let url, !redirect.isEmpty else { return false }
        return url.hasPrefix(redirect)
    }

    /// A navigation to `url`: what to send (`.some(url)`) and whether to let the page go there.
    /// Each redirect is sent once.
    public mutating func navigation(to url: String?) -> (send: String?, allow: Bool) {
        guard Self.isRedirect(url, page.redirect) else { return (nil, true) }
        defer { answered = true }
        return (answered ? nil : url, false)
    }

    /// The window closed: `url: null` goes back, unless the redirect was sent already.
    public mutating func closed() -> Bool {
        defer { answered = true }
        return !answered
    }
}

// MARK: The commands

extension PlayerApi {
    public func streamingStatus() async throws -> StreamingStatus { try await backend.call("streaming_status") }
    public func streamingSetQuality(_ quality: String) async throws { try await backend.call("streaming_set_quality", ["quality": quality]) }
    /// Waits until the sign-in page answers, is closed, or gives up (15 minutes).
    public func streamingLogin(_ service: String) async throws -> [StreamingAccount] { try await backend.call("streaming_login", ["service": service]) }
    public func streamingLogout(_ service: String) async throws { try await backend.call("streaming_logout", ["service": service]) }

    private struct LoginResult: Encodable {
        let url: String?
        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(url, forKey: .url)
        }
        enum CodingKeys: String, CodingKey { case url }
    }

    /// Where the sign-in page went (an address starting with the event's `redirect`), or nil: the
    /// page was closed.
    public func streamingLoginResult(_ url: String?) async throws { try await backend.call("streaming_login_result", LoginResult(url: url)) }
    public func streamingSearch(_ service: String, _ query: String) async throws -> StreamSearch { try await backend.call("streaming_search", ["service": service, "query": query]) }
    public func streamingAlbum(_ service: String, _ id: String) async throws -> StreamAlbumPage { try await backend.call("streaming_album", ["service": service, "id": id]) }
    public func streamingFavorites(_ service: String) async throws -> [SAlbum] { try await backend.call("streaming_favorites", ["service": service]) }
    public func streamingPlaylists(_ service: String) async throws -> [SPlaylist] { try await backend.call("streaming_playlists", ["service": service]) }
    public func streamingPlaylist(_ service: String, _ id: String) async throws -> StreamPlaylistPage { try await backend.call("streaming_playlist", ["service": service, "id": id]) }
    public func streamingImportPlaylist(_ service: String, _ id: String) async throws -> Imported { try await backend.call("streaming_import_playlist", ["service": service, "id": id]) }
    /// Looks up a playlist's missing entries on `service`; how many were found.
    public func streamingFindMissing(playlist: String, service: String) async throws -> Int { try await backend.call("streaming_find_missing", ["playlistId": playlist, "service": service]) }
}
