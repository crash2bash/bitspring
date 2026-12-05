import Foundation

// The equalizer's data, as the commands answer it (api.ts's EqBand, EqPreset, StoredPreset,
// EqState, EqChanged; crates/engine/src/dsp/eq.rs and apps/desktop/src-tauri/src/eq.rs on the
// Rust side; Android's core/Eq.kt). A key the core leaves out reads as the engine's default
// (its structs are `#[serde(default)]`).

/// A band's filter.
public enum FilterKind: String, Codable, Sendable, Hashable, CaseIterable {
    case peak, lowShelf, highShelf, lowPass, highPass, bandPass, notch, allPass

    /// Peak and the shelves have a gain.
    public var hasGain: Bool { self == .peak || self == .lowShelf || self == .highShelf }
    /// The passes have a slope (dB per octave) as well as a Q.
    public var hasSlope: Bool { self == .lowPass || self == .highPass }
}

/// Which channels a band acts on.
public enum BandChannels: String, Codable, Sendable, Hashable, CaseIterable {
    case both, left, right

    /// Channel `ch` (0 left, 1 right) is one of them.
    public func covers(_ ch: Int) -> Bool {
        switch self {
        case .both: true
        case .left: ch == 0
        case .right: ch == 1
        }
    }
}

public enum EqPhase: String, Codable, Sendable, Hashable, CaseIterable {
    case minimum, linear
}

public struct EqBand: Codable, Sendable, Hashable {
    public var enabled = true
    public var kind = FilterKind.peak
    /// Centre or corner frequency, Hz.
    public var freq: Double = 1000
    /// dB (peak and shelves).
    public var gain: Double = 0
    public var q: Double = 1
    /// dB per octave for the passes: 6 ... 48. At 12 the filter is one biquad with this band's
    /// Q; the other slopes are Butterworth.
    public var slope = 12
    public var channels = BandChannels.both

    public init(enabled: Bool = true, kind: FilterKind = .peak, freq: Double = 1000, gain: Double = 0, q: Double = 1, slope: Int = 12, channels: BandChannels = .both) {
        self.enabled = enabled
        self.kind = kind
        self.freq = freq
        self.gain = gain
        self.q = q
        self.slope = slope
        self.channels = channels
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EqBand()
        enabled = try c.value(.enabled, or: d.enabled)
        kind = try c.value(.kind, or: d.kind)
        freq = try c.value(.freq, or: d.freq)
        gain = try c.value(.gain, or: d.gain)
        q = try c.value(.q, or: d.q)
        slope = try c.value(.slope, or: d.slope)
        channels = try c.value(.channels, or: d.channels)
    }
}

/// A point of a free-form curve (GraphicEQ): `[Hz, dB]` in JSON.
public struct CurvePoint: Codable, Sendable, Hashable {
    public var hz: Double
    public var db: Double

    public init(_ hz: Double, _ db: Double) {
        self.hz = hz
        self.db = db
    }

    public init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        hz = try c.decode(Double.self)
        db = try c.decode(Double.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(hz)
        try c.encode(db)
    }
}

/// A preset as the editor changes it (what `eq_save` takes).
public struct EqPreset: Codable, Sendable, Hashable {
    public var name = ""
    /// dB; ignored while `autoPreamp` is on.
    public var preamp: Double = 0
    /// Lower the level by exactly the curve's highest boost, so the EQ can never clip.
    public var autoPreamp = false
    /// dB; positive turns the left channel down (the image moves right), negative the right.
    public var balance: Double = 0
    public var bands: [EqBand] = []
    /// A free-form curve (GraphicEQ), interpolated on a log-frequency axis.
    public var curve: [CurvePoint] = []
    public var phase = EqPhase.minimum

    public init(name: String = "", preamp: Double = 0, autoPreamp: Bool = false, balance: Double = 0, bands: [EqBand] = [], curve: [CurvePoint] = [], phase: EqPhase = .minimum) {
        self.name = name
        self.preamp = preamp
        self.autoPreamp = autoPreamp
        self.balance = balance
        self.bands = bands
        self.curve = curve
        self.phase = phase
    }

    private enum CodingKeys: String, CodingKey {
        case name, preamp, autoPreamp, balance, bands, curve, phase
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.value(.name, or: "")
        preamp = try c.value(.preamp, or: 0)
        autoPreamp = try c.value(.autoPreamp, or: false)
        balance = try c.value(.balance, or: 0)
        bands = try c.value(.bands, or: [])
        curve = try c.value(.curve, or: [])
        phase = try c.value(.phase, or: .minimum)
    }
}

/// A preset as the core keeps it: its id and when it last changed, besides the preset.
public struct StoredPreset: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var preset: EqPreset
    /// Seconds since 1970.
    public var updated: Int64

    public var name: String { preset.name }

    public init(id: String, preset: EqPreset, updated: Int64 = 0) {
        self.id = id
        self.preset = preset
        self.updated = updated
    }

    private enum CodingKeys: String, CodingKey {
        case id, updated
    }

    /// The preset's own keys sit beside `id` and `updated` (`#[serde(flatten)]`).
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        updated = try c.value(.updated, or: 0)
        preset = try EqPreset(from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        try preset.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(updated, forKey: .updated)
    }
}

/// An output's EQ binding (`{"mode":"off"}` or `{"mode":"preset","id":...}`).
public struct DeviceEq: Codable, Sendable, Hashable {
    public var mode: String
    public var id: String?

