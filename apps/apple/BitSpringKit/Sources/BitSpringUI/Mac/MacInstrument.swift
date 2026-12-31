#if os(macOS)
import BitSpringModel
import CoreText
import SwiftUI

/// The signal card (design/mock/mac-player.html `.instrument`, from the web UI's Display.svelte):
/// one pane of glass (radius 22, 14 18 16 in) with the state line (the lamp in the signal's
/// colour, the output with its connection), the dark display set into it (the rate and bits in
/// 52-point numerals with the file's own format under them, the L/R meters with their scale and
/// peak marks beside them, or under them where the column is narrower than 520), the chain of
/// four stations joined by lines that say each what it does to the signal, and the sentence; in
/// the Queue beside layout, the seek bar under it all (`foot`). Frosted glass with a lit rim
/// (``GlassPane``).
///
/// When the signal's state changes its lamp pulses once, softly, the state's word and the
/// sentence cross-fade and the colours follow in ``Motion/signal``.
struct MacInstrument: View {
    let readout: Readout
    let sweep: Int
    /// The column is narrower than 520: the meters go under the readout.
    let narrow: Bool
    /// What closes the card (the Queue beside layout's seek bar), 12 under the sentence.
    var foot: AnyView?
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let colour = Web.tone(readout.tone)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Circle()
                    .fill(readout.tone == .off ? Web.slate600 : colour)
                    .frame(width: 7, height: 7)
                    .boxShadows(Circle(), readout.tone == .off ? [] : [.outer(0, 0, 8, 0, colour.opacity(0.7))])
                    .phaseAnimator([false, true], trigger: readout.tone) { lamp, up in
                        lamp.scaleEffect(up && !reduceMotion ? MacMotion.lampPulse : 1)
                    } animation: { up in
                        up ? Motion.press : Motion.content
                    }
                Text(readout.lamp)
                    .font(Web.font(.semibold, 14))
                    .foregroundStyle(colour)
                    .contentTransition(.opacity)
                    .fixedSize()
                Spacer(minLength: 9)
                if let place = readout.place {
                    Text(place)
                        .font(Web.font(.regular, 14))
                        .foregroundStyle(Web.mist)
                        .truncationMode(.tail)
                }
            }
            .lineLimit(1)
            .frame(height: 17)
            .accessibilityElement(children: .combine)
            DarkDisplay(readout: readout, narrow: narrow)
                .padding(.top, 11)
            if let chain = readout.chain {
                MacChain(nodes: chain, links: readout.links, sweep: sweep)
                    .padding(.top, 15)
            }
            Text(readout.verdict)
                .font(Web.font(.regular, 13.5))
                .foregroundStyle(readout.tone == .off ? Web.mist : colour)
                .contentTransition(.opacity)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 11)
            // The way to Bit-perfect mode, under the verdict: something plays, not bit-perfect,
            // on an output that can have the mode and isn't in it.
            if model.store.offersBitPerfectMode {
                MacBitPerfectHint()
                    .padding(.top, 12)
                    .transition(.opacity)
            }
            if let foot {
                foot.padding(.top, 12)
            }
        }
        .animation(Motion.signal, value: readout.tone)
        .animation(Motion.content, value: readout.lamp)
        .animation(Motion.content, value: readout.verdict)
        .animation(Motion.content, value: model.store.offersBitPerfectMode)
        .padding(EdgeInsets(top: 14, leading: 18, bottom: 16, trailing: 18))
        .padding(1)
        .glassPane(RoundedRectangle(cornerRadius: 22, style: .circular), .readout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: readout.lamp))
    }
}

/// The dark display set into the card: a deeper glass, lit from nothing, shadowed inside.
private struct DarkDisplay: View {
    let readout: Readout
    let narrow: Bool
    @Environment(\.strings) private var s

