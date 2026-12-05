#if os(macOS)
import AppKit
import BitSpringModel
import SwiftUI

/// The curve's plot inside its dark screen (mac-eq.html's `.scope` SVG, 640 × 268 drawn 682
/// wide): 20 Hz to 20 kHz on a log scale from 36 in to 15 from the end, ± the scale's dB from 15
/// under the top to 28 over the bottom (the frequencies under it, the decibels at its leading
/// side). The engine's scale (``CurveScale``) for the heights, offset for the margins.
struct MacCurveScale {
    static let left: CGFloat = 36
    static let right: CGFloat = 15
    static let top: CGFloat = 15
    static let bottom: CGFloat = 28

    let inner: CurveScale
    let width: CGFloat
    let height: CGFloat

    init(width: CGFloat, height: CGFloat, range: Int) {
        self.width = width
        self.height = height
        inner = CurveScale(width: Double(max(1, width - Self.left - Self.right)), height: Double(height), range: range, padT: Double(Self.top), padB: Double(Self.bottom))
    }

    func x(_ f: Double) -> CGFloat { Self.left + inner.x(f) }
    func fx(_ px: CGFloat) -> Double { inner.fx(px - Self.left) }
    func y(_ db: Double) -> CGFloat { inner.y(db) }
    func dby(_ py: CGFloat) -> Double { inner.dby(py) }
    var plotLeft: CGFloat { Self.left }
    var plotRight: CGFloat { width - Self.right }
    var plotTop: CGFloat { Self.top }
    var plotBottom: CGFloat { height - Self.bottom }
}

