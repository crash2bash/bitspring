import BitSpringModel
import CoreGraphics
import ImageIO
import SwiftUI

/// What the glass refracts: the playing album's cover blurred down to its colours and muted so
/// it never competes with the signal colours, darker towards the edges and the bottom, and a soft
/// glow low on the screen in the signal's colour (brass untouched, violet processed, none when
/// nothing plays). As on Android and the desktop (backdrop.ts) the cover becomes one small
/// finished picture, worked out once per cover and only scaled up here: nothing is filtered per
/// frame.
struct Backdrop: View {
    let picture: CGImage?
    let signal: SignalState
    /// Where the signal's glow stands, in the window (the play key's middle); nil: low on the
    /// screen, behind the mini player.
    var glow: CGPoint?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Palette.ground
                if let picture {
                    // Overhanging the window by 12 % a side: its blurred edges stay out of sight.
                    Image(decorative: picture, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geo.size.width * 1.24, height: geo.size.height * 1.24)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .transition(.opacity)
                        .id(ObjectIdentifier(picture))
                } else {
                    NeutralLights()
                }
                // Darker towards the edges, and towards the bottom where the keys sit.
                EllipticalGradient(
                    stops: [.init(color: .clear, location: 0), .init(color: .clear, location: 0.45), .init(color: Color(hex: 0x050A10, opacity: 0.5), location: 1)],
                    center: UnitPoint(x: 0.5, y: 0.35), startRadiusFraction: 0, endRadiusFraction: 0.85
                )
                LinearGradient(
                    stops: [.init(color: .clear, location: 0.45), .init(color: Color(hex: 0x050910, opacity: 0.6), location: 1)],
                    startPoint: .top, endPoint: .bottom
                )
                #if os(iOS)
                // The design's glow (`.ambient::after`): an ellipse of 300 × 190 round the play
                // key in the signal's colour at 30 %, gone by 72 % of it; cross-faded on a change.
                let frame = geo.frame(in: .global)
                let at = glow.map { CGPoint(x: $0.x - frame.minX, y: $0.y - frame.minY) } ?? CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.84)
                ForEach([SignalState.bitPerfect, .processed], id: \.self) { tone in
                    EllipseGlow(centre: at, rx: 300, ry: 190, colour: Look.live(tone))
                        .opacity(signal == tone ? 1 : 0)
                }
                #else
                Halo(color: LiveColors(signal).live, strength: signal == .none ? 0 : signal == .bitPerfect ? 0.30 : 0.32)
                #endif
            }
        }
        // The room's light: a new cover's colours and the signal's glow, slowly.
        .animation(Motion.ambient, value: picture.map(ObjectIdentifier.init))
        .animation(Motion.ambient, value: signal)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Where a screen wants the backdrop's glow (the play key's middle, in the window's space).
struct GlowAnchorKey: PreferenceKey {
    static let defaultValue: CGPoint? = nil
    static func reduce(value: inout CGPoint?, nextValue: () -> CGPoint?) {
        value = nextValue() ?? value
    }
}

extension View {
    /// Asks for the backdrop's glow under this view's middle.
    func glowAnchor(_ on: Bool = true) -> some View {
        background {
            GeometryReader { geo in
                let f = geo.frame(in: .global)
                Color.clear.preference(key: GlowAnchorKey.self, value: on ? CGPoint(x: f.midX, y: f.midY) : nil)
            }
        }
    }
}

/// Cool neutral light with no cover: depth without brass or violet in it.
private struct NeutralLights: View {
    var body: some View {
        ZStack {
            EllipticalGradient(
                colors: [Color(hex: 0x346E7C, opacity: 0.38), .clear],
                center: UnitPoint(x: 0.2, y: 0.12), startRadiusFraction: 0, endRadiusFraction: 0.6
            )
            EllipticalGradient(
                colors: [Color(hex: 0x304678, opacity: 0.32), .clear],
                center: UnitPoint(x: 0.85, y: 0.9), startRadiusFraction: 0, endRadiusFraction: 0.6
            )
        }
    }
}

/// The signal's glow, rising from below the screen.
private struct Halo: View {
    let color: Color
    let strength: Double

