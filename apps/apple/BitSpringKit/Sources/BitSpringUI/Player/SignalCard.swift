import BitSpringModel
import SwiftUI

/// The signal card's sizes: the phone's (design/mock iphone-signal.html `.phone .instrument`)
/// and the unfolded Duo's (duo-open.html `.duo .instrument`).
struct CardMetrics: Equatable {
    var radius: CGFloat
    var padding: EdgeInsets
    var displayRadius: CGFloat
    var displayPadding: EdgeInsets
    var rate: CGFloat
    var chainGap: CGFloat
    var chainName: CGFloat
    var chainDetail: CGFloat

    var compact = false

    static let landscape = CardMetrics(
        radius: 20, padding: EdgeInsets(top: 9, leading: 12, bottom: 10, trailing: 12),
        displayRadius: 12, displayPadding: EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12),
        rate: 36, chainGap: 7, chainName: 12.5, chainDetail: 11.5, compact: true
    )
    static let phone = CardMetrics(
        radius: 26, padding: EdgeInsets(top: 14, leading: 16, bottom: 15, trailing: 16),
        displayRadius: 16, displayPadding: EdgeInsets(top: 14, leading: 16, bottom: 12, trailing: 16),
        rate: 46, chainGap: 8, chainName: 13, chainDetail: 12
    )
    static let duo = CardMetrics(
        radius: 22, padding: EdgeInsets(top: 13, leading: 15, bottom: 14, trailing: 15),
        displayRadius: 13, displayPadding: EdgeInsets(top: 14, leading: 18, bottom: 13, trailing: 18),
        rate: 44, chainGap: 7, chainName: 12.5, chainDetail: 11.5
    )
}

/// The Signal face's card (design/mock `.instrument`): one pane of the system's glass with the
/// state line (the lamp in the signal's colour, the output and its connection), the dark display
/// set into it (the rate and bits, the file's own format, the L/R meters with their scale and
/// the held peak in the signal's colour), the chain of four stations joined by lines, and the
/// sentence. The display is not glass: it is the app's own inset screen.
///
/// Where the whole card doesn't fit (a short window: the folded iPhone Duo, a phone on its
/// side, a large text size), whole parts give way, never half a row: first the sentence, then
/// the chain, then the file line. The lamp, the numbers and the meters always stay.
struct SignalCard: View {
    let readout: Readout
    /// How many of the parts that may give way are shown: 3 all of them, 2 without the sentence,
    /// 1 without the chain too, 0 without the file line either.
    var parts = Self.allParts
    /// Changes with each new track or signal: the chain's lines light up again.
    var sweep = 0
    var metrics = CardMetrics.phone
    /// Under the verdict, with it: the way to Bit-perfect mode (``BitPerfectModeLink``).
    var hint: AnyView?

    static let allParts = 3

    var body: some View {
        let colour = Look.tone(readout.tone)
        VStack(alignment: .leading, spacing: 0) {
            StateLine(readout: readout, colour: colour)
            InsetDisplay(readout: readout, showsFile: parts >= 1, metrics: metrics)
                .padding(.top, metrics.compact ? 6 : 11)
            if parts >= 2, let chain = readout.chain {
                ChainView(nodes: chain, links: readout.links, sweep: sweep, metrics: metrics)
                    .padding(.top, 15)
            }
            if parts >= 3 {
                Text(readout.verdict)
                    .font(Look.font(.regular, 13.5, .footnote))
                    .foregroundStyle(colour)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentTransition(.opacity)
                    .padding(.top, 11)
                if let hint {
                    hint.padding(.top, 12)
                }
            }
        }
        .padding(metrics.padding)
        .glassPane(in: RoundedRectangle(cornerRadius: metrics.radius, style: .continuous))
        // The state's words and colour cross-fade into the new state's.
        .animation(Motion.signal, value: readout.lamp)
        .animation(Motion.signal, value: readout.verdict)
        .animation(Motion.signal, value: readout.tone)
        .accessibilityElement(children: .contain)
    }
}

/// The lamp (a dot with its glow and the word, 14 semibold in the signal's colour) and the
/// output with its connection (14, mist), on one line; under each other where they don't fit.
private struct StateLine: View {
    let readout: Readout
    let colour: Color

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 9) { lamp; Spacer(minLength: 9); place }
            VStack(alignment: .leading, spacing: 4) { lamp; place }
        }
        .accessibilityElement(children: .combine)
    }

    private var lamp: some View {
        HStack(spacing: 9) {
            SignalDot(tone: readout.tone, colour: colour)
            Text(readout.lamp)
                .font(Look.font(.semibold, 14, .subheadline))
                .foregroundStyle(colour)
                .lineLimit(1)
                .contentTransition(.opacity)
        }
    }

    @ViewBuilder private var place: some View {
        if let place = readout.place {
            Text(place)
                .font(Look.font(.regular, 14, .subheadline))
                .foregroundStyle(Look.mist)
                .lineLimit(1)
        }
    }
}

