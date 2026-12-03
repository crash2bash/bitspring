import BitSpringCore
import Foundation

// The stand-in core's Qobuz and TIDAL (FakeBackend's `streaming_*`, stream_on.rs's commands): a
// small made-up catalogue for each service, accounts signed in or out by the scene, a session
// that has expired, a network that fails, and a sign-in whose page (a page of the stand-in's
// own, never a service's) is sent on, closed, or finished by the service by itself. Like the
// real core, only the Mac has them; on the iPhone the commands answer as stream_off.rs does.

/// How the stand-in ends a sign-in.
enum FakeSignIn: Sendable {
    /// The page sends itself to the redirect address after a moment (a listener signing in).
    case redirect
    /// The page stays until it is closed.
    case stay
    /// The service finishes by itself after a moment, without the page (Qobuz's loopback).
    case byItself
}

struct FakeStreaming: Sendable {
    var accounts: [String: StreamingAccount]
    var quality = "max"
    /// Services whose sign-in has expired: every catalogue command fails.
    var expired: Set<String> = []
    /// The network is out of reach: every catalogue command fails.
    var offline = false
    var signIn = FakeSignIn.redirect

    private(set) var albums: [String: [SAlbum]] = [:]
    private(set) var albumTracks: [String: [STrack]] = [:]
    private(set) var favorites: [String: [String]] = [:]
    private(set) var playlists: [String: [SPlaylist]] = [:]
    private(set) var playlistTracks: [String: [STrack]] = [:]

    /// Where the stand-in's sign-in page is sent at the end.
    static let redirect = "http://localhost:1/bitspring-demo-signin/"
    static let user = "listener@example.com"

    init(scene: DemoScene) {
        accounts = Dictionary(uniqueKeysWithValues: streamingServices.map { ($0, StreamingAccount(service: $0, signedIn: false)) })
        let signedIn: [String] = switch scene {
        case .streaming, .signIn, .signInClosed, .signInSelf: []
        case .streamTidal: ["qobuz", "tidal"]
        case .streamOffline: ["tidal"]
        default: ["qobuz"]
        }
        for s in signedIn { accounts[s] = StreamingAccount(service: s, signedIn: true, user: Self.user) }
        if scene == .streamExpired { expired = ["qobuz"] }
        if scene == .streamOffline { offline = true }
        signIn = scene == .signInClosed ? .stay : scene == .signInSelf ? .byItself : .redirect
        makeCatalogue()
    }

    // MARK: The catalogue

