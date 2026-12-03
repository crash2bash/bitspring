import BitSpringModel
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// The design's terms for the iPhone and the iPhone Duo (design/mock/iphone-signal.html,
/// iphone-cover.html, iphone-library.html, duo-open.html): the colours, the type and the sizes
/// their CSS gives, a CSS px being a point. The Mac's window has the same design in its own
/// terms (Mac/WebTokens.swift, macOS only); these grow with Dynamic Type, each beside the text
/// style it stands for.
enum Look {
    // MARK: Colours

    /// --ground: under the backdrop.
    static let ground = Color(hex: 0x0B1217)
    static let porcelain = Color(hex: 0xE8EDEA)
    /// --mist: secondary words.
    static let mist = Color(hex: 0xB2BFC3)
    /// --mist-dim: the quietest words (a meter's L and R, the year under a tile).
    static let mistDim = Color(hex: 0x7F9197)
    static let brass = Color(hex: 0xC9A45C)
    static let violet = Color(hex: 0x8C7AE6)
    static let alarm = Color(hex: 0xE5625E)
    static let ink = Color(hex: 0x121D23)
    /// A lit meter segment.
    static let lit = Color(hex: 0xDFE6E3)
    /// An unlit one.
    static let unlit = Color.white.opacity(0.10)
    /// The seek bar's track.
    static let track = Color.white.opacity(0.14)
    /// The hairline between rows (`inset 0 1px 0 rgba(255,255,255,.055)`).
    static let rule = Color.white.opacity(0.055)
    /// The selected segment, the queue's current row (`rgba(255,255,255,.14)`, `.07`).
    static let pill = Color.white.opacity(0.14)
    static let rowOn = Color.white.opacity(0.07)

    /// --live: brass bit-perfect, violet processed, porcelain with nothing playing.
    static func live(_ signal: SignalState) -> Color {
        switch signal {
        case .bitPerfect: brass
        case .processed: violet
        case .none: porcelain
        }
    }

    /// A lamp's colour (the state line, the chain's lines, the sentence).
    static func tone(_ tone: Tone) -> Color {
        switch tone {
        case .ok: brass
        case .dsp: violet
        case .alarm: alarm
        case .off: mist
        }
    }

    // MARK: Type

    enum Face: String {
        case regular = "Barlow-Regular"
        case medium = "Barlow-Medium"
        case semibold = "Barlow-SemiBold"
        case displayMedium = "BarlowSemiCondensed-Medium"
        case displaySemibold = "BarlowSemiCondensed-SemiBold"
    }

    /// `face` at `size` points at the default text size, growing with Dynamic Type as `style`
    /// does; `num`: figures all one width.
    static func font(_ face: Face, _ size: CGFloat, _ style: Font.TextStyle = .body, num: Bool = false) -> Font {
        let font = Font.custom(face.rawValue, size: size, relativeTo: style)
        return num ? font.monospacedDigit() : font
    }

    // MARK: Motion

    /// The selection pill flowing to the next choice (the web UI's liquid.ts: ω 26, ζ 0.8).
    static let pillMotion = Animation.spring(response: 2 * .pi / 26, dampingFraction: 0.8)
}

// MARK: - The design's icons

/// The design's thin-stroke icons (the mocks' inline SVGs: a 20-point box, 1.5-point lines with
/// round ends and joins), drawn from their path data rather than SF Symbols.
enum DesignIcon {
    struct Layer: Sendable {
        var d: String
        var fill = false
        var stroke: CGFloat = 1.5
        /// Filled with nothing: cut out of what is under it (the equalizer's knobs).
        var knockout = false
        var dash: [CGFloat] = []
    }

    static func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> String {
        "M\(cx + r) \(cy)A\(r) \(r) 0 1 1 \(cx - r) \(cy)A\(r) \(r) 0 1 1 \(cx + r) \(cy)z"
    }