    var body: some View {
        Group {
            if narrow {
                VStack(alignment: .leading, spacing: 6) {
                    atDac
                    numbers
                    file
                    MacMeters().padding(.top, 8)
                }
            } else {
                HStack(alignment: .center, spacing: 30) {
                    VStack(alignment: .leading, spacing: 6) {
                        atDac
                        numbers
                        file
                    }
                    .fixedSize()
                    MacMeters()
                }
            }
        }
        .padding(EdgeInsets(top: 14, leading: 18, bottom: 13, trailing: 18))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 13, style: .circular)
                .fill(LinearGradient(colors: [Color(.sRGB, red: 3 / 255, green: 7 / 255, blue: 12 / 255, opacity: 0.78), Color(.sRGB, red: 6 / 255, green: 11 / 255, blue: 16 / 255, opacity: 0.66)], startPoint: .top, endPoint: .bottom))
        }
        .boxShadows(RoundedRectangle(cornerRadius: 13, style: .circular), [
            .inset(0, 1, 0, 0, .black.opacity(0.6)),
            .inset(0, 0, 0, 1, .white.opacity(0.05)),
            .inset(0, 10, 24, 0, .black.opacity(0.35)),
        ])
    }

    /// Over the figures: they are what the DAC gets, the line under them the file (a 24-bit
    /// file in a DAC's 32-bit words reads "32 bit"). Nothing with nothing playing.
    @ViewBuilder
    private var atDac: some View {
        if readout.atDac {
            Text(s.t("signal.atDac"))
                .font(Web.font(.regular, 13.5))
                .foregroundStyle(Web.mist)
                .lineLimit(1)
        }
    }

    /// "192 kHz 32 bit", or "DSD128 DoP", or dashes with nothing playing: 52-point numerals
    /// (line-height 0.98), their units 19 points in mist, 5 after and 16 before the next.
    /// Each figure and unit a text of its own (an Arabic unit must not pull a number into its run).
    private var numbers: some View {
        let dim = readout.rate == nil && readout.dsd == nil
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let dsd = readout.dsd {
                pair(dsd, "DoP", dim: false, last: true)
            } else {
                pair(readout.rate ?? "– –", s.t("unit.khz"), dim: dim, last: false)
                pair(readout.bits ?? "– –", s.t("unit.bit"), dim: dim, last: true)
            }
        }
        .lineLimit(1)
        .cssBox(.displaySemibold, 52, 0.98)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func pair(_ value: String, _ unit: String, dim: Bool, last: Bool) -> some View {
        Text(value)
            .font(Web.font(.displaySemibold, 52, num: true))
            .foregroundStyle(dim ? Web.slate500 : Web.porcelain)
            // (The rate and the depth roll to their new figures.)
            .contentTransition(.numericText())
            .animation(Motion.content, value: value)
        Text(unit)
            .font(Web.font(.displayMedium, 19))
            .foregroundStyle(Web.mist)
            .padding(.leading, 5)
            .padding(.trailing, last ? 0 : 16)
    }

    private var file: some View {
        Text(readout.source)
            .contentTransition(.opacity)
            .animation(Motion.content, value: readout.source)
            .font(Web.font(.regular, 13.5))
            .foregroundStyle(Web.mist)
            .lineLimit(1)
            // (A track waiting to resume is named here: a long title ends in "…" at about the
            // figures' width rather than taking the meters' room.)
            .frame(idealWidth: readout.restored ? 250 : nil, alignment: .leading)
            .frame(height: 17)
    }
}

extension View {
    /// The box CSS gives a line of `size`-point text in `face` at a `lineHeight` below its
    /// natural one: the glyphs' box, centred, cut to the line's height (half the difference off
    /// the top, half off the bottom).
    func cssBox(_ face: Web.Face, _ size: CGFloat, _ lineHeight: CGFloat) -> some View {
        let font = CTFontCreateWithName(face.rawValue as CFString, size, nil)
        let natural = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        let cut = (natural - size * lineHeight) / 2
        return padding(.top, -cut).padding(.bottom, -cut)
    }
}

/// The labels and scale stay in the SwiftUI layout. Only the native meter surface
/// redraws when a segment, peak, or decibel figure changes.
struct MacMeters: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(verbatim: "L").frame(height: 14)
                    Text(verbatim: "R").frame(height: 14)
                }
                .font(Web.font(.regular, 12))
                .foregroundStyle(Web.mockMistDim)
                .frame(width: 12, alignment: .leading)
                MacMeterDisplay(store: model.store, playing: model.store.playing, signal: model.store.signal)
                    .frame(height: 35)
            }
            MeterScale()
                .padding(.leading, 21)
                .padding(.trailing, 39)
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

