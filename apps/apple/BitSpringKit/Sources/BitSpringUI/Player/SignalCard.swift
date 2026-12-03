import BitSpringModel
import CoreText
import SwiftUI

/// The Signal face: the lamp and where the signal goes, the big rate and bit numbers with the
/// file's own format and the L/R meters set into a dark instrument screen, the File → Engine →
/// DAC → Headphones chain and the sentence that sums it up. A pane of glass, as on Android.
///
/// Where the whole card doesn't fit (a short window: the folded iPhone Duo, a phone on its
/// side), whole parts give way, never half a row: first the sentence, then the chain, then the
/// file line. The lamp, the numbers and the meters always stay.
struct SignalCard: View {
    let readout: Readout
    /// How many of the parts that may give way are shown: 3 all of them, 2 without the sentence,
    /// 1 without the chain too, 0 without the file line either.
    var parts = Self.allParts
    /// Changes with each new track or signal: the chain's cables light up again.
    var sweep = 0

    static let allParts = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHead(readout: readout)
                .padding(.horizontal, 6)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 0) {
                Numbers(readout: readout)
                    .padding(.bottom, parts >= 1 ? 0 : 12)
                if parts >= 1 {
                    Text(readout.source)
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                        .padding(.bottom, 12)
                }
                LevelMeters()
                    .padding(.bottom, 8)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.well, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.top, 12)
            .padding(.bottom, parts >= 2 ? 14 : 0)
            if parts >= 2, let chain = readout.chain {
                ChainView(nodes: chain, links: readout.links, sweep: sweep)
                    .padding(.horizontal, 6)
                    .padding(.bottom, parts >= 3 ? 10 : 0)
            }
            if parts >= 3 {
                Text(readout.verdict)
                    .font(BrandType.small)
                    .foregroundStyle(readout.tone == .off ? Palette.mist : readout.tone.textColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }
        }
        .padding(16)
        .glassPane(in: RoundedRectangle(cornerRadius: 34, style: .continuous))
    }
}

/// The lamp (a dot and its word) and the output with its connection.
private struct CardHead: View {
    let readout: Readout

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { lamp; Spacer(minLength: 12); place }
            VStack(alignment: .leading, spacing: 4) { lamp; place }
        }
        .accessibilityElement(children: .combine)
    }

    private var lamp: some View {
        HStack(spacing: 8) {
            Circle().fill(readout.tone.dotColor).frame(width: 8, height: 8)
            Text(readout.lamp)
                .font(BrandType.label)
                .foregroundStyle(readout.tone.textColor)
                .lineLimit(1)
        }
    }

    @ViewBuilder private var place: some View {
        if let place = readout.place {
            Text(place)
                .font(BrandType.body)
                .foregroundStyle(Palette.mist)
                .lineLimit(1)
        }
    }
}

/// "192 kHz 32 bit", or "DSD128 DoP", or dashes with nothing playing. Each figure and its unit
/// are texts of their own: in one string, an Arabic unit next to a number pulls the number into
/// its right-to-left run and the line comes out scrambled.
private struct Numbers: View {
    let readout: Readout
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
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func pair(_ value: String, _ unit: String, dim: Bool, last: Bool) -> some View {
        Text(value)
            .font(BrandType.digits)
            .foregroundStyle(dim ? Palette.mistDim : Palette.on)
        Text(unit)
            .font(BrandType.unit)
            .foregroundStyle(Palette.mist)
            .padding(.leading, 6)
            .padding(.trailing, last ? 0 : 18)
    }
}

/// File → Engine → DAC → Headphones: brass cables where the signal goes through untouched,
/// violet dashes where it is changed.
private struct ChainView: View {
    let nodes: [ChainNode]
    let links: [String?]
    let sweep: Int
    /// The size the small text has at the reader's text size (as BrandType.small grows).
    @ScaledMetric(relativeTo: .footnote) private var textSize: CGFloat = 13

    var body: some View {
        ChainLayout {
            ForEach(Array(nodes.enumerated()), id: \.offset) { _, node in
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.name)
                        .font(BrandType.smallMedium)
                        .foregroundStyle(Palette.on)
                        .lineLimit(2)
                    Text(node.detail)
                        .font(BrandType.small)
                        .foregroundStyle(Palette.mist)
                        .lineLimit(3)
                }
                .accessibilityElement(children: .combine)
                .layoutValue(key: LongestWord.self, value: longestWord(node))
            }
            ForEach(Array(links.enumerated()), id: \.offset) { i, altered in
                Cable(altered: altered != nil, index: i, sweep: sweep)
            }
        }
    }

    /// The width of the node's longest word: the narrowest it gets without breaking one.
    private func longestWord(_ node: ChainNode) -> CGFloat {
        func widest(_ text: String, _ font: String) -> CGFloat {
            let ctFont = CTFontCreateWithName(font as CFString, textSize, nil)
            return text.split(whereSeparator: \.isWhitespace).map { word in
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(word), attributes: [.init(kCTFontAttributeName as String): ctFont]))
                return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            }.max() ?? 0
        }
        return ceil(max(widest(node.name, "Barlow-Medium"), widest(node.detail, "Barlow-Regular"))) + 1
    }
}

