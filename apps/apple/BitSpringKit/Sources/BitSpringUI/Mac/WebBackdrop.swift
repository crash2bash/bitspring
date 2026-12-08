#if os(macOS)
import BitSpringModel
import CoreGraphics
import SwiftUI

/// The Mac window's backdrop (design/mock/mac-player.html's `.ambient`): the design's ground,
/// the playing album's cover made into one small finished picture (backdrop.ts's, ported below:
/// its colours muted and blurred) overhanging the window by 12 % a side, darkened towards the
/// edges (glass.css `.ambient::after`), and the signal's glow
/// rising under the record's keys (`::after`: 420 × 220 round `glow`, the signal's colour at
/// 30 % fading out by 72 %), cross-faded on a new signal in ``Motion/ambient``.
struct WebBackdropLayers: View {
    let picture: CGImage?
    let signal: SignalState
    /// Where the glow stands, in the window (nil: none).
    var glow: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Web.ground
                if let picture {
                    Image(decorative: picture, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geo.size.width * 1.24, height: geo.size.height * 1.24)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .transition(.opacity)
                        .id(ObjectIdentifier(picture))
                }
                // A darkening towards the edges, over the cover (glass.css `.ambient::after`).
                CSSRadial(rx: 1.2, ry: 0.9, cx: 0.5, cy: 0.4, stops: [
                    .init(color: .clear, location: 0),
                    .init(color: Color(.sRGB, red: 5 / 255, green: 9 / 255, blue: 12 / 255, opacity: 0.4), location: 1),
                ])
                if let glow, geo.size.width > 0, geo.size.height > 0 {
                    ForEach([SignalState.bitPerfect, .processed], id: \.self) { tone in
                        CSSRadial(rx: 420 / geo.size.width, ry: 220 / geo.size.height, cx: glow.x / geo.size.width, cy: glow.y / geo.size.height, stops: [
                            .init(color: Web.live(tone).opacity(0.3), location: 0),
                            .init(color: Web.live(tone).opacity(0), location: 0.72),
                        ])
                        .opacity(signal == tone ? 1 : 0)
                    }
                }
            }
        }
        // The room's light: a new cover's backdrop and the signal's glow change slowly (the
        // first picture, at launch, with the window's one arranged moment).
        .animation(reduceMotion ? Motion.fade : MacLaunch.played ? Motion.ambient : Motion.content, value: picture.map(ObjectIdentifier.init))
        .animation(reduceMotion ? Motion.fade : Motion.ambient, value: signal)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}


/// The glass of the design (the header's keys and tab pills, the signal card's pane, the mini
/// player): the system's own Liquid Glass in the surface's shape (macOS 26 and later), which
/// bends and lights the backdrop as the mock can only draw it; before macOS 26 the system's thin
/// material in the same shape with the design's hairline. `interactive`: a key made of the
/// glass, which answers the pointer itself. Untinted: the glass carries no colour of the signal.
struct GlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var interactive = false

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(interactive ? Glass.regular.interactive() : Glass.regular, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Web.glassEdge, lineWidth: 1))
        }
    }
}

extension View {
    func glassSurface<S: InsettableShape>(_ shape: S, interactive: Bool = false) -> some View {
        modifier(GlassSurface(shape: shape, interactive: interactive))
    }
}

/// A pane of frosted glass as the Tauri app's glass look drew it (glass.css): the panes the
/// window is built of, under the header's system glass.
/// - `.readout`: the signal card. --glass-tint over the backdrop, the 1-point edge, the lit rim
///   (light along the top edge, a fainter one along the bottom, a faint ring) and the lift.
/// - `.panel`: the queue. Lighter: rgba(14, 20, 26, 0.24), the edge and a line of light along
///   its top, no lift.
/// The backdrop under them is already one blurred picture, so they need no blur of their own.
/// With Reduce Transparency the tint turns all but solid.
struct GlassPane<S: InsettableShape>: ViewModifier {
    enum Kind { case readout, panel }

    let shape: S
    let kind: Kind
    @Environment(\.accessibilityReduceTransparency) private var reduced