/// The equalizer's curve on the Mac (the mock's `.scope`): EqCurve's abilities in the design's
/// drawing. A dot dragged moves its band (frequency left and right, gain up and down; written
/// when let go); a double click on the ground adds a band there, a click lets go of the
/// selection; the wheel over a dot changes its Q, a trackpad's pinch the selected band's Q; with
/// the curve focused Tab and ⇧Tab go from band to band, the arrows move the selected one (Shift
/// for bigger steps), [ and ] change its Q, Delete removes it, ⌘Z and ⇧⌘Z undo and redo;
/// hovering reads the curve out. Violet while the equalizer processes what plays, mist while it
/// is off here or compared. Left to right in every language; VoiceOver finds each band as its
/// frequency and its gain, each adjustable.
///
/// How it moves: a new preset, the equalizer turned on or off, Compare: the drawn response
/// becomes the other one point by point (``MacCurveResponse``, in ``Motion/content``), never a
/// jump; a dot dragged follows the hand with nothing in between. A dot under the pointer grows a
/// little, held it grows more with a soft violet halo and the readout follows it, let go it
/// settles; a new band's dot comes up from nothing, a removed one shrinks away.
struct MacEqCurve: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drag: MacCurveDrag?
    @State private var pinchFrom: Double?
    @State private var hover: CGPoint?
    @State private var size = CGSize.zero
    @FocusState private var focused: Bool

    private static let space = "macEqCurve"

    var body: some View {
        let eq = model.eq
        let draft = eq.draft ?? EqPreset()
        let dim = !eq.heard || eq.bypass
        let sc = MacCurveScale(width: size.width, height: size.height, range: eq.range)
        ZStack(alignment: .topLeading) {
            MacCurvePlot(response: MacCurveResponse(draft, selected: eq.selectedBand, width: sc.plotRight - sc.plotLeft, dim: dim), preset: draft, selected: eq.selectedBand, range: eq.range, dragging: drag?.index, hoverX: drag == nil ? hover?.x : nil)
                .animation(MacMotion.or(Motion.content, reduceMotion), value: eq.editId)
                .animation(MacMotion.or(Motion.content, reduceMotion), value: dim)
                .contentShape(Rectangle())
                .onTapGesture(count: 2, coordinateSpace: .local) { at in
                    eq.addBand(freq: EqMath.roundF(sc.fx(at.x)), gain: EqMath.roundG(min(Double(eq.range), max(-Double(eq.range), sc.dby(at.y)))))
                }
                .onTapGesture {
                    eq.selectedBand = nil
                    focused = true
                }
                .accessibilityElement()
                .accessibilityLabel(s.t("eq.editorLabel"))
                .accessibilityHint(s.t("eq.editorHelp"))
            if size.width > 0 {
                ForEach(draft.bands.indices, id: \.self) { i in
                    let b = draft.bands[i]
                    let at = CGPoint(x: sc.x(min(EqMath.hi, max(EqMath.lo, b.freq))), y: sc.y(EqMath.nodeDb(b)))
                    MacBandDot(index: i, channels: b.channels, enabled: b.enabled, selected: eq.selectedBand == i, dragging: drag?.index == i, dim: dim)
                        .position(at)
                        .gesture(dragDot(i, sc))
                        .accessibilityHidden(true)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.01).combined(with: .opacity))
                    MacBandAccessibility(index: i, band: b)
                        .position(at)
                }
            }
        }
        // (A band put in or taken out: the dots come and go; a new preset's dots move to theirs.)
        .animation(MacMotion.or(Motion.control, reduceMotion), value: draft.bands.count)
        .animation(MacMotion.or(Motion.content, reduceMotion), value: eq.editId)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coordinateSpace(.named(Self.space))
        .onGeometry({ $0.size }) { size = $0 }
        .simultaneousGesture(pinch)
        .onContinuousHover(coordinateSpace: .local) { phase in
            if case .active(let at) = phase { hover = at } else { hover = nil }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in key(press) }
        .modifier(MacWheelQ(size: size, hover: hover))
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(s.t("eq.editorLabel"))
    }

    private func dragDot(_ i: Int, _ sc: MacCurveScale) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { v in
                let eq = model.eq
                guard let d = eq.draft, d.bands.indices.contains(i) else { return }
                let b = d.bands[i]
                if drag?.index != i {
                    drag = MacCurveDrag(index: i, dx: v.startLocation.x - sc.x(b.freq), dy: v.startLocation.y - sc.y(EqMath.nodeDb(b)))
                    eq.dotHeld = true
                    eq.selectedBand = i
                    focused = true
                }
                guard let g = drag, v.translation != .zero else { return }
                let freq = EqMath.roundF(min(22000, max(10, sc.fx(v.location.x - g.dx))))
                let gain = b.kind.hasGain ? EqMath.roundG(min(30, max(-30, sc.dby(v.location.y - g.dy)))) : nil
                if freq != b.freq || (gain != nil && gain != b.gain) {
                    eq.dragBand(i, freq: freq, gain: gain, final: false)
                    drag?.moved = true
                }
            }
            .onEnded { _ in
                if drag?.moved == true { model.eq.commit() }
                drag = nil
                model.eq.dotHeld = false
            }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                let eq = model.eq
                guard let i = eq.selectedBand, var d = eq.draft, d.bands.indices.contains(i) else { return }
                if pinchFrom == nil { pinchFrom = d.bands[i].q }
                let q = EqMath.pinchedQ(pinchFrom ?? d.bands[i].q, ratio: v.magnification)
                guard q != d.bands[i].q else { return }
                d.bands[i].q = q
                eq.edit(d, final: false)
            }
            .onEnded { _ in
                if pinchFrom != nil { model.eq.commit() }
                pinchFrom = nil
            }
    }

    private func key(_ press: SwiftUI.KeyPress) -> SwiftUI.KeyPress.Result {
        let eq = model.eq
        if press.modifiers.contains(.command), press.characters.lowercased() == "z" {
            if press.modifiers.contains(.shift) { eq.redo() } else { eq.undo() }
            return .handled
        }
        if press.key == .tab, let count = eq.draft?.bands.count, count > 0 {
            let back = press.modifiers.contains(.shift)
            let next = eq.selectedBand.map { back ? $0 - 1 : $0 + 1 } ?? (back ? count - 1 : 0)
            guard (0..<count).contains(next) else { return .ignored }
            eq.selectedBand = next
            return .handled
        }
        guard let i = eq.selectedBand, let b = eq.draft?.bands[safe: i] else { return .ignored }
        let big = press.modifiers.contains(.shift)
        switch press.key {
        case .rightArrow, .leftArrow:
            eq.patchBand(i) { $0.freq = EqMath.steppedF($0.freq, up: press.key == .rightArrow, big: big) }
        case .upArrow, .downArrow:
            let up = press.key == .upArrow
            eq.patchBand(i) { band in
                if b.kind.hasGain { band.gain = EqMath.steppedG(band.gain, up: up, big: big) } else { band.q = EqMath.steppedQ(band.q, up: up) }
            }
        case .pageUp, .pageDown:
            eq.patchBand(i) { $0.q = EqMath.steppedQ($0.q, up: press.key == .pageUp) }
        case .delete, .deleteForward:
            eq.removeBand(i)
        default:
            switch press.characters {
            case "]": eq.patchBand(i) { $0.q = EqMath.steppedQ($0.q, up: true) }
            case "[": eq.patchBand(i) { $0.q = EqMath.steppedQ($0.q, up: false) }
            default: return .ignored
            }
        }
        return .handled
    }
}

