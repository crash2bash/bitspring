import BitSpringModel
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// The response curve (EqCurve.svelte): 20 Hz to 20 kHz on a log scale against ± the scale's dB,
/// with the web's grid and labels, the summed response (the right channel dashed when the two
/// differ), the selected band's own response, the preamp line, hatching where the EQ and preamp
/// go past full scale, and a dot per band. Violet while the EQ processes what plays; neutral
/// while it is off here or compared: the one place in this screen for the signal's colours.
///
/// The touch, decided so the page still scrolls: a dot dragged moves its band (frequency left
/// and right, gain up and down; the sound follows, written when the finger lifts); a touch that
/// starts away from the dots is the page's (it scrolls); two fingers pinching change the selected
/// band's Q; a double tap on empty ground adds a band there, a tap lets go of the selection. With
/// a pointer: hovering reads the curve out, the scroll wheel over a dot changes its Q, and with
/// the curve focused Tab and ⇧Tab go from band to band, the arrow keys move the selected band
/// (Shift for bigger steps), [ and ] change its Q, Delete removes it, ⌘Z and ⇧⌘Z undo and redo.
///
/// Frequency always grows to the right: the plot is laid out left to right in every language.
/// VoiceOver finds each band as two adjustable elements: its frequency, and its gain (its Q for
/// a kind without one).
struct EqCurve: View {
    let height: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var drag: CurveDrag?
    @State private var pinchFrom: Double?
    @State private var hover: CGPoint?
    @State private var width: CGFloat = 0
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How many times a dragged band's gain has crossed 0 dB (for the tick in the hand).
    @State private var zeroCrossings = 0

    private static let space = "eqCurve"