    func body(content: Content) -> some View {
        content
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(Web.glassEdge, lineWidth: 1))
            .boxShadows(shape, kind == .readout ? CSSShadow.rim + [CSSShadow.lift] : [CSSShadow.topLight])
    }

    private var fill: Color {
        switch kind {
        case .readout: Web.glassTint(reduced)
        case .panel: reduced ? Web.glassTint(true) : Web.panel
        }
    }
}

extension View {
    func glassPane<S: InsettableShape>(_ shape: S, _ kind: GlassPane<S>.Kind) -> some View {
        modifier(GlassPane(shape: shape, kind: kind))
    }
}

/// A round key of glass (glass.css `.keys .key`): --glass-quiet in a circle with the 1-point
/// edge, a little lighter under the pointer.
struct GlassDisc: View {
    let size: CGFloat
    var over = false

    var body: some View {
        Circle()
            .fill(over ? Color.white.opacity(0.11) : Web.glassQuiet)
            .overlay(Circle().strokeBorder(Web.glassEdge, lineWidth: 1))
            .frame(width: size, height: size)
            .animation(Motion.hover, value: over)
    }
}

/// Glass shapes that sit together (the tab pills, the header's keys) sampled and drawn as one,
/// so they blend where they come close (`GlassEffectContainer`).
struct GlassTogether<Content: View>: View {
    var spacing: CGFloat = 14
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// backdrop.ts's picture: the cover shrunk to 160 px, blurred (as far as 64 px of the drawn
/// cover), muted (saturation 1.05, brightness 0.8) at 85 % over the page's colour and the two
/// cool lights, then veiled darker over a bright cover. Worked out once per cover and window
/// size, never per frame.
enum WebAmbient {
    static let overscan = 0.12
    static let blur = 64.0
    static let size = 160.0
    /// (backdrop.ts mutes to 0.6 and 0.72; the Mac keeps more of the cover's colour, as the
    /// approved design has it.)
    static let saturate = 1.05
    static let brightness = 0.8
    static let opacity = 0.85
    static let base: [Double] = [9, 16, 21]
    /// (x, y, rx, ry, rgb, alpha), bottom first.
    static let lights: [(Double, Double, Double, Double, [Double], Double)] = [
        (0.85, 0.9, 0.55, 0.5, [48, 70, 120], 0.32),
        (0.2, 0.12, 0.5, 0.45, [52, 110, 124], 0.38),
    ]
    static let lightEnd = 0.72
    static let veil: [Double] = [6, 10, 14]
    /// The most the veil darkens (backdrop.ts stops at 0.62): with all of the picture kept, a
    /// near-white cover would leave the page a light grey that the dim small text (the shelf's
    /// years and formats) is hard to read on. Only covers brighter than about two-thirds of
    /// white on average go past 0.62.
    static let veilMost = 0.78
    /// How much of the web UI's picture is kept over the design's ground (#0b1217): all of it,
    /// the album's colours as bright as the Tauri app's glass look had them (the redesign of
    /// 8 December 2026; the first native window kept 0.32 of it).
    static let presence = 1.0
    static let ground: [Double] = [11, 18, 23]

