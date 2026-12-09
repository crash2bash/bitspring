#if os(macOS)
import BitSpringModel
import SwiftUI

// The pieces the Mac's other screens are made of (design/mock/mac-library.html, mac-album.html,
// mac-eq.html, mac-enhancers.html, mac-output.html): the keys and pills of glass in their bars,
// the segmented choices, switches and options of the popovers, the artwork, the hairlines.
// Glass where the mocks draw it (`.glass`); plain content on the backdrop everywhere else.

// MARK: - Keys of glass

/// A key of glass in a bar (mac-library.html `.bar .key`, mac-eq.html `.modes .key`,
/// `.side h2 .key`): a capsule `height` tall, its 1-point edge included, its words `padding` in;
/// `on`: lit as a chosen pill is (white 14 %, a line of light along its top).
struct GlassKey<Label: View>: View {
    var height: CGFloat = 34
    var padding: CGFloat = 14
    var on = false
    /// It takes the width it is given (the album's Shuffle), its words centred.
    var grows = false
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            label
                .lineLimit(1)
                .frame(maxWidth: grows ? .infinity : nil)
                .frame(height: height - 2)
                .padding(.horizontal, padding)
                .background { if on { LitPill() } }
                .padding(1)
                .contentShape(Capsule())
                .glassSurface(Capsule(), interactive: true)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: !grows, vertical: true)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Where a legacy scroller (a mouse, Screen Sharing) takes room: a scroll view reaches that far
/// into the page's trailing margin, so its content keeps the design's width.
@MainActor
enum Scroller {
    static var width: CGFloat {
        NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }
}

extension View {
    /// The scroll view's scroller in the page's margin (see ``Scroller``).
    func scrollerInMargin() -> some View {
        padding(.trailing, -Scroller.width)
    }
}

/// A menu whose key is of glass, as ``GlassKey`` (the shelf's order, the playlists' New).
struct GlassMenuKey<Label: View, Content: View>: View {
    var height: CGFloat = 34
    var padding: CGFloat = 14
    @ViewBuilder let content: Content
    @ViewBuilder let label: Label

    var body: some View {
        Menu {
            content
        } label: {
            label
                .lineLimit(1)
                .frame(height: height - 2)
                .padding(.horizontal, padding)
                .padding(1)
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .glassSurface(Capsule(), interactive: true)
    }
}

/// The chosen pill's light: white 14 % with a line of light along its top (glass.css `.on`).
struct LitPill: View {
    var opacity = 0.14

    var body: some View {
        Capsule()
            .fill(Color.white.opacity(opacity))
            .boxShadows(Capsule(), [.inset(0, 1, 0, 0, .white.opacity(0.16))])
    }
}

/// One of a few, as pills in a capsule of glass (the header's tabs, the Library's sections, the
/// equalizer's phase): the chosen one lit. A new choice is answered at once and the light flows to
/// it as real glass (see ``MacPillGlass``). `pad`: each pill's padding (5 13 in the
/// design's bars, 6 15 in the header); `again`: a click on the one already chosen.
struct GlassPills<Value: Hashable>: View {
    let items: [(Value, String)]
    let selection: Value
    let label: String
    var size: CGFloat = 13.5
    var font: Web.Face = .medium
    var pad = EdgeInsets(top: 5, leading: 13, bottom: 5, trailing: 13)
    var again: ((Value) -> Void)?
    let pick: (Value) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pill

    var body: some View {
        pills
    }

