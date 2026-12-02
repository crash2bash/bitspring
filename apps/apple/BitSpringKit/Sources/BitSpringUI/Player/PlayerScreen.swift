import BitSpringModel
import SwiftUI

/// What the player shows above the title.
enum Face: String, CaseIterable, Hashable {
    case cover, signal, lyrics
}

extension UiSettings {
    /// The face as the web UI keeps it: `npFace` (cover or signal) and the `lyrics` switch, which
    /// takes the stage while a track plays.
    @MainActor
    func face(hasTrack: Bool) -> Face {
        if bool("lyrics", false) && hasTrack { return .lyrics }
        return string("npFace", "cover") == "signal" ? .signal : .cover
    }

    @MainActor
    func pickFace(_ face: Face) {
        if face == .lyrics {
            put("lyrics", true)
            return
        }
        put("lyrics", false)
        put("npFace", face.rawValue)
    }
}

/// How the player is laid out in the space it is given. Decided from that space alone (never
/// the device, the screen or its orientation), so a window that changes size while the app
/// runs (the iPhone Duo folding, a Mac window, a phone turned) rearranges the same views. The
/// web UI's "phone" is a width up to 700 or a height up to 500.
enum PlayerArrangement: Equatable {
    /// One column: the display above, the keys below (an upright phone, the folded Duo).
    case tall
    /// The display on the leading side, the keys beside it (a phone on its side).
    case wideShort
    /// The display on the leading side; the keys and the queue beside it (the unfolded Duo, a
    /// Mac window). The content keeps a readable width; the backdrop fills the rest.
    case wideTall

    init(size: CGSize) {
        if size.width > 700 && size.height > 500 {
            self = .wideTall
        } else if size.width > size.height && size.height <= 500 {
            self = .wideShort
        } else {
            self = .tall
        }
    }

    /// The widest the content gets.
    static let maxContentWidth: CGFloat = 1180
}

/// The Player tab: what plays, how it reaches the DAC, and the keys.
struct PlayerScreen: View {
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        GeometryReader { geo in
            let arrangement = PlayerArrangement(size: geo.size)
            let split = arrangement == .wideTall ? midline(geo) : nil
            // One layout that changes shape, so the views in it (the face, a scrub in progress,
            // the queue's scroll) stay the same views when the arrangement changes.
            let layout = switch arrangement {
            case .tall: AnyLayout(VStackLayout(spacing: 14))
            case .wideShort: AnyLayout(HStackLayout(alignment: .center, spacing: 24))
            case .wideTall:
                if let split {
                    AnyLayout(MidlineColumns(split: split, gap: 40, inset: 20, widest: [600, 480]))
                } else {
                    AnyLayout(HStackLayout(alignment: .top, spacing: 40))
                }
            }
            layout {
                DisplayColumn(arrangement: arrangement)
                    .frame(maxWidth: arrangement == .wideTall ? 600 : .infinity, maxHeight: .infinity)
                ControlsColumn(arrangement: arrangement)
                    .frame(maxWidth: arrangement == .wideTall ? 480 : .infinity, maxHeight: arrangement == .tall ? nil : .infinity)
            }
            .padding(.horizontal, split != nil ? 0 : arrangement == .tall ? 16 : 20)
            .padding(.top, arrangement == .tall ? 4 : 8)
            .padding(.bottom, arrangement == .tall ? 8 : 12)
            .frame(maxWidth: split != nil ? .infinity : PlayerArrangement.maxContentWidth)
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    /// Wide and tall on the iPhone (the unfolded Duo), where the window may fold down its
    /// middle: the gutter goes on the window's midline, so neither column lies across the fold.
    /// The system keeps a rail of its own on the far side there (the status bar and the tabs),
    /// which reaches this screen as a safe-area inset: centring on the screen's own middle
    /// would put the gutter half that inset away from the fold. So the window's width is this
    /// screen's far edge in the window plus the inset beyond it (measuring a view that ignores
    /// safe areas does not see past that rail). Returns the distance from this screen's leading
    /// edge to the window's midline; nil where that leaves too little room on either side.
    /// (The Mac's window has a sidebar and no fold: its columns stay as they are.)
    private func midline(_ geo: GeometryProxy) -> CGFloat? {
        #if os(iOS)
        // `.global` is the window's space, in physical left and right whatever the language.
        let frame = geo.frame(in: .global)
        let insets = geo.safeAreaInsets
        let beyond = direction == .leftToRight ? insets.trailing : insets.leading
        let window = frame.maxX + beyond
        let fromLeft = window / 2 - frame.minX
        let fromLeading = direction == .leftToRight ? fromLeft : frame.width - fromLeft
        let least = MidlineColumns.narrowest + 20 + 20
        guard fromLeading >= least, frame.width - fromLeading >= least else { return nil }
        return fromLeading
        #else
        return nil
        #endif
    }
}

/// Two columns either side of a gutter centred on `split` (from the leading edge): the first
/// between the leading inset and the gutter, the second between the gutter and the trailing
/// inset, each as wide as its side allows up to `widest`, centred on its side, at the top.
struct MidlineColumns: Layout {
    let split: CGFloat
    let gap: CGFloat
    let inset: CGFloat
    let widest: [CGFloat]