    static func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> String {
        "M\(x + r) \(y)h\(w - 2 * r)a\(r) \(r) 0 0 1 \(r) \(r)v\(h - 2 * r)a\(r) \(r) 0 0 1 \(-r) \(r)h\(-(w - 2 * r))a\(r) \(r) 0 0 1 \(-r) \(-r)v\(-(h - 2 * r))a\(r) \(r) 0 0 1 \(r) \(-r)z"
    }

    static let shuffle = [Layer(d: "M2.5 6h2.6c1.3 0 2.5.7 3.2 1.8l3.4 4.4c.7 1.1 1.9 1.8 3.2 1.8h2.6M2.5 14h2.6c1.3 0 2.5-.7 3.2-1.8M11.7 7.8c.7-1.1 1.9-1.8 3.2-1.8h2.6M15.3 3.8L17.5 6l-2.2 2.2M15.3 11.8l2.2 2.2-2.2 2.2")]
    static let previous = [Layer(d: "M15.5 4.5v11L7 10z", fill: true), Layer(d: "M5 4.5v11")]
    static let next = [Layer(d: "M4.5 4.5v11L13 10z", fill: true), Layer(d: "M15 4.5v11")]
    static let repeatAll = [Layer(d: "M4 9V8a2.5 2.5 0 012.5-2.5h9M13.3 3.3l2.2 2.2-2.2 2.2M16 11v1a2.5 2.5 0 01-2.5 2.5h-9M6.7 16.7l-2.2-2.2 2.2-2.2")]
    /// With a 1 inside: the one track repeats.
    static let repeatOne = repeatAll + [Layer(d: "M9 8.5l1.5-1.1v5.2")]
    static let pause = [
        Layer(d: box(4.2, 3, 4, 14, 1), fill: true, stroke: 0),
        Layer(d: box(11.8, 3, 4, 14, 1), fill: true, stroke: 0),
    ]
    /// (The mocks draw only the pause: the web UI's triangle, at this box's scale.)
    static let play = [Layer(d: "M6.2 3.5v13l10.8-6.5z", fill: true, stroke: 0)]
    static let heartPath = "M10 16.5S3.2 12.6 3.2 7.9a3.5 3.5 0 016.8-1.3 3.5 3.5 0 016.8 1.3c0 4.7-6.8 8.6-6.8 8.6z"
    static let heart = [Layer(d: heartPath)]
    static let heartOn = [Layer(d: heartPath, fill: true)]
    static let lyrics = [Layer(d: "M4 4.5h12a1.5 1.5 0 011.5 1.5v7a1.5 1.5 0 01-1.5 1.5H9l-3.5 2.7V14.5H4A1.5 1.5 0 012.5 13V6A1.5 1.5 0 014 4.5zM6.5 8.3h7M6.5 11h4.5")]
    /// The settings key: a hub, a ring, and the teeth as a dashed ring.
    static let gear = [
        Layer(d: circle(10, 10, 2.4)),
        Layer(d: circle(10, 10, 5.4)),
        Layer(d: circle(10, 10, 7.1), stroke: 2.2, dash: [2.6, 2.975]),
    ]
    /// The output key's chevron (a 16-point box).
    static let chevron = [Layer(d: "M4 6l4 4 4-4")]
    /// The search field's glass (a 16-point box).
    static let search = [Layer(d: circle(7, 7, 4.5)), Layer(d: "M10.5 10.5L14 14")]
    /// The folders.
    static let folder = [Layer(d: "M2.5 6V4.8a1.3 1.3 0 011.3-1.3h3.4l1.6 1.8h7.4a1.3 1.3 0 011.3 1.3v8.6a1.3 1.3 0 01-1.3 1.3H3.8a1.3 1.3 0 01-1.3-1.3z")]
    /// The orders and filters: three lines, shorter down.
    static let sort = [Layer(d: "M3.5 6h13M5.5 10h9M8 14h4")]

