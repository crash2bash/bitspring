import BitSpringModel
import SwiftUI

// The equalizer's curve as shapes whose points animate: a new preset, the EQ switched on or off,
// Compare, the curve morphs from one response to the other (`Motion.content`) rather than
// jumping. (While a dot is dragged nothing animates: the curve follows the finger.)

/// A row of numbers that animates as one value, point by point (a response sampled across the
/// plot). Rows of different lengths meet at the shorter one's length, padded with its last.
struct SampledCurve: VectorArithmetic, Sendable {
    var values: [Double]

    init(_ values: [Double]) {
        self.values = values
    }

    static var zero: SampledCurve { SampledCurve([]) }

    private static func combine(_ a: SampledCurve, _ b: SampledCurve, _ op: (Double, Double) -> Double) -> SampledCurve {
        let n = max(a.values.count, b.values.count)
        guard n > 0 else { return .zero }
        func at(_ v: [Double], _ i: Int) -> Double { v.isEmpty ? 0 : v[min(i, v.count - 1)] }
        return SampledCurve((0..<n).map { op(at(a.values, $0), at(b.values, $0)) })
    }

    static func + (a: SampledCurve, b: SampledCurve) -> SampledCurve { combine(a, b, +) }
    static func - (a: SampledCurve, b: SampledCurve) -> SampledCurve { combine(a, b, -) }

    mutating func scale(by rhs: Double) {
        values = values.map { $0 * rhs }
    }

    var magnitudeSquared: Double {
        values.reduce(0) { $0 + $1 * $1 }
    }
}

/// A response across the plot: `dbs` sampled at even steps of log frequency from 20 Hz to 20
/// kHz, as a line, or (`filled`) as the area between it and 0 dB.
struct ResponseShape: Shape {
    var dbs: SampledCurve
    let range: Int
    var filled = false

    var animatableData: SampledCurve {
        get { dbs }
        set { dbs = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let sc = CurveScale(width: rect.width, height: rect.height, range: range)
        let v = dbs.values
        guard v.count > 1 else { return Path() }
        var p = Path()
        for (i, db) in v.enumerated() {
            let pt = CGPoint(x: rect.minX + Double(i) / Double(v.count - 1) * rect.width, y: rect.minY + sc.y(db))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        if filled {
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + sc.y(0)))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + sc.y(0)))
            p.closeSubpath()
        }
        return p
    }
}

/// The curve's drawn response: the selected band alone, the summed response filled to 0 dB and
/// its line, the right channel dashed when it differs; in violet while the EQ processes what
/// plays, neutral while it is off here or compared.
struct ResponseLayers: View {
    let preset: EqPreset
    let selected: Int?
    let range: Int
    let dim: Bool
    let width: CGFloat

    var body: some View {
        let ink = dim ? Palette.mist : Palette.violet
        let alpha = dim ? 0.55 : 1
        let n = EqMath.curvePoints(width)
        let freqs = EqMath.logspace(EqMath.lo, EqMath.hi, n)
        let design = EqDesign(preset)
        let split = EqMath.isSplit(preset)
        let left = SampledCurve(freqs.map { design.shape($0, 0) })
        let right = SampledCurve(split ? freqs.map { design.shape($0, 1) } : left.values)
        let band = selected.flatMap { preset.bands[safe: $0] }
        let alone = SampledCurve(band.map { b in freqs.map { EqMath.bandDb(b, $0, EqMath.drawRate) } } ?? Array(repeating: 0, count: n))
        GeometryReader { geo in
            let sc = CurveScale(width: geo.size.width, height: geo.size.height, range: range)
            ZStack {
                ResponseShape(dbs: alone, range: range, filled: true)
                    .fill(Palette.on.opacity(band == nil ? 0 : 0.07))
                ResponseShape(dbs: alone, range: range, filled: true)
                    .stroke(Palette.on.opacity(band == nil ? 0 : 0.35), lineWidth: 1)
                ResponseShape(dbs: left, range: range, filled: true)
                    .fill(LinearGradient(
                        stops: [.init(color: ink.opacity(0.28 * alpha), location: 0), .init(color: ink.opacity(0.04 * alpha), location: 0.5), .init(color: ink.opacity(0.28 * alpha), location: 1)],
                        startPoint: UnitPoint(x: 0, y: sc.padT / max(sc.height, 1)), endPoint: UnitPoint(x: 0, y: (sc.height - sc.padB) / max(sc.height, 1))
                    ))
                ResponseShape(dbs: right, range: range)
                    .stroke(ink.opacity(split ? 0.85 * alpha : 0), style: StrokeStyle(lineWidth: 1.75, lineJoin: .round, dash: [5, 4]))
                ResponseShape(dbs: left, range: range)
                    .stroke(ink.opacity(alpha), style: StrokeStyle(lineWidth: 2.25, lineJoin: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