    public init(mode: String, id: String? = nil) {
        self.mode = mode
        self.id = id
    }

    public static let off = DeviceEq(mode: "off")
    public static func preset(_ id: String) -> DeviceEq { DeviceEq(mode: "preset", id: id) }
}

/// The EQ state (`eq_state`): the presets, which one each output plays, the compare switch.
public struct EqState: Codable, Sendable, Hashable {
    public var presets: [StoredPreset] = []
    /// The preset chosen last, on any output: what the editor shows on an output with none of
    /// its own.
    public var activeId: String?
    /// Earlier versions' one switch for every output: while `perDevice` is false, `activeId`
    /// plays on every output without a binding. The start-up adoption switches it off for good.
    public var enabled = false
    /// The EQ belongs to each output: set by the adoption.
    public var perDevice = false
    /// Compare: the music plays without the EQ, at its average loudness.
    public var bypass = false
    /// Each output's binding, by settings key.
    public var devices: [String: DeviceEq] = [:]
    /// The preset each output last played, by settings key: what switching it on again comes
    /// back to.
    public var last: [String: String] = [:]
    /// The settings key of the output that plays now, and the preset in effect there.
    public var playingOn: String?
    public var effectiveId: String?

    public init(presets: [StoredPreset] = [], activeId: String? = nil, enabled: Bool = false, perDevice: Bool = false, bypass: Bool = false, devices: [String: DeviceEq] = [:], last: [String: String] = [:], playingOn: String? = nil, effectiveId: String? = nil) {
        self.presets = presets
        self.activeId = activeId
        self.enabled = enabled
        self.perDevice = perDevice
        self.bypass = bypass
        self.devices = devices
        self.last = last
        self.playingOn = playingOn
        self.effectiveId = effectiveId
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        presets = try c.value(.presets, or: [])
        activeId = try c.decodeIfPresent(String.self, forKey: .activeId)
        enabled = try c.value(.enabled, or: false)
        perDevice = try c.value(.perDevice, or: false)
        bypass = try c.value(.bypass, or: false)
        devices = try c.value(.devices, or: [:])
        last = try c.value(.last, or: [:])
        playingOn = try c.decodeIfPresent(String.self, forKey: .playingOn)
        effectiveId = try c.decodeIfPresent(String.self, forKey: .effectiveId)
    }

    /// The id of the EQ preset that plays on the output with settings key `key` (nil: EQ off
    /// there). An output without a binding plays without, except in an earlier version's state
    /// (one EQ for every output).
    public func playingId(on key: String) -> String? {
        let id: String? = if let b = devices[key] {
            b.mode == "preset" ? b.id : nil
        } else {
            !perDevice && enabled ? activeId : nil
        }
        return presets.contains { $0.id == id } ? id : nil
    }

    /// The name of the EQ preset that plays on the output with settings key `key`.
    public func presetName(on key: String) -> String? {
        let id = playingId(on: key)
        return presets.first { $0.id == id }?.name
    }

    public func preset(_ id: String?) -> StoredPreset? {
        presets.first { $0.id == id }
    }
}

/// What a change to the EQ answers: the state after it, and the new signal path when what plays
/// had to restart (an EQ switched on or off, a different filter layout) or its name changed.
public struct EqChanged: Codable, Sendable, Hashable {
    public var state: EqState
    public var signal: Signal?

    public init(state: EqState, signal: Signal? = nil) {
        self.state = state
        self.signal = signal
    }
}

/// What an import answers: the new presets' ids, in the order made (the first plays on the
/// output the import was made for), and the change.
public struct EqImported: Codable, Sendable, Hashable {
    public var ids: [String]
    public var changed: EqChanged

    public init(ids: [String], changed: EqChanged) {
        self.ids = ids
        self.changed = changed
    }

    private enum CodingKeys: String, CodingKey {
        case ids
    }

    /// `state` and `signal` sit beside `ids` (`#[serde(flatten)]`).
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ids = try c.value(.ids, or: [])
        changed = try EqChanged(from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        try changed.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ids, forKey: .ids)
    }
}

/// The formats the core writes a preset in (`eq_export`), with the file's extension.
public enum EqFormat: String, Codable, Sendable, Hashable, CaseIterable {
    case apo, graphicEq, easyEffects, csv, hifi

    public var ext: String {
        switch self {
        case .apo, .graphicEq: "txt"
        case .easyEffects, .hifi: "json"
        case .csv: "csv"
        }
    }

    /// The formats the Export menu offers, in its order (the web's `FORMATS`).
    public static let menu: [EqFormat] = [.apo, .graphicEq, .easyEffects, .csv, .hifi]
}

/// A headphone profile built into the core (`eq_headphones`): the model and whose measurement.
public struct HeadphoneProfile: Codable, Sendable, Hashable {
    public var name: String
    public var source: String

    public init(name: String, source: String) {
        self.name = name
        self.source = source
    }
}

/// An entry of AutoEQ's whole catalogue (`eq_catalog`): the model, whose measurement, and on
/// what rig.
public struct CatalogEntry: Codable, Sendable, Hashable {
    public var name: String
    public var source: String
    public var rig: String?

    public init(name: String, source: String, rig: String? = nil) {
        self.name = name
        self.source = source
        self.rig = rig
    }
}
