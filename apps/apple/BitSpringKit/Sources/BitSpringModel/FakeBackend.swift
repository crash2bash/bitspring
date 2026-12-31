import BitSpringCore
import CoreGraphics
import Foundation
import ImageIO
import os

/// A scene the stand-in core starts in: what the screens look like in each state, for
/// screenshots, previews and checks without the engine (`-demo <scene>`).
public enum DemoScene: String, CaseIterable, Sendable {
    /// A 192 kHz / 24-bit FLAC to a USB DAC, untouched.
    case bitPerfect = "bitperfect"
    /// A 44.1 kHz / 16-bit FLAC upsampled to 192 kHz with an equalizer on.
    case processed
    /// A DSD128 file to the DAC as DoP, bit for bit.
    case dsd
    /// An MP3, decoded and otherwise untouched.
    case lossy
    /// Nothing playing, an empty queue.
    case none
    /// The output failed: the DAC was unplugged while a track played.
    case error
    /// The output failed with nothing loaded: the DAC unplugged after the queue was cleared.
    case idleError = "idleerror"
    /// The queue couldn't go on to the next track: the DAC refused its format.
    case advance
    /// Nothing playing and nothing in the library: what the Library says to do first.
    case libraryEmpty = "empty"
    /// The library mid-scan: half of its albums found so far, the scan's progress showing.
    case scanning
    /// The 44.1 kHz FLAC upsampled to 352.8 kHz through the long linear-phase filter (1M taps
    /// on the Mac; a phone plays the 64k one), the processor's load showing.
    case upsampled
    /// PCM to DSD128 (DSD64 on the iPhone), stepped down to the 5th-order modulator by the core.
    case dsdOut = "dsdout"
    /// Volume levelling by album, the library's loudness mid-measurement.
    case levelling
    /// An impulse response loaded for convolution, crossfeed on.
    case convolution
    /// A crash report of an earlier run waiting to be read.
    case crash
    /// The phone remote on, with its address and code (the Mac's: a phone has none).
    case remote
    /// Bluetooth headphones picked that the correction profiles know: the headphone hint.
    case headphones
    /// The equalizer: a ten-band preset playing on the Q7, two more presets kept.
    case eq
    /// A headphone profile from the catalogue playing on the Q7.
    case eqProfile = "eqprofile"
    /// The ten-band preset, compared (the EQ bypassed at its average loudness).
    case eqBypass = "eqbypass"
    /// The ten-band preset just edited: a band selected, the preamp set by hand so the curve
    /// clips, an undo step to go back.
    case eqEdit = "eqedit"
    /// The headphone hint taken up: the AirPods picked, the picker open with their name typed in.
    case eqPick = "eqpick"
    /// Text pasted that is no preset: the paste sheet with the core's refusal.
    case eqImport = "eqimport"
    /// The Library's playlists: "Late night" open (a track of it whose file is gone), a smart
    /// one and an empty one beside it.
    case playlists
    /// The smart playlist open with its rule editor.
    case smartEdit = "smartedit"
    /// The picker that adds a track to a playlist, over the album it is on.
    case pick
    /// The Lyrics face with timed words following the first track.
    case lyrics
    /// The Lyrics face with untimed words (the second track's tags).
    case lyricsPlain = "lyricsplain"
    /// The Lyrics face for a track without any, the online lookup off.
    case lyricsNone = "lyricsnone"
    /// The Lyrics face for a track whose online lookup can't reach LRCLIB.
    case lyricsOffline = "lyricsoffline"
    /// The tag editor for a whole album, its artists differing (a compilation).
    case tags
    /// The tag editor for one track.
    case tagsOne = "tagsone"
    /// The quality check: "Polar Night Suite" open, checked (upsampled), the library measured.
    case quality
    /// One track's quality report open: a genuine hi-res file.
    case qualityGenuine = "qgenuine"
    /// An upsampled one: the wall at the CD's limit.
    case qualityUpsampled = "qupsampled"
    /// A lossless file made from an MP3: the wall at 16 kHz, clipping.
    case qualityLossy = "qlossy"
    /// One that can't be told: the highs fading gradually low.
    case qualityUnclear = "qunclear"
    /// An album's check under way ("Small Hours"): its progress.
    case checking
    /// The track list by DR, the whole library measured.
    case dynamics
    /// The rip check found one track of "Late Night Sessions" differing.
    case rip
    /// A rip verified, another pressing ("ليالي القاهرة").
    case ripVerified = "ripverified"
    /// A disc the database doesn't know yet ("The Long Corridors"): offered again.
    case ripUnknown = "ripunknown"
    /// "Verify the rip" pressed: the question before going online.
    case ripAsk = "ripask"
    /// A rip check reading the album.
    case ripping
    /// A rip check that couldn't reach the database.
    case ripOffline = "ripoffline"
    /// The blind test of the equalizer playing, its first trial (the trial count to choose).
    case abx
    /// The long filter against the standard one, a few trials in.
    case abxFilters = "abxfilters"
    /// A blind test's result: a difference heard.
    case abxResult = "abxresult"
    /// A blind test being prepared.
    case abxPreparing = "abxprep"
    /// Two sides that are the same audio.
    case abxSame = "abxsame"
    /// Two files of the same music (the Mac's "Blind test against another file").
    case abxFiles = "abxfiles"

    /// Streaming (the Mac's): Qobuz and TIDAL signed out.
    case streaming
    /// Signed in to Qobuz, a search's albums and tracks.
    case streamSearch = "streamsearch"
    /// A Qobuz album open.
    case streamAlbum = "streamalbum"
    /// The favourite albums.
    case streamFavorites = "streamfav"
    /// The account's playlists.
    case streamPlaylists = "streamlists"
    /// A service playlist open (with "Save to my playlists").
    case streamPlaylist = "streamplaylist"
    /// A service playlist just saved into the app's playlists.
    case streamImport = "streamimport"
    /// Both services signed in, TIDAL picked.
    case streamTidal = "streamtidal"
    /// The Qobuz sign-in has expired: the favourites can't be fetched.
    case streamExpired = "streamexpired"
    /// TIDAL out of reach: a search fails.
    case streamOffline = "streamoffline"
    /// A local playlist with a file gone, "Find missing on Qobuz" pressed.
    case streamFind = "streamfind"
    /// A Qobuz track playing (the player and the signal card), the queue of its album.
    case streamPlaying = "streamplaying"
    /// "Sign in to Qobuz" pressed: the sign-in window, which the page completes.
    case signIn = "signin"
    /// The sign-in window closed by the listener: cancelled.
    case signInClosed = "signinclosed"
    /// A sign-in the service finishes by itself (Qobuz's loopback): the window goes.
    case signInSelf = "signinself"

    /// The Network section: the media servers and computers, a search for more under way.
    case network
    /// An album on the media server open, its tracks with their art and formats.
    case netFolder = "netfolder"
    /// A computer found on the network that wants a user name and password: its sign-in.
    case netLogin = "netlogin"

    /// The streaming scenes (the Mac's; on the iPhone the stand-in, as the core, has no services).
    public static let streamScenes: [DemoScene] = [.streaming, .streamSearch, .streamAlbum, .streamFavorites, .streamPlaylists, .streamPlaylist, .streamImport, .streamTidal, .streamExpired, .streamOffline, .signIn, .signInClosed, .signInSelf]

    /// The Network section's scenes.
    public static let networkScenes: [DemoScene] = [.network, .netFolder, .netLogin]

    /// The quality check's and the rip check's scenes, in the Library.
    public static let checkScenes: [DemoScene] = [.quality, .qualityGenuine, .qualityUpsampled, .qualityLossy, .qualityUnclear, .checking, .dynamics, .rip, .ripVerified, .ripUnknown, .ripAsk, .ripping, .ripOffline]
    /// The blind test's scenes, over the player.
    public static let abxScenes: [DemoScene] = [.abx, .abxFilters, .abxResult, .abxPreparing, .abxSame, .abxFiles]

    /// The UI settings the scene starts with (the processing kept for the Q7), as the web UI
    /// keeps them: what the screens then send to the stand-in, as to the core.
    public func uiSettings(platform: Platform = .current) -> [String: JSONValue] {
        // The equalizer's scenes start on its tab.
        if [.eq, .eqProfile, .eqBypass, .eqEdit, .eqPick, .eqImport].contains(self) { return ["screen": .string("eq")] }
        // The playlists' and the tag editor's in the Library, the lyrics' on their face.
        if [.playlists, .smartEdit].contains(self) { return ["screen": .string("library"), "lib.view": .string("playlists")] }
        if [.pick, .tags, .tagsOne].contains(self) { return ["screen": .string("library")] }
        if [.lyrics, .lyricsPlain, .lyricsNone].contains(self) { return ["screen": .string("player"), "lyrics": .bool(true)] }
        if self == .lyricsOffline { return ["screen": .string("player"), "lyrics": .bool(true), "lyricsOnline": .bool(true)] }
        if self == .dynamics { return ["screen": .string("library"), "lib.view": .string("tracks"), "lib.trackSort": .string("dr"), "lib.trackAsc": .bool(false)] }
        if Self.checkScenes.contains(self) { return ["screen": .string("library"), "lib.view": .string("albums")] }
        if Self.abxScenes.contains(self) { return ["screen": .string("player")] }
        if self == .streamFind { return ["screen": .string("library"), "lib.view": .string("playlists")] }
        if self == .streamPlaying { return ["screen": .string("player")] }
        if Self.networkScenes.contains(self) { return ["screen": .string("network")] }
        if Self.streamScenes.contains(self) {
            let tab = [.streamFavorites, .streamExpired].contains(self) ? "favorites" : [.streamPlaylists, .streamPlaylist, .streamImport].contains(self) ? "playlists" : "search"
            return ["screen": .string("streaming"), "stream.tab": .string(tab), "stream.service": .string([.streamTidal, .streamOffline].contains(self) ? "tidal" : "qobuz")]
        }
        var dsp = DspSettings()
        switch self {
        case .upsampled:
            dsp.upsampleKhz = 384
            dsp.upsampleFilter = "linear"
            dsp.upsampleTaps = 1_048_576
        case .dsdOut:
            // The 7th order as chosen: the core's step to the 5th is taken over at the start.
            dsp.dsdOut = 128
            dsp.dsdOrder = 7
        case .levelling:
            dsp.level = "album"
        case .convolution:
            dsp.convolution = FakeBackend.irPath(platform)
            dsp.crossfeed = "medium"
        default:
            return [:]
        }
        let entry = DspEntry(name: "FiiO Q7", settings: dsp)
        guard let data = try? JSONEncoder().encode(["usb:fiio-q7": entry]),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return [:] }
        return ["dspByDevice": json]
    }
}

/// The album the stand-in plays and the output it plays on.
public enum DemoContent: String, Sendable {
    /// Its own: "Strings in Winter" (2019) in five formats on a FiiO Q7 (the tests', the iPhone's).
    case native
    /// The web UI's mock backend's (mock.ts, mockCovers.ts): "Strings in Winter" (2021), four
    /// 44.1 kHz / 16-bit FLAC tracks of 4:11 on a "USB DAC" at 44.1 kHz, the mock's artwork and
    /// meters; processed means its equalizer "Planar headphones" with −0.8 dB of headroom for
    /// peaks. For comparing the Mac app with screenshots of the web UI on the same content.
    case web
    /// The Mac's Now Playing design (apps/apple/design/mock/mac-player.html): the native album on
    /// the FiiO Q7 as it shows it: "Strings in Winter" (2021), its five tracks (4:11, 7:18,
    /// 5:02, 6:40, and the encore's 3:26: the album page's), the mock's artwork; processed means the first track a 44.1 kHz / 16-bit FLAC
    /// upsampled to 176.4 kHz, linear phase, 64k (the screens send that processing, as the
    /// `upsampled` scene's), no equalizer.
    case design
}

/// How a demo starts, beyond its scene (debug launch arguments, for screenshots).
public struct DemoOptions: Sendable {
    public var content: DemoContent
    /// The playing track's title, in place of its own (a long one).
    public var title: String?
    /// Loaded and paused.
    public var paused: Bool
    /// Where in the track it starts (seconds).
    public var position: Double?
    /// The clock stands: the position stays where it starts while playing (the meters still
    /// move), so two screenshots show the same time.
    public var frozen: Bool