private struct MacCurveDrag: Equatable {
    var index: Int
    var dx: Double
    var dy: Double
    var moved = false
}

/// The responses the curve draws, sampled across its width: the left channel's (and the right's
/// where they differ), the selected band's own, the channels' gains, the preamp, and how dim it
/// is drawn (0: violet, heard; 1: mist, off or compared). Animatable as one vector, so a new
/// preset's curve grows out of the last one point by point.
struct MacCurveResponse: Equatable {
    /// Points per curve.
    var n: Int
    var split: Bool
    var hasSelected: Bool
    /// left (n), right (n), selected (n), then gain L, gain R, preamp, dim.
    var values: MacSamples

    init(_ preset: EqPreset, selected: Int?, width: CGFloat, dim: Bool) {
        let n = EqMath.curvePoints(max(1, width))
        let freqs = EqMath.logspace(EqMath.lo, EqMath.hi, n)
        let design = EqDesign(preset)
        let preamp = EqMath.effectivePreamp(preset)
        let split = EqMath.isSplit(preset)
        let left = freqs.map { design.shape($0, 0) }
        let right = split ? freqs.map { design.shape($0, 1) } : left
        let band = selected.flatMap { preset.bands[safe: $0] }
        let own = band.map { b in freqs.map { EqMath.bandDb(b, $0, EqMath.drawRate) } } ?? [Double](repeating: 0, count: n)
        self.n = n
        self.split = split
        hasSelected = band != nil
        values = MacSamples(left + right + own + [EqMath.channelGainDb(preset, 0, preamp: preamp), EqMath.channelGainDb(preset, 1, preamp: preamp), preamp, dim ? 1 : 0])
    }

    func left(_ i: Int) -> Double { values[i] }
    func right(_ i: Int) -> Double { values[n + i] }
    func own(_ i: Int) -> Double { values[2 * n + i] }
    func gain(_ ch: Int) -> Double { values[3 * n + ch] }
    var preamp: Double { values[3 * n + 2] }
    var dim: Double { min(max(values[3 * n + 3], 0), 1) }
}

/// A vector of samples for SwiftUI to interpolate (two of different lengths: the shorter's
/// samples, the rest as the longer has them).
struct MacSamples: VectorArithmetic {
    var v: [Double]

    init(_ v: [Double]) { self.v = v }

    subscript(_ i: Int) -> Double { i < v.count ? v[i] : 0 }

    static var zero: MacSamples { MacSamples([]) }

    private static func combine(_ a: MacSamples, _ b: MacSamples, _ op: (Double, Double) -> Double) -> MacSamples {
        let n = max(a.v.count, b.v.count)
        return MacSamples((0..<n).map { op($0 < a.v.count ? a.v[$0] : 0, $0 < b.v.count ? b.v[$0] : 0) })
    }

    static func + (a: MacSamples, b: MacSamples) -> MacSamples { combine(a, b, +) }
    static func - (a: MacSamples, b: MacSamples) -> MacSamples { combine(a, b, -) }
    mutating func scale(by rhs: Double) { for i in v.indices { v[i] *= rhs } }
    var magnitudeSquared: Double { v.reduce(0) { $0 + $1 * $1 } }
}

/// What the curve draws, as the mock: the frequency grid (white 4.5 %, the decades 11 %), the
/// decibel lines (6 %, 0 dB 16 %), their labels in 11 mist-dim, the preamp as a dotted line with
/// its words, where the curve goes past full scale hatched in alarm, the selected band's own
/// response, the summed response filled to 0 dB (violet 26 % to 2 %) and stroked (2.2), the right
/// channel dashed where it differs, and the readout while dragging or hovering. The response is
/// the animatable part (``MacCurveResponse``).
private struct MacCurvePlot: View, @MainActor Animatable {
    var response: MacCurveResponse
    let preset: EqPreset
    let selected: Int?
    let range: Int
    let dragging: Int?
    let hoverX: CGFloat?
    @Environment(\.strings) private var s

