import CoreGraphics
import Foundation
import ImageIO
import os

/// The stand-in core's library: albums and tracks shaped as the core sends them, grouped and
/// ordered as the engine does it (album artist and title; disc, number, path), with album ids
/// made the engine's way. ``demo(root:)`` is a dozen albums for the demo scenes and screenshots;
/// ``synthetic(albums:tracksPerAlbum:)`` a big one for timing the lists.
public struct FakeLibrary: Sendable {
    public var albums: [Album]
    public var tracks: [LibTrack]
    /// Each album's artwork colours (centre, edge), by id; an album without is missing here.
    var covers: [String: (UInt32, UInt32)]
    /// Albums whose artwork is a picture of the design's (Resources/DemoCovers), by id: its file.
    var art: [String: String] = [:]
    /// The folder its files are in: the library folder that holds them.
    public var root: String

    public static let empty = FakeLibrary(albums: [], tracks: [], covers: [:], root: "/")

    /// One album as the demo describes it.
    struct Spec {
        var artist: String
        var title: String
        var year: String?
        var genre: String?
        var rate: Int
        var bits: Int?
        var format: String
        var cover: (UInt32, UInt32)?
        /// Each disc's tracks: title, the track's own artist (a compilation), length in seconds.
        var discs: [[(String, String?, Double)]]
        /// Paths of the tracks, when they must be these (the player's demo album).
        var paths: [String]? = nil
        /// Per track, where the album mixes formats: (format, rate, bits).
        var formats: [(String, Int, Int?)]? = nil
        /// The design's artwork for it: a picture in Resources/DemoCovers, by name.
        var art: String? = nil
    }

    /// The engine's album id: FNV-1a of "artist\u{1f}title" in lower case, as 16 hex digits.
    static func albumId(artist: String, title: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in "\(artist.lowercased())\u{1f}\(title.lowercased())".utf8 {
            h ^= UInt64(b)
            h = h &* 0x100_0000_01b3
        }
        return String(format: "%016llx", h)
    }

    /// The library of `specs`, its files under `root`, changed `mtime`s apart (the "recently
    /// added" order follows the list).
    static func make(_ specs: [Spec], root: String) -> FakeLibrary {
        var albums: [Album] = []
        var tracks: [LibTrack] = []
        var covers: [String: (UInt32, UInt32)] = [:]
        var art: [String: String] = [:]
        for (n, spec) in specs.enumerated() {
            let picture = spec.art.flatMap { Bundle.module.url(forResource: $0, withExtension: "jpg", subdirectory: "DemoCovers")?.path(percentEncoded: false) }
            let id = albumId(artist: spec.artist, title: spec.title)
            let folder = "\(root)/\(spec.artist)/\(spec.title.replacingOccurrences(of: "/", with: "-"))"
            var indices: [Int] = []
            var k = 0
            for (d, disc) in spec.discs.enumerated() {
                for (i, (title, trackArtist, secs)) in disc.enumerated() {
                    let (format, rate, bits) = spec.formats?[k] ?? (spec.format, spec.rate, spec.bits)
                    let name = spec.discs.count > 1 ? "\(d + 1)-\(String(format: "%02d", i + 1)) \(title)" : "\(String(format: "%02d", i + 1)) \(title)"
                    // (The player's paths as far as it has them: the web UI's album has four.)
                    let given = spec.paths.flatMap { k < $0.count ? $0[k] : nil }
                    let path = given ?? "\(folder)/\(name).\(format == "DSF" ? "dsf" : format == "MP3" ? "mp3" : "flac")"
                    let lossless = format != "MP3"
                    indices.append(tracks.count)
                    tracks.append(LibTrack(
                        path: path, title: title, artist: trackArtist ?? spec.artist, albumArtist: spec.artist, album: spec.title,
                        genre: spec.genre, year: spec.year, trackNumber: i + 1, discNumber: spec.discs.count > 1 ? d + 1 : nil,
                        duration: secs, sampleRate: rate, bits: bits, format: format, lossless: lossless, hasCover: spec.cover != nil || picture != nil,
                        size: Int64(secs * Double(rate) * 6), mtime: 1_700_000_000 + Int64(n) * 86_400, albumId: id,
                        hiRes: lossless && (rate > 48000 || (bits ?? 0) > 16)
                    ))
                    k += 1
                }
            }
            let own = indices.map { tracks[$0] }
            let best = own.max { ($0.bits ?? 0, $0.sampleRate) < ($1.bits ?? 0, $1.sampleRate) }
            albums.append(Album(
                id: id, title: spec.title, artist: spec.artist, year: spec.year, genre: spec.genre, tracks: indices,
                duration: own.reduce(0) { $0 + $1.duration }, maxRate: best?.sampleRate ?? spec.rate, maxBits: best?.bits,
                format: best?.format ?? spec.format, hiRes: own.contains(where: \.hiRes), hasCover: spec.cover != nil || picture != nil
            ))
            if let cover = spec.cover { covers[id] = cover }
            if let picture { art[id] = picture }
        }
        return FakeLibrary(albums: albums, tracks: tracks, covers: covers, art: art, root: root)
    }

