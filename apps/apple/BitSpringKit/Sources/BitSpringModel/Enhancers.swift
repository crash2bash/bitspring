import Foundation

// What the processing sheet offers and says, worked out the way Enhancers.svelte does it (and
// Android's core/Enhancers.kt). Pure: the sheet words it, the tests check it without a screen.

/// The choices the processing sheet offers on a platform, and the rules that decide which of its
/// parts show. The web UI decides none of them by output or source: a DAC that takes less, a
/// network player, a DSD file are said after the fact (``DsdNotice``, from the core's notes).
public struct EnhancerOptions: Sendable, Hashable {
    public let platform: Platform

    public init(platform: Platform) {
        self.platform = platform
    }

    /// "Upsample to": off, or at most this rate (kHz). The core takes the highest rate of the
    /// source's family that the DAC accepts up to it, so every choice is offered on every output.
    public static let upsampleKhz: [Double?] = [nil, 192, 384, 768]
    /// The upsampling filters; nil is the standard one (the core's own short filter).
    public static let filters: [String?] = [nil, "linear", "minimum", "apodizing"]
    /// The two lengths of the long filters, in taps.
    public static let taps = [65536, 1_048_576]
    /// Hz of transition band at each length, for a 44.1 kHz recording.
    public static let transitionHz: [Int: Double] = [65536: 13, 1_048_576: 0.8]
    public static let crossfeeds: [String?] = [nil, "light", "medium", "strong"]
    public static let levels: [String?] = [nil, "track", "album"]
    /// The modulator orders, the better one first.
    public static let dsdOrders = [7, 5]
    /// Each modulator's signal-to-noise at each rate, dB: measured by the engine's tests (a 1 kHz
    /// tone at full scale against the noise from 20 Hz to 20 kHz), rounded down.
    public static let dsdSnr: [Int: [Int: Int]] = [
        64: [5: 109, 7: 119],
        128: [5: 127, 7: 132],
        256: [5: 146, 7: 160],
    ]

    /// DSD output rates: an iPhone takes DSD64 only (the higher rates cost a core's worth of
    /// battery or more); a Mac offers them all, and the output steps down by itself when the
    /// processor can't keep up.
    public var dsdOut: [Int?] { platform == .iPhone ? [nil, 64] : [nil, 64, 128, 256] }

    /// The DSD rate chosen, as it plays: a higher one in an iPhone's settings plays as DSD64.
    public func dsdChosen(_ settings: DspSettings) -> Int? {
        platform == .iPhone && settings.dsdOut != nil ? 64 : settings.dsdOut
    }

    /// The filter's length is chosen on a computer, for the linear and minimum-phase filters;
    /// a phone plays the shorter length only (the core holds it to it).
    public func hasLength(_ settings: DspSettings) -> Bool {
        platform == .mac && (settings.upsampleFilter == "linear" || settings.upsampleFilter == "minimum")
    }

    /// The filter block shows while it has something to filter: upsampling, or DSD output (which
    /// upsamples to its own rate through the same filter).
    public static func showsFilter(_ settings: DspSettings) -> Bool {
        settings.upsampleKhz != nil || settings.dsdOut != nil
    }

    /// The phone remote is a computer's (a phone is the remote).
    public var hasRemote: Bool { platform == .mac }

    /// Exclusive access is the Mac's to choose (the output sheet).
    public var hasExclusive: Bool { platform == .mac }
}

/// What breaks bit-perfect, as `enh.on.*` keys, in the header's and the footer's order. The two
/// lossy switches and the peak headroom aren't here: they don't change a lossless file.
public func activeProcessing(_ settings: DspSettings, eqName: String?) -> [String] {
    var on: [String] = []
    if settings.upsampleKhz != nil { on.append("enh.on.upsampling") }
    if settings.dsdOut != nil { on.append("enh.on.dsd") }
    if eqName != nil { on.append("enh.on.eq") }
    if settings.convolution != nil { on.append("enh.on.convolution") }
    if settings.crossfeed != nil { on.append("enh.on.crossfeed") }
    if settings.level != nil { on.append("enh.on.level") }
    return on
}

/// Something acts on lossy files only.
public func lossyOn(_ settings: DspSettings) -> Bool { settings.headroom || settings.restoreHighs }

/// The footer: `enh.footerOn` naming ``activeProcessing``, else bit-perfect with or without the
/// lossy corrections.
public func footerKey(_ settings: DspSettings, eqName: String?) -> String {
    if !activeProcessing(settings, eqName: eqName).isEmpty { return "enh.footerOn" }
    return lossyOn(settings) ? "enh.footerLossy" : "enh.footerPure"
}

/// The header button's state: what is on, else whether the lossy corrections are
/// (`enh.lossyOnly`) or nothing (`enh.off`).
public func triggerStateKeys(_ settings: DspSettings, eqName: String?) -> [String] {
    let on = activeProcessing(settings, eqName: eqName)
    return on.isEmpty ? [lossyOn(settings) ? "enh.lossyOnly" : "enh.off"] : on
}

