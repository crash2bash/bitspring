import Foundation

// Each output's processing, as the web UI keeps and sends it (+page.svelte's `DSP_DEFAULTS`,
// `dspByDevice`; api.ts's `DspSettings`; Android's DspSettings): the settings themselves, kept
// in ui-settings.json under `dspByDevice` by each output's settings key, and sent to the core
// with `set_dsp` at the start and on every switch of output.

/// The processing of one output. Missing keys read as the defaults (the web UI spreads what was
/// kept over `DSP_DEFAULTS`); a value left off is written as `null`, as the web UI writes it.
public struct DspSettings: Codable, Sendable, Hashable {
    /// Upsample to this rate (kHz); nil: off.
    public var upsampleKhz: Double?
    /// "linear" | "minimum" | "apodizing"; nil: the standard filter.
    public var upsampleFilter: String?
    /// 65536 or 1048576 (Linear and Minimum only).
    public var upsampleTaps: Int = 65536
    /// "light" | "medium" | "strong"
    public var crossfeed: String?
    /// The impulse response file to convolve with.
    public var convolution: String?
    /// Lossy files only: lower the level by exactly the decoded overshoot.
    public var headroom = true
    /// Lossy files only: synthesise the octave above the encoder's low-pass.
    public var restoreHighs = false
    /// Volume levelling: "track" | "album"; nil: off.
    public var level: String?
    /// With other processing on: lower a track whose true peak would overshoot full scale.
    public var peakHeadroom = true
    /// Encode PCM to DSD at this rate (64, 128, 256) and send it as DoP; nil: off.
    public var dsdOut: Int?
    /// The modulator for it (5 or 7).
    public var dsdOrder = 7

    /// What an output starts with: nothing that changes the signal (the two headroom switches
    /// act only on lossy files, or while other processing runs). The core has the same.
    public static let defaults = DspSettings()

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case upsampleKhz, upsampleFilter, upsampleTaps, crossfeed, convolution, headroom, restoreHighs, level, peakHeadroom, dsdOut, dsdOrder
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.defaults
        upsampleKhz = try c.decodeIfPresent(Double.self, forKey: .upsampleKhz)
        upsampleFilter = try c.decodeIfPresent(String.self, forKey: .upsampleFilter)
        upsampleTaps = try c.value(.upsampleTaps, or: d.upsampleTaps)
        crossfeed = try c.decodeIfPresent(String.self, forKey: .crossfeed)
        convolution = try c.decodeIfPresent(String.self, forKey: .convolution)
        headroom = try c.value(.headroom, or: d.headroom)
        restoreHighs = try c.value(.restoreHighs, or: d.restoreHighs)
        level = try c.decodeIfPresent(String.self, forKey: .level)
        peakHeadroom = try c.value(.peakHeadroom, or: d.peakHeadroom)
        dsdOut = try c.decodeIfPresent(Int.self, forKey: .dsdOut)
        dsdOrder = try c.value(.dsdOrder, or: d.dsdOrder)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(upsampleKhz, forKey: .upsampleKhz)
        try c.encode(upsampleFilter, forKey: .upsampleFilter)
        try c.encode(upsampleTaps, forKey: .upsampleTaps)
        try c.encode(crossfeed, forKey: .crossfeed)
        try c.encode(convolution, forKey: .convolution)
        try c.encode(headroom, forKey: .headroom)
        try c.encode(restoreHighs, forKey: .restoreHighs)
        try c.encode(level, forKey: .level)
        try c.encode(peakHeadroom, forKey: .peakHeadroom)
        try c.encode(dsdOut, forKey: .dsdOut)
        try c.encode(dsdOrder, forKey: .dsdOrder)
    }
}

/// An output's processing as kept, with the output's name as last seen (to offer the settings
/// of an output that isn't connected now).
public struct DspEntry: Codable, Sendable, Hashable {
    public var name: String
    public var settings: DspSettings

    public init(name: String, settings: DspSettings) {
        self.name = name
        self.settings = settings
    }
}

/// The impulse response loaded for convolution.
public struct IrInfo: Codable, Sendable, Hashable {
    public var name: String
    public var channels: Int
    public var rate: Double
    public var seconds: Double
}

/// What `set_dsp` answers: the new signal path when what plays restarted with the settings,
/// and the impulse response they load.
public struct DspResult: Codable, Sendable, Hashable {
    public var signal: Signal?
    public var convolution: IrInfo?
}

/// The filter an automatic step left on, until the listener picks one (the panel says why).
public struct FilterStepped: Sendable, Hashable {
    public var filter: String?
    public var taps: Int?
}

/// The same for the DSD output: what it was left on, and whether the step lowered the rate,
/// took the lighter modulator, or turned the output off ("rate" | "order" | "off").
public struct DsdStepped: Sendable, Hashable {
    public var dsdOut: Int?
    public var order: Int?
    public var kind: String
}

/// A file to queue (`expand_paths`), with the title and artist a CUE sheet gives it.
public struct ExpandedFile: Codable, Sendable, Hashable {
    public var path: String
    public var title: String?
    public var artist: String?

    public init(path: String, title: String? = nil, artist: String? = nil) {
        self.path = path
        self.title = title
        self.artist = artist
    }
}

/// An output's own volume (`output_volume`): a network player's, or a Mac output's where it has
/// one, 0...100. `kind`: "device", "software" or "fixed" (held there: it can't be moved).
public struct OutputVolume: Codable, Sendable, Hashable {
    public var level: Int
    public var kind: String
}

/// The archives the core plays music from as it is, without unpacking them.
public let archiveExtensions = ["zip", "rar"]

/// The audio files' extensions the core opens (api.ts's `AUDIO_EXTENSIONS`, lib.rs's own list).
public let audioExtensions = ["flac", "wav", "aif", "aiff", "m4a", "alac", "mp3", "ogg", "opus", "caf", "mka", "dsf", "dff", "ape", "wv", "tta", "iso", "dts"]
