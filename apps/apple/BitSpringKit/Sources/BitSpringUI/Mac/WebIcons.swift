#if os(macOS)
import SwiftUI

/// The web UI's own icons (inline SVGs in +page.svelte, Heart.svelte, Stars.svelte,
/// DevicePicker.svelte, AddToPlaylist.svelte), drawn from their path data at the sizes and line
/// widths the web UI gives them: thin strokes, not SF Symbols.
enum WebIcon {
    /// One `<path>` (or shape) of an icon: filled, stroked, or both.
    struct Layer: Sendable {
        var d: String
        var fill = false
        var evenOdd = false
        var stroke: CGFloat = 0
        var cap: CGLineCap = .butt
        var join: CGLineJoin = .miter
        /// `stroke-dasharray`, in the view box's units.
        var dash: [CGFloat] = []
    }

    // +page.svelte's settings key: a gear, 16 × 16.
    static let gear: [Layer] = [
        Layer(d: "M6.9 1.5h2.2l.4 1.8 1.2.5 1.6-1 1.5 1.5-1 1.6.5 1.2 1.8.4v2.2l-1.8.4-.5 1.2 1 1.6-1.5 1.5-1.6-1-1.2.5-.4 1.8H6.9l-.4-1.8-1.2-.5-1.6 1-1.5-1.5 1-1.6-.5-1.2-1.8-.4V6.9l1.8-.4.5-1.2-1-1.6 1.5-1.5 1.6 1 1.2-.5z", stroke: 1.3, join: .round),
        Layer(d: "M10.2 8A2.2 2.2 0 1 1 5.8 8A2.2 2.2 0 1 1 10.2 8z", stroke: 1.3),
    ]
    /// DevicePicker's chevron, 10 × 6.
    static let chevron: [Layer] = [Layer(d: "M1 1l4 4 4-4", stroke: 1.5)]
    /// AddToPlaylist's compact "+", 12 × 12.
    static let plus: [Layer] = [Layer(d: "M6 1v10M1 6h10", stroke: 1.6)]
    /// The queue row's remove key, 10 × 10.
    static let remove: [Layer] = [Layer(d: "M1 1l8 8M9 1l-8 8", stroke: 1.5)]

    // The transport (viewBox 22, drawn 18; play and pause viewBox 26, drawn 24).
    static let shuffle: [Layer] = [
        Layer(d: "M3 6.5h3.2c1.6 0 2.7.7 3.6 2.1l2.4 3.8c.9 1.4 2 2.1 3.6 2.1H19M3 14.5h3.2c1.2 0 2.1-.4 2.9-1.4M12.9 7.9c.8-1 1.7-1.4 2.9-1.4H19M16.5 4L19 6.5 16.5 9M16.5 12l2.5 2.5-2.5 2.5", stroke: 1.5, cap: .round, join: .round),
    ]
    static let previous: [Layer] = [Layer(d: "M6 4v14M18 4L8 11l10 7z", fill: true, stroke: 1.5, join: .round)]
    static let next: [Layer] = [Layer(d: "M16 4v14M4 4l10 7-10 7z", fill: true, stroke: 1.5, join: .round)]
    static let play: [Layer] = [Layer(d: "M8 4.5v17l14-8.5z", fill: true)]
    static let pause: [Layer] = [
        Layer(d: "M7 5h3a1 1 0 0 1 1 1v14a1 1 0 0 1-1 1h-3a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1z", fill: true),
        Layer(d: "M16 5h3a1 1 0 0 1 1 1v14a1 1 0 0 1-1 1h-3a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1z", fill: true),
    ]
    static let repeatAll: [Layer] = [
        Layer(d: "M4 10V8.5a3 3 0 0 1 3-3h10M14.5 3L17 5.5 14.5 8M18 12v1.5a3 3 0 0 1-3 3H5M7.5 14L5 16.5 7.5 19", stroke: 1.5, cap: .round, join: .round),
    ]
    static let repeatOne: [Layer] = repeatAll + [Layer(d: "M9.9 9.4l1.7-1.2v5.7", stroke: 1.6, cap: .round, join: .round)]
    /// A speech bubble with a quotation mark: the words of the song.
    static let lyrics: [Layer] = [
        Layer(d: "M4 4.5h14a1.5 1.5 0 0 1 1.5 1.5v9a1.5 1.5 0 0 1-1.5 1.5h-7.5L6 20v-3.5H4A1.5 1.5 0 0 1 2.5 15V6A1.5 1.5 0 0 1 4 4.5z", stroke: 1.5, join: .round),
        Layer(d: "M8 9.2h2.2v2.1c0 1-.5 1.7-1.6 2M12.4 9.2h2.2v2.1c0 1-.5 1.7-1.6 2", stroke: 1.4, cap: .round),
    ]