    var body: some View {
        EllipticalGradient(
            stops: [
                .init(color: color.opacity(strength), location: 0),
                .init(color: color.opacity(strength * 0.45), location: 0.4),
                .init(color: color.opacity(0), location: 1),
            ],
            center: UnitPoint(x: 0.5, y: 0.95), startRadiusFraction: 0, endRadiusFraction: 0.55
        )
    }
}

/// The cover as a finished backdrop picture (backdrop.ts, Android's `ambientOf`): shrunk,
/// blurred, its colour kept strong (saturation 1.15, brightness 0.66), laid at 85 % over the
/// backdrop's colour, then veiled darker over a bright cover so the text keeps its contrast.
enum Ambient {
    static func picture(from source: CGImage) -> CGImage? {
        let side = 40
        let w = source.width >= source.height ? side : max(1, side * source.width / max(source.height, 1))
        let h = source.height >= source.width ? side : max(1, side * source.height / max(source.width, 1))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let small = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        small.interpolationQuality = .high
        small.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let bytes = small.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let n = w * h
        var r = [Float](repeating: 0, count: n), g = r, b = r
        for i in 0..<n {
            r[i] = Float(bytes[i * 4]) / 255
            g[i] = Float(bytes[i * 4 + 1]) / 255
            b[i] = Float(bytes[i * 4 + 2]) / 255
        }
        for _ in 0..<3 {
            boxBlur(&r, w, h, 3)
            boxBlur(&g, w, h, 3)
            boxBlur(&b, w, h, 3)
        }
        var luminance: Float = 0
        for i in 0..<n { luminance += 0.2126 * r[i] + 0.7152 * g[i] + 0.0722 * b[i] }
        luminance /= Float(n)
        let veil = min(0.62, 0.22 + luminance * 0.6)
        let base: [Float] = [9 / 255, 16 / 255, 21 / 255]
        let veilColor: [Float] = [6 / 255, 10 / 255, 14 / 255]
        var out = [UInt8](repeating: 255, count: n * 4)
        for i in 0..<n {
            let grey = 0.2126 * r[i] + 0.7152 * g[i] + 0.0722 * b[i]
            for (c, v) in [r[i], g[i], b[i]].enumerated() {
                let muted = max(0, grey + (v - grey) * 1.15) * 0.66
                let over = muted * 0.85 + base[c] * 0.15
                let final = min(1, max(0, over * (1 - veil) + veilColor[c] * veil))
                out[i * 4 + c] = UInt8((final * 255).rounded())
            }
        }
        guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
        return CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
            decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    /// One box blur pass of radius `radius`, rows then columns, clamped at the edges.
    private static func boxBlur(_ v: inout [Float], _ w: Int, _ h: Int, _ radius: Int) {
        var tmp = [Float](repeating: 0, count: v.count)
        let span = Float(2 * radius + 1)
        for y in 0..<h {
            for x in 0..<w {
                var s: Float = 0
                for k in -radius...radius { s += v[y * w + min(max(x + k, 0), w - 1)] }
                tmp[y * w + x] = s / span
            }
        }
        for y in 0..<h {
            for x in 0..<w {
                var s: Float = 0
                for k in -radius...radius { s += tmp[min(max(y + k, 0), h - 1) * w + x] }
                v[y * w + x] = s / span
            }
        }
    }
}

/// The artwork of what plays, decoded from the `data:` or `file:` URL the core gives.
enum CoverArt {
    /// The picture at most `maxPixels` a side, or nil (none, or unreadable).
    static func image(from cover: String, maxPixels: Int = 1024) -> CGImage? {
        let source: CGImageSource?
        if cover.hasPrefix("data:") {
            guard let comma = cover.firstIndex(of: ","), cover[..<comma].hasSuffix(";base64"),
                  let data = Data(base64Encoded: String(cover[cover.index(after: comma)...]))
            else { return nil }
            source = CGImageSourceCreateWithData(data as CFData, nil)
        } else if let url = URL(string: cover), url.isFileURL {
            source = CGImageSourceCreateWithURL(url as CFURL, nil)
        } else {
            source = CGImageSourceCreateWithURL(URL(filePath: cover) as CFURL, nil)
        }
        guard let source else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