    /// A dozen albums: the player's demo album, a two-disc one, a compilation, hi-res and CD
    /// ones, an MP3 album, DSD, names in Cyrillic, Japanese and Arabic, a very long title, and
    /// one without artwork. `playerPaths`: the demo album's five files, as the player has them.
    /// `playerDurations`: their lengths where the player has its own (the Mac's design content).
    public static func demo(root: String, playerPaths: [String], playerDurations: [Double]? = nil) -> FakeLibrary {
        make(demoSpecs(playerPaths: playerPaths, playerDurations: playerDurations), root: root)
    }

    /// The phone's design (design/mock/iphone-library.html, mac-library.html): its ten albums
    /// with its artwork, the newest first in the "recently added" order as the mock shows them
    /// (Paper Moons, Signal Path, Strings in Winter, which plays, Surround Sessions, ...), after
    /// the demo's own dozen (so the playlists and the other scenes still find their tracks).
    /// `playerPaths`, `playerDurations`: the design's four tracks of "Strings in Winter" (2021).
    public static func design(root: String, playerPaths: [String], playerDurations: [Double]) -> FakeLibrary {
        let t = { (titles: [String]) in titles.enumerated().map { ($0.element, String?.none, Double(190 + ($0.offset * 53) % 230)) } }
        let shown: [Spec] = [
            Spec(artist: "Ada Marlow", title: "Paper Moons", year: "2017", genre: "Jazz", rate: 48000, bits: 24, format: "FLAC", cover: nil,
                 discs: [t(["Lanterns", "Paper Moons", "Night Market", "Slow Tide", "Origami"])], art: "design-paper-moons"),
            Spec(artist: "Echo Field", title: "Signal Path", year: "2020", genre: "Electronic", rate: 44100, bits: nil, format: "MP3", cover: nil,
                 discs: [t(["Carrier", "Signal Path", "Phase", "Return"])], art: "design-signal-path"),
            Spec(artist: "Halvorsen Quartet", title: "Strings in Winter", year: "2021", genre: "Classical", rate: 192000, bits: 24, format: "FLAC", cover: nil,
                 // (A fifth track the queue doesn't hold: the Mac's album page shows five.)
                 discs: [zip(["I. Allegro", "II. Adagio", "III. Scherzo", "IV. Finale"], playerDurations).map { ($0, String?.none, $1) } + [("Encore: Vinterlys", nil, 206)]],
                 paths: playerPaths, formats: [("FLAC", 192000, 24), ("FLAC", 44100, 16), ("MP3", 44100, nil), ("FLAC", 96000, 24), ("FLAC", 192000, 24)],
                 art: "strings-in-winter-design"),
            Spec(artist: "Halvorsen Quartet", title: "Surround Sessions", year: "2023", genre: "Classical", rate: 96000, bits: 24, format: "FLAC", cover: nil,
                 discs: [t(["Front", "Centre", "Rear", "Height"])], art: "design-surround-sessions"),
            Spec(artist: "Nordlys Ensemble", title: "Quiet Harbour", year: "2019", genre: "Ambient", rate: 44100, bits: 16, format: "FLAC", cover: nil,
                 discs: [t(["Moorings", "Fog Bell", "Low Light", "Harbour"])], art: "design-quiet-harbour"),
            Spec(artist: "Fennel", title: "City Rain", year: "2015", genre: "Rock", rate: 44100, bits: 16, format: "FLAC", cover: nil,
                 discs: [t(["Umbrellas", "City Rain", "Neon", "Puddles"])], art: "design-city-rain"),
            Spec(artist: "Clara Voss", title: "Glasshouse", year: "2022", genre: "Classical", rate: 96000, bits: 24, format: "FLAC", cover: nil,
                 discs: [t(["Panes", "Glasshouse", "Ferns"])], art: "design-glasshouse"),
            Spec(artist: "Ada Marlow", title: "Low Tide", year: "2012", genre: "Jazz", rate: 44100, bits: 16, format: "FLAC", cover: nil,
                 discs: [t(["Low Tide", "Shells", "Breakwater"])], art: "design-low-tide"),
            Spec(artist: "Echo Field", title: "After Hours", year: "2018", genre: "Electronic", rate: 48000, bits: 24, format: "FLAC", cover: nil,
                 discs: [t(["After Hours", "Night Bus", "Static"])], art: "design-after-hours"),
            Spec(artist: "Ada Marlow", title: "Paper Moons II", year: "2019", genre: "Jazz", rate: 48000, bits: 24, format: "FLAC", cover: nil,
                 discs: [t(["Kites", "Paper Moons II", "Fold"])], art: "design-paper-moons"),
        ]
        // (The demo's own "Strings in Winter" is the design's here: one album by that id.)
        let own = demoSpecs(playerPaths: [], playerDurations: nil).filter { $0.title != "Strings in Winter" }
        return make(own + shown.reversed(), root: root)
    }

