import Foundation

// The quality check, the dynamics and the rip check as the commands answer them (api.ts
// QualityReport, Dynamics, RipResult; the engine's quality.rs and ripcheck.rs, the command
// layer's loudness.rs), and the pure parts of quality.ts, QualityDialog.svelte's chart and
// Library.svelte's album page that decide what is said (Android's Quality.kt is the twin).

/// What the check concludes (the engine's `Verdict`): its kind, and for "padded" the bits the
/// file really holds.
public struct QualityVerdict: Codable, Sendable, Hashable {
    /// "genuine" | "upsampled" | "fromLossy" | "padded" | "lossy" | "dsd" | "inconclusive"
    public var kind: String
    public var bits: Int?

    public init(kind: String, bits: Int? = nil) {
        self.kind = kind
        self.bits = bits
    }
}

/// What the quality check found in one file (`quality_check`, `quality_cached`).
public struct QualityReport: Codable, Sendable, Hashable {
    public var verdict: QualityVerdict
    public var sampleRate: Int
    /// Bit depth the file declares, and the one its samples use (24-bit files only).
    public var bits: Int?
    public var effectiveBits: Int?
    /// Where the music ends, Hz; nil: it reaches the top of the file's range.
    public var cutoffHz: Double?
    /// The music stops at a wall there (rather than fading out).
    public var wall: Bool
    /// The average spectrum in dB, evenly from 0 Hz to half the sample rate.
    public var spectrum: [Double]
    /// The highest sample level, dBFS.
    public var peakDb: Double
    /// Places where the signal stays at full scale for 3 samples or more.
    public var clipped: Int
    /// Seconds of audio that went into the spectrum (silence left out).
    public var analysedSecs: Double

    public init(
        verdict: QualityVerdict, sampleRate: Int, bits: Int? = nil, effectiveBits: Int? = nil, cutoffHz: Double? = nil,
        wall: Bool = false, spectrum: [Double] = [], peakDb: Double = 0, clipped: Int = 0, analysedSecs: Double = 0
    ) {
        self.verdict = verdict
        self.sampleRate = sampleRate
        self.bits = bits
        self.effectiveBits = effectiveBits
        self.cutoffHz = cutoffHz
        self.wall = wall
        self.spectrum = spectrum
        self.peakDb = peakDb
        self.clipped = clipped
        self.analysedSecs = analysedSecs
    }
}

/// What was measured of the dynamics of a track, or of an album as a whole.
public struct Dynamics: Codable, Sendable, Hashable {
    /// The DR figure, not rounded: how far the peaks stand above the loudest passages.
    public var dr: Double?
    /// Loudness range (LRA), LU.
    public var lra: Double?
    /// Integrated loudness, LUFS.
    public var lufs: Double?
    /// True peak, dBFS.
    public var peakDb: Double?

    public init(dr: Double? = nil, lra: Double? = nil, lufs: Double? = nil, peakDb: Double? = nil) {
        self.dr = dr
        self.lra = lra
        self.lufs = lufs
        self.peakDb = peakDb
    }
}

/// `dynamics`' answer: the figures by track path and by album id, or nothing new since `rev`.
public struct DynamicsUpdate: Codable, Sendable, Hashable {
    /// Moves whenever something new was measured.
    public var rev: Int64
    public var tracks: [String: Dynamics]?
    /// The albums measured whole: their DR (the mean of their tracks') and loudness range.
    public var albums: [String: Dynamics]?

    public init(rev: Int64, tracks: [String: Dynamics]? = nil, albums: [String: Dynamics]? = nil) {
        self.rev = rev
        self.tracks = tracks
        self.albums = albums
    }
}

/// What checking a CD rip against other people's rips came to (`rip_check`, `rip_cached`).
public struct RipResult: Codable, Sendable, Hashable {
    /// "checked" | "unfit"
    public var kind: String
    /// checked: "verified" | "partly" | "different" | "unknown"
    public var status: String?
    /// Rips in the database with this very audio.
    public var matching: Int
    /// Rips of this disc in the database, whatever their audio.
    public var known: Int
    /// The shift in samples at which it matched (another pressing when not 0).
    public var offset: Int64
    /// When partly: per track, the same as in the database (nil: can't tell).
    public var tracks: [Bool?]
    public var checkedAt: Int64
    /// unfit: "format" | "frames" | "length"
    public var why: String?

    public init(kind: String, status: String? = nil, matching: Int = 0, known: Int = 0, offset: Int64 = 0, tracks: [Bool?] = [], checkedAt: Int64 = 0, why: String? = nil) {
        self.kind = kind
        self.status = status
        self.matching = matching
        self.known = known
        self.offset = offset
        self.tracks = tracks
        self.checkedAt = checkedAt
        self.why = why
    }

    enum CodingKeys: String, CodingKey { case kind, status, matching, known, offset, tracks, checkedAt, why }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        matching = try c.decodeIfPresent(Int.self, forKey: .matching) ?? 0
        known = try c.decodeIfPresent(Int.self, forKey: .known) ?? 0
        offset = try c.decodeIfPresent(Int64.self, forKey: .offset) ?? 0
        tracks = try c.decodeIfPresent([Bool?].self, forKey: .tracks) ?? []
        checkedAt = try c.decodeIfPresent(Int64.self, forKey: .checkedAt) ?? 0
        why = try c.decodeIfPresent(String.self, forKey: .why)
    }
}