/// The dark display set into the card (`.display`): a recessed screen lit from nothing, the
/// numbers, the file line and the meters in one column.
private struct InsetDisplay: View {
    let readout: Readout
    let showsFile: Bool
    let metrics: CardMetrics
    @Environment(\.strings) private var s

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: metrics.displayRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 4) {
            // The figures are what the DAC gets, the line under them the file: said, as the two
            // differ (a 24-bit file in a DAC's 32-bit words reads "32 bit").
            if readout.atDac {
                Text(s.t("signal.atDac"))
                    .font(Look.font(.regular, 13.5, .footnote))
                    .foregroundStyle(Look.mist)
                    .lineLimit(1)
            }
            Numbers(readout: readout, size: metrics.rate)
            if showsFile {
                Text(readout.source)
                    .font(Look.font(.regular, 13.5, .footnote))
                    .foregroundStyle(Look.mist)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LevelMeters(compact: metrics.compact)
                .padding(.top, metrics.compact ? 2 : 8)
        }
        .padding(metrics.displayPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            shape.fill(LinearGradient(colors: [Color(hex: 0x03070C, opacity: 0.78), Color(hex: 0x060B10, opacity: 0.66)], startPoint: .top, endPoint: .bottom))
        }
        // The screen's own depth: dark along its top, a faint rim, shadow falling inside.
        .overlay {
            shape.strokeBorder(Color.white.opacity(0.05), lineWidth: 1)
        }
        .overlay {
            shape.fill(LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .clear, location: 0.22)], startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
        }
    }
}

/// "192 kHz 32 bit", or "DSD128 DoP", or dashes with nothing playing: Barlow Semi Condensed 600
/// at `size`, the units 19 in mist, 5 after a number and 16 before the next. Each figure and its
/// unit are texts of their own: in one string, an Arabic unit next to a number pulls the number
/// into its right-to-left run and the line comes out scrambled.
private struct Numbers: View {
    let readout: Readout
    let size: CGFloat
    @Environment(\.strings) private var s