    private var pills: some View {
        ZStack {
            if #available(macOS 26, *) {
                MacPillGlass(items: items, selection: selection, size: size, font: font, pad: pad)
            }
            HStack(spacing: 0) {
                ForEach(items, id: \.0) { value, name in
                    let chosen = value == selection
                    Button {
                        if chosen {
                            again?(value)
                        } else {
                            withAnimation(MacMotion.or(Motion.control, reduceMotion)) { pick(value) }
                        }
                    } label: {
                        Hovering { over in
                            pillWords(name, size: size, font: font, pad: pad)
                                .foregroundStyle(chosen || over ? Web.porcelain : Web.mist)
                                .contentShape(Capsule())
                                .background {
                                    // (Before the system's glass: the design's lit pill, moving under a
                                    // matched geometry.)
                                    if #unavailable(macOS 26), chosen {
                                        if reduceMotion {
                                            LitPill().transition(.opacity)
                                        } else {
                                            LitPill().matchedGeometryEffect(id: "pill", in: pill)
                                        }
                                    }
                                }
                                .animation(Motion.hover, value: over)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
        .padding(3)
        .padding(1)
        .glassSurface(Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// A pill's words, as wide and tall as the pill.
@MainActor
private func pillWords(_ name: String, size: CGFloat, font: Web.Face, pad: EdgeInsets) -> some View {
    Text(name)
        .font(Web.font(font, size))
        .lineLimit(1)
        .fixedSize()
        .frame(height: 17)
        .padding(pad)
}

/// The chosen pill's light with the system's glass (macOS 26 and later): one shape of real glass,
/// lit as the design's pill (white 14 % in it), in a ``GlassEffectContainer`` under the words
/// (glass in a container is drawn over what isn't glass, so the words sit above it, sharp). A new
/// choice carries that one glass across to it in ``Motion/control``, the system drawing it as it
/// goes. (Handing the glass from pill to pill under a `glassEffectID` was tried: the system lets
/// the old one go to a drop that swells into the new, and with the words inside the glass it
/// smears them; the system's segmented control has its own white segment that doesn't move.)
/// Under Reduce Motion the light fades from one pill to the other.
@available(macOS 26, *)
struct MacPillGlass<Value: Hashable>: View {
    let items: [(Value, String)]
    let selection: Value
    let size: CGFloat
    let font: Web.Face
    let pad: EdgeInsets
    var opacity = 0.14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glass

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(items, id: \.0) { value, name in
                    pillWords(name, size: size, font: font, pad: pad)
                        .hidden()
                        .background {
                            if reduceMotion {
                                if value == selection {
                                    light.transition(.opacity)
                                }
                            } else {
                                Color.clear.matchedGeometryEffect(id: value, in: glass)
                            }
                        }
                }
            }
            .background {
                if !reduceMotion {
                    light.matchedGeometryEffect(id: selection, in: glass, isSource: false)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The tint that, over the glass's own light, comes out as the design's lit pill (white
    /// `lit` over the capsule): measured against the drawn pill, white 14 % → 6 %.
    static func tint(_ lit: Double) -> Double { lit * 0.43 }

    private var light: some View {
        Color.clear.glassEffect(Glass.regular.tint(.white.opacity(Self.tint(opacity))), in: Capsule())
    }
}

// MARK: - The popovers' controls

/// One of a few in a popover (mac-enhancers.html `.seg`): pills sharing the row, on a dark well
/// (black 26 %, a faint ring); the chosen one white 15 % with a line of light. The chosen one's
/// light is real glass (macOS 26 and later) carried to a new choice as the header's is
/// (``MacPillGlass``); before, the design's lit pill under a matched geometry; under Reduce Motion
/// it fades across.
struct PopSeg<Value: Hashable>: View {
    let label: String
    let choices: [Value]
    let selection: Value
    let name: (Value) -> String
    let pick: (Value) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pill

    var body: some View {
        ZStack {
            lights
            HStack(spacing: 0) {
                ForEach(choices, id: \.self) { value in
                    let chosen = value == selection
                    Button {
                        if !chosen { withAnimation(MacMotion.or(Motion.control, reduceMotion)) { pick(value) } }
                    } label: {
                        Hovering { over in
                            Text(name(value))
                                .font(Web.font(.regular, 13.5))
                                .foregroundStyle(chosen || over ? Web.porcelain : Web.mist)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                                .frame(height: 17)
                                .padding(.vertical, 6)
                                .contentShape(Capsule())
                                .animation(Motion.hover, value: over)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name(value))
                    .accessibilityAddTraits(chosen ? [.isSelected, .isButton] : .isButton)
                }
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.black.opacity(0.26)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    /// The chosen one's light, under the words: a place for each choice, the light in the chosen.
    @ViewBuilder private var lights: some View {
        let places = HStack(spacing: 0) {
            ForEach(choices, id: \.self) { value in
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 29)
                    .background {
                        if reduceMotion {
                            if value == selection { light.transition(.opacity) }
                        } else {
                            Color.clear.matchedGeometryEffect(id: value, in: pill)
                        }
                    }
            }
        }
        .background {
            if !reduceMotion {
                light.matchedGeometryEffect(id: selection, in: pill, isSource: false)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 0) { places }
        } else {
            places
        }
    }

    @ViewBuilder private var light: some View {
        if #available(macOS 26, *) {
            // (Over the popover's own glass, untinted glass alone comes out as the design's white
            // 15 %: measured against the drawn pill.)
            Color.clear.glassEffect(Glass.regular, in: Capsule())
        } else {
            LitPill(opacity: 0.15)
        }
    }
}

/// The design's switch (mac-eq.html `.switch`): 40 × 24, porcelain with a dark knob at its end
/// when on, white 16 % with a porcelain knob at its start when off. Brass and violet are the
/// signal's, never a switch's. A switch to VoiceOver, as it is.
struct WebSwitch: View {
    let label: String
    let isOn: Bool
    var enabled = true
    let set: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { set(!isOn) } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Web.porcelain : Color.white.opacity(0.16))
                Circle()
                    .fill(isOn ? Web.ink : Web.porcelain)
                    .frame(width: 18, height: 18)
                    .padding(3)
            }
            .frame(width: 40, height: 24)
            .contentShape(Capsule())
            .animation(MacMotion.or(Motion.control, reduceMotion), value: isOn)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityRepresentation {
            Toggle(label, isOn: Binding(get: { isOn }, set: { set($0) }))
        }
    }
}

/// A switch with its name and what it does (mac-enhancers.html `.line`): the name in 16, the
/// sentence under it, the switch at the trailing end.
struct PopSwitchLine: View {
    let title: String
    var help: String?
    let isOn: Bool
    var enabled = true
    let set: (Bool) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                PopHeading(title)
                if let help { PopHint(help) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
            WebSwitch(label: title, isOn: isOn, enabled: enabled, set: set)
                .accessibilityHint(help ?? "")
        }
    }
}

/// One of a few that each need a sentence (mac-enhancers.html `.opt`): a radio, the name, what it
/// does under it; the chosen one on a faint wash.
struct PopOption: View {
    let title: String
    let detail: String
    let on: Bool
    let pick: () -> Void

    var body: some View {
        Button { if !on { pick() } } label: {
            Hovering { over in
                HStack(alignment: .top, spacing: 10) {
                    Circle()
                        .strokeBorder(on ? Web.porcelain : Web.mockMistDim, lineWidth: on ? 5 : 1.5)
                        .frame(width: 16, height: 16)
                        .frame(width: 18)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title)
                            .font(Web.font(.regular, 14))
                            .foregroundStyle(Web.porcelain)
                        Text(detail)
                            .font(Web.font(.regular, 12.5))
                            .foregroundStyle(Web.mist)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 7)
                .padding(.horizontal, 8)
                .background(RoundedRectangle(cornerRadius: 9, style: .circular).fill(Color.white.opacity(on ? 0.06 : over ? 0.03 : 0)))
                .contentShape(Rectangle())
                .animation(Motion.hover, value: over)
                .animation(Motion.control, value: on)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
    }
}

/// A popover's heading (`.pop h3`): Barlow Semi Condensed 600, 16.
struct PopHeading: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(Web.font(.displaySemibold, 16))
            .foregroundStyle(Web.porcelain)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A popover's small print (`.pop .hint`): 12.5, mist, 1.4 apart.
struct PopHint: View {
    let text: String
    var color = Web.mist

    init(_ text: String, color: Color = Web.mist) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(Web.font(.regular, 12.5))
            .foregroundStyle(color)
            .cssLines(12.5, 1.4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Between a popover's sections (`.pop section + section`): 15 above, a hairline (white 8 %),
/// 14 under it.
struct PopRule: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 1)
            .padding(.top, 15)
            .padding(.bottom, 13)
            .accessibilityHidden(true)
    }
}

/// A popover's frame: the content 16 18 18 in, scrolling inside itself where it is taller than
/// the window leaves room for, the system's popover glass behind it.
struct PopFrame<Content: View>: View {
    let width: CGFloat
    var tallest: CGFloat = 640
    @ViewBuilder let content: Content
    var body: some View {
        ViewThatFits(in: .vertical) {
            padded.fixedSize(horizontal: false, vertical: true)
            ScrollView { padded }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: tallest)
        }
        .frame(width: width)
        .frame(maxHeight: tallest, alignment: .top)
    }

    private var padded: some View {
        content
            .padding(EdgeInsets(top: 16, leading: 18, bottom: 18, trailing: 18))
            .frame(width: width, alignment: .leading)
    }
}

// MARK: - Artwork

/// An album's artwork in a square of `side` (radius `corner`): the picture once it is in, until
/// then (and for an album without) its first letter on quiet glass.
///
/// `hero`: the cover that travels between the shelf's tile and the album's page (``macHero``):
/// shown as the same album's cover on the other side, it is carried from one place and size to
/// the other in the same change.
struct MacArt: View {
    let album: Album
    let side: CGFloat
    var corner: CGFloat = 10
    /// The grid's small copy, or the whole picture (the album's page).
    var small = true
    var hero = false
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var scale
    @Environment(\.macHero) private var heroSpace
    @State private var loaded: CGImage?
    @State private var loadedKey = ""

    var body: some View {
        let px = CoverCache.pixels(side, scale: scale)
        let key = "\(album.id)/\(px)"
        let image = model.covers.cached(album.id, pixels: px) ?? (loadedKey == key ? loaded : nil)
        // (The picture fills whatever box it is given, so it can be carried at any size.)
        Web.slate700
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    Text(String(album.title.prefix(1)))
                        .font(Web.font(.displaySemibold, max(14, side * 0.3)))
                        .foregroundStyle(Web.mockMistDim)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .circular))
            .modifier(HeroArt(id: hero ? album.id : nil, space: heroSpace))
            .frame(width: side, height: side)
            .accessibilityHidden(true)
        .task(id: album.hasCover ? key : "") {
            guard album.hasCover, image == nil else { return }
            let got = await model.covers.load(album.id, small: small, pixels: px)
            guard !Task.isCancelled, let got else { return }
            withAnimation(Motion.hover) {
                loaded = got
                loadedKey = key
            }
        }
    }
}

/// The cover carried between the tile and the page (a matched geometry in the window).
private struct HeroArt: ViewModifier {
    let id: String?
    let space: Namespace.ID?

    func body(content: Content) -> some View {
        if let id, let space {
            content.matchedGeometryEffect(id: "art|\(id)", in: space)
        } else {
            content
        }
    }
}

// MARK: - Words

/// A section's heading in a column (mac-eq.html `.side h2`): Barlow Semi Condensed 600, 17.
struct ColumnHeading: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(Web.font(.displaySemibold, 17))
            .foregroundStyle(Web.porcelain)
            .lineLimit(1)
            .frame(height: 20)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The way back from a page: a key of glass (``GlassKey``: the glass of the header's tabs and
/// keys), 38 tall, with a chevron and where it goes back to in 15 medium, porcelain. It stands
/// in for the design's crumb (mac-album.html `.crumbs`: 13.5 in mist, straight on the backdrop),
/// which was small to see and to hit. A long name (an artist's page) ends in "…"; ⌘[ and Escape
/// take it too.
struct BackCrumb: View {
    let title: String
    let back: () -> Void
    @Environment(\.strings) private var s

    private static let chevron: [WebIcon.Layer] = [WebIcon.Layer(d: "M10 3L5 8l5 5", stroke: 1.5, cap: .round, join: .round)]

    var body: some View {
        GlassKey(height: 38, padding: 13, action: back) {
            HStack(spacing: 6) {
                SVGIcon(layers: Self.chevron, box: CGSize(width: 16, height: 16), width: 15)
                Text(title)
                    .font(Web.font(.medium, 15))
                    .frame(maxWidth: 260, alignment: .leading)
            }
            .foregroundStyle(Web.porcelain)
            // (The chevron's box has room round it: the words get as much at their end.)
            .padding(.trailing, 3)
        }
        .keyboardShortcut("[", modifiers: .command)
        .help(s.t("lib.back"))
        .accessibilityLabel(s.t("lib.back"))
        .accessibilityValue(title)
    }
}

extension Web {
    /// The hairline between rows (`.row + .row`): white 5.5 %.
    static let hairline = Color.white.opacity(0.055)
    /// A table's rule under its header (`.thead`): white 8 %.
    static let rule = Color.white.opacity(0.08)
}

/// The design's own icons for the Library, the album and the Equalizer (their mocks' inline
/// SVGs, 20 × 20 unless said).
extension WebIcon {
    enum Mock {
        /// 16 × 16.
        static let search: [WebIcon.Layer] = [WebIcon.Layer(d: "M11.5 7A4.5 4.5 0 1 1 2.5 7A4.5 4.5 0 1 1 11.5 7zM10.5 10.5L14 14", stroke: 1.5, cap: .round, join: .round)]
        /// 16 × 16: up and down.
        static let order: [WebIcon.Layer] = [WebIcon.Layer(d: "M5 6.5L8 3.5l3 3M5 9.5l3 3 3-3", stroke: 1.5, cap: .round, join: .round)]
        static let play: [WebIcon.Layer] = [WebIcon.Layer(d: "M5 3l12 7-12 7z", fill: true)]
        static let more: [WebIcon.Layer] = [WebIcon.Layer(d: "M6 10A1 1 0 1 1 4 10A1 1 0 1 1 6 10zM11 10A1 1 0 1 1 9 10A1 1 0 1 1 11 10zM16 10A1 1 0 1 1 14 10A1 1 0 1 1 16 10z", fill: true, stroke: 1.5)]
        /// 16 × 16.
        static let check: [WebIcon.Layer] = [WebIcon.Layer(d: "M3.5 8.5l3 3 6-7", stroke: 1.5, cap: .round, join: .round)]
        static let alarm: [WebIcon.Layer] = [WebIcon.Layer(d: "M10 3.5l7 12.5H3zM10 8.5v3.5", stroke: 1.5, cap: .round, join: .round), WebIcon.Layer(d: "M10.9 14A.9 .9 0 1 1 9.1 14A.9 .9 0 1 1 10.9 14z", fill: true)]
        static let previous: [WebIcon.Layer] = [WebIcon.Layer(d: "M15.5 4.5v11L7 10z", fill: true, stroke: 1.5, cap: .round, join: .round), WebIcon.Layer(d: "M5 4.5v11", stroke: 1.5, cap: .round)]
        static let next: [WebIcon.Layer] = [WebIcon.Layer(d: "M4.5 4.5v11L13 10z", fill: true, stroke: 1.5, cap: .round, join: .round), WebIcon.Layer(d: "M15 4.5v11", stroke: 1.5, cap: .round)]
        static let pause: [WebIcon.Layer] = [WebIcon.Layer(d: "M5.2 3h2a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1h-2a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1zM12.8 3h2a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1h-2a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1z", fill: true)]
        static let queue: [WebIcon.Layer] = [WebIcon.Layer(d: "M3.5 5.5h9M3.5 10h9M3.5 14.5h5.5M15.5 8.5v6.2a1.7 1.7 0 11-1.2-1.6", stroke: 1.5, cap: .round, join: .round)]
        // The Equalizer's tools.
        static let undo: [WebIcon.Layer] = [WebIcon.Layer(d: "M7 5L3.5 8.5 7 12M3.5 8.5h8a4 4 0 010 8H9", stroke: 1.5, cap: .round, join: .round)]
        static let redo: [WebIcon.Layer] = [WebIcon.Layer(d: "M13 5l3.5 3.5L13 12M16.5 8.5h-8a4 4 0 000 8H11", stroke: 1.5, cap: .round, join: .round)]
        static let export: [WebIcon.Layer] = [WebIcon.Layer(d: "M10 3v9M6.5 6.5L10 3l3.5 3.5M4 12v3.5h12V12", stroke: 1.5, cap: .round, join: .round)]
        static let duplicate: [WebIcon.Layer] = [WebIcon.Layer(d: "M7 7h9v9H7zM4 13V4h9", stroke: 1.5, cap: .round, join: .round)]
        static let trash: [WebIcon.Layer] = [WebIcon.Layer(d: "M5 6h10M8 6V4h4v2M6.5 6l.6 10h5.8l.6-10", stroke: 1.5, cap: .round, join: .round)]
        /// The design's heart, outlined.
        static let heart = WebIcon.Design.heart
        static let heartOn = WebIcon.Design.heartOn
        /// A playlist (the album's record place on a playlist's page): lines and a note.
        static let playlist = queue
        /// A smart playlist: a spark.
        static let smart: [WebIcon.Layer] = [WebIcon.Layer(d: "M10 2.5l1.7 4.6 4.8 1.7-4.8 1.7L10 15.1l-1.7-4.6-4.8-1.7 4.8-1.7zM15.5 13l.7 1.8 1.8.7-1.8.7-.7 1.8-.7-1.8-1.8-.7 1.8-.7z", stroke: 1.4, cap: .round, join: .round)]
        static let plus: [WebIcon.Layer] = [WebIcon.Layer(d: "M10 4v12M4 10h12", stroke: 1.5, cap: .round)]
        static let chevronDown: [WebIcon.Layer] = [WebIcon.Layer(d: "M4 6l4 4 4-4", stroke: 1.5, cap: .round, join: .round)]
        static let chevronRight: [WebIcon.Layer] = [WebIcon.Layer(d: "M6 4l4 4-4 4", stroke: 1.5, cap: .round, join: .round)]
        static let folder: [WebIcon.Layer] = [WebIcon.Layer(d: "M2.5 5.5a1.5 1.5 0 011.5-1.5h3.6l1.6 1.8H16a1.5 1.5 0 011.5 1.5v7.7a1.5 1.5 0 01-1.5 1.5H4a1.5 1.5 0 01-1.5-1.5z", stroke: 1.5, cap: .round, join: .round)]
        static let shuffle = WebIcon.Design.shuffle
    }
}
#endif