    // The Mac design's record and title keys (design/mock/mac-player.html: viewBox 20, 1.5 lines,
    // round ends and joins).
    enum Design {
        static let shuffle: [Layer] = [Layer(d: "M2.5 6h2.6c1.3 0 2.5.7 3.2 1.8l3.4 4.4c.7 1.1 1.9 1.8 3.2 1.8h2.6M2.5 14h2.6c1.3 0 2.5-.7 3.2-1.8M11.7 7.8c.7-1.1 1.9-1.8 3.2-1.8h2.6M15.3 3.8L17.5 6l-2.2 2.2M15.3 11.8l2.2 2.2-2.2 2.2", stroke: 1.5, cap: .round, join: .round)]
        static let previous: [Layer] = [
            Layer(d: "M15.5 4.5v11L7 10z", fill: true, stroke: 1.5, cap: .round, join: .round),
            Layer(d: "M5 4.5v11", stroke: 1.5, cap: .round, join: .round),
        ]
        static let next: [Layer] = [
            Layer(d: "M4.5 4.5v11L13 10z", fill: true, stroke: 1.5, cap: .round, join: .round),
            Layer(d: "M15 4.5v11", stroke: 1.5, cap: .round, join: .round),
        ]
        static let repeatAll: [Layer] = [Layer(d: "M4 9V8a2.5 2.5 0 012.5-2.5h9M13.3 3.3l2.2 2.2-2.2 2.2M16 11v1a2.5 2.5 0 01-2.5 2.5h-9M6.7 16.7l-2.2-2.2 2.2-2.2", stroke: 1.5, cap: .round, join: .round)]
        /// With a 1 inside: the one track repeats (the web UI's mark, at this box's scale).
        static let repeatOne: [Layer] = repeatAll + [Layer(d: "M9 8.5l1.5-1.1v5.2", stroke: 1.5, cap: .round, join: .round)]
        static let lyrics: [Layer] = [Layer(d: "M4 4.5h12a1.5 1.5 0 011.5 1.5v7a1.5 1.5 0 01-1.5 1.5H9l-3.5 2.7V14.5H4A1.5 1.5 0 012.5 13V6A1.5 1.5 0 014 4.5zM6.5 8.3h7M6.5 11h4.5", stroke: 1.5, cap: .round, join: .round)]
        /// The sleep timer's: a crescent (the iPhone's).
        static let moon: [Layer] = [Layer(d: "M16.8 11A7 7 0 119 3.2a5.6 5.6 0 007.8 7.8z", stroke: 1.5, cap: .round, join: .round)]
        static let heartPath = "M10 16.5S3.2 12.6 3.2 7.9a3.5 3.5 0 016.8-1.3 3.5 3.5 0 016.8 1.3c0 4.7-6.8 8.6-6.8 8.6z"
        static let heart: [Layer] = [Layer(d: heartPath, stroke: 1.5, cap: .round, join: .round)]
        static let heartOn: [Layer] = [Layer(d: heartPath, fill: true, stroke: 1.5, cap: .round, join: .round)]
        static let pause: [Layer] = [
            Layer(d: "M5.2 3h2a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1h-2a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1z", fill: true),
            Layer(d: "M12.8 3h2a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1h-2a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1z", fill: true),
        ]
        /// (The design draws only the pause: the web UI's triangle, at this box's scale.)
        static let play: [Layer] = [Layer(d: "M6.2 3.5v13l10.8-6.5z", fill: true)]
        /// The web UI's queue mark (its tab bar's), for the mini player's queue key.
        static let queue: [Layer] = [Layer(d: "M3 5h16M3 11h16M3 17h10", stroke: 1.6, cap: .round)]
    }

