import Foundation

// The core's data, as the commands answer it. Field names are those of
// apps/desktop/src/lib/api.ts (the Rust side serialises camelCase), so one JSON reads in every
// UI; the Android app has the same types (core/Types.kt). A field the web UI may find missing
// takes its default here too: those types decode by hand, through `KeyedDecodingContainer.value`.

/// An audio output (`list_devices`).
public struct Device: Codable, Sendable, Hashable, Identifiable {
    public var uid: String
    /// What the output's processing settings are remembered under (see api.ts).
    public var key: String
    public var name: String
    public var transport: String
    public var channels: Int
    /// f64 on the Rust side ("48000.0").
    public var rates: [Double]
    public var nominalRate: Double
    public var isDefault: Bool
    public var bitPerfectCapable: Bool
    /// The highest DSD the device takes as DoP (64, 128, 256), if any.
    public var maxDop: Int?
    /// A network player (UPnP/DLNA, Chromecast), streamed to over the network.
    public var network: Bool
    public var model: String?
    public var `protocol`: String?

    public var id: String { uid }

    /// The Mac's volume of it may be held at full level (`PlayerStore.setFixedVolume`), for a
    /// DAC with a control of its own: not the Mac's speakers, its headphone jack or Bluetooth
    /// headphones, where the Mac's volume is the only one there is.
    public var canFixVolume: Bool { !network && bitPerfectCapable && transport != "BuiltIn" }

    public init(
        uid: String, key: String, name: String, transport: String, channels: Int, rates: [Double],
        nominalRate: Double, isDefault: Bool, bitPerfectCapable: Bool, maxDop: Int? = nil,
        network: Bool = false, model: String? = nil, protocol: String? = nil
    ) {
        self.uid = uid
        self.key = key
        self.name = name
        self.transport = transport
        self.channels = channels
        self.rates = rates
        self.nominalRate = nominalRate
        self.isDefault = isDefault
        self.bitPerfectCapable = bitPerfectCapable
        self.maxDop = maxDop
        self.network = network
        self.model = model
        self.protocol = `protocol`
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uid = try c.decode(String.self, forKey: .uid)
        key = try c.value(.key, or: uid)
        name = try c.decode(String.self, forKey: .name)
        transport = try c.value(.transport, or: "")
        channels = try c.value(.channels, or: 2)
        rates = try c.value(.rates, or: [])
        nominalRate = try c.value(.nominalRate, or: 0)
        isDefault = try c.value(.isDefault, or: false)
        bitPerfectCapable = try c.value(.bitPerfectCapable, or: false)
        maxDop = try c.decodeIfPresent(Int.self, forKey: .maxDop)
        network = try c.value(.network, or: false)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        `protocol` = try c.decodeIfPresent(String.self, forKey: .protocol)
    }
}

/// Why DoP was asked for and a DSD file plays as PCM; `kind` picks which fields are set.
public struct DsdNote: Codable, Sendable, Hashable {
    public var kind: String
    public var device: String?
    public var khz: Double?
    public var dsd: String?
    public var channels: Int?

    public init(kind: String, device: String? = nil, khz: Double? = nil, dsd: String? = nil, channels: Int? = nil) {
        self.kind = kind
        self.device = device
        self.khz = khz
        self.dsd = dsd
        self.channels = channels
    }
}

/// Why DSD output was asked for and PCM plays.
public struct DsdOutNote: Codable, Sendable, Hashable {
    public var kind: String
    public var device: String?
    public var dsd: String?
    public var khz: Double?

    public init(kind: String, device: String? = nil, dsd: String? = nil, khz: Double? = nil) {
        self.kind = kind
        self.device = device
        self.dsd = dsd
        self.khz = khz
    }
}

public struct Downmix: Codable, Sendable, Hashable {
    public var to: String
    public var gainDb: Double

    public init(to: String, gainDb: Double) {
        self.to = to
        self.gainDb = gainDb
    }
}

