import Foundation

// The blind test (ABX): what the commands answer (api.ts AbxPrepared, AbxResult; the command
// layer's abx.rs, the engine's abx.rs), what is asked for (abx.svelte.ts), and the pure parts of
// AbxDialog.svelte: the dialog's state as the answers come in, and the notes on what was done to
// make the two comparable (Android's Abx.kt is the twin).

/// A long filter a side was upsampled with (filter against filter).
public struct AbxFilter: Codable, Sendable, Hashable {
    public var kind: String
    public var taps: Int

    public init(kind: String, taps: Int) {
        self.kind = kind
        self.taps = taps
    }
}

/// One side of a blind test, as it was found and as it plays.
public struct AbxSide: Codable, Sendable, Hashable {
    public var rate: Int
    public var bits: Int?
    /// Brought to the other one's sample rate for the test.
    public var resampled: Bool
    /// Turned down by this much to match the other (0 or negative), dB.
    public var gainDb: Double
    /// Filter against filter: the long filter it was upsampled with (nil: the standard one).
    public var filter: AbxFilter?

    public init(rate: Int, bits: Int? = nil, resampled: Bool = false, gainDb: Double = 0, filter: AbxFilter? = nil) {
        self.rate = rate
        self.bits = bits
        self.resampled = resampled
        self.gainDb = gainDb
        self.filter = filter
    }
}

/// What was done to make the two comparable.
public struct AbxPrepared: Codable, Sendable, Hashable {
    /// The rate both play at.
    public var rate: Int
    public var a: AbxSide
    public var b: AbxSide
    /// How much later B's music started than A's (ms, negative: earlier); already cut away.
    public var offsetMs: Double
    /// 1: the same waveform; near 0: different music.
    public var likeness: Double
    public var seconds: Double
    /// The music is longer than what is compared.
    public var shortened: Bool
    /// Sample for sample the same: nothing to hear.
    public var identical: Bool

    public init(rate: Int, a: AbxSide, b: AbxSide, offsetMs: Double = 0, likeness: Double = 1, seconds: Double, shortened: Bool = false, identical: Bool = false) {
        self.rate = rate
        self.a = a
        self.b = b
        self.offsetMs = offsetMs
        self.likeness = likeness
        self.seconds = seconds
        self.shortened = shortened
        self.identical = identical
    }
}

/// One answered trial, told only when the test is over.
public struct AbxTrial: Codable, Sendable, Hashable {
    public var xIsA: Bool
    public var saidA: Bool

    public init(xIsA: Bool, saidA: Bool) {
        self.xIsA = xIsA
        self.saidA = saidA
    }

    public var right: Bool { xIsA == saidA }
}

public struct AbxResult: Codable, Sendable, Hashable {
    public var correct: Int
    public var total: Int
    /// The chance of doing at least this well by guessing.
    public var p: Double
    public var trials: [AbxTrial]

    public init(correct: Int, total: Int, p: Double, trials: [AbxTrial]) {
        self.correct = correct
        self.total = total
        self.p = p
        self.trials = trials
    }

    /// By convention: below one chance in twenty, a difference is very likely heard.
    public var heard: Bool { p < 0.05 }
}

/// `abx_start`'s answer.
public struct AbxInfo: Codable, Sendable, Hashable {
    public var prepared: AbxPrepared
    public var trials: Int

    public init(prepared: AbxPrepared, trials: Int) {
        self.prepared = prepared
        self.trials = trials
    }
}

/// `abx_answer`'s answer: how many trials are done, and the result with the last one.
public struct AbxProgress: Codable, Sendable, Hashable {
    public var done: Int
    public var total: Int
    public var result: AbxResult?

    public init(done: Int, total: Int, result: AbxResult? = nil) {
        self.done = done
        self.total = total
        self.result = result
    }
}

/// The three keys of the test.
public enum AbxWhich: String, Codable, Sendable, CaseIterable {
    case a, b, x

    public var letter: String { rawValue.uppercased() }
}

/// The chance of getting at least `correct` of `total` right by guessing (each trial a coin
/// toss): the engine's `p_value`, for tests and the stand-in.
public func abxPValue(correct: Int, total: Int) -> Double {
    guard total > 0 else { return 1 }
    let k0 = min(max(correct, 0), total)
    var term = pow(0.5, Double(total))
    var sum = k0 == 0 ? term : 0
    for k in stride(from: 1, through: total, by: 1) {
        term *= Double(total - k + 1) / Double(k)
        if k >= k0 { sum += term }
    }
    return min(1, sum)
}