    // Heart.svelte (viewBox 22): the outline is the ring between FULL and HOLE, as fills.
    static let heartFull = "M10.46 18.72L4.06 12.12L4 12.05A4.75 4.75 0 0 1 11 5.69A4.75 4.75 0 0 1 18 12.05L17.94 12.12L11.54 18.72A.75 .75 0 0 1 10.46 18.72Z"
    static let heartHole = "M11 17.12L5.17 11.11A3.25 3.25 0 0 1 10.4 7.25A.75 .75 0 0 0 11.6 7.25A3.25 3.25 0 0 1 16.83 11.11Z"
    static let heartOn: [Layer] = [Layer(d: heartFull, fill: true, evenOdd: true)]
    static let heartOff: [Layer] = [Layer(d: heartFull + heartHole, fill: true, evenOdd: true)]

    /// Stars.svelte's star, viewBox 14.
    static let star: [Layer] = [Layer(d: "M7 1.3l1.7 3.6 3.9.5-2.9 2.7.8 3.9L7 10.1 3.5 12l.8-3.9L1.4 5.4l3.9-.5z", fill: true, stroke: 1, join: .round)]
}

/// An icon of the web UI: its layers in a `box`-sized view box, drawn `width` × `height` in the
/// foreground style.
struct SVGIcon: View {
    let layers: [WebIcon.Layer]
    var box = CGSize(width: 22, height: 22)
    let width: CGFloat
    var height: CGFloat?

    var body: some View {
        let h = height ?? width
        Canvas { context, size in
            context.scaleBy(x: size.width / box.width, y: size.height / box.height)
            for layer in layers {
                let path = SVGPath.parse(layer.d)
                if layer.fill { context.fill(path, with: .foreground, style: FillStyle(eoFill: layer.evenOdd)) }
                if layer.stroke > 0 {
                    context.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: layer.stroke, lineCap: layer.cap, lineJoin: layer.join, miterLimit: 4, dash: layer.dash))
                }
            }
        }
        .frame(width: width, height: h)
        .accessibilityHidden(true)
    }
}

/// SVG path data (`d`) to a Path: M L H V C S Q T A Z, absolute and relative.
enum SVGPath {
    private static let cache = Cache()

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

    static func parse(_ d: String) -> Path {
        cache.get(d) { make(d) }
    }

    private static func make(_ d: String) -> Path {
        var tokens = Tokens(Array(d.utf8))
        var path = Path()
        var cur = CGPoint.zero, start = CGPoint.zero
        var lastControl: CGPoint?
        var lastQuad: CGPoint?
        var command: UInt8 = 0
        while let c = tokens.command() ?? (command != 0 && tokens.hasNumber() ? command : nil) {
            command = c
            let rel = c >= 97
            let base = rel ? cur : .zero
            func pt() -> CGPoint? {
                guard let x = tokens.number(), let y = tokens.number() else { return nil }
                return CGPoint(x: base.x + x, y: base.y + y)
            }
            var control: CGPoint?
            var quad: CGPoint?
            switch c | 0x20 {
            case UInt8(ascii: "m"):
                guard let p = pt() else { return path }
                path.move(to: p)
                cur = p
                start = p
                // Further pairs after a move are lines.
                command = rel ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "l"):
                guard let p = pt() else { return path }
                path.addLine(to: p)
                cur = p
            case UInt8(ascii: "h"):
                guard let x = tokens.number() else { return path }
                cur = CGPoint(x: rel ? cur.x + x : x, y: cur.y)
                path.addLine(to: cur)
            case UInt8(ascii: "v"):
                guard let y = tokens.number() else { return path }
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
                quad = q
                cur = p
            case UInt8(ascii: "t"):
                let q = lastQuad.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                guard let p = pt() else { return path }
                path.addQuadCurve(to: p, control: q)
                quad = q
                cur = p
            case UInt8(ascii: "a"):
                guard let rx = tokens.number(), let ry = tokens.number(), let rot = tokens.number(),
                      let large = tokens.flag(), let sweep = tokens.flag(), let p = pt()
                else { return path }
                arc(&path, from: cur, to: p, rx: rx, ry: ry, rotation: rot, large: large != 0, sweep: sweep != 0)
                cur = p
            case UInt8(ascii: "z"):
                path.closeSubpath()
                cur = start
            default:
                return path
            }
            lastControl = control
            lastQuad = quad
            if c | 0x20 == UInt8(ascii: "z") { command = 0 }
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
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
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

    /// The path data's commands and numbers.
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
        mutating func flag() -> CGFloat? {
            skip()
            guard i < bytes.count, bytes[i] == 48 || bytes[i] == 49 else { return nil }
            i += 1
            return bytes[i - 1] == 49 ? 1 : 0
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
#endif