    /// The demo's dozen albums.
    static func demoSpecs(playerPaths: [String], playerDurations: [Double]?) -> [Spec] {
        let t = { (titles: [String]) in titles.enumerated().map { ($0.element, String?.none, Double(180 + ($0.offset * 47) % 220)) } }
        return [
            Spec(artist: "Halvorsen Quartet", title: "Strings in Winter", year: "2019", genre: "Classical", rate: 192000, bits: 24, format: "FLAC",
                 cover: (0xE6EEFF, 0x172850),
                 discs: [[("I. Allegro", nil, 251), ("II. Adagio", nil, 438), ("III. Scherzo", nil, 296), ("IV. Finale", nil, 342), ("V. Coda", nil, 205)].enumerated().map { i, t in
                     (t.0, t.1, playerDurations.flatMap { i < $0.count ? $0[i] : nil } ?? t.2)
                 }],
                 paths: playerPaths,
                 formats: [("FLAC", 192000, 24), ("FLAC", 44100, 16), ("MP3", 44100, nil), ("FLAC", 96000, 24), ("DSF", 5_644_800, 1)]),
            Spec(artist: "Ada Kerr", title: "Small Hours", year: "2015", genre: "Jazz", rate: 96000, bits: 24, format: "FLAC",
                 cover: (0xF5A07A, 0x5A0C0C), discs: [t(["Blue Lamp", "Midnight Ferry", "Small Hours", "Paper Moon Hotel", "Last Call"])]),
            Spec(artist: "Ada Kerr", title: "Blue Rooms", year: "2018", genre: "Jazz", rate: 44100, bits: nil, format: "MP3",
                 cover: (0x9FE6B4, 0x0B3D1E), discs: [t(["Room One", "Room Two", "Room Three", "Room Four"])]),
            Spec(artist: "Nordlys Ensemble", title: "Polar Night Suite", year: "2021", genre: "Ambient", rate: 192000, bits: 24, format: "FLAC",
                 cover: (0xD2C2FF, 0x24104A),
                 discs: [t(["Dusk", "Aurora", "Drift"]), t(["Ice Field", "Long Night", "Dawn"])]),
            Spec(artist: "Various Artists", title: "Late Night Sessions", year: "2017", genre: "Jazz", rate: 44100, bits: 16, format: "FLAC",
                 cover: (0xFFD08A, 0x5A2E00),
                 discs: [[("After Hours", "Ada Kerr", 312), ("Slow Train", "Odd Meter Trio", 268), ("Northern Lights", "Nordlys Ensemble", 401), ("Closing Time", "Fennel", 222)]]),
            Spec(artist: "Мария Соколова", title: "Зимние песни", year: "2012", genre: "Folk", rate: 48000, bits: 24, format: "FLAC",
                 cover: (0x9AF2FF, 0x003C48), discs: [t(["Метель", "Белая дорога", "Огни деревни"])]),
            Spec(artist: "坂本ハルカ", title: "夜の光", year: "2020", genre: "Ambient", rate: 96000, bits: 24, format: "FLAC",
                 cover: (0xFFF2A0, 0x4A3C00), discs: [t(["月の道", "静かな川", "朝まで"])]),
            Spec(artist: "فرقة النيل", title: "ليالي القاهرة", year: "2016", genre: "World", rate: 44100, bits: 16, format: "FLAC",
                 cover: (0xFF9ADC, 0x480036), discs: [t(["ليلة أولى", "على النيل", "الفجر"])]),
            Spec(artist: "The Long Corridors", title: "A Very Long Album Title That Keeps Going Well Past the Edge of Any Tile (Deluxe Anniversary Edition)",
                 year: "2010", genre: "Rock", rate: 44100, bits: 16, format: "FLAC",
                 cover: (0xC8C8C8, 0x202020), discs: [t(["Corridor A", "Corridor B", "Corridor C"])]),
            Spec(artist: "Fennel", title: "Basement Demos", year: "2008", genre: nil, rate: 44100, bits: 16, format: "FLAC",
                 cover: nil, discs: [t(["Demo 1", "Demo 2", "Demo 3"])]),
            Spec(artist: "Odd Meter Trio", title: "Seven Over Eight", year: "2014", genre: "Jazz", rate: 2_822_400, bits: 1, format: "DSF",
                 cover: (0xA0D8FF, 0x0A2A48), discs: [t(["Seven", "Eight", "Fifteen"])]),
            Spec(artist: "Clara Voss", title: "Bach: Cello Suites", year: "2023", genre: "Classical", rate: 192000, bits: 24, format: "FLAC",
                 cover: (0xF4E6C8, 0x4A3A20),
                 discs: [t(["Suite No. 1: Prélude", "Suite No. 1: Allemande", "Suite No. 2: Prélude", "Suite No. 10: Gigue"])]),
            Spec(artist: "Ørjan Åsheim", title: "Fjord Light", year: "2022", genre: "Folk", rate: 96000, bits: 24, format: "FLAC",
                 cover: (0x8AF0D8, 0x003C3C), discs: [t(["Ålesund", "Øya", "Lys"])]),
        ]
    }