    var body: some View {
        let eq = model.eq
        let draft = eq.draft ?? EqPreset()
        let dim = !eq.heard || eq.bypass
        let sc = CurveScale(width: Double(width), height: Double(height), range: eq.range)
        ZStack(alignment: .topLeading) {
            CurvePlot(preset: draft, selected: eq.selectedBand, range: eq.range, dim: dim, dragging: drag?.index, hoverX: drag == nil ? hover?.x : nil)
                .contentShape(Rectangle())
                .onTapGesture(count: 2, coordinateSpace: .local) { at in
                    eq.addBand(freq: EqMath.roundF(sc.fx(at.x)), gain: EqMath.roundG(min(Double(eq.range), max(-Double(eq.range), sc.dby(at.y)))))
                }
                .onTapGesture { eq.selectedBand = nil }
                .accessibilityElement()
                .accessibilityLabel(s.t("eq.editorLabel"))
                .accessibilityHint(s.t(model.platform == .mac ? "eq.editorHelp" : "native.eqEditorHelpTouch"))
            if width > 0 {
                ForEach(draft.bands.indices, id: \.self) { i in
                    let b = draft.bands[i]
                    let at = CGPoint(x: sc.x(min(EqMath.hi, max(EqMath.lo, b.freq))), y: sc.y(EqMath.nodeDb(b)))
                    BandDot(index: i, channels: b.channels, enabled: b.enabled, selected: eq.selectedBand == i, dragging: drag?.index == i, dim: dim)
                        .position(at)
                        .gesture(dragDot(i, sc))
                        .accessibilityHidden(true)
                        // A new band's dot grows from nothing; a removed one shrinks away.
                        .transition(Motion.reducedTransition(reduceMotion, .scale(scale: 0.01).combined(with: .opacity)))
                    BandAccessibility(index: i, band: b)
                        .position(at)
                }
            }
        }
        .animation(Motion.moving(Motion.control, reduceMotion), value: draft.bands.count)
        // A tick in the hand as a dragged band's gain crosses 0 dB.
        .sensoryFeedback(.selection, trigger: zeroCrossings)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .coordinateSpace(.named(Self.space))
        .onGeometry({ $0.size.width }) { width = $0 }
        .background(Palette.well, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.outline, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .simultaneousGesture(pinch)
        .onContinuousHover(coordinateSpace: .local) { phase in
            if case .active(let at) = phase { hover = at } else { hover = nil }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in key(press) }
        #if os(macOS)
        .modifier(WheelQ(width: width, height: height, hover: hover))
        #endif
        // The plot is the same in every language: frequency grows to the right.
        .environment(\.layoutDirection, .leftToRight)
        // Its labels grow with the type up to a size the plot still has room for (each band's
        // numbers are in the list below it, at any size).
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(s.t("eq.editorLabel"))
    }

    /// A dot dragged: its band follows the finger, offset by where on the dot it was taken.
    private func dragDot(_ i: Int, _ sc: CurveScale) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { v in
                let eq = model.eq
                guard let d = eq.draft, d.bands.indices.contains(i) else { return }
                let b = d.bands[i]
                if drag?.index != i {
                    drag = CurveDrag(index: i, dx: v.startLocation.x - sc.x(b.freq), dy: v.startLocation.y - sc.y(EqMath.nodeDb(b)))
                    eq.dotHeld = true
                    eq.selectedBand = i
                }
                guard let g = drag, v.translation != .zero else { return }
                let freq = EqMath.roundF(min(22000, max(10, sc.fx(v.location.x - g.dx))))
                let gain = b.kind.hasGain ? EqMath.roundG(min(30, max(-30, sc.dby(v.location.y - g.dy)))) : nil
                if freq != b.freq || (gain != nil && gain != b.gain) {
                    if let gain, (gain == 0 && b.gain != 0) || gain * b.gain < 0 { zeroCrossings += 1 }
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

    /// Two fingers pinching (a trackpad's pinch on the Mac): the selected band's Q, spreading
    /// the fingers widens the band.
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

    /// The web's keys on the selected band.
    private func key(_ press: KeyPress) -> KeyPress.Result {
        let eq = model.eq
        if press.modifiers.contains(.command), press.characters.lowercased() == "z" {
            if press.modifiers.contains(.shift) { eq.redo() } else { eq.undo() }
            return .handled
        }
        // Tab and ⇧Tab go from band to band, as focus does from dot to dot in the web UI (each
        // of its dots takes the focus and selects its band); past the last, focus moves on.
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

/// Which band's dot is being dragged, and where on it the finger took it.
private struct CurveDrag: Equatable {
    var index: Int
    var dx: Double
    var dy: Double
    var moved = false
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// What the curve draws: the grid, the response, the selected band's own, the preamp, the
/// hatching past full scale, the readout. Everything but the dots, which are views (they take
/// a finger).
private struct CurvePlot: View {
    let preset: EqPreset
    let selected: Int?
    let range: Int
    let dim: Bool
    let dragging: Int?
    let hoverX: CGFloat?
    @Environment(\.strings) private var s

    var body: some View {
        ZStack {
            // The grid, the hatching past full scale and the preamp.
            Canvas { ctx, size in
                let sc = CurveScale(width: size.width, height: size.height, range: range)
                drawGrid(&ctx, sc)
                let n = EqMath.curvePoints(size.width)
                let freqs = EqMath.logspace(EqMath.lo, EqMath.hi, n)
                let design = EqDesign(preset)
                let preamp = EqMath.effectivePreamp(preset)
                let split = EqMath.isSplit(preset)
                let shapes = (0..<(split ? 2 : 1)).map { ch in freqs.map { design.shape($0, ch) } }
                let gains = [0, 1].map { EqMath.channelGainDb(preset, $0, preamp: preamp) }
                // Where the EQ and the preamp go past full scale: hatched in the alarm colour.
                var over = Path()
                for i in freqs.indices where shapes[0][i] + gains[0] > 0.05 || shapes[split ? 1 : 0][i] + gains[1] > 0.05 {
                    let x = sc.x(freqs[i])
                    over.move(to: CGPoint(x: x, y: sc.padT))
                    over.addLine(to: CGPoint(x: x, y: sc.height - sc.padB))
                }
                ctx.stroke(over, with: .color(Palette.alarm.opacity(0.18)), lineWidth: 2)
                // The preamp.
                if abs(preamp) > 0.05 {
                    let y = sc.y(preamp)
                    ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(Palette.mist), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                    ctx.draw(Text(s.t("eq.preampTick", ["db": s.num(preamp)])).font(BrandType.figures).foregroundStyle(Palette.mist), at: CGPoint(x: size.width - 6, y: y + 4), anchor: .topTrailing)
                }
            }
            // The selected band alone and the response: shapes whose points morph.
            GeometryReader { geo in
                ResponseLayers(preset: preset, selected: selected, range: range, dim: dim, width: geo.size.width)
            }
            // The dragged band's numbers, riding above the finger; else, under a pointer, the
            // curve at its place.
            Canvas { ctx, size in
                let sc = CurveScale(width: size.width, height: size.height, range: range)
                if let d = dragging, let b = preset.bands[safe: d] {
                    let x = sc.x(min(EqMath.hi, max(EqMath.lo, b.freq)))
                    ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: sc.padT)); $0.addLine(to: CGPoint(x: x, y: sc.height - sc.padB)) }, with: .color(Palette.on.opacity(0.3)), lineWidth: 1)
                    let value = b.kind.hasGain ? "\(s.signed(b.gain)) \(s.t("unit.db"))" : "Q \(s.num(b.q, maxFraction: 2))"
                    readout(&ctx, sc, x: x, text: "\(s.hertz(b.freq))   \(value)", above: sc.y(EqMath.nodeDb(b)))
                } else if let hx = hoverX, hx >= 0, hx <= size.width {
                    let f = sc.fx(hx)
                    let preamp = EqMath.effectivePreamp(preset)
                    let db = EqDesign(preset).shape(f, 0) + EqMath.channelGainDb(preset, 0, preamp: preamp)
                    ctx.stroke(Path { $0.move(to: CGPoint(x: hx, y: sc.padT)); $0.addLine(to: CGPoint(x: hx, y: sc.height - sc.padB)) }, with: .color(Palette.outline), style: StrokeStyle(lineWidth: 1, dash: [1, 3]))
                    readout(&ctx, sc, x: hx, text: "\(s.hertz(f))   \(s.signed(db)) \(s.t("unit.db"))", above: nil)
                }
            }
        }
        // A new preset, the EQ on or off, Compare, another band chosen: the curve morphs.
        .animation(Motion.content, value: Morph(preset: preset, dim: dim, selected: selected))
        .accessibilityHidden(true)
    }

    /// What, changing, morphs the curve: another preset, the EQ on or off or compared, a band
    /// added or taken away or chosen. (A drag changes none of it: the curve follows the finger.)
    private struct Morph: Equatable {
        var name: String
        var bands: Int
        var dim: Bool
        var selected: Int?

        init(preset: EqPreset, dim: Bool, selected: Int?) {
            name = preset.name
            bands = preset.bands.count
            self.dim = dim
            self.selected = selected
        }
    }

    private func drawGrid(_ ctx: inout GraphicsContext, _ sc: CurveScale) {
        for f in EqMath.gridHz {
            let x = sc.x(f)
            ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: sc.padT)); $0.addLine(to: CGPoint(x: x, y: sc.height - sc.padB)) }, with: .color(Palette.on.opacity(EqMath.isDecade(f) ? 0.13 : 0.06)), lineWidth: 1)
        }
        let step = EqMath.dbStep(range)
        for db in EqMath.dbLines(range) {
            let y = sc.y(Double(db))
            ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: sc.width, y: y)) }, with: .color(Palette.on.opacity(db == 0 ? 0.26 : 0.06)), lineWidth: 1)
            if db != 0 && db % (step * 2) == 0 {
                // Above its line, but the top one under it (above is out of the plot).
                let top = db == range
                ctx.draw(Text("\(db > 0 ? "+" : "−")\(s.num(abs(db)))").font(BrandType.figures).foregroundStyle(Palette.mistDim), at: CGPoint(x: 4, y: top ? y + 2 : y - 2), anchor: top ? .topLeading : .bottomLeading)
            }
        }
        for f in EqMath.labelHz {
            let anchor: UnitPoint = f == EqMath.lo ? .bottomLeading : f == EqMath.hi ? .bottomTrailing : .bottom
            let x = f == EqMath.lo ? 4 : f == EqMath.hi ? sc.width - 4 : sc.x(f)
            ctx.draw(Text(s.hertzTick(f)).font(BrandType.figures).foregroundStyle(Palette.mistDim), at: CGPoint(x: x, y: sc.height - 4), anchor: anchor)
        }
    }

    /// A line of numbers on a dark plate: riding above the finger at `above` (the dragged dot's
    /// height; beside it, toward the middle, where the top leaves no room), or at the top of the
    /// plot; kept inside it.
    private func readout(_ ctx: inout GraphicsContext, _ sc: CurveScale, x: Double, text: String, above: Double?) {
        let resolved = ctx.resolve(Text(text).font(BrandType.label.monospacedDigit()).foregroundStyle(Palette.on))
        let size = resolved.measure(in: CGSize(width: sc.width, height: 40))
        var left = min(max(x - size.width / 2, 10), sc.width - size.width - 10)
        var top = sc.padT + 4
        if let above {
            // Clear of a fingertip over the dot.
            let over = above - 44 - size.height
            if over >= sc.padT + 2 {
                top = over
            } else {
                top = min(max(above - size.height / 2, sc.padT + 2), sc.height - sc.padB - size.height - 4)
                let toRight = x < sc.width / 2
                left = toRight ? x + 30 : x - 30 - size.width
                left = min(max(left, 10), sc.width - size.width - 10)
            }
        }
        let plate = CGRect(x: left - 6, y: top - 2, width: size.width + 12, height: size.height + 4)
        ctx.fill(Path(roundedRect: plate, cornerRadius: 6), with: .color(Palette.ink.opacity(0.85)))
        ctx.draw(resolved, at: CGPoint(x: left, y: top), anchor: .topLeading)
    }
}