/// How the playing track reaches the DAC: what the readout is worked out from.
public struct Signal: Codable, Sendable, Hashable {
    public var sourceRate: Int
    /// As stored (32 for a float file too).
    public var sourceBits: Int?
    /// PCM with more significant bits than the core's 24 carry: the lowest are cut. Not a 32-bit
    /// float file, nor 24-bit audio padded out to 32. Can settle after the start: see
    /// `NowPlaying.signalNow`. (Missing from an older core: false.)
    public var sourceTruncated = false
    /// A float file: when cut, rounded to a grid far finer than hearing, not shorn of a byte.
    public var sourceFloat = false
    /// What a cut source is cut to: the fewest bits a step on the way holds (older core: nil, 24).
    public var sourceKeptBits: Int?
    /// f64 on the Rust side ("96000.0").
    public var deviceRate: Double
    public var dacBits: Int?
    public var dacFloat: Bool = false
    public var integerMode: Bool = false
    public var exclusive: Bool = false
    public var transport: String
    public var resampled: Bool = false
    public var eq: String?
    public var eqLinear: Bool = false
    public var convolution: String?
    /// "light" | "medium" | "strong"
    public var crossfeed: String?
    public var sourceLossy: Bool = false
    /// What the source is where its file's type doesn't say it ("DTS-CD"); nil = what the type says.
    public var sourceFormat: String?
    public var headroomDb: Double?
    public var headroomMeasured: Bool = false
    public var restoreFromHz: Double?
    public var levelDb: Double?
    /// "track" | "album" | "peak" | "unknown"
    public var levelBasis: String?
    public var levelLimited: Bool = false
    /// The file's 1-bit rate (Hz) when it is DSD.
    public var dsdRate: Int?
    public var dop: Bool = false
    public var dsdNote: DsdNote?
    public var layout: String = "Stereo"
    public var downmix: Downmix?
    /// "linear" | "minimum" | "apodizing"
    public var upsampleFilter: String?
    public var upsampleTaps: Int?
    public var dsdOut: Int?
    public var dsdOutOrder: Int?
    public var dsdOutNote: DsdOutNote?
    public var bitPerfect: Bool

    public init(sourceRate: Int, sourceBits: Int?, deviceRate: Double, dacBits: Int?, transport: String, bitPerfect: Bool) {
        self.sourceRate = sourceRate
        self.sourceBits = sourceBits
        self.deviceRate = deviceRate
        self.dacBits = dacBits
        self.transport = transport
        self.bitPerfect = bitPerfect
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sourceRate = try c.decode(Int.self, forKey: .sourceRate)
        sourceBits = try c.decodeIfPresent(Int.self, forKey: .sourceBits)
        sourceTruncated = try c.value(.sourceTruncated, or: false)
        sourceFloat = try c.value(.sourceFloat, or: false)
        sourceKeptBits = try c.decodeIfPresent(Int.self, forKey: .sourceKeptBits)
        deviceRate = try c.decode(Double.self, forKey: .deviceRate)
        dacBits = try c.decodeIfPresent(Int.self, forKey: .dacBits)
        dacFloat = try c.value(.dacFloat, or: false)
        integerMode = try c.value(.integerMode, or: false)
        exclusive = try c.value(.exclusive, or: false)
        transport = try c.value(.transport, or: "")
        resampled = try c.value(.resampled, or: false)
        eq = try c.decodeIfPresent(String.self, forKey: .eq)
        eqLinear = try c.value(.eqLinear, or: false)
        convolution = try c.decodeIfPresent(String.self, forKey: .convolution)
        crossfeed = try c.decodeIfPresent(String.self, forKey: .crossfeed)
        sourceLossy = try c.value(.sourceLossy, or: false)
        sourceFormat = try c.decodeIfPresent(String.self, forKey: .sourceFormat)
        headroomDb = try c.decodeIfPresent(Double.self, forKey: .headroomDb)
        headroomMeasured = try c.value(.headroomMeasured, or: false)
        restoreFromHz = try c.decodeIfPresent(Double.self, forKey: .restoreFromHz)
        levelDb = try c.decodeIfPresent(Double.self, forKey: .levelDb)
        levelBasis = try c.decodeIfPresent(String.self, forKey: .levelBasis)
        levelLimited = try c.value(.levelLimited, or: false)
        dsdRate = try c.decodeIfPresent(Int.self, forKey: .dsdRate)
        dop = try c.value(.dop, or: false)
        dsdNote = try c.decodeIfPresent(DsdNote.self, forKey: .dsdNote)
        layout = try c.value(.layout, or: "Stereo")
        downmix = try c.decodeIfPresent(Downmix.self, forKey: .downmix)
        upsampleFilter = try c.decodeIfPresent(String.self, forKey: .upsampleFilter)
        upsampleTaps = try c.decodeIfPresent(Int.self, forKey: .upsampleTaps)
        dsdOut = try c.decodeIfPresent(Int.self, forKey: .dsdOut)
        dsdOutOrder = try c.decodeIfPresent(Int.self, forKey: .dsdOutOrder)
        dsdOutNote = try c.decodeIfPresent(DsdOutNote.self, forKey: .dsdOutNote)
        bitPerfect = try c.value(.bitPerfect, or: false)
    }
}