    /// A big library of made-up albums (for timing the lists): `albums` albums of
    /// `tracksPerAlbum` tracks, a few hundred artists, every few a hi-res one, the same on
    /// every run.
    public static func synthetic(albums count: Int, tracksPerAlbum: Int) -> FakeLibrary {
        var random = SeededRandom(seed: 42)
        let first = ["Ada", "Bram", "Clara", "Dmitri", "Elif", "Farid", "Greta", "Hana", "Ivo", "Jun", "Kasia", "Lars", "Mira", "Noor", "Otto", "Pia", "Quinn", "Rosa", "Sven", "Tomás", "Ulla", "Vera", "Wim", "Yuki", "Zofia", "Мария", "Иван", "ハルカ", "سلمى", "Øystein"]
        let last = ["Kerr", "Voss", "Lind", "Okafor", "Novak", "Haddad", "Berg", "Sato", "Moreau", "Quist", "Petrov", "Åberg", "Costa", "Nakamura", "Ferreira", "Dahl", "Lehto", "Kovač", "Soto", "Weiss"]
        let words = ["Night", "River", "Glass", "Winter", "Light", "Echo", "Harbour", "Signal", "Paper", "Velvet", "Iron", "Salt", "Amber", "Quiet", "Northern", "Hollow", "Silver", "Distant", "Golden", "Last"]
        let genres = ["Jazz", "Classical", "Rock", "Folk", "Ambient", "Electronic", "Soul", "Blues", "World", "Pop"]
        var specs: [Spec] = []
        specs.reserveCapacity(count)
        for n in 0..<count {
            let artist = "\(first[Int(random.next() % UInt64(first.count))]) \(last[n % last.count])"
            let title = "\(words[Int(random.next() % 20)]) \(words[Int(random.next() % 20)]) \(n)"
            let hiRes = n % 3 == 0
            // (Every title its own, as in a real library: the sort keys are made per distinct text.)
            let discs = [(0..<tracksPerAlbum).map { i in ("\(words[(n + i) % 20]) \(words[(n * 7 + i) % 20]) \(n * tracksPerAlbum + i)", String?.none, Double(120 + (n + i * 37) % 400)) }]
            specs.append(Spec(
                artist: artist, title: title, year: String(1955 + n % 70), genre: n % 11 == 0 ? nil : genres[n % genres.count],
                rate: hiRes ? 96000 : 44100, bits: hiRes ? 24 : 16, format: "FLAC", cover: (0x8090A0, 0x102030), discs: discs
            ))
        }
        return make(specs, root: "/Music")
    }

