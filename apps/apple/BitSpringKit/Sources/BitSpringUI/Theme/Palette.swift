import BitSpringModel
import SwiftUI

/// The brand's colours (apps/desktop/src/lib/theme.css, Android's Palette.kt and GlassTokens):
/// slate housing and porcelain legends, brass for an untouched signal (gold-plated contacts),
/// violet for a processed one. Brass and violet mean the signal and nothing else: they reach a
/// view only through ``LiveColors`` or ``Tone``, never as a decoration.
public enum Palette {
    public static let brass = Color(hex: 0xC9A45C)
    public static let violet = Color(hex: 0x8C7AE6)
    public static let alarm = Color(hex: 0xE5625E)
    public static let porcelain = Color(hex: 0xE8EDEA)
    /// Solid dark for marks on light fills.
    public static let ink = Color(hex: 0x121D23)

    // The iPhone's in the design's terms (design/mock/iphone-*.html, ``Look``); the Mac's as
    // they were (its window draws from Mac/WebTokens.swift).
    #if os(iOS)
    /// The backdrop's own colour, under everything (the design's --ground).
    public static let ground = Look.ground
    /// Text and icons (--porcelain).
    public static let on = Look.porcelain
    /// Secondary text (--mist).
    public static let mist = Look.mist
    /// The dim digits with nothing playing, disabled text (--mist-dim).
    public static let mistDim = Look.mistDim
    /// Hairlines (--edge).
    public static let outline = Color.white.opacity(0.13)
    /// The unlit meter segments, the seek bar's unplayed part.
    public static let track = Look.track
    /// The lit meter segments.
    public static let played = Look.lit
    /// The instrument screen set into the signal card (and the equalizer's curve): dark and
    /// recessed (the design's `.display`).
    public static let well = Color(hex: 0x03070C, opacity: 0.78)
    #else
    /// The backdrop's own colour, under everything (glass.css `.ambient`).
    public static let ground = Color(hex: 0x091015)
    /// Text and icons.
    public static let on = Color(hex: 0xF1F4F2)
    /// Secondary text.
    public static let mist = Color(hex: 0xE8EEF0, opacity: 0.70)
    /// The dim digits with nothing playing, disabled text.
    public static let mistDim = Color(hex: 0xE8EEF0, opacity: 0.45)
    /// Hairlines.
    public static let outline = Color.white.opacity(0.17)
    /// The unlit meter segments, the seek bar's unplayed part.
    public static let track = Color.white.opacity(0.20)
    /// The lit meter segments.
    public static let played = Color(hex: 0xF1F4F2)
    /// The instrument screen set into the signal card: dark and recessed.
    public static let well = Color(hex: 0x030710, opacity: 0.58)
    #endif
    #if os(iOS)
    /// The row that plays (or is picked) in a list: the design's `.row.now`, white 7 %.
    public static let current = Color.white.opacity(0.07)
    #else
    /// The row that plays (or is picked) in a list.
    public static let current = Color(hex: 0x030710, opacity: 0.58)
    #endif
    /// A sheet's own ground: solid, as on Android (a sheet covering most of the screen reads
    /// better opaque than blurred).
    public static let sheet = Color(hex: 0x111925)
    /// Where artwork will be (or there is none): slate-700, under the web UI's faint ribs.
    public static let raised = Color(hex: 0x1F3039)
    /// A swipe action's ground: slate-500 (brass and violet are the signal's).
    public static let slate = Color(hex: 0x3D5763)
}

/// What plays now, in the colours that mean it: `live` for the play key, the output's dot and
/// the current queue row; `text` the same tuned for words on a dark panel. Brass when the DAC
/// gets the file untouched, violet when it is processed, porcelain when nothing plays.
public struct LiveColors: Sendable, Hashable {
    public var live: Color
    public var text: Color

    public init(_ signal: SignalState) {
        switch signal {
        #if os(iOS)
        // (The design writes in the signal's own colour: the state, the sentence, the row playing.)
        case .bitPerfect: (live, text) = (Palette.brass, Palette.brass)
        case .processed: (live, text) = (Palette.violet, Color(hex: 0xA294F0))
        #else
        case .bitPerfect: (live, text) = (Palette.brass, Color(hex: 0xE3C486))
        case .processed: (live, text) = (Palette.violet, Color(hex: 0xB4A8F2))
        #endif
        case .none: (live, text) = (Palette.porcelain, Palette.porcelain)
        }
    }
}

extension Tone {
    /// The lamp's words.
    public var textColor: Color {
        switch self {
        case .ok: LiveColors(.bitPerfect).text
        case .dsp: LiveColors(.processed).text
        case .alarm: Palette.alarm
        case .off: Palette.mistDim
        }
    }

    /// The lamp's dot.
    public var dotColor: Color {
        switch self {
        case .ok: Palette.brass
        case .dsp: Palette.violet
        case .alarm: Palette.alarm
        case .off: Palette.outline
        }
    }
}

extension EnvironmentValues {
    /// The live colours of what plays (set by the shell from the store).
    @Entry public var live = LiveColors(.none)
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double(hex >> 16 & 0xFF) / 255,
            green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

extension Color {
    /// This colour lightened toward white by `amount` (0...1): the play key's sign on its tint.
    func towardWhite(_ amount: Double) -> Color {
        if #available(iOS 18, macOS 15, *) {
            return mix(with: .white, by: amount)
        }
        return self
    }
}