    public init(content: DemoContent = .native, title: String? = nil, paused: Bool = false, position: Double? = nil, frozen: Bool = false) {
        self.content = content
        self.title = title
        self.paused = paused
        self.position = position
        self.frozen = frozen
    }
}

/// A stand-in for the Rust core: one album on a FiiO Q7, with a clock that runs and meters that
/// move, and a library of a dozen albums around it, in one of the ``DemoScene``s. It answers the
/// commands the player and library screens use, as the core does (api.ts's shapes), and plays
/// nothing. Android's FakeBackend.kt is its twin.
public final class FakeBackend: Backend {
    private struct Track {
        let path: String
        let title: String
        let duration: Double
        let signal: Signal
        var artist = "Halvorsen Quartet"
        var album = "Strings in Winter"
        var year: String? = "2019"
    }

    /// The library's folders and files as the stand-in keeps them: every file it knows
    /// (`all`), and what the folders and skipped folders leave of them.
    private struct Shelf {
        var all: FakeLibrary
        var status: LibraryStatus
        var library = FakeLibrary.empty
    }

    private struct State {
        var queue: [String]
        var index: Int?
        var now: NowPlaying?
        var rev: Int64 = 1
        var paused = false
        var shuffle = false
        var `repeat` = "off"
        /// The position at `since` while playing; the position itself while paused.
        var position: Double = 0
        var since = ContinuousClock.now
        var marks = Marks()
        var error: EngineError?
        var advanceError: AdvanceError?
        var random = SeededRandom(seed: 7)
        var filterStep: FilterStep?
        var dsdStep: DsdStep?
        /// What the screens asked for, for tests: `play_file` calls, `set_dsp` calls in order.
        var playFiles = 0
        var dspSent: [(uid: String, settings: DspSettings, dop: Bool?)] = []
        var shelf: Shelf
        /// Library commands answered, for tests (`library_albums` fetches).
        var albumFetches = 0
        /// Each output's processing as sent (by uid): what a track started there plays with.
        var dsp: [String: DspSettings] = [:]
        /// `set_fades` and `set_crossfade` as sent, in order, for tests.
        var fadesSent: [Bool] = []
        /// `play_file` has begun and doesn't answer yet (``holdOpening()``).
        var opening = false
        /// The access each `play_file` asked for, in order, for tests.
        var exclusiveSent: [Bool] = []
        var crossfadeSent: [Double] = []
        /// The outputs in Bit-perfect mode (settings keys), and every `set_bit_perfect_outputs`
        /// as sent, in order, for tests.
        var bitPerfect: [String] = []
        var bitPerfectSent: [(keys: [String], restart: Bool)] = []
        /// Every `set_fixed_volume_outputs` as sent, in order, for tests.
        var fixedVolumeSent: [[String]] = []
        var loudness = LoudnessStatus()
        var remote = RemoteStatus(enabled: false)
        var crash: String?
        var eq = FakeEq()
        /// The channel tests started, for tests.
        var channelTests = 0
        /// `eq_save` calls that wrote to disk (`persist`), for tests.
        var eqWrites = 0
        var playlists = FakePlaylists()
        /// Events to send once the command is answered (outside the lock).
        var announce: [String] = []
        /// `lyrics` lookups that went online, for tests.
        var onlineLookups = 0
        /// The quality check, the dynamics, the rip check and the blind test.
        var checks = FakeChecks()
        /// The checks answer at once (tests).
        var quick = false
        /// Commands that fail, as the core's can (tests).
        var refused: Set<String> = []
        /// A stream that stalled: buffering, the position standing still (tests).
        var stalled = false
        /// Qobuz and TIDAL (the Mac's).
        var streaming: FakeStreaming
        /// A sign-in waiting for its page's answer.
        var loginWaiting: CheckedContinuation<String?, Never>?
        /// The media servers and shares (every build's).
        var network = FakeNetwork()
        /// The outputs listed from now on, in place of the scene's (tests).
        var outputs: [Device]?
        /// Outputs that are listed and won't open (tests).
        var wontOpen: Set<String> = []
        /// iPhone: the route left when the one asked for goes while the next file opens.
        var leaves: Device?
        /// The next Play starts the track anew on this output (tests).
        var routeAtPlay: Device?
        /// The output was given back in a long pause: Play starts the track anew, if it can (tests).
        var released = false
        /// The output the last `play_file` asked for, when it is one listed (tests).
        var playsOn: Device?
        /// The sleep timer (`set_sleep_timer`), and every one as sent, in order, for tests.
        var sleep: SleepTimer?
        var sleepSent: [(minutes: Int?, endOfTrack: Bool)] = []
        /// Every `set_dsd_wire` as sent, in order, for tests.
        var dsdWireSent: [(uid: String, dop: Bool)] = []
    }

    private let state: OSAllocatedUnfairLock<State>
    private let hub = EventHub()
    /// Where the demo library's files are.
    public let libraryRoot: String
    private let devices: [Device]
    private let tracks: [Track]
    private let platform: Platform

    /// The queue the demo starts with: the whole album.
    public let sampleQueue: [String]
    /// Where the queue starts (the scene's track).
    public let startIndex: Int
    public let scene: DemoScene
    private let options: DemoOptions
    /// The player's album's artwork, as the core hands it over.
    private let albumCover: String?
    /// When the stand-in started: the web content's meters go by it.
    private let born = ContinuousClock.now

    /// `library`: the library to stand in with (a big one for timing); the demo's dozen albums
    /// when left out.
    public init(scene: DemoScene = .bitPerfect, platform: Platform = .current, library: FakeLibrary? = nil, options: DemoOptions = DemoOptions()) {
        self.scene = scene
        self.platform = platform
        self.options = options
        let web = options.content == .web
        let design = options.content == .design
        albumCover = web ? Self.webCover : design ? Self.designCover : Self.coverDataURL
        // (Its uid and key stay the Q7's whatever it is called: the scenes' settings are kept by them.)
        let q7 = Device(
            uid: "usb:fiio-q7", key: "usb:fiio-q7", name: web ? "USB DAC" : "FiiO Q7", transport: "Usb", channels: 2,
            rates: [44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000, 705600, 768000],
            nominalRate: web ? 44100 : 192000, isDefault: true, bitPerfectCapable: true, maxDop: 256
        )
        let builtIn = platform == .mac
            ? Device(uid: "builtin:speakers", key: "builtin:speakers", name: "MacBook Pro Speakers", transport: "BuiltIn", channels: 2, rates: [44100, 48000, 88200, 96000], nominalRate: 48000, isDefault: false, bitPerfectCapable: true)
            : Device(uid: "builtin:speaker", key: "builtin:speaker", name: "Speaker", transport: "BuiltIn", channels: 2, rates: [48000], nominalRate: 48000, isDefault: false, bitPerfectCapable: false)
        // Headphones the correction profiles know, picked (the hint's scene).
        let airPods = Device(uid: "bt:airpods-pro", key: "bt:airpods-pro", name: "AirPods Pro", transport: "Bluetooth", channels: 2, rates: [48000], nominalRate: 48000, isDefault: true, bitPerfectCapable: false)
        var outputs = [.headphones, .eqPick].contains(scene) ? [airPods, Device(uid: q7.uid, key: q7.key, name: q7.name, transport: q7.transport, channels: 2, rates: q7.rates, nominalRate: q7.nominalRate, isDefault: false, bitPerfectCapable: true, maxDop: 256), builtIn] : [q7, builtIn]
        if design && platform == .mac && outputs[0].uid == q7.uid {
            // The Mac design's outputs (mac-output.html): the Q7, the Mac's speakers (no
            // bit-perfect), AirPods, and a network player.
            outputs = [
                q7,
                Device(uid: "builtin:speakers", key: "builtin:speakers", name: "Mac Studio Speakers", transport: "BuiltIn", channels: 2, rates: [44100, 48000, 88200, 96000], nominalRate: 48000, isDefault: false, bitPerfectCapable: false),
                Device(uid: airPods.uid, key: airPods.key, name: airPods.name, transport: airPods.transport, channels: 2, rates: airPods.rates, nominalRate: 48000, isDefault: false, bitPerfectCapable: false),
                Device(uid: "upnp:wiim-living-room", key: "upnp:wiim-living-room", name: "Living Room (WiiM Pro)", transport: "Network", channels: 2, rates: [44100, 48000, 88200, 96000, 176400, 192000], nominalRate: 48000, isDefault: false, bitPerfectCapable: true, network: true, protocol: "UPnP"),
            ]
        }
        devices = outputs

        var direct = Signal(sourceRate: 192000, sourceBits: 24, deviceRate: 192000, dacBits: 32, transport: "Usb", bitPerfect: true)
        direct.integerMode = true
        direct.exclusive = true
        var processed = direct
        processed.sourceRate = 44100
        processed.sourceBits = 16
        processed.resampled = true
        processed.upsampleFilter = "minimum"
        processed.upsampleTaps = 65536
        processed.bitPerfect = false
        var lossy = direct
        lossy.sourceRate = 44100
        lossy.sourceBits = nil
        lossy.deviceRate = 44100
        lossy.sourceLossy = true
        lossy.bitPerfect = false
        var finale = direct
        finale.sourceRate = 96000
        finale.deviceRate = 96000
        var dsd = direct
        dsd.sourceRate = 5_644_800
        dsd.sourceBits = 1
        dsd.deviceRate = 352_800
        dsd.dacBits = 24
        dsd.dsdRate = 5_644_800
        dsd.dop = true

        let root = platform == .mac ? "/Users/listener/Music" : "/var/mobile/Documents"
        libraryRoot = root
        let folder = "\(root)/Halvorsen Quartet/Strings in Winter"
        if web {
            // mock.ts's: every track 4:11, its PCM read as 44.1 kHz / 16-bit, untouched.
            var cd = direct
            cd.sourceRate = 44100
            cd.sourceBits = 16
            cd.deviceRate = 44100
            tracks = ["I. Allegro", "II. Adagio", "III. Scherzo", "IV. Finale"].enumerated().map { i, title in
                Track(path: "\(folder)/0\(i + 1) \(title).flac", title: i == 0 ? options.title ?? title : title, duration: 251, signal: cd, year: "2021")
            }
        } else if design {
            var first = direct
            if scene == .processed {
                first.sourceRate = 44100
                first.sourceBits = 16
                first.deviceRate = 44100
            }
            tracks = [
                Track(path: "\(folder)/01 I. Allegro.flac", title: options.title ?? "I. Allegro", duration: 251, signal: first, year: "2021"),
                Track(path: "\(folder)/02 II. Adagio.flac", title: "II. Adagio", duration: 438, signal: processed, year: "2021"),
                Track(path: "\(folder)/03 III. Scherzo.mp3", title: "III. Scherzo", duration: 302, signal: lossy, year: "2021"),
                Track(path: "\(folder)/04 IV. Finale.flac", title: "IV. Finale", duration: 400, signal: finale, year: "2021"),
                // (The album's fifth: the album page and the queue hold the same five tracks.)
                Track(path: "\(folder)/05 Encore Vinterlys.flac", title: "Encore: Vinterlys", duration: 206, signal: direct, year: "2021"),
            ]
        } else {
            tracks = [
                Track(path: "\(folder)/01 I. Allegro.flac", title: "I. Allegro", duration: 251, signal: direct),
                Track(path: "\(folder)/02 II. Adagio.flac", title: "II. Adagio", duration: 438, signal: processed),
                Track(path: "\(folder)/03 III. Scherzo.mp3", title: "III. Scherzo", duration: 296, signal: lossy),
                Track(path: "\(folder)/04 IV. Finale.flac", title: "IV. Finale", duration: 342, signal: finale),
                Track(path: "\(folder)/05 V. Coda.dsf", title: "V. Coda", duration: 205, signal: dsd),
            ]
        }
        let paths = tracks.map(\.path)

        // The library: the player's album among a dozen; none at all in the empty scene; half of
        // it found so far mid-scan. A phone's library is its app folder, always there; a Mac's
        // starts with none chosen.
        // (The design shows the design's own shelf: design/mock/iphone-library.html,
        // mac-library.html.)
        let all = library ?? (design
            ? FakeLibrary.design(root: root, playerPaths: paths, playerDurations: tracks.map(\.duration))
            : FakeLibrary.demo(root: root, playerPaths: paths, playerDurations: tracks.map(\.duration)))
        var status = LibraryStatus(folders: [all.root], fixed: platform == .iPhone ? [all.root] : [], revision: 1)
        if scene == .libraryEmpty && platform == .mac { status.folders = [] }
        if scene == .scanning { status.scanning = [57, 140] }
        var shelf = Shelf(all: scene == .libraryEmpty ? .empty : all, status: status)
        if scene == .scanning {
            shelf.all = FakeLibrary(albums: Array(all.albums.prefix(7)), tracks: all.tracks, covers: all.covers, art: all.art, root: all.root)
        }
        Self.reshelve(&shelf)

        var s = State(queue: paths, shelf: shelf, streaming: FakeStreaming(scene: scene))
        var start: Int
        switch scene {
        case .bitPerfect, .error, .scanning, .crash, .remote, .headphones, .eq, .eqProfile, .eqBypass, .eqEdit, .eqPick, .eqImport,
             .playlists, .smartEdit, .pick, .lyrics, .tags, .tagsOne, .quality, .qualityGenuine, .qualityUpsampled, .qualityLossy,
             .qualityUnclear, .checking, .dynamics, .rip, .ripVerified, .ripUnknown, .ripAsk, .ripping, .ripOffline,
             .streaming, .streamSearch, .streamAlbum, .streamFavorites, .streamPlaylists, .streamPlaylist, .streamImport, .streamTidal,
             .streamExpired, .streamOffline, .streamFind, .signIn, .signInClosed, .signInSelf, .network, .netFolder, .netLogin: start = 0
        case .streamPlaying: start = 1
        case .processed, .upsampled, .dsdOut, .levelling, .convolution, .lyricsPlain, .abx, .abxFilters, .abxResult, .abxPreparing,
             .abxSame, .abxFiles: start = 1
        case .lossy, .advance, .lyricsNone, .lyricsOffline: start = 2
        case .dsd: start = 4
        case .none, .libraryEmpty, .idleError: start = 0
        }
        // The web UI's mock plays its first track in both of its states, bit-perfect and processed
        // (its equalizer on); the other scenes' tracks, as far as its four go.
        if web || design { start = scene == .processed ? 0 : min(start, tracks.count - 1) }
        let idle = scene == .none || scene == .libraryEmpty || scene == .idleError
        if !idle {
            s.index = start
            s.position = [0: 74.0, 1: 95.0, 2: 40.0, 4: 31.0][start] ?? 0
            // The words a little way in: a line lit, some sung, the rest to come.
            if scene == .lyrics { s.position = 52 }
            if let at = options.position { s.position = at }
            if options.paused { s.paused = true }
        }
        if scene == .error {
            s.paused = true
            s.error = EngineError(code: "deviceUnplugged")
        }
        if scene == .idleError { s.error = EngineError(code: "deviceUnplugged") }
        if scene == .advance {
            // The core stopped at the track it couldn't open: nothing loaded, the queue on it.
            s.index = 2
            s.rev = 2
            s.advanceError = AdvanceError(name: "III. Scherzo", error: EngineError(code: "formatRefused"))
        }
        // A Qobuz album's tracks in the queue, the second playing (the Mac's).
        let streamQueue = scene == .streamPlaying && platform == .mac ? s.streaming.albumTracks["0060254711"] ?? [] : []
        sampleQueue = idle ? [] : streamQueue.isEmpty ? paths : streamQueue.map(\.uri)
        startIndex = idle ? -1 : start
        if idle { s.queue = [] }
        if !streamQueue.isEmpty {
            s.queue = sampleQueue
            s.position = 128
        }
        if !idle && scene != .advance {
            s.now = Self.nowPlaying(streamQueue.isEmpty ? tracks[start] : Self.streamTrack(streamQueue[start], tracks[0].signal), device: outputs[0], rev: s.rev, cover: streamQueue.isEmpty ? albumCover : streamQueue[start].cover)
        }
        // The upsampled and DSD scenes play the album's 44.1 kHz FLAC as it is, before the screens
        // send its processing (the Adagio's own upsampling and EQ are the `processed` scene's).
        if [.upsampled, .dsdOut, .levelling, .convolution].contains(scene), var now = s.now {
            now.signal = tracks[0].signal
            now.signal.sourceRate = 44100
            now.signal.sourceBits = 16
            now.signal.deviceRate = 44100
            s.now = now
        }
        if scene == .dsdOut {
            // The processor couldn't keep up at the 7th order: the core took the 5th.
            s.dsdStep = DsdStep(seq: 1, dsdOut: 128, order: 5, deviceKey: q7.key)
        }
        if scene == .levelling {
            let total = s.shelf.library.tracks.count
            s.loudness = LoudnessStatus(analysed: total * 2 / 5, tracks: total, running: [total * 2 / 5, total])
            // What the measurement has done so far: those tracks' dynamics.
            for t in s.shelf.library.tracks.prefix(total * 2 / 5) { s.checks.measure(t) }
        }
        Self.prepareChecks(scene, &s.checks, library: s.shelf.library)
        // The Mac design's album page (mac-album.html): "Strings in Winter" checked, every track
        // genuine, measured DR 13, 12, 13, 12, 13 (the album's loudness range 9 LU).
        if design, let album = s.shelf.library.albums.first(where: { $0.title == "Strings in Winter" && $0.year == "2021" }) {
            for (i, t) in album.tracks.map({ s.shelf.library.tracks[$0] }).enumerated() {
                var report = FakeChecks.report(t, album: album.title)
                report.verdict.kind = "genuine"
                s.checks.cached[t.path] = report
                s.checks.measured[t.path] = Dynamics(dr: i % 2 == 0 ? 13 : 12, lra: 7.5 - Double(i % 3), lufs: -21, peakDb: -0.6)
                s.checks.rev += 1
            }
        }
        if scene == .remote {
            s.remote = Self.remoteOn(token: Self.demoToken)
        }
        if scene == .crash {
            s.crash = Self.demoCrash(platform)
        }
        s.eq = FakeEq(state: Self.demoEq(scene, q7: q7.key, design: design))
        // The mock's own preset.
        if web && scene == .processed, !s.eq.state.presets.isEmpty { s.eq.state.presets[0].preset.name = "Planar headphones" }
        // The design's processing is the upsampling alone.
        if design && scene == .processed { s.eq = FakeEq(state: EqState(perDevice: true)) }
        if scene != .libraryEmpty { s.playlists = FakePlaylists(demo: all) }
        if var now = s.now {
            now.signal = Self.withEq(now.signal, s.eq.state, key: outputs[0].key, web: web)
            s.now = now
            s.eq.state.playingOn = outputs[0].key
            s.eq.state.effectiveId = s.eq.state.playingId(on: outputs[0].key)
        }
        state = OSAllocatedUnfairLock(initialState: s)
    }