private struct LongestWord: LayoutValueKey {
    static let defaultValue: CGFloat? = nil
}

/// One link of the chain: a brass bar, or violet dashes. When the chain shows and with each new
/// track or signal the cables light up one after another from the file's end (Display.svelte's
/// `light-up`: 420 ms each, 160 ms apart); with Reduce Motion they are simply there.
private struct Cable: View {
    let altered: Bool
    let index: Int
    let sweep: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = true

    var body: some View {
        Canvas { context, size in
            if !altered {
                context.fill(Capsule().path(in: CGRect(origin: .zero, size: size)), with: .color(Palette.brass))
            } else {
                var x: CGFloat = 0
                while x < size.width {
                    let w = min(6, size.width - x)
                    context.fill(Capsule().path(in: CGRect(x: x, y: 0, width: w, height: size.height)), with: .color(Palette.violet))
                    x += 9
                }
            }
        }
        .frame(width: 16, height: 3)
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
            withAnimation(.timingCurve(0.2, 0.7, 0.2, 1, duration: 0.42).delay(Double(index) * 0.16)) { lit = true }
        }
    }
}

/// Lays the chain out in one row: the four nodes, each with a cable after it but the last.
/// Each node gets the width its words want on one line when the row allows it; otherwise its
/// words wrap, the room going to the nodes that need it most (Android's Chain layout).
private struct ChainLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        let placed = measure(width: width, subviews: subviews)
        return CGSize(width: width, height: placed.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placed = measure(width: bounds.width, subviews: subviews)
        let n = placed.widths.count
        let cables = Array(subviews.dropFirst(n))
        let cableWidth = cables.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width }
        let free = bounds.width - placed.widths.reduce(0, +) - cableWidth
        let gap = cables.isEmpty ? 0 : free / CGFloat(2 * cables.count)
        var x = bounds.minX
        for i in 0..<n {
            let size = subviews[i].sizeThatFits(ProposedViewSize(width: placed.widths[i], height: nil))
            subviews[i].place(at: CGPoint(x: x, y: bounds.midY - size.height / 2), proposal: ProposedViewSize(width: placed.widths[i], height: size.height))
            x += placed.widths[i]
            if i < cables.count {
                x += gap
                let c = cables[i].sizeThatFits(.unspecified)
                cables[i].place(at: CGPoint(x: x, y: bounds.midY - c.height / 2), proposal: .unspecified)
                x += c.width + gap
            }
        }
    }

    private func measure(width: CGFloat, subviews: Subviews) -> (widths: [CGFloat], height: CGFloat) {
        let n = (subviews.count + 1) / 2
        let nodes = Array(subviews.prefix(n))
        let cables = Array(subviews.dropFirst(n))
        let minGap: CGFloat = 6
        let available = max(CGFloat(n), width - cables.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width + 2 * minGap })
        let most = nodes.map { $0.sizeThatFits(.unspecified).width }
        // The narrowest a node gets without breaking a word: its longest word.
        let least = zip(nodes, most).map { node, most in min(node[LongestWord.self] ?? most, most) }
        let widths: [CGFloat]
        if most.reduce(0, +) <= available {
            widths = most
        } else if least.reduce(0, +) <= available {
            let spare = available - least.reduce(0, +)
            let want = zip(most, least).map { $0 - $1 }
            let wantAll = max(want.reduce(0, +), 1)
            widths = least.enumerated().map { $1 + spare * want[$0] / wantAll }
        } else {
            widths = Array(repeating: available / CGFloat(n), count: n)
        }
        let height = zip(nodes, widths).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max() ?? 0
        return (widths, height)
    }
}

/// The signal in one line, under the cover: lamp, "FLAC 192/24 → 192/32", and the way up to
/// the full readout.
struct SignalStrip: View {
    let readout: Readout
    /// Say the error's reason here (unless the title row says it: a track that couldn't start).
    var showsError = true
    let open: () -> Void
    @Environment(\.strings) private var s

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Circle().fill(readout.tone.dotColor).frame(width: 8, height: 8)
                Text(readout.lamp)
                    .font(BrandType.label)
                    .foregroundStyle(readout.tone.textColor)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 12)
                if let rates = readout.rates {
                    Text(rates)
                        .font(BrandType.rates)
                        .foregroundStyle(Palette.on)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .environment(\.layoutDirection, .leftToRight)
                } else if readout.tone == .alarm && showsError {
                    Text(readout.verdict)
                        .font(BrandType.small)
                        .foregroundStyle(Palette.mist)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.mist)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassPane(in: RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
        .accessibilityLabel(s.list(readout.lamp, readout.rates ?? (readout.tone == .alarm && showsError ? readout.verdict : nil)))
        .accessibilityHint(s.t("np.openSignal"))
    }
}