    // The tab bar's.
    static let player = [Layer(d: circle(10, 10, 7)), Layer(d: circle(10, 10, 2))]
    static let library = [
        Layer(d: box(3.5, 3.5, 5.4, 5.4, 1.2)), Layer(d: box(11.1, 3.5, 5.4, 5.4, 1.2)),
        Layer(d: box(3.5, 11.1, 5.4, 5.4, 1.2)), Layer(d: box(11.1, 11.1, 5.4, 5.4, 1.2)),
    ]
    static let equalizer = [
        Layer(d: "M5 3.5v13M10 3.5v13M15 3.5v13"),
        Layer(d: circle(5, 12, 1.8), knockout: true), Layer(d: circle(10, 7, 1.8), knockout: true), Layer(d: circle(15, 11, 1.8), knockout: true),
    ]
    static let queue = [Layer(d: "M3.5 5.5h9M3.5 10h9M3.5 14.5h5.5M15.5 8.5v6.2a1.7 1.7 0 11-1.2-1.6")]

    static func tab(_ tab: AppTab) -> [Layer] {
        switch tab {
        case .player: player
        case .library: library
        case .eq: equalizer
        case .queue: queue
        }
    }

    /// The layers drawn into `context`, scaled from a `box`-point view box to `size`.
    static func draw(_ layers: [Layer], box: CGFloat, in context: inout GraphicsContext, size: CGSize, shading: GraphicsContext.Shading) {
        context.scaleBy(x: size.width / box, y: size.height / box)
        for layer in layers {
            let path = IconPath.parse(layer.d)
            if layer.knockout {
                context.blendMode = .clear
                context.fill(path, with: .color(.black))
                context.blendMode = .normal
            }
            if layer.fill { context.fill(path, with: shading) }
            if layer.stroke > 0 {
                context.stroke(path, with: shading, style: StrokeStyle(lineWidth: layer.stroke, lineCap: layer.dash.isEmpty ? .round : .butt, lineJoin: .round, dash: layer.dash))
            }
        }
    }

    #if os(iOS)
    /// An icon as a template image (the tab bar's, which takes pictures rather than views),
    /// `side` points square.
    @MainActor
    static func image(_ layers: [Layer], side: CGFloat = 22, box: CGFloat = 20) -> UIImage {
        let renderer = ImageRenderer(content: PathIcon(layers: layers, box: box, side: side).foregroundStyle(.black))
        renderer.scale = 3
        guard let made = renderer.uiImage else { return UIImage() }
        return made.withRenderingMode(.alwaysTemplate)
    }
    #endif
}

/// One of the design's icons, `side` points square, in the foreground style.
struct PathIcon: View {
    let layers: [DesignIcon.Layer]
    var box: CGFloat = 20
    let side: CGFloat