    /// How many tracks the screens started themselves (`play_file`), for tests.
    public var playFileCalls: Int { state.withLock { $0.playFiles } }

    /// Every `set_dsp` so far, in order, for tests.
    public var dspSent: [(uid: String, settings: DspSettings, dop: Bool?)] { state.withLock { $0.dspSent } }

    /// `set_fades` and `set_crossfade` as sent, in order, for tests.
    public var exclusiveSent: [Bool] { state.withLock { $0.exclusiveSent } }
    public var fadesSent: [Bool] { state.withLock { $0.fadesSent } }
    public var crossfadeSent: [Double] { state.withLock { $0.crossfadeSent } }
    /// Every `set_bit_perfect_outputs` so far, in order, for tests.
    public var bitPerfectSent: [(keys: [String], restart: Bool)] { state.withLock { $0.bitPerfectSent } }
    /// Every `set_fixed_volume_outputs` so far, in order, for tests.
    public var fixedVolumeSent: [[String]] { state.withLock { $0.fixedVolumeSent } }
    /// The channel tests started, for tests.
    public var channelTests: Int { state.withLock { $0.channelTests } }
    /// Every `set_sleep_timer` and `set_dsd_wire` so far, in order, for tests.
    public var sleepSent: [(minutes: Int?, endOfTrack: Bool)] { state.withLock { $0.sleepSent } }
    public var dsdWireSent: [(uid: String, dop: Bool)] { state.withLock { $0.dsdWireSent } }

    /// The sleep timer's minutes are over now, for tests: the music pauses, and the core says that
    /// something changed.
    public func sleepTimeIsUp() {
        state.withLock {
            if $0.sleep?.endsAt != nil { $0.sleep = SleepTimer(endsAt: 0) }
            sleepIfDue(&$0)
        }
        announce("player")
    }

    private func sleepIfDue(_ s: inout State) {
        guard let ends = s.sleep?.endsAt, ends <= SleepTimer.clock() else { return }
        s.sleep = nil
        if s.now != nil, !s.paused {
            setPosition(position(s), &s)
            s.paused = true
        }
    }
    /// The EQ state as the stand-in keeps it, and how many saves were written, for tests.
    public var eqState: EqState { state.withLock { $0.eq.state } }
    public var eqWrites: Int { state.withLock { $0.eqWrites } }

    /// The core stepping down by itself (the processor couldn't keep up), for tests.
    public func stepDown(filter: FilterStep? = nil, dsd: DsdStep? = nil) {
        state.withLock {
            if let filter { $0.filterStep = filter }
            if let dsd { $0.dsdStep = dsd }
        }
    }

    /// Every file the stand-in's library knows (whatever its folders leave of them), for tests.
    public var library: FakeLibrary { state.withLock { $0.shelf.all } }

    /// How many times the screens fetched the library's albums, for tests.
    public var albumFetches: Int { state.withLock { $0.albumFetches } }

    /// What the core announces: here only what a test or the stand-in itself says (`library`
    /// after a change of its folders); the player screens poll it.
    public var events: AsyncStream<CoreEvent> { hub.subscribe() }

    /// Announce `name` to every subscriber, as the core does (`library`, `marks`).
    public func announce(_ name: String) {
        hub.send(CoreEvent(name: name, payloadJSON: "null"))
    }

    /// The core asks the player for `kind` (the `remote` event: a key of the system's, say).
    public func remote(_ kind: String) {
        hub.send(CoreEvent(name: "remote", payloadJSON: "{\"kind\":\"\(kind)\"}"))
    }

    /// The outputs from now on, with no word of it (listed later than announced).
    public func relist(_ outputs: [Device]) { state.withLock { $0.outputs = outputs } }

    /// The next `play_file` answers only once ``letOpen()`` says so (a slow disk), for tests.
    public func holdOpening() { state.withLock { $0.opening = true } }
    public func letOpen() { state.withLock { $0.opening = false } }

    /// A pause was long: the output is given back, and Play starts the track anew on it.
    public func releasePaused() { state.withLock { $0.released = $0.paused && $0.now != nil } }

    /// Outputs that are listed and won't open (another app has them).
    public func wontOpen(_ uids: Set<String>) { state.withLock { $0.wontOpen = uids } }
    /// iPhone: what the next track starts on is pulled out while its file opens; `left` is what stays.
    public func pullOutWhileOpening(leaving left: Device) { state.withLock { $0.leaves = left } }

    /// iPhone: Play after a long pause, with another route by then: the core starts the track
    /// anew there by itself, and says only that something changed.
    public func playAnew(on route: Device) {
        state.withLock { startAnew(on: route, &$0) }
        announce("player")
    }

    /// The same at the next Play the app itself asks for: found by its own look at the state.
    public func changeRouteAtPlay(to route: Device) { state.withLock { $0.routeAtPlay = route } }

    private func startAnew(on route: Device, _ s: inout State) {
        s.outputs = [route]
        setPosition(position(s), &s)
        s.paused = false
        s.rev += 1
        s.now?.rev = s.rev
        // (DSD goes as PCM to an output the core wasn't told the mode of.)
        if s.now?.deviceUid != route.uid { s.now?.signal.dop = false }
        s.now?.deviceName = route.name
        s.now?.deviceUid = route.uid
        s.playsOn = route
        s.error = nil
    }

    /// iPhone: the headphones pulled out (or put away): the core pauses, says so as an error, and
    /// iOS plays on `route` from now on.
    public func pullOut(to route: Device) {
        state.withLock { s in
            s.outputs = [route]
            setPosition(position(s), &s)
            s.paused = true
            s.error = EngineError(code: "deviceUnplugged")
        }
        announce("player")
    }

    /// The outputs from now on, announced as the core does: `arrived` were plugged in.
    public func setOutputs(_ outputs: [Device], arrived: [String] = []) {
        relist(outputs)
        let uids = arrived.map { "\"\($0)\"" }.joined(separator: ",")
        hub.send(CoreEvent(name: "outputs", payloadJSON: "{\"arrived\":[\(uids)]}"))
    }

