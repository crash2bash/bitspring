#if os(macOS)
import BitSpringModel
import CoreText
import SwiftUI

/// The web UI's glass look in numbers: apps/desktop/src/lib/theme.css and glass.css (the tokens
/// under `:root[data-look="glass"]`), and the sizes +page.svelte, Display.svelte, Scrub.svelte,
/// DevicePicker.svelte and Enhancers.svelte give the Mac's window. A CSS px is a point. The Mac
/// window is drawn from these, so it is the web UI's glass look one to one; the phone keeps
/// ``Palette`` and ``BrandType`` until it is redone the same way.
enum Web {
    // MARK: Colours (theme.css, glass.css)

    static let porcelain = Color(hex: 0xE8EDEA)
    /// --mist and --mist-dim in the glass look.
    static let mist = Color(hex: 0xB2BFC3)
    static let mistDim = Color(hex: 0x85979C)
    /// The Mac design's own (design/mock/mac-player.html): a little darker.
    static let mockMistDim = Color(hex: 0x7F9197)
    static let brass = Color(hex: 0xC9A45C)
    static let brassGlow = Color(.sRGB, red: 201 / 255, green: 164 / 255, blue: 92 / 255, opacity: 0.35)
    static let violet = Color(hex: 0x8C7AE6)
    static let violetGlow = Color(.sRGB, red: 140 / 255, green: 122 / 255, blue: 230 / 255, opacity: 0.4)
    static let alarm = Color(hex: 0xE5625E)
    static let ink = Color(hex: 0x121D23)
    /// The page under everything (`html[data-look="glass"]`, `.ambient`).
    static let page = Color(hex: 0x091015)
    /// The Mac design's ground (`--ground`).
    static let ground = Color(hex: 0x0B1217)
    /// The Mac design's glass (`.glass`): the header's keys and the signal card.
    static func glassFill(_ reduced: Bool) -> Color {
        reduced ? Color(.sRGB, red: 22 / 255, green: 30 / 255, blue: 38 / 255, opacity: 0.92) : Color(.sRGB, red: 22 / 255, green: 30 / 255, blue: 38 / 255, opacity: 0.42)
    }

    /// The slate surface tokens, translucent in the glass look.
    static let slate900 = Color(.sRGB, red: 14 / 255, green: 20 / 255, blue: 26 / 255, opacity: 0.42)
    static let slate800 = Color.white.opacity(0.03)
    static let slate700 = Color.white.opacity(0.085)
    static let slate600 = Color.white.opacity(0.13)
    static let slate500 = Color.white.opacity(0.3)

    /// --glass-tint (the readout's pane), --glass-tint-strong (what floats over content),
    /// --glass-quiet (keys, capsules), --glass-edge (their hairline).
    static func glassTint(_ reduced: Bool) -> Color {
        reduced ? Color(.sRGB, red: 22 / 255, green: 30 / 255, blue: 38 / 255, opacity: 0.9) : Color(.sRGB, red: 20 / 255, green: 28 / 255, blue: 36 / 255, opacity: 0.34)
    }

    static func glassTintStrong(_ reduced: Bool) -> Color {
        reduced ? Color(.sRGB, red: 24 / 255, green: 32 / 255, blue: 40 / 255, opacity: 0.97) : Color(.sRGB, red: 22 / 255, green: 30 / 255, blue: 38 / 255, opacity: 0.66)
    }

    static let glassQuiet = Color.white.opacity(0.05)
    static let glassEdge = Color.white.opacity(0.13)
    /// The queue's panel (and the equalizer's presets): rgba(14, 20, 26, 0.24).
    static let panel = Color(.sRGB, red: 14 / 255, green: 20 / 255, blue: 26 / 255, opacity: 0.24)
    /// The mini player's capsule: rgba(14, 20, 26, 0.3).
    static let miniFill = Color(.sRGB, red: 14 / 255, green: 20 / 255, blue: 26 / 255, opacity: 0.3)

    /// `color-mix(in srgb, <a> <share>, <b>)` of two colours with their alphas (CSS mixes them
    /// premultiplied).
    static func mix(_ a: (Double, Double, Double, Double), _ share: Double, _ b: (Double, Double, Double, Double)) -> Color {
        let alpha = a.3 * share + b.3 * (1 - share)
        guard alpha > 0 else { return .clear }
        func c(_ x: Double, _ y: Double) -> Double { (x * a.3 * share + y * b.3 * (1 - share)) / alpha / 255 }
        return Color(.sRGB, red: c(a.0, b.0), green: c(a.1, b.1), blue: c(a.2, b.2), opacity: alpha)
    }