// MARK: The verdicts

/// Verdicts that say the file is less than it claims (quality.ts `SUSPECT`).
public let suspectVerdicts: Set<String> = ["upsampled", "fromLossy", "padded"]

/// How a verdict's badge looks: suspect in alarm, genuine as a tick, the rest quiet.
public enum BadgeTone: Sendable {
    case suspect, ok, open

    public init(_ kind: String) {
        self = suspectVerdicts.contains(kind) ? .suspect : kind == "genuine" ? .ok : .open
    }
}

/// A sentence to say: its key and its figures, in kHz (formatted with one decimal at most,
/// quality.ts's `khz`).
public struct Words: Sendable, Hashable {
    public var key: String
    public var khz: [String: Double]

    public init(_ key: String, _ khz: [String: Double] = [:]) {
        self.key = key
        self.khz = khz
    }
}

/// One or two sentences on what the check found (quality.ts `verdictDetail`).
public func verdictDetail(_ r: QualityReport) -> Words {
    let cut = r.cutoffHz.map { ["khz": $0 / 1000] } ?? [:]
    switch r.verdict.kind {
    case "genuine":
        guard let hz = r.cutoffHz else { return Words("q.d.genuineFull") }
        return Words(hz > 22_500 ? "q.d.genuineHigh" : "q.d.genuineFade", cut)
    case "upsampled":
        // No wall: what gave it away is the music's mirror image above the old file's limit.
        if !r.wall, let hz = r.cutoffHz {
            return Words("q.d.mirror", ["khz": hz / 1000, "rate": Double(r.sampleRate) / 1000, "from": hz * 2 / 1000])
        }
        return Words("q.d.upsampled", cut.merging(["rate": Double(r.sampleRate) / 1000]) { a, _ in a })
    case "fromLossy": return Words("q.d.fromLossy", cut)
    case "padded": return Words("q.d.padded")
    case "lossy": return Words("q.d.lossy")
    case "dsd": return Words("q.d.dsd")
    default:
        if r.analysedSecs < 3 { return Words("q.d.short") }
        return Words(r.wall ? "q.d.wallAmbiguous" : "q.d.gradualLow", cut)
    }
}

/// The album's verdicts, most common first, with their counts (Library.svelte's
/// `qualitySummary`; equal counts keep the order they were first met in).
public func verdictCounts(_ reports: [QualityReport]) -> [(kind: String, count: Int)] {
    var order: [String] = []
    var counts: [String: Int] = [:]
    for r in reports {
        if counts[r.verdict.kind] == nil { order.append(r.verdict.kind) }
        counts[r.verdict.kind, default: 0] += 1
    }
    return order.enumerated()
        .sorted { a, b in counts[a.element]! != counts[b.element]! ? counts[a.element]! > counts[b.element]! : a.offset < b.offset }
        .map { ($0.element, counts[$0.element]!) }
}

/// Every track of the album checked and measured: "Check quality" isn't offered any more (an
/// album checked before the dynamics were measured still owes those).
public func albumChecked(_ paths: [String], quality: [String: QualityReport], dynamics: [String: Dynamics]) -> Bool {
    !paths.isEmpty && paths.allSatisfy { quality[$0] != nil && dynamics[$0] != nil }
}

// MARK: The rip check

/// What a CD holds: 16 bits, 44.1 kHz, stereo, and not a lossy copy of it (Library.svelte's
/// `ripFit`): the albums the rip check is offered for.
public func ripFit(_ tracks: [LibTrack]) -> Bool {
    !tracks.isEmpty && tracks.allSatisfy { $0.lossless && $0.bits == 16 && $0.sampleRate == 44_100 && $0.channels == 2 }
}

/// "Verify the rip" is offered: nothing known yet, or the database didn't have the disc (and
/// may by now).
public func ripOffer(fit: Bool, _ rip: RipResult?) -> Bool {
    fit && (rip == nil || (rip?.kind == "checked" && rip?.status == "unknown"))
}

/// The database's rips disagree with track `i` (its badge).
public func ripMiss(_ rip: RipResult?, _ i: Int) -> Bool {
    guard let rip, rip.kind == "checked", rip.status == "partly", rip.tracks.indices.contains(i) else { return false }
    return rip.tracks[i] == false
}

/// The answer says something is wrong with the rip (the line in alarm).
public func ripBad(_ rip: RipResult?) -> Bool {
    rip?.kind == "checked" && (rip?.status == "partly" || rip?.status == "different")
}

/// The track numbers (else places, counted from 1) of the tracks that differ.
public func ripBadTracks(_ rip: RipResult, numbers: [Int?]) -> [Int] {
    rip.tracks.enumerated().compactMap { i, ok in
        ok == false ? ((numbers.indices.contains(i) ? numbers[i] : nil) ?? i + 1) : nil
    }
}

// MARK: The spectrum chart