    /// The library from now on (a scan found new files, or lost some), its revision moved;
    /// `scanning`: a scan's progress, or none. Announced as the core does.
    public func setLibrary(_ library: FakeLibrary, scanning: [Int]? = nil) {
        state.withLock {
            $0.shelf.all = library
            $0.shelf.status.scanning = scanning
            $0.shelf.status.revision += 1
            Self.reshelve(&$0.shelf)
        }
        announce("library")
    }

    /// What the folders and skipped folders leave of every file the stand-in knows, as albums
    /// grouped anew; the counts of the status follow.
    private static func reshelve(_ shelf: inout Shelf) {
        let status = shelf.status
        let kept = shelf.all.tracks.indices.filter { i in
            let p = shelf.all.tracks[i].path
            return status.folders.contains { FolderPlace.isInside(p, $0) } && !status.skipped.contains { FolderPlace.isInside(p, $0) }
        }
        var newIndex: [Int: Int] = [:]
        for (n, i) in kept.enumerated() { newIndex[i] = n }
        let albums = shelf.all.albums.compactMap { a -> Album? in
            let tracks = a.tracks.compactMap { newIndex[$0] }
            guard !tracks.isEmpty else { return nil }
            var b = a
            b.tracks = tracks
            b.trackCount = tracks.count
            return b
        }
        shelf.library = FakeLibrary(albums: albums, tracks: kept.map { shelf.all.tracks[$0] }, covers: shelf.all.covers, art: shelf.all.art, root: shelf.all.root)
        shelf.status.albums = albums.count
        shelf.status.tracks = kept.count
    }

    public func invoke(_ command: String, argsJSON: String) async throws -> Data {
        let args = (try? JSONDecoder().decode([String: JSONValue].self, from: Data(argsJSON.utf8))) ?? [:]
        if command == "streaming_login" { return try JSONEncoder().encode(try await login(args)) }
        if command == "streaming_login_result" {
            let url: String? = if case .string(let u) = args["url"] { u } else { nil }
            state.withLock { s in
                s.loginWaiting?.resume(returning: url)
                s.loginWaiting = nil
            }
            return Data("null".utf8)
        }
        if command.hasPrefix("streaming_") {
            if state.withLock({ $0.refused.contains(command) }) { throw FakeEq.error("other", detail: "\(command) refused") }
            // `-demoStreaming NO`: none, as the App Store build's core answers (its store screenshots).
            let d = UserDefaults.standard
            let off = d.object(forKey: "demoStreaming") != nil && !d.bool(forKey: "demoStreaming")
            let available = platform == .mac && !off
            return try state.withLock { s in
                let known = Set(s.shelf.library.tracks.map(\.path))
                return try s.streaming.answer(command, args, playlists: &s.playlists, known: known, available: available)
            }
        }
        if command.hasPrefix("network_") {
            if state.withLock({ $0.refused.contains(command) }) { throw FakeEq.error("other", detail: "\(command) refused") }
            // The search takes its moment, as the core's three seconds; a folder a little.
            if !quick {
                if command == "network_discover" { try await Task.sleep(for: .seconds(2)) }
                if command == "network_browse" || command == "network_add_smb" { try await Task.sleep(for: .milliseconds(250)) }
            }
            return try state.withLock { try $0.network.answer(command, args) }
        }
        // A blind test's start and stop are counted, as the core counts them: a start that a stop
        // overtook while it was being prepared leaves what plays alone.
        let ticket = command == "abx_start" || command == "abx_stop" ? state.withLock { s -> Int in
            s.checks.asked += 1
            return s.checks.asked
        } : 0
        try await takeItsTime(command, args)
        if state.withLock({ $0.refused.contains(command) }) { throw FakeEq.error("other", detail: "\(command) refused") }
        let (answer, announced) = try state.withLock { s -> (Data, [String]) in
            s.checks.ticket = ticket
            let a = try answer(command, args, &s)
            defer { s.announce = [] }
            return (a, s.announce)
        }
        while command == "play_file", state.withLock({ $0.opening }) { try await Task.sleep(for: .milliseconds(5)) }
        for name in announced { announce(name) }
        return answer
    }