/// A band's dot: its number (L or R for one channel), lit when selected, dashed when off, a
/// little larger while dragged. The touch target around it is the size of a finger.
private struct BandDot: View {
    let index: Int
    let channels: BandChannels
    let enabled: Bool
    let selected: Bool
    let dragging: Bool
    let dim: Bool
    @Environment(\.strings) private var s

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ink = dim ? Palette.mist : Palette.violet
        let r: CGFloat = 11
        ZStack {
            // Under the finger: a soft halo in the signal's violet.
            Circle()
                .fill(Palette.violet.opacity(dragging ? 0.28 : 0))
                .scaleEffect(dragging && !reduceMotion ? 1.9 : 1)
            Circle()
                .fill(selected ? ink : Palette.ink)
            Circle()
                .strokeBorder(enabled ? Palette.on : Palette.mistDim, style: StrokeStyle(lineWidth: 1.5, dash: enabled ? [] : [2, 2]))
            Text(channels == .left ? "L" : channels == .right ? "R" : s.num(index + 1))
                .font(.custom("BarlowSemiCondensed-SemiBold", size: 11, relativeTo: .caption2))
                .foregroundStyle(selected ? Palette.ink : enabled ? Palette.on : Palette.mistDim)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .frame(width: r * 2, height: r * 2)
        // Taken, it grows at once; let go, it settles.
        .scaleEffect(dragging && !reduceMotion ? 13.0 / 11 : 1)
        .opacity(dim ? 0.6 : 1)
        .frame(width: 44, height: 44)
        .contentShape(Circle())
        .animation(dragging ? Motion.press : Motion.control, value: dragging)
    }
}