    var body: some View {
        Canvas { context, size in
            DesignIcon.draw(layers, box: box, in: &context, size: size, shading: .foreground)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

// MARK: - SVG path data

/// SVG path data (`d`) to a Path: M L H V C S Q Z A, absolute and relative, cached.
enum IconPath {
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String: Path] = [:]
        func get(_ d: String, _ make: () -> Path) -> Path {
            lock.lock()
            defer { lock.unlock() }
            if let p = paths[d] { return p }
            let p = make()
            paths[d] = p
            return p
        }
    }

    private static let cache = Cache()

    static func parse(_ d: String) -> Path {
        cache.get(d) { make(d) }
    }

    private static func make(_ d: String) -> Path {
        var t = Tokens(Array(d.utf8))
        var path = Path()
        var cur = CGPoint.zero, start = CGPoint.zero
        var lastControl: CGPoint?
        var command: UInt8 = 0
        while let c = t.command() ?? (command != 0 && t.hasNumber() ? command : nil) {
            command = c
            let rel = c >= 97
            let base = rel ? cur : .zero
            func pt() -> CGPoint? {
                guard let x = t.number(), let y = t.number() else { return nil }
                return CGPoint(x: base.x + x, y: base.y + y)
            }
            var control: CGPoint?
            switch c | 0x20 {
            case UInt8(ascii: "m"):
                guard let p = pt() else { return path }
                path.move(to: p)
                cur = p
                start = p
                command = rel ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "l"):
                guard let p = pt() else { return path }
                path.addLine(to: p)
                cur = p
            case UInt8(ascii: "h"):
                guard let x = t.number() else { return path }
                cur = CGPoint(x: rel ? cur.x + x : x, y: cur.y)
                path.addLine(to: cur)
            case UInt8(ascii: "v"):
                guard let y = t.number() else { return path }
                cur = CGPoint(x: cur.x, y: rel ? cur.y + y : y)
                path.addLine(to: cur)
            case UInt8(ascii: "c"):
                guard let c1 = pt(), let c2 = pt(), let p = pt() else { return path }
                path.addCurve(to: p, control1: c1, control2: c2)
                control = c2
                cur = p
            case UInt8(ascii: "s"):
                let c1 = lastControl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                guard let c2 = pt(), let p = pt() else { return path }
                path.addCurve(to: p, control1: c1, control2: c2)
                control = c2
                cur = p
            case UInt8(ascii: "q"):
                guard let q = pt(), let p = pt() else { return path }
                path.addQuadCurve(to: p, control: q)
                cur = p
            case UInt8(ascii: "a"):
                guard let rx = t.number(), let ry = t.number(), let rot = t.number(), let large = t.flag(), let sweep = t.flag(), let p = pt() else { return path }
                arc(&path, from: cur, to: p, rx: rx, ry: ry, rotation: rot, large: large, sweep: sweep)
                cur = p
            case UInt8(ascii: "z"):
                path.closeSubpath()
                cur = start
                command = 0
            default:
                return path
            }
            lastControl = control
        }
        return path
    }

    /// An elliptical arc as cubic curves (SVG's endpoint parameterisation, F.6.5).
    private static func arc(_ path: inout Path, from p0: CGPoint, to p1: CGPoint, rx rx0: CGFloat, ry ry0: CGFloat, rotation: CGFloat, large: Bool, sweep: Bool) {
        var rx = abs(rx0), ry = abs(ry0)
        guard rx > 0, ry > 0, p0 != p1 else {
            path.addLine(to: p1)
            return
        }
        let phi = rotation * .pi / 180
        let cosP = cos(phi), sinP = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cosP * dx + sinP * dy
        let y1 = -sinP * dx + cosP * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 {
            rx *= sqrt(lambda)
            ry *= sqrt(lambda)
        }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = sqrt(max(0, num / den))
        if large == sweep { coef = -coef }
        let cx1 = coef * rx * y1 / ry
        let cy1 = -coef * ry * x1 / rx
        let cx = cosP * cx1 - sinP * cy1 + (p0.x + p1.x) / 2
        let cy = sinP * cx1 + cosP * cy1 + (p0.y + p1.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        }
        let theta1 = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
        var delta = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }
        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / CGFloat(segments)
        let k = 4.0 / 3.0 * tan(step / 4)
        func point(_ t: CGFloat) -> CGPoint {
            CGPoint(x: cx + rx * cos(t) * cosP - ry * sin(t) * sinP, y: cy + rx * cos(t) * sinP + ry * sin(t) * cosP)
        }
        func derivative(_ t: CGFloat) -> CGPoint {
            CGPoint(x: -rx * sin(t) * cosP - ry * cos(t) * sinP, y: -rx * sin(t) * sinP + ry * cos(t) * cosP)
        }
        var t = theta1
        for i in 0..<segments {
            let t2 = t + step
            let a = point(t), b = point(t2)
            let da = derivative(t), db = derivative(t2)
            let end = i == segments - 1 ? p1 : b
            path.addCurve(to: end, control1: CGPoint(x: a.x + k * da.x, y: a.y + k * da.y), control2: CGPoint(x: b.x - k * db.x, y: b.y - k * db.y))
            t = t2
        }
    }

    private struct Tokens {
        let bytes: [UInt8]
        var i = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        mutating func skip() {
            while i < bytes.count, [32, 9, 10, 13, 44].contains(bytes[i]) { i += 1 }
        }

        mutating func command() -> UInt8? {
            skip()
            guard i < bytes.count else { return nil }
            let b = bytes[i]
            if (b >= 65 && b <= 90 && b != 69) || (b >= 97 && b <= 122 && b != 101) {
                i += 1
                return b
            }
            return nil
        }

        /// An arc's flag: one digit, which may run into the next number ("a2.5 2.5 0 012.5-2.5").
        mutating func flag() -> Bool? {
            skip()
            guard i < bytes.count, bytes[i] == 48 || bytes[i] == 49 else { return nil }
            i += 1
            return bytes[i - 1] == 49
        }

        mutating func hasNumber() -> Bool {
            skip()
            guard i < bytes.count else { return false }
            let b = bytes[i]
            return (b >= 48 && b <= 57) || b == 45 || b == 43 || b == 46
        }

        mutating func number() -> CGFloat? {
            skip()
            let from = i
            if i < bytes.count, bytes[i] == 45 || bytes[i] == 43 { i += 1 }
            var dot = false, digits = false
            while i < bytes.count {
                let b = bytes[i]
                if b >= 48 && b <= 57 {
                    digits = true
                    i += 1
                } else if b == 46 && !dot {
                    dot = true
                    i += 1
                } else {
                    break
                }
            }
            if i < bytes.count, bytes[i] == 101 || bytes[i] == 69 {
                i += 1
                if i < bytes.count, bytes[i] == 45 || bytes[i] == 43 { i += 1 }
                while i < bytes.count, bytes[i] >= 48 && bytes[i] <= 57 { i += 1 }
            }
            guard digits, let s = String(bytes: bytes[from..<i], encoding: .ascii), let v = Double(s) else {
                i = from
                return nil
            }
            return CGFloat(v)
        }
    }
}