/// −60 … 0 under the meters, each figure under its own decibels (the first and the last flush
/// with the meter's ends).
private struct MeterScale: View {
    private static let marks: [Double] = [-60, -40, -20, -12, -6, 0]

    var body: some View {
        GeometryReader { geo in
            ForEach(Self.marks, id: \.self) { d in
                let text = d == 0 ? "0" : String(Int(d)).replacingOccurrences(of: "-", with: "−")
                let x = geo.size.width * (d + 60) / 60
                Text(verbatim: text)
                    .font(Web.font(.regular, 10.5, num: true))
                    .foregroundStyle(Web.mockMistDim)
                    .fixedSize()
                    .frame(width: 40, alignment: d == -60 ? .leading : d == 0 ? .trailing : .center)
                    .position(x: d == -60 ? x + 20 : d == 0 ? x - 20 : x, y: 6.5)
            }
        }
        .frame(height: 13)
    }
}

/// File → Engine → DAC → Headphones: the stations (13.5 semibold, what each does under it in
/// 12.5), joined by 2-point lines, 12 apart, the lines sharing what is left of the row (never
/// shorter than 10: the stations' words wrap first). Each line is in its own colour
/// (``Readout/links``, as in the other apps): brass where the signal passes untouched, violet
/// dashes where it is changed, so the chain shows at which step that is. When the chain shows
/// and with each new track or signal the lines light up one after another from the file's end
/// (Display.svelte's `light-up`, in ``Motion/content`` each, ``MacMotion/chainStep`` apart); with
/// Reduce Motion they are there.
private struct MacChain: View {
    let nodes: [ChainNode]
    let links: [String?]
    let sweep: Int

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(Array(nodes.enumerated()), id: \.offset) { i, node in
                if i > 0 {
                    MacCable(altered: i - 1 < links.count && links[i - 1] != nil, index: i - 1, sweep: sweep)
                        .frame(minWidth: 10, maxWidth: .infinity)
                        .padding(.top, 8)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(node.name)
                        .font(Web.font(.semibold, 13.5))
                        .foregroundStyle(Web.porcelain)
                        .frame(minHeight: 13.5 * 1.25)
                    Text(node.detail)
                        .font(Web.font(.regular, 12.5))
                        .foregroundStyle(Web.mist)
                        .frame(minHeight: 12.5 * 1.25)
                }
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct MacCable: View {
    let altered: Bool
    let index: Int
    let sweep: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = true

    var body: some View {
        CableLine(dashed: altered)
            .fill(altered ? Web.violet : Web.brass.opacity(0.9))
            .frame(height: 2)
            // (From the leading end: the signal's direction in a right-to-left language too.)
            .scaleEffect(x: lit ? 1 : 0, anchor: .leading)
            .opacity(lit ? 1 : 0.2)
            .accessibilityHidden(true)
            .task(id: sweep) {
                guard !reduceMotion else {
                    lit = true
                    return
                }
                var dark = Transaction()
                dark.disablesAnimations = true
                withTransaction(dark) { lit = false }
                try? await Task.sleep(for: .milliseconds(16))
                withAnimation(Motion.content.delay(Double(index) * MacMotion.chainStep)) { lit = true }
            }
    }
}

/// The line itself: whole, or in dashes of 5 with 3 between them (as the iPhone's).
private struct CableLine: Shape {
    let dashed: Bool

    func path(in rect: CGRect) -> Path {
        guard dashed else { return Capsule().path(in: rect) }
        var path = Path()
        for x in stride(from: rect.minX, to: rect.maxX, by: 8) {
            path.addPath(Capsule().path(in: CGRect(x: x, y: rect.minY, width: min(5, rect.maxX - x), height: rect.height)))
        }
        return path
    }
}

/// Under the verdict (Android's BitPerfectModeLink): what Bit-perfect mode would do here, and the
/// way to it, the output's popover, where it is turned on.
private struct MacBitPerfectHint: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.macPopovers) private var popovers

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            PopHint(s.t("bp.signalHint"))
            GlassKey(height: 30, padding: 12, action: open) {
                Text(s.t("bp.title")).font(Web.font(.medium, 13)).foregroundStyle(Web.porcelain)
            }
            .fixedSize()
        }
    }

    private func open() {
        if let popovers { popovers.open = .output } else { model.sheet = .output }
    }
}
#endif