    private mutating func makeCatalogue() {
        struct Spec {
            let id: String
            let title: String
            let artist: String
            let year: String
            let genre: String
            let bits: Int
            let rate: Int
            let colors: (UInt32, UInt32)
            let tracks: [(String, Double)]
        }
        let specs: [(String, [Spec])] = [
            ("qobuz", [
                Spec(id: "0060254711", title: "Nordlys", artist: "Kari Lunde Trio", year: "2021", genre: "Jazz", bits: 24, rate: 96000, colors: (0xD8F0E8, 0x163A3A), tracks: [
                    ("Aurora Road", 312), ("Kveld", 268), ("Polar Drift", 401), ("The Long Light", 355), ("Fjord Song", 289), ("Nordlys", 446),
                ]),
                Spec(id: "0060254712", title: "Small Hours (Live)", artist: "Ada Kerr", year: "2019", genre: "Jazz", bits: 24, rate: 48000, colors: (0xF2E0C8, 0x4A2A18), tracks: [
                    ("Blue Lamp (Live)", 301), ("Moved Away", 274), ("Night Bus", 330), ("Small Hours", 412),
                ]),
                Spec(id: "0060254713", title: "Bach: Partitas", artist: "Elin Brandt", year: "2023", genre: "Classical", bits: 24, rate: 192000, colors: (0xF5EBD8, 0x3A2A50), tracks: [
                    ("Partita No. 1: Allemande", 245), ("Partita No. 1: Courante", 168), ("Partita No. 2: Sarabande", 296), ("Partita No. 2: Gigue", 201),
                ]),
                Spec(id: "0060254714", title: "Glass Harbour", artist: "The Quiet Ferries", year: "2018", genre: "Indie", bits: 16, rate: 44100, colors: (0xE0E8F5, 0x1E2C48), tracks: [
                    ("Harbour Lights", 214), ("Paper Boats", 198), ("Low Tide", 241), ("Ferry Back", 226), ("Gulls", 187),
                ]),
            ]),
            ("tidal", [
                Spec(id: "201110", title: "Ocean Rooms", artist: "Mira Sol", year: "2022", genre: "Electronic", bits: 24, rate: 44100, colors: (0xD0F0F8, 0x0E2A40), tracks: [
                    ("Tidepool", 284), ("Ocean Rooms", 331), ("Salt", 252), ("Undertow", 305),
                ]),
                Spec(id: "201111", title: "Midnight Cartography", artist: "Halden", year: "2020", genre: "Ambient", bits: 16, rate: 44100, colors: (0xE8E0F8, 0x281E48), tracks: [
                    ("North Is a Direction", 377), ("Contour", 290), ("Legend", 318),
                ]),
            ]),
        ]
        var number = 19_512_574
        for (service, list) in specs {
            for spec in list {
                let cover = FakeCovers.file(id: "stream-\(spec.id)", colors: spec.colors).map { URL(filePath: $0).absoluteString }
                let hiRes = spec.bits > 16 || spec.rate > 48000
                let tracks = spec.tracks.enumerated().map { i, t -> STrack in
                    number += 7
                    return STrack(
                        uri: "\(service):track:\(number)", service: service, id: String(number), title: t.0, artist: spec.artist,
                        album: spec.title, albumId: spec.id, albumArtist: spec.artist, year: spec.year, duration: t.1, trackNumber: i + 1,
                        discNumber: 1, cover: cover, isrc: "NOX\(spec.year.suffix(2))\(String(format: "%05d", number % 100_000))",
                        bits: spec.bits, rate: spec.rate, hiRes: hiRes
                    )
                }
                albums[service, default: []].append(SAlbum(
                    id: spec.id, service: service, title: spec.title, artist: spec.artist, year: spec.year, genre: spec.genre, cover: cover,
                    trackCount: tracks.count, duration: tracks.reduce(0) { $0 + $1.duration }, bits: spec.bits, rate: spec.rate, hiRes: hiRes
                ))
                albumTracks[spec.id] = tracks
            }
        }
        favorites = ["qobuz": ["0060254711", "0060254713", "0060254714"], "tidal": ["201110"]]
        let (byService, byAlbum) = (albums, albumTracks)
        let all = { (s: String) in (byService[s] ?? []).flatMap { byAlbum[$0.id] ?? [] } }
        let q = all("qobuz"), t = all("tidal")
        let lists: [(String, String, String, String?, [STrack])] = [
            ("qobuz", "5501", "Sunday Morning", "Listener", [q[1], q[4], q[12], q[16], q[7]]),
            ("qobuz", "5502", "Hi-Res Discoveries", "Qobuz", [q[2], q[10], q[0], q[5]]),
            ("tidal", "uuid-7f3a", "Focus", "Listener", [t[0], t[5], t[3]]),
        ]
        for (service, id, name, owner, tracks) in lists {
            playlists[service, default: []].append(SPlaylist(id: id, service: service, name: name, trackCount: tracks.count, cover: tracks.first?.cover, owner: owner))
            playlistTracks[id] = tracks
        }
    }

    /// Every track of the catalogue, by its uri.
    func track(_ uri: String) -> STrack? {
        for list in albumTracks.values {
            if let t = list.first(where: { $0.uri == uri }) { return t }
        }
        return nil
    }

    func status(available: Bool) -> StreamingStatus {
        guard available else { return StreamingStatus(available: false) }
        return StreamingStatus(available: true, accounts: streamingServices.compactMap { accounts[$0] }, quality: quality)
    }

    static func error(_ code: String, service: String, detail: String? = nil) -> CoreError {
        var json = ["code": code, "service": serviceName(service)]
        if let detail { json["detail"] = detail }
        return CoreError(json: (try? JSONEncoder().encode(json)) ?? Data())
    }