    /// --live as numbers, for mixing.
    static func liveRGB(_ signal: SignalState) -> (Double, Double, Double, Double) {
        switch signal {
        case .bitPerfect: (201, 164, 92, 1)
        case .processed: (140, 122, 230, 1)
        case .none: (232, 237, 234, 1)
        }
    }

    /// The colour of what plays (--live): brass bit-perfect, violet processed, porcelain idle.
    static func live(_ signal: SignalState) -> Color {
        switch signal {
        case .bitPerfect: brass
        case .processed: violet
        case .none: porcelain
        }
    }

    /// A lamp's tone in the web UI's colours (Display.svelte's `.lamp.*`, `.verdict.*`).
    static func tone(_ tone: Tone) -> Color {
        switch tone {
        case .ok: brass
        case .dsp: violet
        case .alarm: alarm
        case .off: mistDim
        }
    }

    // MARK: Radii (glass.css)

    static let rSm: CGFloat = 6
    static let rMd: CGFloat = 10
    static let rLg: CGFloat = 16
    static let rGlass: CGFloat = 22

    // MARK: Type (theme.css: the root's 15px is the rem; a 1.25 scale)

    static let rem: CGFloat = 15
    static let tXs: CGFloat = 0.75 * rem
    static let tSm: CGFloat = 0.875 * rem
    static let tMd: CGFloat = 1 * rem
    static let tLg: CGFloat = 1.25 * rem
    static let tXl: CGFloat = 1.563 * rem
    static let t2xl: CGFloat = 2.441 * rem
    /// body's line-height.
    static let leading: CGFloat = 1.45

    enum Face: String {
        case regular = "Barlow-Regular"
        case medium = "Barlow-Medium"
        case semibold = "Barlow-SemiBold"
        /// --font-display, at 400, 500 and 600.
        case display = "BarlowSemiCondensed-Regular"
        case displayMedium = "BarlowSemiCondensed-Medium"
        case displaySemibold = "BarlowSemiCondensed-SemiBold"
    }

    /// A face at a size; `num`: tabular figures (the web UI's `.num`).
    static func font(_ face: Face, _ size: CGFloat, num: Bool = false) -> Font {
        let font = Font.custom(face.rawValue, fixedSize: size)
        return num ? font.monospacedDigit() : font
    }
}

// MARK: - Text set as CSS sets it

extension View {
    /// One line of text in a CSS line box: `size` × `lineHeight` tall, the glyphs centred in it
    /// (CSS puts half the leading above and half below).
    func cssLine(_ size: CGFloat, _ lineHeight: CGFloat = Web.leading) -> some View {
        lineLimit(1).frame(height: (size * lineHeight * 100).rounded() / 100)
    }

    /// Text that wraps, each line `size` × `lineHeight` tall (the system's own line height before
    /// macOS 26).
    @ViewBuilder
    func cssLines(_ size: CGFloat, _ lineHeight: CGFloat = Web.leading) -> some View {
        if #available(macOS 26, *) {
            self.lineHeight(.exact(points: size * lineHeight))
        } else {
            self
        }
    }
}

// MARK: - Box shadows, as CSS draws them

/// One `box-shadow` of CSS around (or, `inset`, inside) `shape`: offset, blur (the CSS blur, a
/// Gaussian of half its size), spread and colour. An outer one is drawn outside the shape only,
/// as CSS clips it: a see-through pane shows no shadow under itself.
struct BoxShadow<S: Shape>: View {
    let shape: S
    var x: CGFloat = 0
    var y: CGFloat = 0
    var blur: CGFloat = 0
    var spread: CGFloat = 0
    let color: Color
    var inset = false