    /// The file of an album's artwork: the design's picture where it has one, else made once per
    /// process as a PNG in the temporary folder (a radial light in the album's colours), or nil
    /// for an album without.
    func coverFile(_ id: String) -> String? {
        if let picture = art[id] { return picture }
        guard let colors = covers[id] else { return nil }
        return FakeCovers.file(id: id, colors: colors)
    }
}

/// The stand-in's artwork files, made on first use.
enum FakeCovers {
    private static let made = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    static func file(id: String, colors: (UInt32, UInt32)) -> String? {
        if let done = made.withLock({ $0[id] }) { return done }
        let folder = FileManager.default.temporaryDirectory.appending(path: "BitSpringDemoCovers", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "\(id).png")
        guard let data = picture(colors) else { return nil }
        guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        let path = url.path(percentEncoded: false)
        made.withLock { $0[id] = path }
        return path
    }

    /// A pale light low in a square of the edge colour (as the player's demo artwork).
    static func picture(_ colors: (UInt32, UInt32), side: Int = 480) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        func rgb(_ hex: UInt32) -> CGColor {
            CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        func mix(_ a: UInt32, _ b: UInt32, _ f: Double) -> UInt32 {
            var out: UInt32 = 0
            for shift in [16, 8, 0] as [UInt32] {
                let x = Double(a >> shift & 0xFF), y = Double(b >> shift & 0xFF)
                out |= UInt32((x + (y - x) * f).rounded()) << shift
            }
            return out
        }
        let (light, edge) = colors
        let stops = [rgb(light), rgb(mix(light, edge, 0.35)), rgb(mix(light, edge, 0.75)), rgb(edge)] as CFArray
        guard let gradient = CGGradient(colorsSpace: space, colors: stops, locations: [0, 0.16, 0.52, 1]) else { return nil }
        let s = CGFloat(side)
        let center = CGPoint(x: s * 0.5, y: s * 0.38)
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: s * 0.62 * 1.18, options: [.drawsAfterEndLocation])
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