    var animatableData: MacSamples {
        get { response.values }
        set { response.values = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            let sc = MacCurveScale(width: size.width, height: size.height, range: range)
            let r = response
            let n = r.n
            let dim = r.dim
            // Violet heard, mist off or compared, and between them while it changes.
            let ink = Color(.sRGB, red: (140 + (178 - 140) * dim) / 255, green: (122 + (191 - 122) * dim) / 255, blue: (230 + (195 - 230) * dim) / 255)
            drawGrid(&ctx, sc)
            let freqs = EqMath.logspace(EqMath.lo, EqMath.hi, n)
            let design = EqDesign(preset)
            let left = (0..<n).map { r.left($0) }
            let right = (0..<n).map { r.right($0) }
            let preamp = r.preamp
            func line(_ dbs: [Double]) -> Path {
                Path { p in
                    for (i, db) in dbs.enumerated() {
                        let pt = CGPoint(x: sc.x(freqs[i]), y: sc.y(db))
                        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    }
                }
            }
            var over = Path()
            for i in freqs.indices where left[i] + r.gain(0) > 0.05 || right[i] + r.gain(1) > 0.05 {
                let x = sc.x(freqs[i])
                over.move(to: CGPoint(x: x, y: sc.plotTop))
                over.addLine(to: CGPoint(x: x, y: sc.plotBottom))
            }
            ctx.stroke(over, with: .color(Web.alarm.opacity(0.18)), lineWidth: 2)
            if abs(preamp) > 0.05 {
                let y = sc.y(preamp)
                ctx.stroke(Path { $0.move(to: CGPoint(x: sc.plotLeft, y: y)); $0.addLine(to: CGPoint(x: sc.plotRight, y: y)) }, with: .color(Web.mist.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                ctx.draw(Text(s.t("eq.preampTick", ["db": s.signed(preamp)])).font(Web.font(.regular, 11, num: true)).foregroundStyle(Web.mist), at: CGPoint(x: sc.plotRight - 4, y: y - 3), anchor: .bottomTrailing)
            }
            if r.hasSelected {
                var area = line((0..<n).map { r.own($0) })
                area.addLine(to: CGPoint(x: sc.plotRight, y: sc.y(0)))
                area.addLine(to: CGPoint(x: sc.plotLeft, y: sc.y(0)))
                area.closeSubpath()
                ctx.fill(area, with: .color(Web.porcelain.opacity(0.05)))
                ctx.stroke(area, with: .color(Web.porcelain.opacity(0.22)), lineWidth: 1)
            }
            let leftLine = line(left)
            var area = leftLine
            area.addLine(to: CGPoint(x: sc.plotRight, y: sc.y(0)))
            area.addLine(to: CGPoint(x: sc.plotLeft, y: sc.y(0)))
            area.closeSubpath()
            let alpha = 1 - 0.4 * dim
            let top = left.map { sc.y($0) }.min() ?? sc.plotTop
            ctx.fill(area, with: .linearGradient(
                Gradient(stops: [.init(color: ink.opacity(0.26 * alpha), location: 0), .init(color: ink.opacity(0.02 * alpha), location: 1)]),
                startPoint: CGPoint(x: 0, y: min(top, sc.y(0) - 1)), endPoint: CGPoint(x: 0, y: max(sc.y(0), left.map { sc.y($0) }.max() ?? sc.plotBottom))
            ))
            if r.split {
                ctx.stroke(line(right), with: .color(ink.opacity(0.85 * alpha)), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round, dash: [5, 4]))
            }
            ctx.stroke(leftLine, with: .color(ink.opacity(alpha)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            if let d = dragging, let b = preset.bands[safe: d] {
                let x = sc.x(min(EqMath.hi, max(EqMath.lo, b.freq)))
                ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: sc.plotTop)); $0.addLine(to: CGPoint(x: x, y: sc.plotBottom)) }, with: .color(Web.porcelain.opacity(0.3)), lineWidth: 1)
                let value = b.kind.hasGain ? "\(s.signed(b.gain)) \(s.t("unit.db"))" : "Q \(s.num(b.q, maxFraction: 2))"
                let up = sc.y(EqMath.nodeDb(b)) < (sc.plotTop + sc.plotBottom) / 2
                readout(&ctx, sc, x: x, text: "\(s.hertz(b.freq))   \(value)", atBottom: up)
            } else if let hx = hoverX, hx >= sc.plotLeft, hx <= sc.plotRight {
                let f = sc.fx(hx)
                let db = design.shape(f, 0) + EqMath.channelGainDb(preset, 0, preamp: EqMath.effectivePreamp(preset))
                ctx.stroke(Path { $0.move(to: CGPoint(x: hx, y: sc.plotTop)); $0.addLine(to: CGPoint(x: hx, y: sc.plotBottom)) }, with: .color(Color.white.opacity(0.13)), style: StrokeStyle(lineWidth: 1, dash: [1, 3]))
                readout(&ctx, sc, x: hx, text: "\(s.hertz(f))   \(s.signed(db)) \(s.t("unit.db"))", atBottom: false)
            }
        }
        .accessibilityHidden(true)
    }

    private static let decades: [Double] = [100, 1000, 10000]
    private static let labels: [Double] = [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000]

    private func drawGrid(_ ctx: inout GraphicsContext, _ sc: MacCurveScale) {
        var f = 30.0
        while f < 20000 {
            let x = sc.x(f)
            let decade = Self.decades.contains(f)
            ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: sc.plotTop)); $0.addLine(to: CGPoint(x: x, y: sc.plotBottom)) }, with: .color(Color.white.opacity(decade ? 0.11 : 0.045)), lineWidth: 1)
            let step = pow(10, floor(log10(f)))
            f = ((f + step) / step).rounded() * step
        }
        let half = Double(range) / 2
        for db in [Double(range), half, 0, -half, -Double(range)] {
            let y = sc.y(db)
            ctx.stroke(Path { $0.move(to: CGPoint(x: sc.plotLeft, y: y)); $0.addLine(to: CGPoint(x: sc.plotRight, y: y)) }, with: .color(Color.white.opacity(db == 0 ? 0.16 : 0.06)), lineWidth: 1)
            let text = db == 0 ? "0" : "\(db > 0 ? "+" : "−")\(s.num(abs(db)))"
            ctx.draw(Text(text).font(Web.font(.regular, 11, num: true)).foregroundStyle(Web.mockMistDim), at: CGPoint(x: sc.plotLeft - 9, y: y), anchor: .trailing)
        }
        for f in Self.labels {
            ctx.draw(Text(s.hertzTick(f)).font(Web.font(.regular, 11, num: true)).foregroundStyle(Web.mockMistDim), at: CGPoint(x: sc.x(f), y: sc.height - 9), anchor: .center)
        }
    }

    private func readout(_ ctx: inout GraphicsContext, _ sc: MacCurveScale, x: Double, text: String, atBottom: Bool) {
        let resolved = ctx.resolve(Text(text).font(Web.font(.medium, 12.5, num: true)).foregroundStyle(Web.porcelain))
        let size = resolved.measure(in: CGSize(width: sc.width, height: 40))
        let left = min(max(x - size.width / 2, sc.plotLeft + 6), sc.plotRight - size.width - 6)
        let top = atBottom ? sc.plotBottom - size.height - 10 : sc.plotTop + 4
        let plate = CGRect(x: left - 7, y: top - 3, width: size.width + 14, height: size.height + 6)
        ctx.fill(Path(roundedRect: plate, cornerRadius: 7), with: .color(Color(.sRGB, red: 9 / 255, green: 14 / 255, blue: 18 / 255, opacity: 0.88)))
        ctx.draw(resolved, at: CGPoint(x: left, y: top), anchor: .topLeading)
    }
}