/// A blind test asked for (abx.svelte.ts's `AbxRequest`): what is compared, on which file.
public struct AbxRequest: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        /// Two files of the same music (`a` against `b`): from the quality report, on the Mac
        /// (a phone's file picker hands out copies).
        case files
        /// The file as it is (A) against it through the processing that is on (B).
        case processing
        /// The playing track upsampled to the DAC's rate with the standard filter (A) and with
        /// the long filter playing it (B).
        case filters
    }

    public var kind: Kind
    /// The file A is (and B, but for `files`).
    public var a: String
    /// `files`: the other file.
    public var b: String?
    /// The music's title, under the dialog's.
    public var title: String
    /// `files`: what to call each side ("Hurt.flac (FLAC 24/96)", "Hurt.flac").
    public var aName: String?
    public var bName: String?

    public init(kind: Kind, a: String, b: String? = nil, title: String, aName: String? = nil, bName: String? = nil) {
        self.kind = kind
        self.a = a
        self.b = b
        self.title = title
        self.aName = aName
        self.bName = bName
    }

    public var id: String { "\(kind.rawValue)|\(a)|\(b ?? "")" }
}

/// The trial counts offered before the first answer.
public let abxTrialCounts = [8, 12, 16, 24]

/// Only files can be tested: not a streaming track (Enhancers.svelte's checks).
public func abxFile(_ path: String?) -> Bool {
    guard let path, !path.isEmpty else { return false }
    return !path.hasPrefix("qobuz:") && !path.hasPrefix("tidal:")
}

/// "Blind test: do I hear it?" is offered: a file plays, and processing that reshapes the sound
/// is on (an equalizer, convolution, crossfeed).
public func canTestProcessing(path: String?, eqName: String?, settings: DspSettings) -> Bool {
    abxFile(path) && (eqName != nil || settings.convolution != nil || settings.crossfeed != nil)
}

/// "Compare with the standard filter, blind": a long filter plays this track, and no DSD output
/// runs (the test plays PCM: it wouldn't be what is heard).
public func canTestFilter(path: String?, signal: Signal?) -> Bool {
    abxFile(path) && signal?.upsampleFilter != nil && signal?.dsdOut == nil
}

/// The dialog's state (AbxDialog.svelte's `$state`s), changed only by the steps below: the two
/// prepared, a key pressed, an answer, "Test again", a new trial count, a failure.
public struct AbxView: Sendable, Hashable {
    public var prepared: AbxPrepared?
    public var error: EngineError?
    public var total = 16
    public var done = 0
    public var result: AbxResult?
    public var listening = AbxWhich.a
    public var paused = false
    /// A switch or an answer is on its way to the player.
    public var busy = false
    /// (Debug builds, for checks on digital silence: two identical sides are tested anyway.)
    public var forceReady = false

    public init() {}

    /// The two are prepared and differ: the keys work.
    public var ready: Bool { prepared != nil && (!(prepared?.identical ?? true) || forceReady) && error == nil }
    /// The trial count can change only before the first answer.
    public var choosesTrials: Bool { done == 0 && result == nil }

    public func preparedWith(_ info: AbxInfo) -> AbxView {
        var v = self
        v.prepared = info.prepared
        v.total = info.trials
        return v
    }

    public func failed(_ e: EngineError) -> AbxView {
        var v = self
        v.error = e
        v.busy = false
        return v
    }

    /// A key pressed: nil when it does nothing now.
    public func listen(_ which: AbxWhich) -> AbxView? {
        guard ready, !busy else { return nil }
        var v = self
        v.listening = which
        v.busy = true
        return v
    }

    public func listened() -> AbxView {
        var v = self
        v.paused = false
        v.busy = false
        return v
    }

    /// An answer given: nil when it does nothing now (not ready, busy, or the test is over).
    public func answer() -> AbxView? {
        guard ready, !busy, result == nil else { return nil }
        var v = self
        v.busy = true
        return v
    }

    public func answered(_ p: AbxProgress) -> AbxView {
        var v = self
        v.done = p.done
        v.result = p.result
        v.busy = false
        return v
    }

    public func again() -> AbxView {
        var v = self
        v.result = nil
        v.done = 0
        v.listening = .a
        return v
    }
}

/// A note on what was done to make the two comparable: its key and its figures (`time`: a
/// length in seconds, `filter`: the long filter, named by the caller).
public struct AbxNote: Sendable, Hashable {
    public var key: String
    public var numbers: [String: Double]
    public var texts: [String: String]
    public var filter: AbxFilter?
    public var time: Double?

    public init(_ key: String, numbers: [String: Double] = [:], texts: [String: String] = [:], filter: AbxFilter? = nil, time: Double? = nil) {
        self.key = key
        self.numbers = numbers
        self.texts = texts
        self.filter = filter
        self.time = time
    }
}