// MARK: - A glow as CSS draws it

/// `radial-gradient(<rx> <ry> at <centre>, <colour> <strength>, transparent 72%)`: an ellipse of
/// radii `rx`, `ry` points round `centre` (in this view's space), fading out by 72 % of them.
struct EllipseGlow: View {
    let centre: CGPoint
    let rx: CGFloat
    let ry: CGFloat
    let colour: Color
    var strength: Double = 0.3

    var body: some View {
        Canvas { context, size in
            guard rx > 0, ry > 0 else { return }
            var c = context
            c.translateBy(x: centre.x, y: centre.y)
            c.scaleBy(x: rx, y: ry)
            let box = CGRect(x: -centre.x / rx, y: -centre.y / ry, width: size.width / rx, height: size.height / ry)
            c.fill(Path(box), with: .radialGradient(Gradient(stops: [
                .init(color: colour.opacity(strength), location: 0),
                .init(color: colour.opacity(strength * 0.45), location: 0.36),
                .init(color: colour.opacity(0), location: 0.72),
            ]), center: .zero, startRadius: 0, endRadius: 1))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - The design's switch

/// A row of choices on a capsule of the system's glass, the chosen one lit (white 14 %, a line
/// of light along its top) and flowing to the next (design/mock `.tabs`: the faces' switch, the
/// library's sections). The capsule answers a touch as glass does.
struct GlassSegments<Value: Hashable>: View {
    let label: String
    let items: [(value: Value, title: String)]
    @Binding var selection: Value
    var disabled: Set<Value> = []
    var fontSize: CGFloat = 14.5
    var padV: CGFloat = 7
    var padH: CGFloat = 20
    /// The segments share the width they are given (the library's sections), rather than each
    /// keeping its words' width (the faces).
    var fill = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.value) { item in
                let chosen = item.value == selection
                let off = disabled.contains(item.value)
                Button {
                    if !off { selection = item.value }
                } label: {
                    Text(item.title)
                        .font(Look.font(.medium, fontSize, .subheadline))
                        .foregroundStyle(chosen ? Look.porcelain : off ? Look.mistDim.opacity(0.6) : Look.mist)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.vertical, padV)
                        .padding(.horizontal, padH)
                        .frame(maxWidth: fill ? .infinity : nil)
                        .background {
                            if chosen {
                                Capsule()
                                    .fill(Look.pill)
                                    .overlay(alignment: .top) {
                                        Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .clear], startPoint: .top, endPoint: .center), lineWidth: 1)
                                    }
                                    .matchedGeometryEffect(id: "pill", in: space)
                            }
                        }
                        // A touch target of 44 points, wider than the pill it draws.
                        .contentShape(.interaction, Rectangle().inset(by: -6))
                }
                .buttonStyle(.plain)
                .disabled(off)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : Look.pillMotion, value: selection)
        .padding(3)
        .modifier(GlassCapsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// The system's Liquid Glass in a capsule, answering a touch; a thin material before iOS 26.
struct GlassCapsule: ViewModifier {
    var interactive = true

    func body(content: Content) -> some View {
        content.glassPane(in: Capsule(), interactive: interactive)
    }
}

// MARK: - The play key

/// Play and pause (design/mock `.play`): a ring in the signal's colour (1.5 points) over a faint
/// fill of it, a glow of it around and a line of light along its top; the sign in the same
/// colour. Not glass: the mocks draw the transport's keys on the backdrop. Dimmed with nothing
/// to play.
struct SignalPlayKey: View {
    let playing: Bool
    let enabled: Bool
    let signal: SignalState
    var side: CGFloat = 76
    var icon: CGFloat = 24
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let live = Look.live(signal)
        Button(action: action) {
            PathIcon(layers: playing ? DesignIcon.pause : DesignIcon.play, side: icon)
                .foregroundStyle(enabled ? live : Color.white.opacity(0.3))
                .id(playing)
                .transition(reduceMotion ? .identity : .scale(scale: 0.4).combined(with: .opacity))
                .frame(width: side, height: side)
                .background {
                    Circle().fill(enabled ? live.opacity(0.09) : Color.white.opacity(0.05))
                        .background(Circle().fill(Color(hex: 0x161E26, opacity: 0.5)))
                }
                .overlay {
                    Circle().strokeBorder(enabled ? live : Color.white.opacity(0.13), lineWidth: 1.5)
                }
                .overlay {
                    Circle().inset(by: 1.5).strokeBorder(LinearGradient(colors: [.white.opacity(0.12), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.2)), lineWidth: 1)
                }
                .shadow(color: enabled ? live.opacity(0.28) : .clear, radius: side * 0.22)
                .contentShape(Circle())
                .animation(reduceMotion ? nil : .spring(response: 0.48, dampingFraction: 0.55), value: playing)
                .animation(.easeInOut(duration: 0.6), value: signal)
        }
        .buttonStyle(PressScale())
        .disabled(!enabled)
    }
}

/// A key that gives a little while pressed and springs back (the design's keys are bare
/// icons: this is all the touch they show).
struct PressScale: ButtonStyle {
    var scale: CGFloat = 0.9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(reduceMotion ? nil : configuration.isPressed ? .easeOut(duration: 0.09) : .spring(response: 0.48, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

/// A key that is its icon alone (the transport's quiet keys, the heart, the mini player's next):
/// `colour`, porcelain while on with a dot under it; a touch target of `side` points.
struct BareKey: View {
    let icon: [DesignIcon.Layer]
    let side: CGFloat
    let iconSide: CGFloat
    let colour: Color
    var on = false
    var enabled = true
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PathIcon(layers: icon, side: iconSide)
                .foregroundStyle(!enabled ? Color.white.opacity(0.3) : on ? Look.porcelain : colour)
                .frame(width: side, height: side)
                .overlay(alignment: .bottom) {
                    if on {
                        Circle().fill(Look.porcelain).frame(width: 4, height: 4)
                            .padding(.bottom, max(0, (side - iconSide) / 2 - 8))
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