/// The processing's cost in percent of one core, where it is worth showing: a long filter or
/// DSD output playing, and the core has measured it. Nil otherwise.
public func loadPercent(_ signal: Signal?, load: Double?) -> Double? {
    guard signal?.upsampleFilter != nil || signal?.dsdOut != nil, let load, load != 0 else { return nil }
    return load * 100
}

/// Why the filter changed by itself, while the filter it left on is still the one chosen.
public enum FilterNotice: Sendable, Hashable {
    /// Reduced to this length (`enh.stepShorter`).
    case shorter(taps: Int)
    /// Back to the standard filter (`enh.stepStandard`).
    case standard

    public init?(_ stepped: FilterStepped?, settings: DspSettings) {
        guard let stepped, stepped.filter == settings.upsampleFilter else { return nil }
        if stepped.filter != nil, let taps = stepped.taps {
            self = .shorter(taps: taps)
        } else {
            self = .standard
        }
    }
}

/// The one notice under DSD output: why it changed by itself, why it doesn't run, or that it
/// runs at a lower rate than chosen.
public enum DsdNotice: Sendable, Hashable {
    case stepOff
    case stepOrder
    case stepRate(dsd: Int)
    /// PCM plays: `enh.dsdOff` with the core's reason.
    case off(DsdOutNote)
    /// `enh.dsdLimited`: the device takes no more than this.
    case limited(dsd: Int)

    public init?(_ stepped: DsdStepped?, settings: DspSettings, signal: Signal?, options: EnhancerOptions) {
        if let s = stepped, s.dsdOut == settings.dsdOut, s.order == nil || s.order == settings.dsdOrder {
            switch s.kind {
            case "off": self = .stepOff
            case "order": self = .stepOrder
            default: self = .stepRate(dsd: s.dsdOut ?? 0)
            }
            return
        }
        if let signal, settings.dsdOut != nil, signal.dsdOut == nil, let note = signal.dsdOutNote {
            self = .off(note)
            return
        }
        if let out = signal?.dsdOut, let chosen = options.dsdChosen(settings), out < chosen {
            self = .limited(dsd: out)
            return
        }
        return nil
    }
}

/// The name to show for an output that has settings: as last seen. One that hasn't been
/// connected since an earlier version's settings became its own has no name yet (those versions
/// kept none, so its key stands in): a Mac's USB uid carries the product's name, anything else
/// is "the output used before" (nil here: the caller words it, `enh.earlierOutput`).
public func storedOutputName(key: String, name: String?) -> String? {
    if let name, !name.isEmpty, name != key { return name }
    guard key.hasPrefix("AppleUSBAudioEngine:") else { return nil }
    let parts = key.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 5 else { return nil }
    let product = parts[2].trimmingCharacters(in: .whitespaces)
    return product.isEmpty ? nil : product
}

/// An output to copy processing from: its settings key and its name (nil: the output used before).
public struct DspSource: Sendable, Hashable, Identifiable {
    public var key: String
    public var name: String?
    public var id: String { key }
}

/// The other outputs with settings of their own, to copy from, by name (`dspOthers`).
public func otherOutputs(_ byDevice: [String: DspEntry], selectedKey: String, earlier: String) -> [DspSource] {
    byDevice.filter { $0.key != selectedKey }
        .map { DspSource(key: $0.key, name: storedOutputName(key: $0.key, name: $0.value.name)) }
        .sorted { ($0.name ?? earlier).localizedStandardCompare($1.name ?? earlier) == .orderedAscending }
}

extension Strings {
    /// "Upsampling, equalizer" for the keys of ``activeProcessing`` (or the trigger's state).
    public func enhancerList(_ keys: [String]) -> String { list(keys.map { t($0) }) }

    /// The step-down notice of the filter. A length written with an abbreviation's dot
    /// ("64 тыс.") ends the sentence with that dot, not a second one.
    public func filterNoticeText(_ notice: FilterNotice) -> String {
        switch notice {
        case .standard: return t("enh.stepStandard")
        case .shorter(let taps):
            let length = t("enh.len.\(taps)")
            let text = t("enh.stepShorter", ["length": length])
            return length.hasSuffix(".") ? text.replacingOccurrences(of: "\(length).", with: length) : text
        }
    }

    public func dsdNoticeText(_ notice: DsdNotice) -> String {
        switch notice {
        case .stepOff: t("enh.dsdStepOff")
        case .stepOrder: t("enh.dsdStepOrder")
        case .stepRate(let dsd): t("enh.dsdStepRate", ["dsd": "DSD\(dsd)"])
        case .off(let note): t("enh.dsdOff", ["reason": dsdOutNoteText(note)])
        case .limited(let dsd): t("enh.dsdLimited", ["dsd": "DSD\(dsd)"])
        }
    }

    /// "Processor load: 34% of one core": one decimal below 10 %, none above.
    public func loadText(_ pct: Double) -> String {
        t("enh.load", ["pct": num(pct, maxFraction: pct < 10 ? 1 : 0)])
    }
}

// MARK: The crossfade setting (Settings.svelte)

