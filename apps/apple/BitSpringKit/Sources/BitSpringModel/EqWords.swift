import Foundation

// The equalizer in words (Equalizer.svelte's `signed`, `presetMeta`, the curve's labels and
// readout, the band's name for VoiceOver): what the screen writes, in the UI language.

extension Strings {
    /// "+3.5", "−2", "0": a gain as the editor writes it. The sign is that of what is shown: an
    /// automatic preamp of −0.00001 reads "0", not "−0".
    public func signed(_ v: Double, maxFraction: Int = 1) -> String {
        let scale = pow(10, Double(maxFraction))
        let shown = (v * scale).rounded() / scale
        return (shown > 0 ? "+" : shown < 0 ? "−" : "") + num(abs(v), maxFraction: maxFraction)
    }

    /// "10 bands, curve, linear phase": what a preset is made of.
    public func presetMeta(_ p: EqPreset) -> String {
        list(
            tn("eq.bandsCount", Double(p.bands.count)),
            p.curve.isEmpty ? nil : t("eq.withCurve"),
            p.phase == .linear ? t("eq.phase.linearShort") : nil
        )
    }

    /// "1.25 kHz", "440 Hz": a frequency as the curve's readout writes it.
    public func hertz(_ f: Double) -> String {
        f >= 1000 ? "\(num(f / 1000, maxFraction: 2)) \(t("unit.khz"))" : "\(num(f, maxFraction: f < 100 ? 1 : 0)) \(t("unit.hz"))"
    }

    /// "1k", "200": a label under the curve.
    public func hertzTick(_ f: Double) -> String {
        f >= 1000 ? "\(num(f / 1000))k" : num(Int(f))
    }

    /// "Band 3, Peak, 1 000 Hz, +3 dB, Q 1.41": a band as the curve's dot is read out.
    public func bandLabel(_ b: EqBand, _ i: Int) -> String {
        var parts = [t("eq.band", ["n": num(i + 1)]), t("eq.kind.\(b.kind.rawValue)"), "\(num(b.freq, maxFraction: 1)) \(t("unit.hz"))"]
        if b.kind.hasGain { parts.append("\(signed(b.gain)) \(t("unit.db"))") }
        parts.append("Q \(num(b.q, maxFraction: 2))")
        return parts.joined(separator: ", ")
    }

    /// The balance: "0", "R 1.5", "L 2".
    public func balanceText(_ balance: Double) -> String {
        balance == 0 ? "0" : "\(balance > 0 ? "R" : "L") \(num(abs(balance)))"
    }

    /// The balance as VoiceOver says it: "centre", "1.5 dB to the right".
    public func balanceSpoken(_ balance: Double) -> String {
        balance == 0 ? t("eq.centre") : t(balance > 0 ? "eq.towardsRight" : "eq.towardsLeft", ["db": num(abs(balance))])
    }

    /// The line under the editor after a command.
    public func eqNoteText(_ note: EqNote) -> String {
        switch note {
        case .imported(let n): tn("eq.imported", Double(n))
        case .saved(let path): t("eq.saved", ["path": path])
        case .copied: t("eq.copied")
        }
    }
}
