#if os(macOS)
import BitSpringModel
import CoreText
import SwiftUI

/// The signal card (design/mock/mac-player.html `.instrument`, from the web UI's Display.svelte):
/// one pane of glass (radius 22, 14 18 16 in) with the state line (the lamp in the signal's
/// colour, the output with its connection), the dark display set into it (the rate and bits in
/// 52-point numerals with the file's own format under them, the L/R meters with their scale and
/// peak marks beside them, or under them where the column is narrower than 520), the chain of
/// four stations joined by lines in the signal's colour, and the sentence.
///
/// When the signal's state changes its lamp pulses once, softly, the state's word and the
/// sentence cross-fade and the colours follow in ``Motion/signal``.
struct MacInstrument: View {
    let readout: Readout
    let sweep: Int
    /// The column is narrower than 520: the meters go under the readout.
    let narrow: Bool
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
                MacChain(nodes: chain, colour: colour, sweep: sweep)
                    .padding(.top, 15)
            }
            Text(readout.verdict)
                .font(Web.font(.regular, 13.5))
                .foregroundStyle(readout.tone == .off ? Web.mist : colour)
                .contentTransition(.opacity)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 11)
        }
        .animation(Motion.signal, value: readout.tone)
        .animation(Motion.content, value: readout.lamp)
        .animation(Motion.content, value: readout.verdict)
        .padding(EdgeInsets(top: 14, leading: 18, bottom: 16, trailing: 18))
        .padding(1)
        .glassSurface(RoundedRectangle(cornerRadius: 22, style: .circular))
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
                    numbers
                    file
                    MacMeters().padding(.top, 8)
                }
            } else {
                HStack(alignment: .center, spacing: 30) {
                    VStack(alignment: .leading, spacing: 6) {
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

/// L and R: 30 segments from −60 dB (gaps of 2.5), lit to the level, the held peak in the
/// signal's colour (red within 1 dB of full scale), the figure beside each, and the scale under
/// them. They ask the core once per 40 ms while music plays, and only until they have fallen
/// back to rest after it stops; between two answers they are drawn up to 60 times a second (the
/// release eased across the 40 ms, the attack at once), so they fall smoothly rather than in
/// 25 steps a second, and the drawing stops with them.
struct MacMeters: View {
    @Environment(AppModel.self) private var model
    @State private var meters = MacMeterFrames()
    @State private var running = false

    var body: some View {
        let playing = model.store.playing
        let peak = Web.live(model.store.signal)
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !running)) { time in
            VStack(spacing: 7) {
                row("L", 0, peak, time.date)
                row("R", 1, peak, time.date)
                MeterScale()
                    .padding(.leading, 21)
                    .padding(.trailing, 39)
                    .padding(.top, -1)
            }
        }
        // A level meter reads left to right in every language, like a scale.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
        .task(id: playing) {
            let start = ContinuousClock.now
            running = playing || !meters.now.atRest
            while playing || !meters.now.atRest {
                let peaks = playing ? await model.store.meter() : []
                let ms = start.duration(to: .now).components
                meters.step(peaks, nowMs: ms.seconds * 1000 + ms.attoseconds / 1_000_000_000_000_000)
                do { try await Task.sleep(for: MeterBallistics.frame) } catch { return }
            }
            // (One last frame drawn at rest, then the timeline stops.)
            try? await Task.sleep(for: MeterBallistics.frame)
            running = false
        }
    }

    private func row(_ name: String, _ channel: Int, _ peak: Color, _ date: Date) -> some View {
        let b = meters.now
        let level = meters.level(channel, at: date)
        return HStack(spacing: 9) {
            Text(verbatim: name)
                .font(Web.font(.regular, 12))
                .foregroundStyle(Web.mockMistDim)
                .frame(width: 12, alignment: .leading)
            Canvas { context, size in
                let gap: CGFloat = 2.5
                let n = MeterBallistics.segments
                let w = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
                let hold = b.holdSegment(channel)
                for i in 0..<n {
                    let db = MeterBallistics.segmentDb(i)
                    let lit = level >= db - 0.01
                    let color: Color = db > -1 && (lit || i == hold) ? Web.alarm : i == hold ? peak : lit ? Color(hex: 0xDFE6E3) : .white.opacity(0.10)
                    let rect = CGRect(x: CGFloat(i) * (w + gap), y: 0, width: w, height: size.height)
                    context.fill(RoundedRectangle(cornerRadius: 1.5, style: .circular).path(in: rect), with: .color(color))
                }
            }
            .frame(height: 11)
            Text(b.figure(channel))
                .font(Web.font(.regular, 12, num: true))
                .foregroundStyle(Web.mist)
                .frame(width: 30, alignment: .trailing)
        }
        .lineLimit(1)
        .frame(height: 14)
    }
}

/// The meters' ballistics, stepped by each answer from the core and read by every frame drawn
/// (not observed: the timeline redraws them): the level between two steps eased from the last
/// to the new where it falls, the new at once where it rises.
@MainActor
final class MacMeterFrames {
    private(set) var now = MeterBallistics()
    private var before = MeterBallistics()
    private var steppedAt = Date.distantPast

    func step(_ peaks: [Double], nowMs: Int64) {
        before = now
        now.step(peaks, nowMs: nowMs)
        steppedAt = Date()
    }

    func level(_ channel: Int, at date: Date) -> Double {
        let from = before.level[channel], to = now.level[channel]
        guard to < from else { return to }
        let k = min(1, max(0, date.timeIntervalSince(steppedAt) / 0.04))
        return from + (to - from) * k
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
/// 12.5), joined by 2-point lines in the signal's colour, 12 apart, the lines sharing what is
/// left of the row (never shorter than 10: the stations' words wrap first). When the chain shows
/// and with each new track or signal the lines light up one after another from the file's end
/// (Display.svelte's `light-up`, in ``Motion/content`` each, ``MacMotion/chainStep`` apart); with
/// Reduce Motion they are there.
private struct MacChain: View {
    let nodes: [ChainNode]
    let colour: Color
    let sweep: Int

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(Array(nodes.enumerated()), id: \.offset) { i, node in
                if i > 0 {
                    MacCable(colour: colour, index: i - 1, sweep: sweep)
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
    let colour: Color
    let index: Int
    let sweep: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = true

    var body: some View {
        Capsule()
            .fill(colour.opacity(0.9))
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
#endif