/// The track the core plays (`now_playing`, `play_file`).
public struct NowPlaying: Codable, Sendable, Hashable {
    public var path: String
    public var title: String
    public var artist: String?
    public var album: String?
    public var year: String?
    /// The track's own artwork as a `data:` URL (the core's answer), or a `file:` URL.
    public var cover: String?
    public var channels: Int
    public var duration: Double
    public var deviceName: String
    /// The uid of that output (two may share a name).
    public var deviceUid: String?
    public var signal: Signal
    /// The status `nowRev` this track started as.
    public var rev: Int64

    public init(
        path: String, title: String, artist: String?, album: String?, year: String?, cover: String?,
        channels: Int, duration: Double, deviceName: String, deviceUid: String? = nil, signal: Signal, rev: Int64
    ) {
        self.path = path
        self.title = title
        self.artist = artist
        self.album = album
        self.year = year
        self.cover = cover
        self.channels = channels
        self.duration = duration
        self.deviceName = deviceName
        self.deviceUid = deviceUid
        self.signal = signal
        self.rev = rev
    }
}

/// An engine error as a code with parameters (hifi_engine::UserError). Every variant's fields
/// are optional here; `code` says which apply.
public struct EngineError: Codable, Sendable, Hashable {
    public var code: String
    public var detail: String?
    public var message: String?
    public var service: String?
    /// The media server or computer a network error is about (`networkLogin`, `networkUnreachable`).
    public var server: String?
    public var device: String?
    public var name: String?
    public var dsd: String?
    public var khz: Double?
    public var current: Double?
    public var from: Double?
    public var to: Double?
    public var channels: Int?
    public var seconds: Double?

    public init(code: String, detail: String? = nil, message: String? = nil, device: String? = nil, name: String? = nil) {
        self.code = code
        self.detail = detail
        self.message = message
        self.device = device
        self.name = name
    }
}

/// The track the queue couldn't go on to, and why.
public struct AdvanceError: Codable, Sendable, Hashable {
    public var name: String
    public var error: EngineError

    public init(name: String, error: EngineError) {
        self.name = name
        self.error = error
    }
}

/// A change of upsampling filter the core made by itself (the processor couldn't keep up).
public struct FilterStep: Codable, Sendable, Hashable {
    public var seq: Int64
    public var filter: String?
    public var taps: Int?
    public var deviceKey: String
}

/// The same for the DSD output.
public struct DsdStep: Codable, Sendable, Hashable {
    public var seq: Int64
    public var dsdOut: Int?
    public var order: Int?
    public var deviceKey: String
}

/// The volume levelling's gain for what plays.
public struct Level: Codable, Sendable, Hashable {
    public var db: Double
    /// "track" | "album" | "peak" | "unknown"
    public var basis: String
    public var limited: Bool

    public init(db: Double, basis: String, limited: Bool) {
        self.db = db
        self.basis = basis
        self.limited = limited
    }
}

/// The player's state (`status`), polled while the app can be seen.
public struct Status: Codable, Sendable, Hashable {
    public var active = false
    public var position: Double = 0
    public var duration: Double = 0
    public var paused = false
    public var finished = false
    public var peakDb: Double?
    public var underruns: Int64 = 0
    public var buffering = false
    public var buffered: Double = 0
    public var error: EngineError?
    public var queueIndex: Int?
    public var nowRev: Int64 = 0
    public var advanceError: AdvanceError?
    /// iPhone: the system volume (0...1); the samples may be scaled below 1.
    public var systemVolume: Double?
    /// iOS: the volume slider on a wired output, where `systemVolume` is nil (see the engine).
    public var wiredVolume: Double?
    public var load: Double?
    public var filterStep: FilterStep?
    public var dsdStep: DsdStep?
    public var crossfading = false
    public var volumeDb: Double?
    public var level: Level?
    /// The signal's `bitPerfect` and `sourceTruncated` as they are now (see
    /// `NowPlaying.signalNow`); nil when nothing plays or the track heard isn't `now_playing`'s yet.
    public var bitPerfect: Bool?
    public var sourceTruncated: Bool?
    /// The sleep timer, while one is set (the screens read ``PlayerStore/sleep``).
    public var sleep: SleepTimer?

