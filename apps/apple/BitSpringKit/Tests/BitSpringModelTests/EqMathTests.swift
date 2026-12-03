// The curve's maths against the engine's: Reference/eq-reference.json holds what
// crates/engine/src/dsp/eq.rs computes (Reference/eq-reference.rs made it) for every kind of
// band at several frequencies, gains, Q values and slopes, and for whole presets (the automatic
// preamp, the balance, bands for one channel, a GraphicEQ curve), at 44.1 and 96 kHz. And the
// editor's rules, as Equalizer.svelte and EqCurve.svelte have them.

import Foundation
import Testing

@testable import BitSpringModel

private struct Reference: Decodable {
    struct BandCase: Decodable {
        let kind: FilterKind
        let freq: Double
        let gain: Double
        let q: Double
        let slope: Int
        let fs: Double
        let at: [Double]
        let db: [Double]
    }

    struct PresetCase: Decodable {
        let preset: EqPreset
        let fs: Double
        let at: [Double]
        let left: [Double]
        let right: [Double]
        let maxBoost: Double
        let preamp: Double
    }

    let bands: [BandCase]
    let presets: [PresetCase]

    static let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Reference/eq-reference.json")

    static func load() throws -> Reference {
        try JSONDecoder().decode(Reference.self, from: Data(contentsOf: file))
    }
}

/// How far `got` is from the engine's `want`, in dB. Deep in a notch or a pass's stop band (the
/// engine's floor is -300 dB) both are only rounding: there the gap counts relative to the depth.
private func gap(_ got: Double, _ want: Double) -> Double {
    if want < -120 && got < -120 { return abs(got - want) / abs(want) }
    return abs(got - want)
}

@Suite struct EqMathTests {
    @Test func eachBandAsTheEngineDesignsIt() throws {
        let ref = try Reference.load()
        #expect(ref.bands.count > 1000)
        var worst = 0.0
        var kinds = Set<FilterKind>()
        var rates = Set<Double>()
        for c in ref.bands {
            let band = EqBand(kind: c.kind, freq: c.freq, gain: c.gain, q: c.q, slope: c.slope)
            for (f, want) in zip(c.at, c.db) {
                let got = EqMath.bandDb(band, f, c.fs)
                let e = gap(got, want)
                worst = max(worst, e)
                #expect(e < 1e-6, "\(c.kind) \(c.freq) Hz \(c.gain) dB Q \(c.q) slope \(c.slope) at \(f) Hz, \(c.fs): \(got) vs \(want)")
            }
            kinds.insert(c.kind)
            rates.insert(c.fs)
        }
        #expect(kinds == Set(FilterKind.allCases))
        #expect(rates == [44100, 96000])
        print("EqMath: largest gap from the engine over \(ref.bands.count) bands: \(worst) dB")
    }

    @Test func wholePresetsAsTheEngineHearsThem() throws {
        let ref = try Reference.load()
        var worst = 0.0
        for c in ref.presets {
            let p = c.preset
            for (i, f) in c.at.enumerated() {
                for (ch, want) in [(0, c.left[i]), (1, c.right[i])] {
                    let got = EqMath.responseDb(p, f, ch, c.fs)
                    worst = max(worst, gap(got, want))
                    #expect(gap(got, want) < 1e-6, "\(p.name) ch \(ch) at \(f) Hz, \(c.fs): \(got) vs \(want)")
                }
            }
            #expect(abs(EqMath.maxBoostDb(p, c.fs) - c.maxBoost) < 1e-6, "\(p.name) \(c.fs)")
            #expect(abs(EqMath.effectivePreamp(p, c.fs) - c.preamp) < 1e-6, "\(p.name) \(c.fs)")
        }
        print("EqMath: largest gap from the engine over \(ref.presets.count) presets: \(worst) dB")
    }

    @Test func theEngineJsonReadsAndWritesTheSame() throws {
        let ref = try Reference.load()
        let channels = try #require(ref.presets.first { $0.preset.name == "Channels" }).preset
        #expect(channels.phase == .linear)
        #expect(channels.bands.map(\.channels) == [.left, .right, .both, .both])
        #expect(channels.balance == -2)
        let curve = try #require(ref.presets.first { $0.preset.name == "Curve" }).preset
        #expect(curve.curve.first == CurvePoint(20, 3))
        let again = try JSONDecoder().decode(EqPreset.self, from: JSONEncoder().encode(curve))
        #expect(again == curve)
        // A preset the core keeps: its own keys beside the id.
        let stored = try JSONDecoder().decode(StoredPreset.self, from: Data(#"{"id":"eq1","updated":5,"name":"A","bands":[{"freq":100}]}"#.utf8))
        #expect(stored.id == "eq1" && stored.name == "A" && stored.preset.bands == [EqBand(freq: 100)])
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stored)) as? [String: Any]
        #expect(written?["id"] as? String == "eq1" && written?["name"] as? String == "A")
    }