/// The notes in the order they matter to a listener (AbxDialog.svelte's `notes`).
public func abxNotes(_ kind: AbxRequest.Kind, _ p: AbxPrepared) -> [AbxNote] {
    var out: [AbxNote] = []
    if kind == .filters {
        // The same track at the same rate, lined up and equally loud by construction: what
        // differs is the filter, and any gain is the same on both.
        out.append(AbxNote("abx.n.filters", numbers: ["from": Double(p.a.rate) / 1000, "to": Double(p.rate) / 1000], filter: p.b.filter))
        if p.a.gainDb < -0.01 { out.append(AbxNote("abx.n.filtersGain", numbers: ["db": -p.a.gainDb])) }
        if p.shortened { out.append(AbxNote("abx.n.short", time: p.seconds)) }
        out.append(AbxNote("abx.n.fade"))
        return out
    }
    if kind == .processing { out.append(AbxNote("abx.n.processing")) }
    if p.a.resampled || p.b.resampled {
        let side = p.a.resampled ? p.a : p.b
        out.append(AbxNote("abx.n.rate", numbers: ["rate": Double(p.rate) / 1000, "from": Double(side.rate) / 1000], texts: ["which": p.a.resampled ? "A" : "B"]))
    }
    if kind == .processing {
        out.append(p.a.gainDb < -0.01 ? AbxNote("abx.n.both", numbers: ["db": -p.a.gainDb]) : AbxNote("abx.n.matched"))
    } else {
        if p.a.gainDb < -0.01 {
            out.append(AbxNote("abx.n.gain", numbers: ["db": -p.a.gainDb], texts: ["which": "A"]))
        } else if p.b.gainDb < -0.01 {
            out.append(AbxNote("abx.n.gain", numbers: ["db": -p.b.gainDb], texts: ["which": "B"]))
        } else {
            out.append(AbxNote("abx.n.level"))
        }
        if abs(p.offsetMs) >= 1 {
            out.append(AbxNote("abx.n.offset", numbers: ["ms": abs(p.offsetMs).rounded()], texts: ["which": p.offsetMs > 0 ? "B" : "A"]))
        }
    }
    if p.shortened { out.append(AbxNote("abx.n.short", time: p.seconds)) }
    out.append(AbxNote("abx.n.fade"))
    return out
}

/// What a blind test interrupted: it plays on from there when the test is closed
/// (+page.svelte's `interrupted`).
public struct Interrupted: Sendable, Hashable {
    public var path: String
    public var index: Int
    public var position: Double
    public var paused: Bool

    public init(path: String, index: Int, position: Double, paused: Bool) {
        self.path = path
        self.index = index
        self.position = position
        self.paused = paused
    }
}

/// Whether to play `was` again once the test is closed: it was there, the queue still holds its
/// track at its place, and nothing else has started meanwhile (+page.svelte's `endAbx`).
public func resumeAfterAbx(_ was: Interrupted?, queue: [String], active: Bool) -> Bool {
    guard let was, queue.indices.contains(was.index) else { return false }
    return queue[was.index] == was.path && !active
}

extension Strings {
    /// A side's filter by its names in the processing sheet: "Linear phase, 1M"; the standard
    /// one for none.
    public func abxFilterName(_ f: AbxFilter?) -> String {
        guard let f else { return t("enh.filter.standard") }
        let name = t("enh.filter.\(f.kind)")
        if f.kind == "apodizing" { return name }
        let length = f.taps == 65536 || f.taps == 1_048_576 ? t("enh.len.\(f.taps)") : num(f.taps)
        return "\(name), \(length)"
    }

    /// A note in words. (A name that ends with an abbreviation's dot, "1 Mio.", ends the
    /// sentence with that dot, not a second one.)
    public func abxNoteText(_ n: AbxNote) -> String {
        var params: [String: String?] = n.texts.mapValues { Optional($0) }
        for (k, v) in n.numbers { params[k] = num(v, maxFraction: k == "ms" ? 0 : 1) }
        if let time = n.time { params["time"] = Format.clock(time) }
        guard n.key == "abx.n.filters" else { return t(n.key, params) }
        let filter = abxFilterName(n.filter)
        params["filter"] = filter
        let text = t(n.key, params)
        return filter.hasSuffix(".") ? text.replacingOccurrences(of: "\(filter).", with: filter) : text
    }

    /// The chance of guessing this well, in percent at two significant digits.
    public func abxChance(_ p: Double) -> String {
        t("abx.chance", ["percent": significant(p * 100, digits: 2)])
    }
}