    var body: some View {
        let margin = inset ? 0 : abs(x) + abs(y) + blur * 1.5 + abs(spread) + 2
        Canvas { context, size in
            let box = CGRect(x: margin, y: margin, width: size.width - 2 * margin, height: size.height - 2 * margin)
            let own = shape.path(in: box)
            if inset {
                context.clip(to: own)
                // Everything outside the shape, moved and shrunk by the spread: what casts inward.
                var caster = Path(CGRect(x: -400, y: -400, width: size.width + 800, height: size.height + 800))
                caster.addPath(shape.path(in: box.insetBy(dx: spread, dy: spread)).offsetBy(dx: x, dy: y))
                if blur > 0 { context.addFilter(.blur(radius: blur / 2)) }
                context.fill(caster, with: .color(color), style: FillStyle(eoFill: true))
            } else {
                var outside = Path(CGRect(origin: .zero, size: size))
                outside.addPath(own)
                context.clip(to: outside, style: FillStyle(eoFill: true))
                let caster = shape.path(in: box.insetBy(dx: -spread, dy: -spread)).offsetBy(dx: x, dy: y)
                if blur > 0 { context.addFilter(.blur(radius: blur / 2)) }
                context.fill(caster, with: .color(color))
            }
        }
        .padding(-margin)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// CSS `box-shadow`s under or over the view, in `shape`: the outer ones behind it, the inset
    /// ones over its fill.
    func boxShadows<S: Shape>(_ shape: S, _ shadows: [CSSShadow]) -> some View {
        background {
            ZStack {
                ForEach(Array(shadows.enumerated()).filter { !$0.element.inset }, id: \.offset) { _, s in
                    BoxShadow(shape: shape, x: s.x, y: s.y, blur: s.blur, spread: s.spread, color: s.color)
                }
            }
        }
        .overlay {
            ZStack {
                ForEach(Array(shadows.enumerated()).filter { $0.element.inset }, id: \.offset) { _, s in
                    BoxShadow(shape: shape, x: s.x, y: s.y, blur: s.blur, spread: s.spread, color: s.color, inset: true)
                }
            }
        }
    }
}

/// One shadow of a `box-shadow` list.
struct CSSShadow {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var blur: CGFloat = 0
    var spread: CGFloat = 0
    var color: Color
    var inset = false

    static func inset(_ x: CGFloat, _ y: CGFloat, _ blur: CGFloat, _ spread: CGFloat, _ color: Color) -> CSSShadow {
        CSSShadow(x: x, y: y, blur: blur, spread: spread, color: color, inset: true)
    }

    static func outer(_ x: CGFloat, _ y: CGFloat, _ blur: CGFloat, _ spread: CGFloat, _ color: Color) -> CSSShadow {
        CSSShadow(x: x, y: y, blur: blur, spread: spread, color: color)
    }

    /// --glass-rim: light along the top edge, a fainter one at the bottom, a faint ring.
    static let rim: [CSSShadow] = [
        .inset(0, 1, 0, 0, .white.opacity(0.24)),
        .inset(0, -1, 0, 0, .white.opacity(0.05)),
        .inset(0, 0, 0, 1, .white.opacity(0.06)),
    ]
    /// --glass-lift.
    static let lift = CSSShadow.outer(0, 14, 40, 0, .black.opacity(0.34))
    /// The light along a quiet panel's top edge (`inset 0 1px 0 rgba(255,255,255,0.1)`).
    static let topLight = CSSShadow.inset(0, 1, 0, 0, .white.opacity(0.1))
}

// MARK: - Radial gradients, as CSS sizes them

/// `radial-gradient(<rx> <ry> at <cx> <cy>, …)`: an ellipse of radii `rx`, `ry` (shares of the
/// box's width and height) round (`cx`, `cy`), its stops along the radius. The system's own
/// gradient in the ellipse's box, which the GPU draws: a `Canvas` the size of the window was
/// painted again on the CPU whenever the backdrop changed (the player coming in brought two of
/// them, issue #136).
/// Past the ellipse's box nothing is drawn, so either the box covers the view (the darkening)
/// or the last stop is clear (the glow).
/// `cx` is from the left edge whatever the language: the glow's place is measured in the window,
/// and a right-to-left layout would otherwise mirror it to the other side.
struct CSSRadial: View {
    let rx: CGFloat
    let ry: CGFloat
    let cx: CGFloat
    let cy: CGFloat
    let stops: [Gradient.Stop]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            EllipticalGradient(stops: stops, center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
                .frame(width: 2 * rx * w, height: 2 * ry * h)
                .position(x: cx * w, y: cy * h)
        }
        .environment(\.layoutDirection, .leftToRight)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - The window's size, for the web UI's media queries

/// The window's size: the web UI's media queries go by the viewport, not by the box a part is
/// given, so the parts here go by it too.
struct WebViewport: Equatable {
    var width: CGFloat = 1120
    var height: CGFloat = 740

    /// `(min-width: 701px) and (max-width: 1000px)`: the queue's column 220 wide, the player's
    /// padding 22 24.
    var narrow: Bool { width <= 1000 }
    /// `(max-height: 700px)`: the player a little tighter (Display.svelte too).
    var short: Bool { height <= 700 }
    /// Display.svelte's `(max-width: 1040px)`: the meters under the numbers.
    var stacked: Bool { width <= 1040 }
    /// `(min-width: 1200px) and (min-height: 600px)`: the words beside the player.
    var lyricsBeside: Bool { width >= 1200 && height >= 600 }
}

extension EnvironmentValues {
    @Entry var webViewport = WebViewport()
}
#endif