/// A band as VoiceOver finds it on the curve: its frequency and its gain (its Q for a kind
/// without a gain), each adjustable (up and down by a sixth of an octave, a decibel, a step
/// of Q), the band selected as it is adjusted.
private struct BandAccessibility: View {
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
                .frame(width: 44, height: 22)
                .accessibilityElement()
                .accessibilityLabel(s.list(name, kind, s.t("eq.col.freq")))
                .accessibilityValue(s.hertz(band.freq))
                .accessibilityAdjustableAction { direction in
                    eq.selectedBand = index
                    eq.patchBand(index) { $0.freq = EqMath.steppedF($0.freq, up: direction == .increment, big: true) }
                }
                .accessibilityAction(named: s.t("eq.removeBand", ["n": s.num(index + 1)])) { eq.removeBand(index) }
            Color.clear
                .frame(width: 44, height: 22)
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

#if os(macOS)
/// The scroll wheel over a dot: its Q (the web's wheel: 6 % a step).
private struct WheelQ: ViewModifier {
    let width: CGFloat
    let height: CGFloat
    let hover: CGPoint?
    @Environment(AppModel.self) private var model
    @State private var monitor: Any?
    @State private var box = HoverBox()

    func body(content: Content) -> some View {
        content
            .onChange(of: hover, initial: true) { _, now in box.at = now }
            .onChange(of: model.eq.range, initial: true) { _, now in box.range = now }
            .onChange(of: width, initial: true) { _, now in box.width = now }
            .onChange(of: height, initial: true) { _, now in box.height = now }
            .onAppear {
                let eq = model.eq
                let box = box
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    let dy = event.scrollingDeltaY
                    // (The monitor runs on the main thread.)
                    let used = MainActor.assumeIsolated { () -> Bool in
                        guard let at = box.at, dy != 0, let p = eq.draft else { return false }
                        let sc = CurveScale(width: box.width, height: box.height, range: box.range)
                        guard let i = p.bands.indices.first(where: { j in
                            let b = p.bands[j]
                            return hypot(sc.x(min(EqMath.hi, max(EqMath.lo, b.freq))) - at.x, sc.y(EqMath.nodeDb(b)) - at.y) < 18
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

/// Where the pointer is over the curve, for the wheel's monitor (which outlives a body).
@MainActor
private final class HoverBox {
    var at: CGPoint?
    var width: CGFloat = 0
    var height: CGFloat = 0
    var range = 12
}
#endif