    /// The narrowest a column may get before the midline is given up.
    static let narrowest: CGFloat = 280

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sides = [
            (from: bounds.minX + inset, to: bounds.minX + split - gap / 2),
            (from: bounds.minX + split + gap / 2, to: bounds.maxX - inset),
        ]
        for (i, subview) in subviews.prefix(2).enumerated() {
            let side = sides[i]
            let room = max(0, side.to - side.from)
            let width = min(room, i < widest.count ? widest[i] : room)
            let x = side.from + (room - width) / 2
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

/// The faces (cover, signal, lyrics) and the one picked.
private struct DisplayColumn: View {
    let arrangement: PlayerArrangement
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        let face = model.settings.face(hasTrack: store.now != nil)
        VStack(spacing: 12) {
            FacePicker(face: face)
                .padding(.horizontal, arrangement == .tall ? 28 : 0)
            Group {
                switch face {
                case .cover: CoverFace(arrangement: arrangement)
                case .signal: SignalFace()
                case .lyrics: LyricsFace()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.18), value: face)
    }
}

/// Cover, Signal, Lyrics: the system's segmented control (glass on iOS 26 and macOS 26).
private struct FacePicker: View {
    let face: Face
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        Picker(s.t("np.faces"), selection: Binding(get: { face }, set: { model.settings.pickFace($0) })) {
            Text(s.t("np.face.cover")).tag(Face.cover)
            Text(s.t("np.face.signal")).tag(Face.signal)
            Text(s.t("np.face.lyrics")).tag(Face.lyrics)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.large)
        .frame(maxWidth: 420)
    }
}

/// The Signal face: the readout card at the top of its space. Where the space is short of the
/// whole card, the card leaves out whole parts (see ``SignalCard``) rather than being cut or
/// scrolled; it is measured again whenever the space changes (a fold, a turn, a window dragged).
private struct SignalFace: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let readout = model.readout
        ViewThatFits(in: .vertical) {
            SignalCard(readout: readout, parts: 3)
            SignalCard(readout: readout, parts: 2)
            SignalCard(readout: readout, parts: 1)
            SignalCard(readout: readout, parts: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// The Cover face: the artwork as large as the space allows, and under it the signal in one
/// line, which opens the Signal face.
private struct CoverFace: View {
    let arrangement: PlayerArrangement
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            GeometryReader { geo in
                let side = max(0, min(geo.size.width, geo.size.height))
                CoverThumb(image: model.cover, size: side, corner: 28)
                    .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
            SignalStrip(readout: model.readout, showsError: model.store.now != nil) { model.settings.pickFace(.signal) }
        }
    }
}

/// The Lyrics face. The words come with the core's `lyrics` command in a later stage; until a
/// track has some, it says so and how to add them.
private struct LyricsFace: View {
    @Environment(\.strings) private var s

    var body: some View {
        EmptyState(symbol: "quote.bubble", title: s.t("lyrics.none"), text: s.t("lyrics.noneHelp"))
    }
}

extension AppModel {
    /// The readout of what plays now, in the UI language, with the player's own error first.
    var readout: Readout {
        let s = strings
        return Readout(
            now: store.now, status: store.status, deviceName: store.deviceName,
            playerError: store.error.map(s.errorLine), strings: s, platform: platform
        )
    }
}

/// The keys' side: the title row, where the track is, the transport, and (wide and tall) the
/// queue under them.
private struct ControlsColumn: View {
    let arrangement: PlayerArrangement

    var body: some View {
        VStack(spacing: 14) {
            if arrangement == .wideShort { Spacer(minLength: 0) }
            TitleRow()
            SeekBar()
            Transport()
                .padding(.bottom, arrangement == .tall ? 4 : 0)
            if arrangement == .wideTall {
                QueueList(embedded: true)
                    .frame(maxHeight: .infinity)
                    .padding(.top, 8)
            }
            if arrangement == .wideShort { Spacer(minLength: 0) }
        }
    }
}

/// A screen or face with nothing to show yet: a symbol, what it is, and one sentence.
struct EmptyState: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(title).font(BrandType.section).foregroundStyle(Palette.on)
            } icon: {
                Image(systemName: symbol).foregroundStyle(Palette.mistDim)
            }
        } description: {
            Text(text).font(BrandType.body).foregroundStyle(Palette.mist)
        }
    }
}