/// A band's dot (the mock's): a dark disc of 10 with a porcelain ring (1.4) and its number in
/// 11 semibold; selected, a violet disc of 11.5 with the number in ink (mist while the equalizer
/// isn't heard); dashed while the band is off. Under the pointer it grows a little
/// (``MacMotion/dotHover``); held, more (``MacMotion/dotHeld``, the size the design gives a dot
/// being dragged) with a soft halo in the signal's violet; let go, it settles. A target of 32.
private struct MacBandDot: View {
    let index: Int
    let channels: BandChannels
    let enabled: Bool
    let selected: Bool
    let dragging: Bool
    let dim: Bool
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var over = false

    var body: some View {
        let ink = dim ? Web.mist : Web.violet
        let r: CGFloat = selected ? 11.5 : 10
        let grow: CGFloat = reduceMotion ? 1 : dragging ? 13 / r : over ? MacMotion.dotHover : 1
        ZStack {
            Circle().fill(selected ? ink : Color(hex: 0x0D141A))
            Circle().strokeBorder(selected ? ink : enabled ? Web.porcelain : Web.mockMistDim, style: StrokeStyle(lineWidth: 1.4, dash: enabled ? [] : [2, 2]))
            Text(channels == .left ? "L" : channels == .right ? "R" : s.num(index + 1))
                .font(Web.font(.semibold, 11, num: true))
                .foregroundStyle(selected ? Web.ink : enabled ? Web.porcelain : Web.mockMistDim)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .frame(width: r * 2, height: r * 2)
        .background {
            Circle()
                .fill(Web.violet.opacity(0.35))
                .blur(radius: 6)
                .scaleEffect(1.7)
                .opacity(dragging ? 1 : 0)
        }
        .scaleEffect(grow)
        .opacity(dim && !selected ? 0.75 : 1)
        .frame(width: 32, height: 32)
        .contentShape(Circle())
        .onHover { over = $0 }
        .animation(Motion.hover, value: over)
        .animation(MacMotion.or(Motion.press, reduceMotion), value: dragging)
        .animation(MacMotion.or(Motion.control, reduceMotion), value: selected)
    }
}

private struct MacBandAccessibility: View {
    let index: Int
    let band: EqBand
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let eq = model.eq
        let name = s.t("eq.band", ["n": s.num(index + 1)])
        let kind = s.t("eq.kind.\(band.kind.rawValue)")
        VStack(spacing: 0) {
            Color.clear
                .frame(width: 32, height: 16)
                .accessibilityElement()
                .accessibilityLabel(s.list(name, kind, s.t("eq.col.freq")))
                .accessibilityValue(s.hertz(band.freq))
                .accessibilityAdjustableAction { direction in
                    eq.selectedBand = index
                    eq.patchBand(index) { $0.freq = EqMath.steppedF($0.freq, up: direction == .increment, big: true) }
                }
                .accessibilityAction(named: s.t("eq.removeBand", ["n": s.num(index + 1)])) { eq.removeBand(index) }
            Color.clear
                .frame(width: 32, height: 16)
                .accessibilityElement()
                .accessibilityLabel(s.list(name, band.kind.hasGain ? s.t("eq.col.gain") : s.t("eq.col.q")))
                .accessibilityValue(band.kind.hasGain ? "\(s.signed(band.gain)) \(s.t("unit.db"))" : s.num(band.q, maxFraction: 3))
                .accessibilityAdjustableAction { direction in
                    eq.selectedBand = index
                    let up = direction == .increment
                    eq.patchBand(index) { b in
                        if b.kind.hasGain { b.gain = EqMath.steppedG(b.gain, up: up, big: true) } else { b.q = EqMath.steppedQ(b.q, up: up) }
                    }
                }
        }
        .allowsHitTesting(false)
    }
}