    @Test func theScaleAndTheGrid() {
        let sc = CurveScale(width: 600, height: 300, range: 12)
        #expect(sc.x(20) == 0)
        #expect(abs(sc.x(20000) - 600) < 1e-9)
        #expect(abs(sc.fx(sc.x(1000)) - 1000) < 1e-9)
        #expect(sc.y(0) == 10 + 134)
        #expect(abs(sc.dby(sc.y(6)) - 6) < 1e-9)
        // Beyond the scale the curve is held at 1.2 times it.
        #expect(sc.y(100) == sc.y(14.4))
        #expect(EqMath.dbLines(6) == [-6, -4, -2, 0, 2, 4, 6])
        #expect(EqMath.dbLines(12) == [-12, -9, -6, -3, 0, 3, 6, 9, 12])
        #expect(EqMath.dbLines(24) == [-24, -18, -12, -6, 0, 6, 12, 18, 24])
        #expect(EqMath.curvePoints(100) == 64)
        #expect(EqMath.curvePoints(800) == 400)
    }

    @Test func roundingAndSteps() {
        #expect(EqMath.roundF(31.46) == 31.5)
        #expect(EqMath.roundF(440.4) == 440)
        #expect(EqMath.roundF(2456) == 2460)
        #expect(EqMath.roundG(-3.14) == -3.1)
        #expect(EqMath.pinchedQ(1.41, ratio: 2) == 0.705)
        #expect(EqMath.pinchedQ(0.06, ratio: 2) == 0.05)
        #expect(EqMath.steppedQ(1, up: true) == 1.1)
        #expect(EqMath.steppedQ(0.05, up: false) == 0.05)
        #expect(EqMath.steppedF(1000, up: true) == 1030)
        #expect(EqMath.steppedF(1000, up: true, big: true) == 1120)
        #expect(EqMath.steppedG(29.95, up: true) == 30)
        #expect(EqMath.steppedG(0, up: false, big: true) == -1)
        // A peak's dot at its gain; a pass's at its own response there.
        #expect(EqMath.nodeDb(EqBand(gain: 4)) == 4)
        #expect(abs(EqMath.nodeDb(EqBand(kind: .highPass, freq: 100, q: 0.70710678)) + 3.01) < 0.01)
    }

    @Test func whereANewBandGoes() {
        #expect(EqMath.newBandFreq([]) == 630)
        // The widest gap is above 1 kHz.
        #expect(EqMath.newBandFreq([EqBand(freq: 100), EqBand(freq: 1000)]) == 4470)
        #expect(EqMath.newBandFreq([EqBand(freq: 200), EqBand(freq: 20000)]) == 2000)
        // Low down, whole hertz.
        #expect(EqMath.newBandFreq([EqBand(freq: 150), EqBand(freq: 300), EqBand(freq: 1000), EqBand(freq: 3000), EqBand(freq: 8000), EqBand(freq: 20000)]) == 55)
    }

    @Test func namesAndTypedNumbers() {
        #expect(EqMath.uniqueName("My EQ", []) == "My EQ")
        #expect(EqMath.uniqueName("My EQ", ["My EQ", "My EQ 2"]) == "My EQ 3")
        #expect(EqMath.parseTyped("2.5k", k: true) == 2500)
        #expect(EqMath.parseTyped("−3,5") == -3.5)
        #expect(EqMath.parseTyped(" +6 dB") == 6)
        #expect(EqMath.parseTyped("1 000") == 1000)
        #expect(EqMath.parseTyped("abc") == nil)
        #expect(EqMath.parseTyped("2.5k") == 2.5)
    }

    @Test func whichPresetTheEditorShowsAndWhetherItIsHeard() {
        let a = StoredPreset(id: "a", preset: EqPreset(name: "A"))
        let b = StoredPreset(id: "b", preset: EqPreset(name: "B"))
        var s = EqState(presets: [a, b], activeId: "a", perDevice: true)
        // An output with nothing of its own: the one chosen last, not heard.
        #expect(EqMath.editId(s, key: "q7") == "a")
        #expect(!EqMath.heard(s, key: "q7"))
        s.devices["q7"] = .preset("b")
        #expect(EqMath.editId(s, key: "q7") == "b")
        #expect(EqMath.heard(s, key: "q7"))
        // Off: the one it played last, not heard.
        s.devices["q7"] = .off
        s.last["q7"] = "b"
        #expect(EqMath.editId(s, key: "q7") == "b")
        #expect(!EqMath.heard(s, key: "q7"))
        // An earlier version's one EQ, before the adoption: heard everywhere unbound.
        let old = EqState(presets: [a], activeId: "a", enabled: true, perDevice: false)
        #expect(EqMath.heard(old, key: "speaker"))
        #expect(EqState(presets: [], perDevice: true).presetName(on: "q7") == nil)
    }

    @Test func templatesAndClipping() {
        #expect(EqTemplate.all.map(\.key) == ["empty", "graphic10", "graphic31", "tone", "headphone"])
        #expect(EqTemplate.all[2].bands.count == 31)
        let p = EqTemplate.all[1].make("x")
        #expect(p.autoPreamp && p.bands.count == 10 && p.bands.allSatisfy { $0.q == 1.41 })
        var boost = p
        boost.bands[4].gain = 6
        #expect(!EqMath.clips(boost))
        boost.autoPreamp = false
        boost.preamp = -3
        #expect(EqMath.clips(boost))
        boost.preamp = -6.1
        #expect(!EqMath.clips(boost))
        #expect(!EqMath.isSplit(p))
        boost.balance = 1
        #expect(EqMath.isSplit(boost))
    }
}