/// QualityDialog.svelte's chart for a chart `width` wide (points): its height, the plot's place,
/// 120 dB under the loudest point on 10 dB lines, the ticks, the CD's limit where the file claims
/// to go beyond it, and the cutoff where the music stops at a wall or an upsampled file's mirror
/// image begins.
public struct SpectrumChart: Sendable {
    public let report: QualityReport
    public let width: Double
    public let height: Double
    public let padL = 38.0, padR = 10.0, padT = 10.0, padB = 24.0
    public let nyquist: Double
    public let top: Double
    public var bottom: Double { top - 120 }
    public var plotWidth: Double { width - padL - padR }
    public var plotHeight: Double { height - padT - padB }

    public static let cdHz = 22_050.0

    public init(width: Double, report: QualityReport) {
        self.report = report
        self.width = max(280, width)
        height = (min(210, max(160, self.width * 0.4))).rounded()
        nyquist = Double(report.sampleRate) / 2
        top = (max(-200, report.spectrum.max() ?? -200) / 10).rounded(.up) * 10
    }

    public func x(_ hz: Double) -> Double { padL + hz / nyquist * plotWidth }
    public func y(_ db: Double) -> Double { padT + (top - max(bottom, min(top, db))) / (top - bottom) * plotHeight }

    /// The trace: each band at its middle.
    public var points: [(x: Double, y: Double)] {
        let n = Double(report.spectrum.count)
        return report.spectrum.enumerated().map { i, d in (x((Double(i) + 0.5) / n * nyquist), y(d)) }
    }

    /// About one label per 60 points.
    public var xStep: Double {
        [2_000.0, 5_000, 10_000, 20_000, 50_000].first { nyquist / $0 * 60 <= plotWidth } ?? 50_000
    }

    public var xTicks: [Double] { (0...Int((nyquist / xStep).rounded(.down))).map { Double($0) * xStep } }
    public var yTicks: [Double] { (0..<5).map { top - Double($0) * 30 } }

    public var suspect: Bool { suspectVerdicts.contains(report.verdict.kind) }
    public var showsCd: Bool { nyquist > 24_000 }
    public var cutoff: Double? {
        report.cutoffHz.flatMap { report.wall || report.verdict.kind == "upsampled" ? $0 : nil }
    }
}

// MARK: In words

extension Strings {
    /// A frequency in kHz with one decimal at most ("22.1", "22,1").
    public func kiloHertz(_ khz: Double) -> String { num(khz, maxFraction: 1) }

    public func verdictLabel(_ kind: String) -> String { t("q.v.\(kind)") }

    /// The sentence `verdictDetail` picked, its figures filled in.
    public func verdictText(_ r: QualityReport) -> String {
        let w = verdictDetail(r)
        return t(w.key, w.khz.mapValues { Optional(kiloHertz($0)) })
    }

    /// "Upsampled (11), Looks genuine (1)": counts only when there is more than one kind.
    public func qualitySummary(_ reports: [QualityReport]) -> String {
        let counts = verdictCounts(reports)
        return list(counts.map { counts.count > 1 ? "\(verdictLabel($0.kind)) (\(num($0.count)))" : verdictLabel($0.kind) })
    }

    /// "DR 9, loudness range 7 LU": an album's figures in one line (empty: none measured).
    public func dynamicsLine(_ d: Dynamics?) -> String {
        guard let d else { return "" }
        return list(d.dr.map { t("dyn.dr", ["n": num(Int($0.rounded()))]) }, d.lra.map { t("dyn.lra", ["n": num(Int($0.rounded()))]) })
    }

    /// A track's DR figure as the column shows it: rounded, a dash when not measured.
    public func drFigure(_ d: Dynamics?) -> String {
        d?.dr.map { num(Int($0.rounded())) } ?? "–"
    }

    /// The rip check's verdict in a sentence, to follow "Rip:" (Library.svelte's `ripText`).
    /// `numbers`: the album's track numbers, in disc order.
    public func ripText(_ rip: RipResult, numbers: [Int?]) -> String {
        if rip.kind == "unfit" { return t("rip.unfit.\(rip.why ?? "format")") }
        switch rip.status {
        case "verified":
            return sentences(tn("rip.verified", Double(rip.matching)), rip.offset != 0 ? t("rip.pressing", ["n": num(Int(abs(rip.offset)))]) : nil)
        case "partly":
            let bad = ripBadTracks(rip, numbers: numbers).map { num($0) }
            return tn("rip.partly", Double(bad.count), ["tracks": list(bad)])
        case "different":
            return tn("rip.different", Double(rip.known))
        default:
            return t("rip.unknown")
        }
    }

    /// A number with at most `digits` significant digits ("4.7", "0.39", "12"): the web's
    /// `maximumSignificantDigits`.
    public func significant(_ n: Double, digits: Int) -> String {
        guard n != 0, n.isFinite else { return num(0) }
        let magnitude = Int(log10(abs(n)).rounded(.down))
        let decimals = max(0, digits - 1 - magnitude)
        let scale = pow(10, Double(digits - 1 - magnitude))
        return num((n * scale).rounded() / scale, maxFraction: decimals)
    }
}