/// The scroll wheel over a dot: its Q (6 % a step).
private struct MacWheelQ: ViewModifier {
    let size: CGSize
    let hover: CGPoint?
    @Environment(AppModel.self) private var model
    @State private var monitor: Any?
    @State private var box = MacHoverBox()

    func body(content: Content) -> some View {
        content
            .onChange(of: hover, initial: true) { _, now in box.at = now }
            .onChange(of: model.eq.range, initial: true) { _, now in box.range = now }
            .onChange(of: size, initial: true) { _, now in box.size = now }
            .onAppear {
                let eq = model.eq
                let box = box
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    let dy = event.scrollingDeltaY
                    let used = MainActor.assumeIsolated { () -> Bool in
                        guard let at = box.at, dy != 0, let p = eq.draft else { return false }
                        let sc = MacCurveScale(width: box.size.width, height: box.size.height, range: box.range)
                        guard let i = p.bands.indices.first(where: { j in
                            let b = p.bands[j]
                            return hypot(sc.x(min(EqMath.hi, max(EqMath.lo, b.freq))) - at.x, sc.y(EqMath.nodeDb(b)) - at.y) < 16
                        }) else { return false }
                        let factor = pow(1.06, dy > 0 ? 1 : -1)
                        eq.selectedBand = i
                        eq.patchBand(i) { $0.q = (min(50, max(0.05, $0.q * factor)) * 1000).rounded() / 1000 }
                        return true
                    }
                    return used ? nil : event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}

@MainActor
private final class MacHoverBox {
    var at: CGPoint?
    var size = CGSize.zero
    var range = 12
}
#endif