/// Crossfades between tracks of different albums (`crossfade`: seconds, 0 = off).
public enum Crossfade {
    /// The lengths offered (the core takes anything else to the nearest of them).
    public static let lengths: [Double] = [2, 4, 6, 8, 12]

    /// The length the switch brings back: the one kept, when it is one of those offered, else 6.
    public static func length(kept: Double) -> Double {
        lengths.contains(kept) ? kept : 6
    }
}

// MARK: What the core answers for these screens

/// How much of the library has its loudness measured (`loudness_status`).
public struct LoudnessStatus: Codable, Sendable, Hashable {
    public var analysed = 0
    public var tracks = 0
    /// [done, total] while the background analysis runs.
    public var running: [Int]?
    /// Measured files whose tags could take the result and don't hold it yet.
    public var untagged = 0
    /// [done, total] while the tags are being written.
    public var tagging: [Int]?
    /// [written, failed] of the last run of this session, once it has finished.
    public var tagged: [Int]?

    public init(analysed: Int = 0, tracks: Int = 0, running: [Int]? = nil, untagged: Int = 0, tagging: [Int]? = nil, tagged: [Int]? = nil) {
        self.analysed = analysed
        self.tracks = tracks
        self.running = running
        self.untagged = untagged
        self.tagging = tagging
        self.tagged = tagged
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        analysed = try c.value(.analysed, or: 0)
        tracks = try c.value(.tracks, or: 0)
        running = try c.decodeIfPresent([Int].self, forKey: .running)
        untagged = try c.value(.untagged, or: 0)
        tagging = try c.decodeIfPresent([Int].self, forKey: .tagging)
        tagged = try c.decodeIfPresent([Int].self, forKey: .tagged)
    }

    /// How often it is asked about while the sheet is open: often while something runs.
    public var pollEvery: Duration { running != nil || tagging != nil ? .milliseconds(700) : .seconds(4) }
}

/// An output's EQ binding (`{"mode":"off"}` or `{"mode":"preset","id":...}`).
public struct DeviceEq: Codable, Sendable, Hashable {
    public var mode: String
    public var id: String?

    public init(mode: String, id: String? = nil) {
        self.mode = mode
        self.id = id
    }
}

/// A preset's id and name: all the summaries need of it.
public struct EqPresetName: Codable, Sendable, Hashable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.value(.name, or: "")
    }
}

/// The parts of the EQ state (`eq_state`, api.ts's `EqState`) the processing sheet and the
/// headphone hint need. The equalizer's own screen reads the rest.
public struct EqState: Codable, Sendable, Hashable {
    public var presets: [EqPresetName] = []
    public var activeId: String?
    public var enabled = false
    public var perDevice = false
    /// Each output's binding, by settings key.
    public var devices: [String: DeviceEq] = [:]
    /// The preset each output last played, by settings key.
    public var last: [String: String] = [:]

    public init(presets: [EqPresetName] = [], activeId: String? = nil, enabled: Bool = false, perDevice: Bool = false, devices: [String: DeviceEq] = [:], last: [String: String] = [:]) {
        self.presets = presets
        self.activeId = activeId
        self.enabled = enabled
        self.perDevice = perDevice
        self.devices = devices
        self.last = last
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        presets = try c.value(.presets, or: [])
        activeId = try c.decodeIfPresent(String.self, forKey: .activeId)
        enabled = try c.value(.enabled, or: false)
        perDevice = try c.value(.perDevice, or: false)
        devices = try c.value(.devices, or: [:])
        last = try c.value(.last, or: [:])
    }

    /// The EQ preset that plays on the output with settings key `key` (nil: EQ off there). An
    /// output without a binding plays without, except in an earlier version's state (one EQ
    /// for every output).
    public func presetName(on key: String) -> String? {
        let id: String? = if let b = devices[key] {
            b.mode == "preset" ? b.id : nil
        } else {
            !perDevice && enabled ? activeId : nil
        }
        return presets.first { $0.id == id }?.name
    }
}

/// What `eq_adopt` answers: the state after the adoption (and a signal, which the screens here
/// don't need: the player's poll shows it).
struct EqChanged: Decodable {
    var state: EqState
}

/// The phone remote (`remote_status`): on or off, and where a phone finds it.
public struct RemoteStatus: Codable, Sendable, Hashable {
    public var enabled: Bool
    public var url: String?
    /// The address as a QR code (SVG markup, made by the core).
    public var qr: String?
    public var error: String?

    public init(enabled: Bool, url: String? = nil, qr: String? = nil, error: String? = nil) {
        self.enabled = enabled
        self.url = url
        self.qr = qr
        self.error = error
    }
}

/// What `update_check` answers. The App Store builds (and every native Apple build) say
/// `enabled: false`: the store does the updating, and nothing about updates shows.
public struct UpdateCheck: Codable, Sendable, Hashable {
    public struct Info: Codable, Sendable, Hashable {
        public var version: String
        public var notes: String?
        public var date: String?
    }

    public var enabled: Bool
    public var current: String
    public var update: Info?
}
