import Foundation

// The equalizer's response, computed here so the curve follows a dragged band at frame rate:
// eqmath.ts in Swift, which mirrors crates/engine/src/dsp/eq.rs (RBJ cookbook biquads,
// Butterworth cascades for the passes, the curve's log-frequency interpolation, the automatic
// preamp, the balance). The tests check it against numbers the engine itself computed
// (Tests/BitSpringModelTests/Resources/eq-reference.json). Pure functions, any thread.

/// One second-order section, normalised (a0 = 1). First-order sections have b2 = a2 = 0.
public struct Biquad: Sendable, Hashable {
    public var b0, b1, b2, a1, a2: Double

    static func norm(_ b0: Double, _ b1: Double, _ b2: Double, _ a0: Double, _ a1: Double, _ a2: Double) -> Biquad {
        Biquad(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    /// The RBJ cookbook biquad of `kind` at `freq` (below Nyquist).
    static func rbj(_ kind: FilterKind, _ freq: Double, _ gainDb: Double, _ q: Double, _ fs: Double) -> Biquad {
        let a = pow(10, gainDb / 40)
        let w0 = 2 * Double.pi * freq / fs
        let sn = sin(w0), cs = cos(w0)
        let alpha = sn / (2 * q)
        switch kind {
        case .peak:
            return norm(1 + alpha * a, -2 * cs, 1 - alpha * a, 1 + alpha / a, -2 * cs, 1 - alpha / a)
        case .lowShelf:
            let s = 2 * a.squareRoot() * alpha
            return norm(a * ((a + 1) - (a - 1) * cs + s), 2 * a * ((a - 1) - (a + 1) * cs), a * ((a + 1) - (a - 1) * cs - s), (a + 1) + (a - 1) * cs + s, -2 * ((a - 1) + (a + 1) * cs), (a + 1) + (a - 1) * cs - s)
        case .highShelf:
            let s = 2 * a.squareRoot() * alpha
            return norm(a * ((a + 1) + (a - 1) * cs + s), -2 * a * ((a - 1) + (a + 1) * cs), a * ((a + 1) + (a - 1) * cs - s), (a + 1) - (a - 1) * cs + s, 2 * ((a - 1) - (a + 1) * cs), (a + 1) - (a - 1) * cs - s)
        case .lowPass:
            return norm((1 - cs) / 2, 1 - cs, (1 - cs) / 2, 1 + alpha, -2 * cs, 1 - alpha)
        case .highPass:
            return norm((1 + cs) / 2, -(1 + cs), (1 + cs) / 2, 1 + alpha, -2 * cs, 1 - alpha)
        case .bandPass:
            return norm(alpha, 0, -alpha, 1 + alpha, -2 * cs, 1 - alpha)
        case .notch:
            return norm(1, -2 * cs, 1, 1 + alpha, -2 * cs, 1 - alpha)
        case .allPass:
            return norm(1 - alpha, -2 * cs, 1 + alpha, 1 + alpha, -2 * cs, 1 - alpha)
        }
    }

    /// A first-order (6 dB/oct) low- or high-pass, by the bilinear transform with prewarping.
    static func firstOrder(high: Bool, _ freq: Double, _ fs: Double) -> Biquad {
        let k = tan(Double.pi * freq / fs)
        let a0 = k + 1
        let a1 = (k - 1) / a0
        return high ? Biquad(b0: 1 / a0, b1: -1 / a0, b2: 0, a1: a1, a2: 0) : Biquad(b0: k / a0, b1: k / a0, b2: 0, a1: a1, a2: 0)
    }

    /// |H(e^jw)| in dB.
    public func magnitudeDb(_ w: Double) -> Double {
        magnitudeDb(Trig(w))
    }

    /// The same with the cosines and sines worked out once for many sections.
    func magnitudeDb(_ t: Trig) -> Double {
        let nr = b0 + b1 * t.c1 + b2 * t.c2
        let ni = -(b1 * t.s1 + b2 * t.s2)
        let dr = 1 + a1 * t.c1 + a2 * t.c2
        let di = -(a1 * t.s1 + a2 * t.s2)
        return 10 * log10(max(1e-30, (nr * nr + ni * ni) / (dr * dr + di * di)))
    }
}

/// cos w, sin w, cos 2w, sin 2w for one frequency: shared by every section evaluated there.
struct Trig: Sendable {
    let c1, s1, c2, s2: Double

    init(_ w: Double) {
        c1 = cos(w)
        s1 = sin(w)
        c2 = cos(2 * w)
        s2 = sin(2 * w)
    }
}

/// Lowest and highest gains designed for: beyond this a filter is a mistake, not a setting.
let eqGainLimit = 30.0

public enum EqMath {
    /// The rate the curve is drawn at (EqCurve.svelte's `FS`).
    public static let drawRate = 48000.0

    /// The sections that realise `b` at `fs` (none when the band does nothing at this rate).
    public static func sections(_ b: EqBand, _ fs: Double) -> [Biquad] {
        guard b.enabled else { return [] }
        let limit = fs * 0.49
        let q = min(50, max(0.05, b.q))
        let gain = min(eqGainLimit, max(-eqGainLimit, b.gain))
        let f = b.freq
        // Above Nyquist these do nothing to anything that can play.
        if [.peak, .notch, .allPass, .lowPass].contains(b.kind) && f >= limit { return [] }
        if b.kind == .bandPass && f >= limit { return [.rbj(.bandPass, limit, 0, q, fs)] }
        if b.kind == .highShelf && f >= fs / 2 { return [] }
        if b.kind.hasGain && gain == 0 { return [] }
        if b.kind.hasSlope {
            let high = b.kind == .highPass
            let fc = min(f, limit)
            let order = min(48, max(6, b.slope)) / 6
            if order == 2 { return [.rbj(b.kind, fc, 0, q, fs)] }
            var out: [Biquad] = []
            if order % 2 == 1 { out.append(.firstOrder(high: high, fc, fs)) }
            // Butterworth pole pairs.
            for k in stride(from: 1, through: order / 2, by: 1) {
                let theta = order % 2 == 0 ? Double(2 * k - 1) * .pi / Double(2 * order) : Double(k) * .pi / Double(order)
                out.append(.rbj(b.kind, fc, 0, 1 / (2 * cos(theta)), fs))
            }
            return out
        }
        return [.rbj(b.kind, min(f, limit), gain, q, fs)]
    }

    /// The free-form curve's gain at `f` (0 with no curve), interpolated on log frequency.
    public static func curveDb(_ p: EqPreset, _ f: Double) -> Double {
        let c = p.curve
        guard let first = c.first, let last = c.last else { return 0 }
        if f <= first.hz { return first.db }
        if f >= last.hz { return last.db }
        var i = 1
        while c[i].hz <= f { i += 1 }
        let (a, b) = (c[i - 1], c[i])
        return a.db + (b.db - a.db) * log(f / a.hz) / log(b.hz / a.hz)
    }

    /// One band's response alone (dB), on or off.
    public static func bandDb(_ b: EqBand, _ f: Double, _ fs: Double) -> Double {
        var on = b
        on.enabled = true
        let t = Trig(2 * .pi * f / fs)
        return sections(on, fs).reduce(0) { $0 + $1.magnitudeDb(t) }
    }

    /// The highest boost of the shape over the audible range, either channel (0 or more).
    public static func maxBoostDb(_ p: EqPreset, _ fs: Double = drawRate) -> Double {
        let top = min(fs / 2, 22000)
        var freqs = (0...480).map { 10 * pow(top / 10, Double($0) / 480) }
        freqs += p.bands.filter { $0.enabled && $0.freq < top }.map(\.freq)
        freqs += p.curve.map(\.hz).filter { $0 < top }
        let d = EqDesign(p, fs)
        let channels = p.bands.contains { $0.channels != .both } ? 2 : 1
        var most = 0.0
        for ch in 0..<channels {
            for f in freqs { most = max(most, d.shape(f, ch)) }
        }
        return most
    }

    /// The preamp in effect (dB): the one set, or the automatic one.
    public static func effectivePreamp(_ p: EqPreset, _ fs: Double = drawRate) -> Double {
        p.autoPreamp ? -maxBoostDb(p, fs) : p.preamp
    }

    /// Channel `ch`'s gain from the preamp and the balance (dB).
    public static func channelGainDb(_ p: EqPreset, _ ch: Int, _ fs: Double = drawRate) -> Double {
        channelGainDb(p, ch, preamp: effectivePreamp(p, fs))
    }

    /// The same with the preamp in effect worked out already (drawing needs it once).
    public static func channelGainDb(_ p: EqPreset, _ ch: Int, preamp: Double) -> Double {
        ch == 0 ? preamp - max(0, p.balance) : preamp - max(0, -p.balance)
    }

    /// The whole response of channel `ch` at `f` (dB): what plays.
    public static func responseDb(_ p: EqPreset, _ f: Double, _ ch: Int, _ fs: Double = drawRate) -> Double {
        channelGainDb(p, ch, fs) + EqDesign(p, fs).shape(f, ch)
    }

    /// Left and right differ (bands for one channel, or the balance).
    public static func isSplit(_ p: EqPreset) -> Bool {
        p.balance != 0 || p.bands.contains { $0.enabled && $0.channels != .both }
    }

    /// `n` frequencies from `lo` to `hi`, evenly spaced on a log scale.
    public static func logspace(_ lo: Double, _ hi: Double, _ n: Int) -> [Double] {
        (0..<n).map { lo * pow(hi / lo, Double($0) / Double(n - 1)) }
    }

    /// The preamp would let the curve go past full scale (the web's `clips`).
    public static func clips(_ p: EqPreset) -> Bool {
        !p.autoPreamp && maxBoostDb(p) + p.preamp > 0.05
    }
}

/// A preset's sections per channel, designed once for drawing many points.
public struct EqDesign: Sendable {
    let preset: EqPreset
    let fs: Double
    let perChannel: [[Biquad]]

    public init(_ p: EqPreset, _ fs: Double = EqMath.drawRate) {
        preset = p
        self.fs = fs
        perChannel = (0..<2).map { ch in
            p.bands.filter { $0.enabled && $0.channels.covers(ch) }.flatMap { EqMath.sections($0, fs) }
        }
    }

    /// The bands' and curve's gain at `f` for channel `ch` (no preamp or balance).
    public func shape(_ f: Double, _ ch: Int) -> Double {
        shape(f, ch, Trig(2 * .pi * f / fs))
    }

    func shape(_ f: Double, _ ch: Int, _ t: Trig) -> Double {
        var db = EqMath.curveDb(preset, f)
        for s in perChannel[ch] { db += s.magnitudeDb(t) }
        return db
    }
}

// MARK: The editor's rules (Equalizer.svelte and EqCurve.svelte; Android's core/EqEdit.kt)

extension EqMath {
    /// The curve's frequency span.
    public static let lo = 20.0
    public static let hi = 20000.0

    /// The vertical lines (every 10, 100, 1000 Hz ...) and the ones drawn stronger.
    public static let gridHz: [Double] = [20, 30, 40, 50, 60, 70, 80, 90, 100, 200, 300, 400, 500, 600, 700, 800, 900, 1000, 2000, 3000, 4000, 5000, 6000, 7000, 8000, 9000, 10000, 20000]
    public static func isDecade(_ f: Double) -> Bool { f == 100 || f == 1000 || f == 10000 }
    /// The frequencies written under the curve.
    public static let labelHz: [Double] = [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000]
    /// The ± dB scales offered.
    public static let ranges = [6, 12, 24]
    /// The slopes offered for the passes.
    public static let slopes = [6, 12, 18, 24, 36, 48]

    /// The dB grid's step at a scale: 2, 3 or 6 dB.
    public static func dbStep(_ range: Int) -> Int { range <= 6 ? 2 : range <= 12 ? 3 : 6 }

    /// The dB lines, from -range to +range.
    public static func dbLines(_ range: Int) -> [Int] {
        let step = dbStep(range)
        let half = range / step
        return (0...(half * 2)).map { ($0 - half) * step }
    }

    /// How many points the curve is drawn with across `width` points.
    public static func curvePoints(_ width: Double) -> Int { max(64, Int((width / 2).rounded())) }

    /// A dragged band's frequency: tenths below 100 Hz, whole hertz below 1 kHz, tens above.
    public static func roundF(_ f: Double) -> Double {
        f < 100 ? (f * 10).rounded() / 10 : f < 1000 ? f.rounded() : (f / 10).rounded() * 10
    }

    /// A dragged band's gain: tenths of a dB.
    public static func roundG(_ g: Double) -> Double { (g * 10).rounded() / 10 }

    /// Where a band's dot sits: its gain, or for a kind without one its response at its frequency.
    public static func nodeDb(_ b: EqBand) -> Double {
        b.kind.hasGain ? b.gain : bandDb(b, b.freq, drawRate)
    }

    /// A band's Q after a pinch that spread the fingers by `ratio` (the web's wheel: three
    /// decimals). Spreading widens the band, so Q goes down.
    public static func pinchedQ(_ q: Double, ratio: Double) -> Double {
        (min(50, max(0.05, q / ratio)) * 1000).rounded() / 1000
    }

    /// One step of Q up or down (the web's arrow keys and [ ]: 10 %, three decimals).
    public static func steppedQ(_ q: Double, up: Bool) -> Double {
        up ? min(50, ((q * 1.1) * 1000).rounded() / 1000) : max(0.05, ((q / 1.1) * 1000).rounded() / 1000)
    }

    /// One step of frequency (the web's arrow keys: a 24th of an octave, a 6th with Shift).
    public static func steppedF(_ f: Double, up: Bool, big: Bool = false) -> Double {
        let step = pow(2, big ? 1.0 / 6 : 1.0 / 24)
        return roundF(up ? min(22000, f * step) : max(10, f / step))
    }

    /// One step of gain (a tenth of a dB, 1 dB with Shift).
    public static func steppedG(_ g: Double, up: Bool, big: Bool = false) -> Double {
        let step = big ? 1.0 : 0.1
        return roundG(up ? min(30, g + step) : max(-30, g - step))
    }

    /// "Add band": in the widest gap between the bands (on a log scale), rounded as a person would.
    public static func newBandFreq(_ bands: [EqBand]) -> Double {
        let fs = [20.0] + bands.map(\.freq).sorted() + [20000.0]
        var best = 1000.0
        var gap = 0.0
        for i in 1..<fs.count {
            let g = log(fs[i] / fs[i - 1])
            if g > gap {
                gap = g
                best = (fs[i] * fs[i - 1]).squareRoot()
            }
        }
        return best < 100 ? best.rounded() : (best / 10).rounded() * 10
    }

    /// `base`, else "`base` 2", "`base` 3" ..., whichever no preset is called yet.
    public static func uniqueName(_ base: String, _ names: [String]) -> String {
        let taken = Set(names)
        if !taken.contains(base) { return base }
        var i = 2
        while taken.contains("\(base) \(i)") { i += 1 }
        return "\(base) \(i)"
    }

    /// A typed number (Equalizer.svelte's `parse` and `numInput`): spaces dropped, a typographic
    /// minus and a decimal comma taken, and with `k` a "k" suffix for thousands ("2.5k"). Nil
    /// when it isn't one (the field then goes back to what it was).
    public static func parseTyped(_ raw: String, k: Bool = false) -> Double? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var mult = 1.0
        if k, s.lowercased().hasSuffix("k") {
            mult = 1000
            s.removeLast()
        }
        var clean = s.filter { !$0.isWhitespace }
        if let r = clean.range(of: "−") { clean.replaceSubrange(r, with: "-") }
        if let r = clean.range(of: ",") { clean.replaceSubrange(r, with: ".") }
        // (JavaScript's parseFloat: the longest number at the start, the rest ignored.)
        guard let m = clean.firstMatch(of: /^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?/), let v = Double(m.output.0), v.isFinite else { return nil }
        return v * mult
    }

    /// The preset the editor shows on the output with settings key `key`: the one it plays,
    /// else the one it played last, else the one chosen last anywhere. Switching the EQ on
    /// there plays it.
    public static func editId(_ s: EqState, key: String) -> String? {
        if let b = s.devices[key], b.mode == "preset" { return b.id }
        if let own = s.last[key], s.presets.contains(where: { $0.id == own }) { return own }
        return s.activeId ?? s.presets.first?.id
    }

    /// The preset shown is heard on that output (no binding but the earlier versions' switch
    /// on: the moment before the start-up adoption, when every output played the one preset).
    public static func heard(_ s: EqState, key: String) -> Bool {
        let id = editId(s, key: key)
        guard s.presets.contains(where: { $0.id == id }) else { return false }
        if let b = s.devices[key] { return b.mode == "preset" }
        return !s.perDevice && s.enabled
    }

    /// A new band (eqmath.ts's `newBand`).
    public static func newBand(kind: FilterKind = .peak, freq: Double = 1000, gain: Double = 0, q: Double = 1, slope: Int = 12) -> EqBand {
        EqBand(kind: kind, freq: freq, gain: gain, q: q, slope: slope)
    }

    /// An empty preset, the automatic preamp on (eqmath.ts's `emptyPreset`).
    public static func emptyPreset(_ name: String) -> EqPreset {
        EqPreset(name: name, autoPreamp: true)
    }
}

/// A starting point for a new preset (eqmath.ts's `TEMPLATES`): its key (`eq.tpl.<key>`) and
/// the preset it makes.
public struct EqTemplate: Sendable, Identifiable {
    public let key: String
    public let bands: [EqBand]
    public var id: String { key }