    /// `streaming_login`: the sign-in page announced (`streaming-login`), then a wait for its
    /// answer (`streaming_login_result`), or, where the scene says so, the service finishing by
    /// itself after a moment. An earlier sign-in still waiting is answered as closed.
    private func login(_ args: [String: JSONValue]) async throws -> [StreamingAccount] {
        guard platform == .mac else { throw FakeStreaming.off }
        guard case .string(let service)? = args["service"], streamingServices.contains(service) else { throw CoreError.other("unknown service") }
        let (page, mode) = state.withLock { ($0.streaming.loginPage(service), $0.streaming.signIn) }
        let payload = String(decoding: (try? JSONEncoder().encode(page)) ?? Data(), as: UTF8.self)
        let url: String? = await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
            state.withLock { s in
                s.loginWaiting?.resume(returning: nil)
                s.loginWaiting = done
            }
            hub.send(CoreEvent(name: "streaming-login", payloadJSON: payload))
            if mode == .byItself {
                Task { [state] in
                    try? await Task.sleep(for: .seconds(3))
                    state.withLock { s in
                        s.loginWaiting?.resume(returning: FakeStreaming.redirect + "?code=loopback")
                        s.loginWaiting = nil
                    }
                }
            }
        }
        guard let url, url.hasPrefix(FakeStreaming.redirect) else { throw CoreError(json: Data(#"{"code":"signInCancelled"}"#.utf8)) }
        return state.withLock { $0.streaming.finishLogin(service) }
    }

    /// The checks take a moment, as the core's do: a quality check a little under a second per
    /// file (held for good past the `checking` scene's limit), a rip check reading its tracks,
    /// a blind test preparing its two (forever in the `abxprep` scene). Tests make them instant.
    public var quick: Bool {
        get { state.withLock { $0.quick } }
        set { state.withLock { $0.quick = newValue } }
    }

    /// The track playing stalls as a stream that stops coming does (or comes again): the core
    /// buffers, its position stands still. For tests.
    public func stall(_ on: Bool = true) {
        state.withLock { s in
            guard on != s.stalled else { return }
            setPosition(position(s), &s)
            s.stalled = on
        }
    }

    /// Make `command` fail from now on (or work again), for tests.
    public func refuse(_ command: String, _ refused: Bool = true) {
        state.withLock {
            if refused { $0.refused.insert(command) } else { $0.refused.remove(command) }
        }
    }

    private func takeItsTime(_ command: String, _ args: [String: JSONValue]) async throws {
        guard !quick else { return }
        switch command {
        case "quality_check":
            let held = state.withLock { s in
                s.checks.qualityCalls += 1
                return s.checks.qualityCalls > s.checks.qualityLimit
            }
            try await Task.sleep(for: held ? .seconds(3600) : .milliseconds(700))
        case "rip_check":
            var count = 0
            if case .array(let items) = args["paths"] { count = items.count }
            let n = count
            state.withLock {
                $0.checks.ripStarted = .now
                $0.checks.ripTotal = n
            }
            try await Task.sleep(for: scene == .ripping ? .seconds(3600) : .milliseconds(600 * n + 300))
        case "abx_start":
            try await Task.sleep(for: scene == .abxPreparing ? .seconds(3600) : .milliseconds(900))
        default:
            break
        }
    }

    /// The database lookups the rip check made, for tests.
    public var ripLookups: Int { state.withLock { $0.checks.lookups } }

    /// How many `lyrics` lookups were allowed online, for tests.
    public var onlineLookups: Int { state.withLock { $0.onlineLookups } }

    private static func nowPlaying(_ t: Track, device: Device, rev: Int64, cover: String? = coverDataURL) -> NowPlaying {
        NowPlaying(
            path: t.path, title: t.title, artist: t.artist, album: t.album, year: t.year,
            cover: cover, channels: 2, duration: t.duration, deviceName: device.name,
            deviceUid: device.uid, signal: t.signal, rev: rev
        )
    }

    private func position(_ s: State) -> Double {
        guard !s.paused, !options.frozen, !s.stalled, s.now != nil || s.checks.abx != nil else { return s.position }
        let d = s.since.duration(to: .now)
        return s.position + Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    private func setPosition(_ p: Double, _ s: inout State) {
        s.position = p
        s.since = .now
    }

    /// The track at `path`: one of the album's, else one of the library's (its own format,
    /// untouched), else a file of 4 seconds (a file opened in a test), named after itself.
    private func track(_ path: String, _ s: State) -> Track {
        if let t = tracks.first(where: { $0.path == path }) { return t }
        if let t = s.streaming.track(path) { return Self.streamTrack(t, tracks[0].signal) }
        if let n = s.network.track(path) {
            // As the media server or share said it: its own format's rate, untouched.
            var signal = tracks[0].signal
            let dsd = n.format?.hasPrefix("DS") == true
            signal.sourceRate = n.hiRes && !dsd ? 96000 : 44100
            signal.sourceBits = n.hiRes && !dsd ? 24 : 16
            signal.deviceRate = Double(signal.sourceRate)
            return Track(path: path, title: n.title, duration: n.duration ?? 240, signal: signal, artist: n.artist ?? "", album: n.album ?? "", year: n.year.map(String.init))
        }
        if let l = s.shelf.all.tracks.first(where: { $0.path == path }) {
            var signal = tracks[0].signal
            signal.sourceRate = l.sampleRate
            signal.sourceBits = l.bits
            signal.deviceRate = Double(l.bits == 1 ? 352_800 : l.sampleRate)
            signal.sourceLossy = !l.lossless
            signal.bitPerfect = l.lossless
            if l.bits == 1 {
                signal.dsdRate = l.sampleRate
                signal.dop = true
                signal.dacBits = 24
            }
            return Track(path: path, title: l.title, duration: l.duration, signal: signal, artist: l.artist ?? unknownArtist, album: l.album ?? "", year: l.year)
        }
        let name = URL(filePath: path).deletingPathExtension().lastPathComponent
        return Track(path: path, title: name, duration: 4, signal: tracks[0].signal)
    }

    /// A service's track as the core plays it: FLAC at its own rate, untouched.
    private static func streamTrack(_ t: STrack, _ base: Signal) -> Track {
        var signal = base
        signal.sourceRate = t.rate ?? 44100
        signal.sourceBits = t.bits ?? 16
        signal.deviceRate = Double(t.rate ?? 44100)
        return Track(path: t.uri, title: t.title, duration: t.duration, signal: signal, artist: t.artist ?? "", album: t.album ?? "", year: t.year)
    }

    /// The names of the queue's entries of a service (the screens remember them as they queue
    /// them; the demo's queue starts with them).
    public var streamLabels: [String: String] {
        state.withLock { s in Dictionary(s.queue.compactMap { uri in s.streaming.track(uri).map { (uri, $0.title) } }) { a, _ in a } }
    }

    /// Bit-perfect mode's chain: nothing of the output's processing, not even a lossy file's
    /// headroom.
    private static let unprocessed: DspSettings = {
        var none = DspSettings.defaults
        none.headroom = false
        none.peakHeadroom = false
        return none
    }()

    private func start(_ i: Int, at: Double, paused: Bool, _ s: inout State) {
        let t = track(s.queue[i], s)
        s.rev += 1
        s.index = i
        // A library album's own artwork, else the demo album's.
        let id = s.shelf.all.tracks.first { $0.path == t.path }?.albumId
        let cover = s.streaming.track(t.path).map { $0.cover } ?? id.map { s.shelf.all.coverFile($0).map { URL(filePath: $0).absoluteString } } ?? Self.coverDataURL
        s.now = Self.nowPlaying(t, device: s.playsOn ?? devices[0], rev: s.rev, cover: tracks.contains { $0.path == t.path } ? albumCover : cover)
        if s.bitPerfect.contains(devices[0].key) {
            // (Bit-perfect mode: none of the output's processing, no EQ.)
            s.now!.signal = processed(t.signal, Self.unprocessed)
        } else {
            if let dsp = s.dsp[devices[0].uid] { s.now!.signal = processed(t.signal, dsp) }
            s.now!.signal = Self.withEq(s.now!.signal, s.eq.state, key: devices[0].key, web: options.content == .web)
        }
        s.paused = paused
        s.released = false
        s.error = nil
        s.advanceError = nil
        setPosition(at, &s)
    }

    /// At the end of a track the queue moves on, as the core does.
    private func advanceIfDone(_ s: inout State) {
        guard let now = s.now, position(s) >= now.duration, let i = s.index else { return }
        let next: Int? = if s.repeat == "one" { i } else if i + 1 < s.queue.count { i + 1 } else if s.repeat == "all" { 0 } else { nil }
        guard let next else {
            setPosition(now.duration, &s)
            s.paused = true
            return
        }
        // (A sleep timer for the end of the track: the next one waits, paused.)
        let ends = s.sleep != nil && s.sleep?.endsAt == nil
        if ends { s.sleep = nil }
        start(next, at: 0, paused: ends, &s)
    }

    private func status(_ s: inout State) -> Status {
        sleepIfDue(&s)
        advanceIfDone(&s)
        var st = Status()
        st.sleep = s.sleep
        // (A blind test plays out of the queue, with nothing shown as playing.)
        let length = s.now?.duration ?? s.checks.abx?.prepared.seconds ?? 0
        st.active = s.now != nil || s.checks.abx != nil
        st.position = min(position(s), length)
        st.duration = length
        st.buffering = s.stalled && s.now != nil
        st.paused = s.paused
        if s.checks.abx != nil && s.now == nil {
            st.finished = position(s) >= length
            st.nowRev = s.rev
            return st
        }
        // (The channel test, out of the queue, is finished when it ends.)
        st.finished = s.now != nil && (s.paused || s.index == nil) && position(s) >= (s.now?.duration ?? 0)
        st.peakDb = s.now != nil && !s.paused ? -6 : nil
        st.queueIndex = s.index
        st.nowRev = s.rev
        st.error = s.error
        st.advanceError = s.advanceError
        st.filterStep = s.filterStep
        st.dsdStep = s.dsdStep
        // A long filter or DSD output costs a share of one core.
        if let sig = s.now?.signal, sig.upsampleFilter != nil || sig.dsdOut != nil {
            st.load = sig.dsdOut != nil ? 0.46 : platform == .mac ? 0.31 : 0.083
        }
        if let sig = s.now?.signal, let db = sig.levelDb, let basis = sig.levelBasis {
            st.level = Level(db: db, basis: basis, limited: false)
        }
        return st
    }

    /// Something like a string quartet: a slow swell with quicker bow strokes on top.
    private func meter(_ s: inout State) -> [Double] {
        guard s.now != nil, !s.paused else { return [-200, -200] }
        if options.content == .web {
            // mock.ts's: a swell with a quicker wobble, on the wall clock.
            let d = born.duration(to: .now)
            let t = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
            let base = -14 + 6 * sin(t * 1.3) + 4 * sin(t * 7.1)
            return [base + 2 * sin(t * 13), base - 2 + 2 * cos(t * 11)]
        }
        let t = position(s)
        let swell = -17 + 6 * sin(t * 2 * .pi / 9)
        return (0..<2).map { c in
            let strokes = 3.5 * sin(t * 2 * .pi * (0.9 + Double(c) * 0.13)) + Double.random(in: -4...2.5, using: &s.random)
            return min(-0.5, swell + strokes - Double(c) * 0.8)
        }
    }

    private func answer(_ command: String, _ args: [String: JSONValue], _ s: inout State) throws -> Data {
        let json = JSONEncoder()
        switch command {
        case "status":
            return try json.encode(status(&s))
        case "now_playing":
            return try json.encode(s.now)
        case "list_devices":
            return try json.encode(s.outputs ?? devices)
        case "system_locales":
            return Data("[]".utf8)
        case "meter":
            return try json.encode(meter(&s))
        case "set_queue":
            if case .array(let paths) = args["paths"] {
                s.queue = paths.compactMap { if case .string(let p) = $0 { p } else { nil } }
            }
            if case .number(let i) = args["index"] { s.index = Int(i) } else { s.index = nil }
            return Data("null".utf8)
        case "play_file":
            guard case .string(let path) = args["path"] else { throw CoreError.other("play_file: no path") }
            let i: Int
            if case .number(let n) = args["index"] {
                i = Int(n)
            } else if let found = s.queue.firstIndex(of: path) {
                i = found
            } else {
                throw CoreError.other("not in the queue: \(path)")
            }
            guard s.queue.indices.contains(i) else { throw CoreError.other("not in the queue: \(path)") }
            s.playFiles += 1
            if case .bool(let alone) = args["exclusive"] { s.exclusiveSent.append(alone) }
            // A service's track: only while signed in (and on the Mac, the only build with them).
            if let svc = serviceOf(path) {
                guard platform == .mac else { throw FakeStreaming.off }
                guard s.streaming.accounts[svc]?.signedIn == true else { throw FakeStreaming.error("signInNeeded", service: svc) }
            }
            // A file that isn't audio: the decoder's refusal.
            if path.lowercased().contains("broken") { throw CoreError.other("unsupported feature: core (probe): no suitable format reader found") }
            // (As in the core, what played has ended by the time the output refuses.)
            if case .string(let uid) = args["deviceUid"], s.wontOpen.contains(uid) {
                s.now = nil
                s.rev += 1
                throw FakeEq.error("deviceBusy")
            }
            if let left = s.leaves {
                (s.leaves, s.outputs, s.now) = (nil, [left], nil)
                throw FakeEq.error("deviceUnplugged")
            }
            // (iPhone: the route the UI knows of is gone.)
            if case .string(let uid) = args["deviceUid"], let listed = s.outputs {
                guard let on = listed.first(where: { $0.uid == uid }) else { throw FakeEq.error("deviceNotFound") }
                s.playsOn = on
            }
            var at = 0.0
            if case .number(let n) = args["startAt"] { at = n }
            var paused = false
            if case .bool(let b) = args["paused"] { paused = b }
            start(i, at: at, paused: paused, &s)
            return try json.encode(s.now)
        case "set_paused":
            if case .bool(let p) = args["paused"], p != s.paused {
                // (A timer that ran out meanwhile was for the listening before this Play.)
                if !p, let ends = s.sleep?.endsAt, ends <= SleepTimer.clock() { s.sleep = nil }
                // (Its output taken by another app since: it says so and waits on, paused.)
                if !p, s.released {
                    s.rev += 1
                    s.now?.rev = s.rev
                    if let uid = s.now?.deviceUid, s.wontOpen.contains(uid) {
                        s.advanceError = AdvanceError(name: s.now?.title ?? "", error: EngineError(code: "deviceBusy"))
                        return Data("null".utf8)
                    }
                    s.advanceError = nil
                    s.released = false
                }
                setPosition(position(s), &s)
                s.paused = p
                if !p, let route = s.routeAtPlay {
                    s.routeAtPlay = nil
                    startAnew(on: route, &s)
                }
            }
            return Data("null".utf8)
        case "set_sleep_timer":
            let minutes: Int? = if case .number(let n) = args["minutes"] { Int(n) } else { nil }
            let endOfTrack = if case .bool(true) = args["endOfTrack"] { true } else { false }
            s.sleepSent.append((minutes, endOfTrack))
            s.sleep = endOfTrack ? SleepTimer() : minutes.map { SleepTimer(endsAt: SleepTimer.clock() + Int64($0) * 60_000) }
            return Data("null".utf8)
        case "set_dsd_wire":
            if case .string(let uid) = args["deviceUid"], case .bool(let dop) = args["dop"] { s.dsdWireSent.append((uid, dop)) }
            return Data("null".utf8)
        case "seek":
            if case .number(let secs) = args["seconds"] {
                setPosition(max(0, min(s.now?.duration ?? s.checks.abx?.prepared.seconds ?? 0, secs)), &s)
            }
            return Data("null".utf8)
        case "stop":
            if s.sleep?.endsAt == nil { s.sleep = nil }
            s.now = nil
            s.index = nil
            s.rev += 1
            s.error = nil
            setPosition(0, &s)
            return Data("null".utf8)
        case "set_play_modes":
            if case .bool(let on) = args["shuffle"] { s.shuffle = on }
            if case .string(let mode) = args["repeat"] { s.repeat = mode }
            return Data("null".utf8)
        case "marks":
            return try json.encode(s.marks)
        case "mark_favorite":
            guard case .string(let path) = args["path"], case .bool(let on) = args["on"] else {
                throw CoreError.other("mark_favorite: arguments")
            }
            var mark = s.marks.tracks[path] ?? Mark()
            mark.fav = on
            mark.at = on ? Int64(Date().timeIntervalSince1970) : 0
            s.marks.tracks[path] = mark.fav || mark.rating != 0 ? mark : nil
            s.marks.rev += 1
            return try json.encode(s.marks.rev)
        case "mark_rating":
            guard case .string(let path) = args["path"], case .number(let n) = args["rating"] else {
                throw CoreError.other("mark_rating: arguments")
            }
            var mark = s.marks.tracks[path] ?? Mark()
            mark.rating = Int(n)
            s.marks.tracks[path] = mark.fav || mark.rating != 0 ? mark : nil
            s.marks.rev += 1
            return try json.encode(s.marks.rev)
        case "mark_album":
            guard case .string(let id) = args["id"], case .bool(let on) = args["on"] else {
                throw CoreError.other("mark_album: arguments")
            }
            s.marks.albums[id] = on ? AlbumMark(at: Int64(Date().timeIntervalSince1970)) : nil
            s.marks.rev += 1
            return try json.encode(s.marks.rev)
        case "set_dsp":
            let settings = try JSONDecoder().decode(DspSettings.self, from: try JSONEncoder().encode(args))
            guard case .string(let uid) = args["deviceUid"] else { throw CoreError.other("set_dsp: arguments") }
            // An impulse response that can't be read: the core's refusal, nothing kept.
            if let ir = settings.convolution, ir.lowercased().contains("broken") {
                throw CoreError(json: Data(#"{"code":"irUnreadable","detail":"not a WAV, FLAC or AIFF file"}"#.utf8))
            }
            let dop: Bool? = if case .bool(let value) = args["dop"] { value } else { nil }
            s.dspSent.append((uid, settings, dop))
            s.dsp[uid] = settings
            // A track playing on that output continues with the new chain.
            var answer = DspResult(signal: nil, convolution: nil)
            if uid == devices[0].uid, var now = s.now, s.index != nil {
                let base = Self.sceneBase(track(now.path, s).signal, scene: scene, path: now.path, tracks: tracks)
                // (In Bit-perfect mode the settings are kept for later; what plays stays untouched.)
                now.signal = s.bitPerfect.contains(devices[0].key)
                    ? processed(base, Self.unprocessed)
                    : Self.withEq(processed(base, settings), s.eq.state, key: devices[0].key, web: options.content == .web)
                s.now = now
                answer.signal = now.signal
                s.filterStep = nil
                s.dsdStep = nil
            }
            answer.convolution = settings.convolution.map { IrInfo(name: URL(filePath: $0).lastPathComponent, channels: 2, rate: 48000, seconds: 0.5) }
            return try json.encode(answer)
        case "set_fades":
            if case .bool(let on) = args["on"] { s.fadesSent.append(on) }
            return Data("null".utf8)
        case "set_crossfade":
            if case .number(let secs) = args["secs"] { s.crossfadeSent.append(secs) }
            return Data("null".utf8)
        case "set_bit_perfect_outputs":
            guard case .array(let items) = args["keys"] else { throw CoreError.other("set_bit_perfect_outputs: arguments") }
            let keys = items.compactMap { if case .string(let k) = $0 { k } else { nil } }
            let restart = if case .bool(false) = args["restart"] { false } else { true }
            s.bitPerfectSent.append((keys, restart))
            let key = devices[0].key
            let changed = s.bitPerfect.contains(key) != keys.contains(key)
            s.bitPerfect = keys
            // What plays there restarts in place, with its processing or without it.
            guard changed, restart, let now = s.now, let i = s.index, !now.path.isEmpty else { return Data("null".utf8) }
            let (rev, at, paused) = (now.rev, position(s), s.paused)
            start(i, at: at, paused: paused, &s)
            s.now!.rev = rev
            s.rev = rev
            return try json.encode(s.now!.signal)
        case "store_reads":
            // As the core's readers take them: the playlists a list, the EQ an object (eq.rs,
            // playlists.rs `file_reads`); anything else is no store of the core's.
            guard case .string(let name) = args["name"], case .string(let text) = args["text"] else { throw CoreError.other("store_reads: arguments") }
            let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
            let reads: Bool = switch (name, value) {
            case ("playlists.json", .array?), ("eq.json", .object?): true
            case ("playlists.json", _), ("eq.json", _): false
            default: true
            }
            return try json.encode(reads)
        case "channel_test":
            // A test tone at a rate the output runs at, past every processing.
            s.channelTests += 1
            var signal = tracks[0].signal
            signal.sourceRate = Int(devices[0].nominalRate)
            signal.sourceBits = 24
            signal.deviceRate = devices[0].nominalRate
            // Three seconds of it, out of the queue; then it is finished.
            s.index = nil
            s.rev += 1
            s.now = NowPlaying(path: "", title: "Test", artist: nil, album: nil, year: nil, cover: nil, channels: 2, duration: 3, deviceName: devices[0].name, signal: signal, rev: s.rev)
            s.paused = false
            setPosition(0, &s)
            return try json.encode(signal)
        case "loudness_status":
            return try json.encode(s.loudness)
        case "loudness_analyze":
            if case .bool(let start) = args["start"] {
                let total = s.shelf.library.tracks.count
                s.loudness.tracks = total
                s.loudness.running = start && s.loudness.analysed < total ? [s.loudness.analysed, total] : nil
            }
            return Data("null".utf8)
        case "loudness_write_tags":
            if case .bool(let start) = args["start"], start {
                s.loudness.tagged = [s.loudness.untagged, 0]
                s.loudness.untagged = 0
            }
            return Data("null".utf8)
        case "eq_state", "eq_adopt", "eq_save", "eq_delete", "eq_set_bypass", "eq_bind_device", "eq_import_file", "eq_import_text",
             "eq_headphones", "eq_add_headphone", "eq_catalog", "eq_add_catalog", "eq_export", "eq_export_text":
            return try eqAnswer(command, args, &s)
        case "eq_suggest":
            guard case .string(let name) = args["name"], case .string(let transport) = args["transport"] else { throw CoreError.other("eq_suggest: arguments") }
            return try json.encode(transport == "Bluetooth" && name.contains("AirPods Pro") ? "AirPods Pro" : nil)
        case "remote_status":
            return try json.encode(s.remote)
        case "remote_enable":
            guard case .bool(let on) = args["enabled"] else { throw CoreError.other("remote_enable: arguments") }
            s.remote = on ? Self.remoteOn(token: Self.demoToken) : RemoteStatus(enabled: false)
            return try json.encode(s.remote)
        case "remote_new_address":
            s.remote = s.remote.enabled ? Self.remoteOn(token: String(Self.demoToken.reversed())) : s.remote
            return try json.encode(s.remote)
        case "crash_report":
            return try json.encode(s.crash)
        case "crash_dismiss":
            s.crash = nil
            return Data("null".utf8)
        case "update_check":
            // As every App Store build: no updater.
            return try json.encode(UpdateCheck(enabled: false, current: "0.26.1", update: nil))
        case "expand_paths":
            guard case .array(let items) = args["paths"] else { throw CoreError.other("expand_paths: arguments") }
            let paths = items.compactMap { if case .string(let p) = $0 { p } else { nil } }
            return try json.encode(Self.expand(paths))
        case "import_files":
            // (Kept where they are: the stand-in has no music folder.)
            return try json.encode(args["paths"] ?? .array([]))
        case "set_fixed_volume_outputs":
            guard case .array(let items) = args["keys"] else { throw CoreError.other("set_fixed_volume_outputs: arguments") }
            s.fixedVolumeSent.append(items.compactMap { if case .string(let k) = $0 { k } else { nil } })
            return Data("null".utf8)
        // Taken and forgotten: the stand-in has no output volume.
        case "output_volume", "set_output_volume":
            return Data("null".utf8)
        case "playlists_list", "playlist_get", "playlist_create", "playlist_update", "playlist_add", "playlists_with",
             "playlist_remove_uri", "playlist_delete", "playlist_import_file", "playlist_import_text", "playlist_export":
            return try playlistAnswer(command, args, &s)
        case "lyrics":
            guard case .string(let path) = args["path"] else { throw CoreError.other("lyrics: arguments") }
            var online = false
            if case .bool(let b) = args["online"] { online = b }
            if online { s.onlineLookups += 1 }
            // By the demo album's own titles (an edited title doesn't change the file's .lrc).
            let title = tracks.first { $0.path == path }?.title ?? ""
            return try json.encode(FakeLyrics.of(path, title: title, online: online))
        case "edit_tags":
            return try editTags(args, &s)
        case "quality_cached", "quality_check", "dynamics", "rip_cached", "rip_progress", "rip_check":
            return try checksAnswer(command, args, &s)
        case "abx_start", "abx_listen", "abx_set_trials", "abx_answer", "abx_again", "abx_stop":
            return try abxAnswer(command, args, &s)
        case "library_status":
            return try json.encode(s.shelf.status)
        case "library_albums":
            s.albumFetches += 1
            return try json.encode(s.shelf.library.albums)
        case "library_tracks":
            return try json.encode(s.shelf.library.tracks)
        case "cover_path":
            guard case .string(let id) = args["id"] else { throw CoreError.other("cover_path: arguments") }
            return try json.encode(s.shelf.all.coverFile(id))
        case "library_add_folder", "library_remove_folder", "library_skip_folder", "library_unskip_folder":
            guard case .string(let path) = args["path"] else { throw CoreError.other("\(command): arguments") }
            var st = s.shelf.status
            switch command {
            case "library_add_folder":
                if !st.folders.contains(path) { st.folders.append(path) }
                st.skipped.removeAll { $0 == path }
            case "library_remove_folder":
                if !st.fixed.contains(path) {
                    st.folders.removeAll { $0 == path }
                    st.skipped.removeAll { s in !st.folders.contains { FolderPlace.isInside(s, $0) } }
                }
            case "library_skip_folder":
                if !st.skipped.contains(path) { st.skipped.append(path) }
            default:
                st.skipped.removeAll { $0 == path }
            }
            st.revision += 1
            s.shelf.status = st
            Self.reshelve(&s.shelf)
            hub.send(CoreEvent(name: "library", payloadJSON: "null"))
            return try json.encode(s.shelf.status)
        case "library_rescan":
            s.shelf.status.revision += 1
            Self.reshelve(&s.shelf)
            return try json.encode(s.shelf.status)
        case "library_subfolders":
            var at: String?
            if case .string(let p) = args["path"] { at = p }
            return try json.encode(Self.subfolders(of: at, s.shelf))
        default:
            throw CoreError.other("\(command): not in the stand-in backend")
        }
    }

    // MARK: The quality check, the dynamics and the rip check

    /// The checks' state each scene starts with: reports kept from earlier checks, the library
    /// measured, rip checks done, the database out of reach.
    private static func prepareChecks(_ scene: DemoScene, _ c: inout FakeChecks, library: FakeLibrary) {
        func album(_ title: String) -> (Album, [LibTrack])? {
            library.albums.first { $0.title == title || $0.artist == title }.map { a in (a, a.tracks.map { library.tracks[$0] }) }
        }
        func keep(_ title: String) {
            guard let (a, tracks) = album(title) else { return }
            for t in tracks { c.cached[t.path] = FakeChecks.report(t, album: a.title) }
        }
        func ripped(_ title: String) {
            guard let (a, tracks) = album(title), let first = tracks.first else { return }
            c.rips[first.path] = FakeChecks.rip(album: a.title, tracks: tracks)
        }
        switch scene {
        case .quality, .qualityGenuine, .qualityUpsampled, .qualityLossy, .qualityUnclear, .dynamics:
            for t in library.tracks { c.measure(t) }
            for a in ["Polar Night Suite", "Small Hours", "Late Night Sessions", "Зимние песни"] { keep(a) }
        case .checking:
            // Two tracks get through; the rest are held, so the progress stays to be seen.
            c.qualityLimit = 2
        case .rip:
            ripped("Late Night Sessions")
            for t in library.tracks { c.measure(t) }
            keep("Late Night Sessions")
        case .ripVerified:
            ripped("ليالي القاهرة")
        case .ripUnknown:
            ripped("The Long Corridors")
        case .ripOffline:
            c.offline = true
        default:
            break
        }
    }

    private func checksAnswer(_ command: String, _ args: [String: JSONValue], _ s: inout State) throws -> Data {
        let json = JSONEncoder()
        let library = s.shelf.library
        func paths() -> [String] {
            if case .array(let items) = args["paths"] { return items.compactMap { if case .string(let p) = $0 { p } else { nil } } }
            return []
        }
        func libTrack(_ path: String) -> (LibTrack, String)? {
            guard let t = library.tracks.first(where: { $0.path == path }) else { return nil }
            return (t, library.albums.first { $0.id == t.albumId }?.title ?? "")
        }
        switch command {
        case "quality_cached":
            return try json.encode(paths().map { s.checks.cached[$0] })
        case "quality_check":
            guard case .string(let path) = args["path"], let (track, album) = libTrack(path) else {
                throw CoreError.other("couldn't open the file")
            }
            let report = s.checks.cached[path] ?? FakeChecks.report(track, album: album)
            s.checks.cached[path] = report
            s.checks.measure(track)
            return try json.encode(report)
        case "dynamics":
            var rev: Int64?
            if case .number(let n) = args["rev"] { rev = Int64(n) }
            return try json.encode(s.checks.dynamicsAnswer(rev, library: library))
        case "rip_cached":
            return try json.encode(paths().first.flatMap { s.checks.rips[$0] })
        case "rip_progress":
            guard let start = s.checks.ripStarted, s.checks.ripTotal > 0 else { return Data("null".utf8) }
            let d = start.duration(to: .now)
            let done = min(s.checks.ripTotal, Int(Double(d.components.seconds) / 0.6))
            return try json.encode([done, s.checks.ripTotal])
        case "rip_check":
            // (Reached once the stand-in has "read" the album: see `invoke`.)
            let list = paths()
            s.checks.ripStarted = nil
            s.checks.ripTotal = 0
            guard let first = list.first, let (_, album) = libTrack(first) else { throw CoreError.other("rip_check: arguments") }
            let tracks = list.compactMap { libTrack($0)?.0 }
            let result = FakeChecks.rip(album: album, tracks: tracks)
            if result.kind == "checked" {
                s.checks.lookups += 1
                if s.checks.offline {
                    throw CoreError(json: Data(#"{"code":"serviceUnreachable","service":"CUETools Database","detail":"The Internet connection appears to be offline."}"#.utf8))
                }
            }
            s.checks.rips[first] = result
            return try json.encode(result)
        default:
            throw CoreError.other("\(command): not in the stand-in backend")
        }
    }

    // MARK: The blind test

    private func abxAnswer(_ command: String, _ args: [String: JSONValue], _ s: inout State) throws -> Data {
        let json = JSONEncoder()
        switch command {
        case "abx_start":
            guard case .string(let kindName) = args["kind"], let kind = AbxRequest.Kind(rawValue: kindName), case .string(let a) = args["a"] else {
                throw CoreError.other("abx_start: arguments")
            }
            if a.hasPrefix("qobuz:") || a.hasPrefix("tidal:") { throw CoreError(json: Data(#"{"code":"abxNotFile"}"#.utf8)) }
            var trials = 16
            if case .number(let n) = args["trials"] { trials = min(40, max(5, Int(n))) }
            let t = track(a, s)
            var prepared = FakeChecks.prepare(kind, seconds: t.duration, rate: Int(t.signal.sourceRate))
            if scene == .abxSame { prepared.identical = true }
            // Closed while it was being prepared (nobody reads this answer): what plays goes on.
            if s.checks.ticket != s.checks.asked { return try json.encode(AbxInfo(prepared: prepared, trials: trials)) }
            // What was playing ends here: nothing is shown as playing while the test runs.
            s.now = nil
            s.index = nil
            s.rev += 1
            var session = FakeChecks.Session(request: kind, prepared: prepared, total: trials, xIsA: true, random: SeededRandom(seed: 11))
            session.xIsA = session.coin()
            s.checks.abx = session
            s.paused = prepared.identical
            setPosition(0, &s)
            return try json.encode(AbxInfo(prepared: prepared, trials: trials))
        case "abx_listen":
            guard case .string(let w) = args["which"], let which = AbxWhich(rawValue: w), var session = s.checks.abx else { return Data("null".utf8) }
            session.listening = which
            s.checks.abx = session
            // From the start again once the music has run out; else on from where it is.
            if position(s) >= session.prepared.seconds { setPosition(0, &s) }
            if s.paused {
                setPosition(position(s), &s)
                s.paused = false
            }
            return Data("null".utf8)
        case "abx_set_trials":
            var n = 16
            if case .number(let v) = args["trials"] { n = Int(v) }
            guard var session = s.checks.abx else { return try json.encode(n) }
            if session.answers.isEmpty { session.total = min(40, max(5, n)) }
            s.checks.abx = session
            return try json.encode(session.total)
        case "abx_answer":
            guard case .bool(let isA) = args["isA"], var session = s.checks.abx else { return try json.encode(AbxProgress(done: 0, total: 0)) }
            if session.answers.count < session.total {
                // The result scene's listener hears it: all right but two.
                let xIsA = scene == .abxResult ? ([3, 9].contains(session.answers.count) ? !isA : isA) : session.xIsA
                session.answers.append(AbxTrial(xIsA: xIsA, saidA: isA))
                session.xIsA = session.coin()
            }
            s.checks.abx = session
            return try json.encode(AbxProgress(done: session.answers.count, total: session.total, result: session.result))
        case "abx_again":
            guard var session = s.checks.abx else { return Data("null".utf8) }
            session.answers = []
            session.xIsA = session.coin()
            session.listening = .a
            s.checks.abx = session
            setPosition(0, &s)
            s.paused = false
            return Data("null".utf8)
        case "abx_stop":
            if s.checks.abx != nil {
                s.checks.abx = nil
                s.paused = false
                setPosition(0, &s)
            }
            return Data("null".utf8)
        default:
            throw CoreError.other("\(command): not in the stand-in backend")
        }
    }

    /// The folders holding library tracks right inside `path` (the library's own folders for
    /// nil), as `library_subfolders` answers.
    private static func subfolders(of path: String?, _ shelf: Shelf) -> [LibrarySubfolder] {
        let tracks = shelf.library.tracks.map(\.path)
        func inside(_ folder: String) -> [String] { tracks.filter { FolderPlace.isInside($0, folder) } }
        func entry(_ folder: String) -> LibrarySubfolder {
            let held = inside(folder)
            let deeper = held.contains { FolderPlace.parent($0) != folder }
            return LibrarySubfolder(path: folder, name: FolderPlace.name(folder), tracks: held.count, hasSubfolders: deeper)
        }
        guard let path else { return shelf.status.folders.map(entry) }
        var children: [String] = []
        for t in inside(path) {
            let rest = FolderPlace.parts(String(t.dropFirst(path.count)))
            guard rest.count > 1 else { continue }
            let child = (path as NSString).appendingPathComponent(rest[0])
            if !children.contains(child) { children.append(child) }
        }
        return children.sorted().map(entry)
    }

    /// The signal `base` takes with `dsp` on the Q7, as the core would play it: upsampled to the
    /// highest rate of the source's family up to the one asked for, PCM to DSD, crossfeed,
    /// convolution, levelling, the lossy corrections. Bit-perfect only while none of them runs.
    private func processed(_ base: Signal, _ dsp: DspSettings) -> Signal {
        var sig = base
        let pcm = base.dsdRate == nil
        let phone = platform == .iPhone
        func filter() {
            sig.upsampleFilter = dsp.upsampleFilter
            sig.upsampleTaps = dsp.upsampleFilter == "linear" || dsp.upsampleFilter == "minimum" ? (phone ? 65536 : dsp.upsampleTaps) : nil
        }
        if pcm, let khz = dsp.upsampleKhz, dsp.dsdOut == nil {
            let family = base.sourceRate % 44100 == 0 ? 44100 : 48000
            if let best = devices[0].rates.filter({ Int($0) % family == 0 && $0 <= khz * 1000 }).max(), best > Double(base.sourceRate) {
                sig.deviceRate = best
                sig.resampled = true
                filter()
            }
        }
        if pcm, let out = dsp.dsdOut {
            let rate = phone ? 64 : out
            sig.dsdOut = rate
            sig.dsdOutOrder = dsp.dsdOrder
            sig.deviceRate = 44100 * Double(rate) / 16
            sig.dacBits = 24
            sig.resampled = true
            filter()
        }
        sig.crossfeed = dsp.crossfeed
        sig.convolution = dsp.convolution.map { URL(filePath: $0).lastPathComponent }
        if let level = dsp.level {
            sig.levelDb = level == "album" ? -4.1 : -5.3
            sig.levelBasis = level
        } else {
            sig.levelDb = nil
            sig.levelBasis = nil
        }
        if base.sourceLossy {
            sig.headroomDb = dsp.headroom ? -0.6 : nil
            sig.headroomMeasured = dsp.headroom
            sig.restoreFromHz = dsp.restoreHighs ? 16000 : nil
        }
        let reshaped = sig.resampled || sig.dsdOut != nil || sig.crossfeed != nil || sig.convolution != nil || sig.levelDb != nil || sig.eq != nil
        sig.bitPerfect = base.bitPerfect && !reshaped
        return sig
    }

    /// The signal a scene's track starts from: the processing scenes play the 44.1 kHz Adagio
    /// untouched until their settings arrive.
    private static func sceneBase(_ base: Signal, scene: DemoScene, path: String, tracks: [Track]) -> Signal {
        guard [.upsampled, .dsdOut, .levelling, .convolution].contains(scene), path == tracks[1].path else { return base }
        var sig = tracks[0].signal
        sig.sourceRate = 44100
        sig.sourceBits = 16
        sig.deviceRate = 44100
        return sig
    }

    /// Where the demo's impulse response is.
    static func irPath(_ platform: Platform) -> String {
        platform == .mac ? "/Users/listener/REW/Room correction 48k.wav" : "/var/mobile/Library/Application Support/Impulse responses/Room correction 48k.wav"
    }

    static let demoToken = "3f9c2a7be41d08c65a1f7e2d9b0c4a83"

    /// The remote on, at an address on a home network.
    static func remoteOn(token: String) -> RemoteStatus {
        let url = "http://192.168.1.20:48173/?t=\(token)"
        return RemoteStatus(enabled: true, url: url, qr: QrCode.svg(for: url))
    }

    /// A report as crash.rs writes one: the version, the system, the error and where.
    static func demoCrash(_ platform: Platform) -> String {
        let system = platform == .mac ? "macOS 26.2, aarch64" : "iOS 26.2, aarch64"
        return """
        BitSpring 0.26.1 — error report
        Time: 2026-12-02 21:14 UTC
        System: \(system)
        Thread: queue
        Error: attempt to subtract with overflow
        Where: engine/src/playback.rs:1184
        Backtrace:
          hifi_engine::playback::Playback::queue_next
          hifi_engine::playback::Playback::run
        """
    }

    /// `expand_paths` as the core does it: folders walked in path order (hidden ones left out),
    /// audio files kept by their extension.
    static func expand(_ paths: [String]) -> [ExpandedFile] {
        let fm = FileManager.default
        func isAudio(_ p: String) -> Bool { audioExtensions.contains(URL(filePath: p).pathExtension.lowercased()) }
        func walk(_ dir: String, _ out: inout [String]) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in names.sorted() where !name.hasPrefix(".") {
                let p = (dir as NSString).appendingPathComponent(name)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue {
                    walk(p, &out)
                } else if isAudio(p) {
                    out.append(p)
                }
            }
        }
        var out: [String] = []
        for p in paths {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue {
                walk(p, &out)
            } else if isAudio(p) {
                out.append(p)
            }
        }
        return out.map { ExpandedFile(path: $0) }
    }

    /// The web UI's mock artwork of "Strings in Winter" (mockCovers.ts's `stringsInWinter`, drawn
    /// once into Resources/DemoCovers), as a file URL.
    static let webCover: String? = Bundle.module.url(forResource: "strings-in-winter", withExtension: "jpg", subdirectory: "DemoCovers")?.absoluteString

    /// The artwork of the Mac's design mock (mac-player.html's cover), as a file URL.
    static let designCover: String? = Bundle.module.url(forResource: "strings-in-winter-design", withExtension: "jpg", subdirectory: "DemoCovers")?.absoluteString

    /// The album's artwork: a pale light low in a deep blue square (player-looks.html's
    /// radial-gradient), as a `data:` URL, the way the core hands a track's own artwork over.
    static let coverDataURL: String? = {
        let side = 480
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        func rgb(_ hex: UInt32) -> CGColor {
            CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        let colors = [rgb(0xE6EEFF), rgb(0x8AA6DC), rgb(0x2F4D90), rgb(0x172850)] as CFArray
        let locations: [CGFloat] = [0, 0.16, 0.52, 1]
        guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: locations) else { return nil }
        let s = CGFloat(side)
        // (CoreGraphics counts y from the bottom: 62 % down is 38 % up.)
        let center = CGPoint(x: s * 0.5, y: s * 0.38)
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: s * 0.62 * 1.18, options: [.drawsAfterEndLocation])
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return "data:image/png;base64," + (data as Data).base64EncodedString()
    }()
}

// MARK: Playlists and tags (playlists.rs's and library.rs's commands, on FakePlaylists)

extension FakeBackend {
    /// The arguments' `key` read as `T`.
    private static func arg<T: Decodable>(_ args: [String: JSONValue], _ key: String, as: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(args[key] ?? .null))
    }

    private func playlistAnswer(_ command: String, _ args: [String: JSONValue], _ s: inout State) throws -> Data {
        let json = JSONEncoder()
        let library = s.shelf.library
        let marks = s.marks
        func string(_ key: String) -> String? {
            if case .string(let v) = args[key] { return v }
            return nil
        }
        switch command {
        case "playlists_list":
            return try json.encode(s.playlists.list(library, marks))
        case "playlist_get":
            return try json.encode(s.playlists.detail(string("id") ?? "", library, marks, streaming: platform == .mac))
        case "playlist_create":
            let entries = try Self.arg(args, "entries", as: [PlaylistEntry]?.self) ?? []
            let smart = try Self.arg(args, "smart", as: SmartRules?.self)
            let p = s.playlists.add(string("name") ?? "", FakePlaylists.enrich(entries, library), smart: smart)
            return try json.encode(s.playlists.summary(p, library, marks))
        case "playlist_update":
            let p = try s.playlists.update(
                string("id") ?? "", name: string("name"),
                entries: try Self.arg(args, "entries", as: [PlaylistEntry]?.self),
                smart: try Self.arg(args, "smart", as: SmartRules?.self)
            )
            return try json.encode(s.playlists.summary(p, library, marks))
        case "playlist_add":
            let entries = try Self.arg(args, "entries", as: [PlaylistEntry].self)
            let p = try s.playlists.addEntries(string("id") ?? "", FakePlaylists.enrich(entries, library))
            return try json.encode(s.playlists.summary(p, library, marks))
        case "playlists_with":
            return try json.encode(s.playlists.holding(string("uri") ?? ""))
        case "playlist_remove_uri":
            let p = try s.playlists.removeUri(string("id") ?? "", string("uri") ?? "")
            return try json.encode(s.playlists.summary(p, library, marks))
        case "playlist_delete":
            s.playlists.delete(string("id") ?? "")
            return Data("null".utf8)
        case "playlist_import_text":
            return try json.encode(s.playlists.importText(string("text") ?? "", name: string("name") ?? "", library))
        case "playlist_import_file":
            let path = string("path") ?? ""
            guard let data = FileManager.default.contents(atPath: path) else {
                throw FakePlaylists.error("playlistUnreadable", detail: "No such file or directory (os error 2)")
            }
            let url = URL(filePath: path)
            return try json.encode(s.playlists.importText(String(decoding: data, as: UTF8.self), name: url.deletingPathExtension().lastPathComponent, library, base: url.deletingLastPathComponent().path(percentEncoded: false)))
        case "playlist_export":
            let id = string("id") ?? ""
            let dest: URL
            if let path = string("path") {
                dest = URL(filePath: path)
            } else {
                let name = s.playlists.stored.first { $0.id == id }?.name ?? "Playlist"
                dest = FileManager.default.temporaryDirectory.appending(path: "\(name).\(string("format") ?? "m3u8")")
            }
            guard let format = PlaylistFormat(rawValue: dest.pathExtension.lowercased() == "m3u" ? "m3u8" : dest.pathExtension.lowercased()) else {
                throw FakePlaylists.error("playlistFormat")
            }
            let text = try s.playlists.export(id, format: format, library, marks)
            do {
                try Data(text.utf8).write(to: dest)
            } catch {
                throw FakePlaylists.error("writeFailed", detail: error.localizedDescription)
            }
            return try json.encode(dest.path(percentEncoded: false))
        default:
            throw CoreError.other("no such command: \(command)")
        }
    }

    /// One `[path, edit]` of `edit_tags`.
    private struct EditPair: Decodable {
        let path: String
        let edit: TagEdit

        init(from decoder: any Decoder) throws {
            var c = try decoder.unkeyedContainer()
            path = try c.decode(String.self)
            edit = try c.decode(TagEdit.self)
        }
    }

    /// Tags written into the stand-in's library (in memory), then "rescanned": its revision moves
    /// and the screens hear of it.
    private func editTags(_ args: [String: JSONValue], _ s: inout State) throws -> Data {
        let edits = try Self.arg(args, "edits", as: [EditPair].self)
        var failed: [TagFailure] = []
        for e in edits {
            if !s.shelf.all.tracks.contains(where: { $0.path == e.path }) {
                failed.append(TagFailure(path: e.path, error: "not in the library"))
            } else if !FakeLibrary.canEdit(e.path) {
                failed.append(TagFailure(path: e.path, error: "tags of this kind of file can't be edited"))
            } else {
                s.shelf.all = s.shelf.all.editing(e.path, e.edit)
            }
        }
        s.shelf.status.revision += 1
        Self.reshelve(&s.shelf)
        s.announce.append("library")
        return try JSONEncoder().encode(failed)
    }
}

// MARK: The equalizer (eq.rs's commands, on FakeEq)

extension FakeBackend {
    /// `signal` with the EQ that plays on output `key` (the output the stand-in plays on).
    /// `web`: as the web UI's mock, an EQ playing takes the peak headroom with it (−0.8 dB).
    fileprivate static func withEq(_ signal: Signal, _ eq: EqState, key: String, web: Bool = false) -> Signal {
        var sig = signal
        let p = eq.preset(eq.playingId(on: key))
        sig.eq = p?.name
        sig.eqLinear = p?.preset.phase == .linear
        if p != nil { sig.bitPerfect = false }
        if web && p != nil && sig.levelBasis == nil {
            sig.levelDb = -0.8
            sig.levelBasis = "peak"
            sig.levelLimited = true
        } else if web && p == nil && sig.levelBasis == "peak" {
            sig.levelDb = nil
            sig.levelBasis = nil
            sig.levelLimited = false
        }
        return sig
    }

    /// What a change answers, as eq.rs's `changed`: the state, and the signal path when what
    /// plays changed with it (an EQ on or off, another one, a new name).
    private func eqChanged(_ s: inout State) -> EqChanged {
        let key = devices[0].key
        var signal: Signal?
        if var now = s.now, !now.path.isEmpty {
            var base = track(now.path, s).signal
            base = Self.sceneBase(base, scene: scene, path: now.path, tracks: tracks)
            if let dsp = s.dsp[devices[0].uid] { base = processed(base, dsp) }
            let next = Self.withEq(base, s.eq.state, key: key, web: options.content == .web)
            if next.eq != now.signal.eq || next.eqLinear != now.signal.eqLinear || next.levelDb != now.signal.levelDb {
                now.signal = next
                s.now = now
                signal = next
            }
        }
        s.eq.state.playingOn = s.now == nil ? nil : key
        s.eq.state.effectiveId = s.now == nil ? nil : s.eq.state.playingId(on: key)
        return EqChanged(state: s.eq.state, signal: signal)
    }

    /// The settings key of output `uid` (an unknown uid is its own key); nil for none.
    private func eqKey(_ args: [String: JSONValue]) -> String? {
        guard case .string(let uid) = args["deviceUid"], !uid.isEmpty else { return nil }
        return devices.first { $0.uid == uid }?.key ?? uid
    }

    private func eqAnswer(_ command: String, _ args: [String: JSONValue], _ s: inout State) throws -> Data {
        let json = JSONEncoder()
        func decode<T: Decodable>(_ key: String, as: T.Type) throws -> T {
            guard let v = args[key] else { throw CoreError.other("\(command): \(key) missing") }
            return try JSONDecoder().decode(T.self, from: try JSONEncoder().encode(v))
        }
        func string(_ key: String) -> String? {
            if case .string(let v) = args[key] { v } else { nil }
        }
        func imported(_ presets: [EqPreset]) throws -> Data {
            let ids = presets.map { s.eq.add($0) }
            try s.eq.placeNew(ids, key: eqKey(args))
            return try json.encode(EqImported(ids: ids, changed: eqChanged(&s)))
        }
        func exported(_ ids: [String], _ format: EqFormat) throws -> String {
            let presets = ids.compactMap { s.eq.state.preset($0)?.preset }
            guard !presets.isEmpty else { throw FakeEq.error("eqNotFound") }
            return FakeEq.export(presets, format)
        }
        switch command {
        case "eq_state":
            _ = eqChanged(&s)
            return try json.encode(s.eq.state)
        case "eq_adopt":
            // (The stand-in's state is never an earlier version's.)
            return try json.encode(eqChanged(&s))
        case "eq_save":
            let preset = try decode("preset", as: EqPreset.self)
            if let id = string("id"), let i = s.eq.state.presets.firstIndex(where: { $0.id == id }) {
                s.eq.state.presets[i].preset = FakeEq.sanitized(preset)
                s.eq.state.presets[i].updated = Int64(Date().timeIntervalSince1970)
            } else {
                let id = s.eq.add(preset)
                try s.eq.placeNew([id], key: eqKey(args))
            }
            if case .bool(true) = args["persist"] { s.eqWrites += 1 }
            return try json.encode(eqChanged(&s))
        case "eq_delete":
            guard let id = string("id") else { throw CoreError.other("eq_delete: arguments") }
            s.eq.delete(id)
            return try json.encode(eqChanged(&s))
        case "eq_set_bypass":
            guard case .bool(let on) = args["bypass"] else { throw CoreError.other("eq_set_bypass: arguments") }
            s.eq.state.bypass = on
            return try json.encode(eqChanged(&s))
        case "eq_bind_device":
            let binding = try decode("binding", as: DeviceEq.self)
            if let key = eqKey(args) {
                try s.eq.bind(key, binding)
            } else if binding.mode == "preset", let id = binding.id {
                guard s.eq.state.preset(id) != nil else { throw FakeEq.error("eqNotFound") }
                s.eq.state.activeId = id
            }
            return try json.encode(eqChanged(&s))
        case "eq_import_text":
            return try imported(FakeEq.importText(string("text") ?? "", name: string("name") ?? ""))
        case "eq_import_file":
            guard let path = string("path") else { throw CoreError.other("eq_import_file: arguments") }
            let text: String
            do {
                text = try String(contentsOf: URL(filePath: path), encoding: .utf8)
            } catch {
                throw FakeEq.error("profileUnreadable", detail: error.localizedDescription)
            }
            var name = URL(filePath: path).deletingPathExtension().lastPathComponent
            for suffix in [" ParametricEQ", " GraphicEQ"] where name.hasSuffix(suffix) { name.removeLast(suffix.count) }
            return try imported(FakeEq.importText(text, name: name))
        case "eq_headphones":
            return try json.encode(FakeEq.builtIn)
        case "eq_add_headphone":
            guard let name = string("name"), let p = FakeEq.builtIn.first(where: { $0.name == name }) else { throw FakeEq.error("eqNotFound") }
            return try imported([FakeEq.profilePreset(name: p.name, source: p.source)])
        case "eq_catalog":
            return try json.encode(FakeEq.catalog)
        case "eq_add_catalog":
            guard case .number(let n) = args["index"], FakeEq.catalog.indices.contains(Int(n)) else { throw FakeEq.error("eqNotFound") }
            let e = FakeEq.catalog[Int(n)]
            guard e.name == string("name"), e.source == string("source") else { throw FakeEq.error("eqNotFound") }
            var preset = FakeEq.profilePreset(name: e.name, source: e.source)
            preset.name = "\(e.name) (\(e.source))"
            return try imported([preset])
        case "eq_export_text":
            return try json.encode(exported(try decode("ids", as: [String].self), try decode("format", as: EqFormat.self)))
        case "eq_export":
            let ids = try decode("ids", as: [String].self)
            let format = try decode("format", as: EqFormat.self)
            let text = try exported(ids, format)
            let path = string("path") ?? FileManager.default.temporaryDirectory.appending(path: "BitSpring EQ exports/\(s.eq.state.preset(ids.first)?.name ?? "BitSpring EQ").\(format.ext)").path(percentEncoded: false)
            do {
                try FileManager.default.createDirectory(at: URL(filePath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(toFile: path, atomically: true, encoding: .utf8)
            } catch {
                throw FakeEq.error("writeFailed", detail: error.localizedDescription)
            }
            return try json.encode(path)
        default:
            throw CoreError.other("\(command): not in the stand-in backend")
        }
    }

    /// The scene's EQ: presets kept and which plays on the Q7.
    fileprivate static func demoEq(_ scene: DemoScene, q7: String, design: Bool = false) -> EqState {
        var smile = EqTemplate.all[1].make("Living room")
        for (i, g) in [4.0, 3.0, 1.5, 0, -1, -1.5, 0, 2, 3.5, 5].enumerated() { smile.bands[i].gain = g }
        if design {
            // The Mac design's (mac-eq.html): its band 5 a peak at 500 Hz, −1.8 dB, Q 1.41; the
            // preamp −4.4 dB, set by hand.
            for (i, g) in [3.4, 2.5, 1.3, -0.2, -1.8, -2.1, -0.7, 1.0, 2.2, 3.4].enumerated() { smile.bands[i].gain = g }
            smile.bands[4].q = 1.41
            smile.autoPreamp = false
            smile.preamp = -4.4
        }
        // `-demoHeadphone <model>`: the kept profile is that model's instead (the store's
        // screenshots show the Audeze LCD-2, as the iPhone preview picks it).
        let model = UserDefaults.standard.string(forKey: "demoHeadphone") ?? "Sennheiser HD 650"
        var profile = FakeEq.profilePreset(name: model, source: "oratory1990")
        profile.name = "\(model) (oratory1990)"
        var night = EqTemplate.all[3].make("Late night")
        night.bands[0].gain = 3
        night.bands[2].gain = -2.5
        if scene == .eqEdit {
            // Set by hand, too high for the boosts: the curve clips.
            smile.autoPreamp = false
            smile.preamp = -1.5
        }
        func stored(_ id: String, _ p: EqPreset) -> StoredPreset { StoredPreset(id: id, preset: p, updated: 1_764_700_000) }
        let kept = [stored("eq1", smile), stored("eq2", profile), stored("eq3", night)]
        switch scene {
        case .processed, .abx, .abxFilters, .abxResult, .abxPreparing, .abxSame, .abxFiles:
            var hd650 = FakeEq.profilePreset(name: "HD 650", source: "oratory1990")
            hd650.name = "HD 650"
            return EqState(presets: [stored("eq1", hd650)], activeId: "eq1", perDevice: true, devices: [q7: .preset("eq1")], last: [q7: "eq1"])
        case .eq, .eqEdit, .eqImport:
            return EqState(presets: kept, activeId: "eq1", perDevice: true, devices: [q7: .preset("eq1")], last: [q7: "eq1"])
        case .eqBypass:
            return EqState(presets: kept, activeId: "eq1", perDevice: true, bypass: true, devices: [q7: .preset("eq1")], last: [q7: "eq1"])
        case .eqProfile:
            return EqState(presets: kept, activeId: "eq2", perDevice: true, devices: [q7: .preset("eq2")], last: [q7: "eq2"])
        case .eqPick:
            // Kept for the Q7; the AirPods have none of their own yet.
            return EqState(presets: kept, activeId: "eq1", perDevice: true, devices: [q7: .preset("eq1")], last: [q7: "eq1"])
        case .convolution:
            // A preset kept, off on the Q7: the convolution plays alone.
            return EqState(presets: [stored("eq1", smile)], activeId: "eq1", perDevice: true, devices: [q7: .off], last: [q7: "eq1"])
        default:
            return EqState(perDevice: true)
        }
    }
}

/// A small random number generator with a seed (SplitMix64): the stand-in's meters move the
/// same way on every run, so screenshots compare.
struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