    var body: some View {
        let dim = readout.rate == nil && readout.dsd == nil
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let dsd = readout.dsd {
                pair(dsd, "DoP", dim: false, last: true)
            } else {
                pair(readout.rate ?? "– –", s.t("unit.khz"), dim: dim, last: false)
                pair(readout.bits ?? "– –", s.t("unit.bit"), dim: dim, last: true)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        // (The line box is the numerals' own, 0.98 of their size: no leading above them.)
        .padding(.vertical, -size * 0.12)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func pair(_ value: String, _ unit: String, dim: Bool, last: Bool) -> some View {
        Text(value)
            .font(Look.font(.displaySemibold, size, .largeTitle, num: true))
            .foregroundStyle(dim ? Color.white.opacity(0.3) : Look.porcelain)
            // A new rate or depth rolls its digits.
            .contentTransition(.numericText(value: Double(value) ?? 0))
            .animation(Motion.content, value: value)
        Text(unit)
            .font(Look.font(.displayMedium, 19, .title3))
            .foregroundStyle(Look.mist)
            .padding(.leading, 5)
            .padding(.trailing, last ? 0 : 16)
    }
}

/// File → Engine → DAC → Headphones (`.chain`): the stations (their name semibold, what each
/// does under it in mist), joined by 2-point lines, the lines sharing
/// what is left of the row (never shorter than 10: the stations' words wrap first). Each line is
/// in its own colour (``Readout/links``, as in the other apps): brass where the signal passes
/// untouched, violet dashes where it is changed. When the chain shows and with each new track or signal
/// the lines light up one after another from the file's end (Display.svelte's `light-up`, in
/// `Motion.content`, three `Motion.stagger` apart); with Reduce Motion they are simply there.
private struct ChainView: View {
    let nodes: [ChainNode]
    let links: [String?]
    let sweep: Int
    let metrics: CardMetrics

    var body: some View {
        HStack(alignment: .top, spacing: metrics.chainGap) {
            ForEach(Array(nodes.enumerated()), id: \.offset) { i, node in
                if i > 0 {
                    let altered = i - 1 < links.count && links[i - 1] != nil
                    Cable(colour: altered ? Look.violet : Look.brass, dashed: altered, index: i - 1, sweep: sweep)
                        .frame(minWidth: 10, maxWidth: .infinity)
                        .padding(.top, 8)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(node.name)
                        .font(Look.font(.semibold, metrics.chainName, .footnote))
                        .foregroundStyle(Look.porcelain)
                    Text(node.detail)
                        .font(Look.font(.regular, metrics.chainDetail, .caption))
                        .foregroundStyle(Look.mist)
                }
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct Cable: View {
    let colour: Color
    let dashed: Bool
    let index: Int
    let sweep: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = true

    var body: some View {
        Canvas { context, size in
            if dashed {
                var x: CGFloat = 0
                while x < size.width {
                    context.fill(Capsule().path(in: CGRect(x: x, y: 0, width: min(5, size.width - x), height: size.height)), with: .color(colour))
                    x += 8
                }
            } else {
                context.fill(Capsule().path(in: CGRect(origin: .zero, size: size)), with: .color(colour.opacity(0.9)))
            }
        }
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
            withAnimation(Motion.content.delay(Double(index) * 3 * Motion.stagger)) { lit = true }
        }
    }
}

/// The signal in one line (`.strip1`): the lamp in the signal's colour and "FLAC 192/24 →
/// 192/32" (or the error's reason), on a pane of the system's glass. It floats on the cover's
/// lower edge (and under the words on the Lyrics face); a tap opens the Signal face.
struct SignalChip: View {
    let readout: Readout
    /// Say the error's reason here (unless the title says it: a track that couldn't start).
    var showsError = true
    /// Over artwork: the glass carries a veil of the ground (the mock's `rgba(12,18,24,.5)`),
    /// so the lamp's brass and violet keep their contrast over a bright cover.
    var overArt = false
    let open: () -> Void
    @Environment(\.strings) private var s

    var body: some View {
        let colour = Look.tone(readout.tone)
        Button(action: open) {
            HStack(spacing: 9) {
                SignalDot(tone: readout.tone, colour: colour)
                Text(readout.lamp)
                    .font(Look.font(.semibold, 14, .subheadline))
                    .foregroundStyle(colour)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .layoutPriority(1)
                Spacer(minLength: 10)
                if let rates = readout.rates {
                    Text(rates)
                        .font(Look.font(.medium, 14, .subheadline, num: true))
                        .foregroundStyle(Look.porcelain)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .contentTransition(.opacity)
                        .environment(\.layoutDirection, .leftToRight)
                } else if readout.tone == .alarm && showsError {
                    Text(readout.verdict)
                        .font(Look.font(.regular, 13, .footnote))
                        .foregroundStyle(Look.mist)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
            // (A touch target of 44 points, the pane 40.)
            .contentShape(.interaction, Rectangle().inset(by: -2))
        }
        .buttonStyle(.plain)
        // The words cross-fade with the signal.
        .animation(Motion.signal, value: readout.lamp)
        .animation(Motion.signal, value: readout.rates)
        .animation(Motion.signal, value: readout.tone)
        .glassPane(in: RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: true, tint: overArt ? Color(hex: 0x0C1218, opacity: 0.5) : nil)
        .accessibilityLabel(s.list(readout.lamp, readout.rates ?? (readout.tone == .alarm && showsError ? readout.verdict : nil)))
        .accessibilityHint(s.t("np.openSignal"))
    }
}

/// The signal's lamp: a dot in its colour with its glow (none with nothing playing). When the
/// state changes it pulses once, softly, and settles (`Motion.control` out, `Motion.signal` back).
struct SignalDot: View {
    let tone: Tone
    let colour: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(tone == .off ? Color.white.opacity(0.13) : colour)
            .frame(width: 7, height: 7)
            .phaseAnimator([false, true], trigger: tone) { dot, pulse in
                dot.scaleEffect(pulse && !reduceMotion ? Moves.lampPulse : 1)
                    .shadow(color: tone == .off ? .clear : colour.opacity(0.7), radius: pulse ? 7 : 4)
            } animation: { pulse in
                pulse ? Motion.control : Motion.signal
            }
    }
}

/// Under the Signal face's verdict, where the signal isn't bit-perfect and the output can have
/// Bit-perfect mode (Android's BitPerfectModeLink): the way to it, in the output's sheet or
/// popover, where the mode is turned on.
struct BitPerfectModeLink: View {
    let open: () -> Void
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(s.t("bp.signalHint"))
                .font(Look.font(.regular, 13, .footnote))
                .foregroundStyle(Palette.mist)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: open) {
                Text(s.t("bp.title"))
                    .font(BrandType.labelLarge)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 32)
            }
            .glassButton()
            .tint(Palette.porcelain)
        }
    }
}