    public func make(_ name: String) -> EqPreset {
        var p = EqMath.emptyPreset(name)
        p.bands = bands
        return p
    }

    public static let all: [EqTemplate] = [
        EqTemplate(key: "empty", bands: []),
        EqTemplate(key: "graphic10", bands: [31.5, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000].map { EqMath.newBand(freq: $0, q: 1.41) }),
        EqTemplate(key: "graphic31", bands: [20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800, 1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500, 16000, 20000].map { EqMath.newBand(freq: $0, q: 4.32) }),
        EqTemplate(key: "tone", bands: [EqMath.newBand(kind: .lowShelf, freq: 105, q: 0.71), EqMath.newBand(freq: 1000, q: 0.7), EqMath.newBand(kind: .highShelf, freq: 10000, q: 0.71)]),
        EqTemplate(key: "headphone", bands: [
            EqMath.newBand(kind: .highPass, freq: 15, q: 0.71, slope: 12),
            EqMath.newBand(kind: .lowShelf, freq: 105, q: 0.71),
            EqMath.newBand(freq: 200, q: 1),
            EqMath.newBand(freq: 1000, q: 1),
            EqMath.newBand(freq: 3000, q: 2),
            EqMath.newBand(freq: 6000, q: 3),
            EqMath.newBand(kind: .highShelf, freq: 10000, q: 0.71),
        ]),
    ]
}

/// The curve's scale for a plot `width` x `height` showing ± `range` dB, with `padT` and `padB`
/// kept free above and below (EqCurve.svelte's `x`, `fx`, `y`, `dby`).
public struct CurveScale: Sendable, Hashable {
    public let width: Double
    public let height: Double
    public let range: Int
    public let padT: Double
    public let padB: Double

    public init(width: Double, height: Double, range: Int, padT: Double = 10, padB: Double = 22) {
        self.width = width
        self.height = height
        self.range = range
        self.padT = padT
        self.padB = padB
    }

    public var plotH: Double { height - padT - padB }

    public func x(_ f: Double) -> Double { log10(f / EqMath.lo) / log10(EqMath.hi / EqMath.lo) * width }

    public func fx(_ px: Double) -> Double { EqMath.lo * pow(EqMath.hi / EqMath.lo, min(1, max(0, px / width))) }

    public func y(_ db: Double) -> Double {
        let r = Double(range)
        return padT + plotH / 2 - max(-r * 1.2, min(r * 1.2, db)) / r * (plotH / 2)
    }

    public func dby(_ py: Double) -> Double { (padT + plotH / 2 - py) / (plotH / 2) * Double(range) }
}