    public var hasLiveSignal: Bool { active && !finished }

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        active = try c.value(.active, or: false)
        position = try c.value(.position, or: 0)
        duration = try c.value(.duration, or: 0)
        paused = try c.value(.paused, or: false)
        finished = try c.value(.finished, or: false)
        peakDb = try c.decodeIfPresent(Double.self, forKey: .peakDb)
        underruns = try c.value(.underruns, or: 0)
        buffering = try c.value(.buffering, or: false)
        buffered = try c.value(.buffered, or: 0)
        error = try c.decodeIfPresent(EngineError.self, forKey: .error)
        queueIndex = try c.decodeIfPresent(Int.self, forKey: .queueIndex)
        nowRev = try c.value(.nowRev, or: 0)
        advanceError = try c.decodeIfPresent(AdvanceError.self, forKey: .advanceError)
        systemVolume = try c.decodeIfPresent(Double.self, forKey: .systemVolume)
        wiredVolume = try c.decodeIfPresent(Double.self, forKey: .wiredVolume)
        load = try c.decodeIfPresent(Double.self, forKey: .load)
        filterStep = try c.decodeIfPresent(FilterStep.self, forKey: .filterStep)
        dsdStep = try c.decodeIfPresent(DsdStep.self, forKey: .dsdStep)
        crossfading = try c.value(.crossfading, or: false)
        volumeDb = try c.decodeIfPresent(Double.self, forKey: .volumeDb)
        level = try c.decodeIfPresent(Level.self, forKey: .level)
        bitPerfect = try c.decodeIfPresent(Bool.self, forKey: .bitPerfect)
        sourceTruncated = try c.decodeIfPresent(Bool.self, forKey: .sourceTruncated)
        sleep = try c.decodeIfPresent(SleepTimer.self, forKey: .sleep)
    }
}

/// What the listener marked on a track: the heart, and stars when ratings are on.
public struct Mark: Codable, Sendable, Hashable {
    public var fav = false
    public var rating = 0
    /// When (seconds since 1970).
    public var at: Int64 = 0

    public init(fav: Bool = false, rating: Int = 0, at: Int64 = 0) {
        self.fav = fav
        self.rating = rating
        self.at = at
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fav = try c.value(.fav, or: false)
        rating = try c.value(.rating, or: 0)
        at = try c.value(.at, or: 0)
    }
}

public struct AlbumMark: Codable, Sendable, Hashable {
    public var at: Int64 = 0

    public init(at: Int64 = 0) {
        self.at = at
    }
}

/// Everything marked (`marks`): `rev` moves on every change.
public struct Marks: Codable, Sendable, Hashable {
    public var rev: Int64 = 0
    public var tracks: [String: Mark] = [:]
    public var albums: [String: AlbumMark] = [:]

    public init(rev: Int64 = 0, tracks: [String: Mark] = [:], albums: [String: AlbumMark] = [:]) {
        self.rev = rev
        self.tracks = tracks
        self.albums = albums
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rev = try c.value(.rev, or: 0)
        tracks = try c.value(.tracks, or: [:])
        albums = try c.value(.albums, or: [:])
    }
}

/// A command from the phone remote or the local API (the `remote` event, api.ts's
/// `RemoteCommand`), carried out by the player like its own keys. `kind`: toggle, next, prev,
/// pause, resume, stop; shuffle (`on`, or flip), repeat (`mode`, or the next one), seek
/// (`secs`), jump (`index`), play and enqueue (`paths`, `index`).
public struct RemoteCommand: Codable, Sendable, Hashable {
    public var kind: String
    public var on: Bool?
    public var mode: String?
    public var secs: Double?
    public var index: Int?
    public var paths: [String]?
}

extension KeyedDecodingContainer {
    /// The value under `key`, or `fallback` when the key is missing or null (as the web UI's
    /// defaults and Kotlin's default values read it).
    func value<T: Decodable>(_ key: Key, or fallback: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback
    }
}