    static let off = CoreError(json: Data(#"{"code":"streamingOff"}"#.utf8))

    /// The service a catalogue command may ask: signed in, the session alive, the network there.
    private func usable(_ service: String) throws {
        guard streamingServices.contains(service) else { throw CoreError.other("unknown service: \(service)") }
        guard accounts[service]?.signedIn == true else { throw Self.error("signInNeeded", service: service) }
        if expired.contains(service) { throw Self.error("signInExpired", service: service) }
        if offline { throw Self.error("serviceUnreachable", service: service, detail: "The Internet connection appears to be offline.") }
    }

    /// The sign-in page of the stand-in: a page of its own (a `data:` address), which sends
    /// itself on to the redirect after a moment where the scene says so.
    func loginPage(_ service: String) -> LoginPage {
        let go = signIn == .redirect ? "<script>setTimeout(function(){location.href='\(Self.redirect)?code=demo'},2500)</script>" : ""
        let html = """
        <!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width"><title>\(serviceName(service))</title>
        <body style="font:16px -apple-system,system-ui;margin:48px 32px;background:#f4f4f2;color:#111">
        <h2>\(serviceName(service))</h2><p>The stand-in core's sign-in page: no account, nothing typed.</p>\(go)
        """
        return LoginPage(url: "data:text/html;base64," + Data(html.utf8).base64EncodedString(), redirect: Self.redirect)
    }

    mutating func finishLogin(_ service: String) -> [StreamingAccount] {
        accounts[service] = StreamingAccount(service: service, signedIn: true, user: Self.user)
        expired.remove(service)
        return streamingServices.compactMap { accounts[$0] }
    }

    // MARK: The commands (all but the sign-in, which waits: see FakeBackend)

    /// `known`: the library's files (what a playlist line can play from).
    mutating func answer(_ command: String, _ args: [String: JSONValue], playlists stored: inout FakePlaylists, known: Set<String>, available: Bool) throws -> Data {
        let json = JSONEncoder()
        func string(_ key: String) -> String {
            if case .string(let v) = args[key] { return v }
            return ""
        }
        let service = string("service")
        if command == "streaming_status" { return try json.encode(status(available: available)) }
        guard available else {
            // (stream_off.rs: the quality is taken and forgotten; everything else refused.)
            if command == "streaming_set_quality" { return Data("null".utf8) }
            throw Self.off
        }
        switch command {
        case "streaming_set_quality":
            if streamQualities.contains(string("quality")) { quality = string("quality") }
            return Data("null".utf8)
        case "streaming_logout":
            accounts[service] = StreamingAccount(service: service, signedIn: false)
            return Data("null".utf8)
        case "streaming_search":
            try usable(service)
            let q = string("query").lowercased()
            let found = (albums[service] ?? []).filter { "\($0.title) \($0.artist)".lowercased().contains(q) }
            let tracks = (albums[service] ?? []).flatMap { albumTracks[$0.id] ?? [] }
                .filter { "\($0.title) \($0.artist ?? "") \($0.album ?? "")".lowercased().contains(q) }
            return try json.encode(StreamSearch(albums: found, tracks: Array(tracks.prefix(20))))
        case "streaming_album":
            try usable(service)
            guard let a = albums[service]?.first(where: { $0.id == string("id") }) else { throw CoreError.other("no such album") }
            return try json.encode(StreamAlbumPage(album: a, tracks: albumTracks[a.id] ?? []))
        case "streaming_favorites":
            try usable(service)
            return try json.encode((favorites[service] ?? []).compactMap { id in albums[service]?.first { $0.id == id } })
        case "streaming_playlists":
            try usable(service)
            return try json.encode(playlists[service] ?? [])
        case "streaming_playlist":
            try usable(service)
            guard let p = playlists[service]?.first(where: { $0.id == string("id") }) else { throw CoreError.other("no such playlist") }
            return try json.encode(StreamPlaylistPage(playlist: p, tracks: playlistTracks[p.id] ?? []))
        case "streaming_import_playlist":
            try usable(service)
            guard let p = playlists[service]?.first(where: { $0.id == string("id") }) else { throw CoreError.other("no such playlist") }
            let entries = (playlistTracks[p.id] ?? []).map(\.entry)
            let made = stored.add(p.name, entries)
            return try json.encode(Imported(id: made.id, name: made.name, total: entries.count, found: entries.count))
        case "streaming_find_missing":
            guard accounts[service]?.signedIn == true else { throw Self.error("signInNeeded", service: service) }
            try usable(service)
            let id = string("playlistId")
            guard let i = stored.stored.firstIndex(where: { $0.id == id }) else { throw FakePlaylists.error("playlistNotFound") }
            let catalogue = (albums[service] ?? []).flatMap { albumTracks[$0.id] ?? [] }
            var found = 0
            for (k, e) in stored.stored[i].entries.enumerated() {
                // (Only what can't play: a file that isn't there, or a line never found.)
                if let uri = e.uri, serviceOf(uri) != nil || known.contains(uri) { continue }
                if let t = catalogue.first(where: { $0.title.lowercased() == e.title.lowercased() && ($0.artist ?? "") == (e.artist ?? $0.artist ?? "") }) {
                    stored.stored[i].entries[k] = t.entry
                    found += 1
                }
            }
            return try json.encode(found)
        default:
            throw CoreError.other("\(command): not in the stand-in backend")
        }
    }
}