    static func picture(from cover: CGImage, window: CGSize) -> CGImage? {
        let w = Double(cover.width), h = Double(cover.height)
        guard w > 0, h > 0, window.width > 0, window.height > 0 else { return nil }
        let scale = size / max(w, h)
        let cw = max(1, Int((w * scale).rounded())), ch = max(1, Int((h * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: cw * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cover, in: CGRect(x: 0, y: 0, width: cw, height: ch))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }

        let winW = Double(window.width), winH = Double(window.height)
        let boxW = winW * (1 + 2 * overscan), boxH = winH * (1 + 2 * overscan)
        let drawn = max(boxW / w, boxH / h)
        let perX = (w / Double(cw)) * drawn, perY = (h / Double(ch)) * drawn
        let ax = perX / winW, bx = ((boxW - w * drawn) / 2 - winW * overscan) / winW
        let ay = perY / winH, by = ((boxH - h * drawn) / 2 - winH * overscan) / winH
        let sigma = (blur / drawn) * scale

        let n = cw * ch
        var r = [Double](repeating: 0, count: n), g = r, b = r
        var a = [Double](repeating: 1, count: n)
        var luminance = 0.0
        // (The bitmap's first row is the picture's top, as the canvas's.)
        for i in 0..<n {
            r[i] = Double(data[i * 4])
            g[i] = Double(data[i * 4 + 1])
            b[i] = Double(data[i * 4 + 2])
            luminance += 0.2126 * linear(data[i * 4]) + 0.7152 * linear(data[i * 4 + 1]) + 0.0722 * linear(data[i * 4 + 2])
        }
        let veilAmount = min(veilMost, 0.22 + luminance / Double(n) * 0.6)
        var tmp = [Double](repeating: 0, count: n)
        for k in 0..<4 {
            switch k {
            case 0: gaussian(&r, &tmp, cw, ch, sigma)
            case 1: gaussian(&g, &tmp, cw, ch, sigma)
            case 2: gaussian(&b, &tmp, cw, ch, sigma)
            default: gaussian(&a, &tmp, cw, ch, sigma)
            }
        }
        var out = [UInt8](repeating: 255, count: n * 4)
        for y in 0..<ch {
            let v = (Double(y) + 0.5) * ay + by
            for x in 0..<cw {
                let i = y * cw + x
                let u = (Double(x) + 0.5) * ax + bx
                var under = base
                for l in lights {
                    let d = hypot((u - l.0) / l.2, (v - l.1) / l.3) / lightEnd
                    if d >= 1 { continue }
                    let la = l.5 * (1 - d)
                    for c in 0..<3 { under[c] += (l.4[c] - under[c]) * la }
                }
                let cover = a[i]
                let cr = r[i] / cover, cg = g[i] / cover, cb = b[i] / cover
                let grey = 0.213 * cr + 0.715 * cg + 0.072 * cb
                let muted = [cr, cg, cb].map { min(255, (grey + ($0 - grey) * saturate) * brightness) }
                let alpha = cover * opacity
                for c in 0..<3 {
                    let over = under[c] + (muted[c] - under[c]) * alpha
                    let veiled = over + (veil[c] - over) * veilAmount
                    // (With a presence under 1, brought down toward the ground.)
                    let kept = ground[c] + (veiled - ground[c]) * presence
                    out[i * 4 + c] = UInt8(max(0, min(255, kept.rounded())))
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
        return CGImage(
            width: cw, height: ch, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: cw * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
            decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    private static func linear(_ v: UInt8) -> Double {
        let x = Double(v) / 255
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    /// Widths of three box blurs that together make a Gaussian of `sigma`.
    private static func boxes(_ sigma: Double) -> [Int] {
        let ideal = sqrt(4 * sigma * sigma + 1)
        var lower = Int(ideal.rounded(.down))
        if lower % 2 == 0 { lower -= 1 }
        lower = max(1, lower)
        let l = Double(lower)
        let m = Int(((12 * sigma * sigma - 3 * l * l - 12 * l - 9) / (-4 * l - 4)).rounded())
        return (0..<3).map { $0 < m ? lower : lower + 2 }
    }

    /// One box blur along rows or columns; beyond the edge there is nothing.
    private static func box(_ src: [Double], _ dst: inout [Double], _ w: Int, _ h: Int, _ width: Int, rows: Bool) {
        let r = (width - 1) >> 1
        let n = rows ? w : h
        let lines = rows ? h : w
        let step = rows ? 1 : w
        let lineStep = rows ? w : 1
        let fw = Double(width)
        for l in 0..<lines {
            let at = l * lineStep
            var sum = 0.0
            var i = 0
            while i <= r && i < n {
                sum += src[at + i * step]
                i += 1
            }
            for i in 0..<n {
                dst[at + i * step] = sum / fw
                let add = i + r + 1, drop = i - r
                if add < n { sum += src[at + add * step] }
                if drop >= 0 { sum -= src[at + drop * step] }
            }
        }
    }

    private static func gaussian(_ ch: inout [Double], _ tmp: inout [Double], _ w: Int, _ h: Int, _ sigma: Double) {
        for width in boxes(sigma) {
            box(ch, &tmp, w, h, width, rows: true)
            box(tmp, &ch, w, h, width, rows: false)
        }
    }
}
#endif
