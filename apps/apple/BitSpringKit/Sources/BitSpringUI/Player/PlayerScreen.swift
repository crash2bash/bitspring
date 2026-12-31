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
/// - Tall (an upright phone, the folded Duo: design/mock iphone-signal.html, iphone-cover.html):
///   one column 16 in from the edges: the faces' switch 14 under the header with the sleep
///   timer's key at the end of its row, the face, then the title block, the seek bar 18 under it
///   and the transport 14 under that, 14 over the tab bar.
/// - Wide and short (a phone on its side): the switch, the timer's key and the face on the
///   leading side, the title, the seek bar and the keys beside it.
/// - Wide and tall (the unfolded Duo: duo-open.html): the Mac's two columns, the gutter on the
///   window's midline so the fold falls in it: the record (the cover, the seek bar and the keys)
///   on the leading side; the title, the signal card and the queue (or the words) on the other.
struct PlayerScreen: View {
    @Environment(\.layoutDirection) private var direction
    @Environment(AppModel.self) private var model
    /// The faces between one and the next (kept here: the same through a fold or a turn).
    @State private var flow: FaceFlow?

    var body: some View {
        let flow = flow ?? FaceFlow(CurrentFace.of(model))
        GeometryReader { geo in
            let arrangement = PlayerArrangement(size: geo.size)
            Group {
                switch arrangement {
                case .tall: TallPlayer(flow: flow)
                case .wideShort: WideShortPlayer(flow: flow)
                case .wideTall: WideTallPlayer(split: midline(geo), size: geo.size)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onAppear { if self.flow == nil { self.flow = flow } }
        .modifier(Arriving())
    }

    /// Wide and tall on the iPhone (the unfolded Duo): the gutter on the window's midline, so
    /// neither column lies across the fold (see ``Midline``).
    private func midline(_ geo: GeometryProxy) -> CGFloat? {
        Midline.split(geo, direction: direction, least: MidlineColumns.narrowest + 28)
    }
}

/// Opened from the mini player: the player fades in, growing a little into place
/// (`Motion.content`; a fade under Reduce Motion).
private struct Arriving: ViewModifier {
    @Environment(\.trackTurn) private var turn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let arriving = turn?.arriving == true
        content
            .opacity(arriving ? 0 : 1)
            .scaleEffect(arriving && !reduceMotion ? Moves.arriveScale : 1)
            .onChange(of: arriving, initial: true) { _, now in
                guard now else { return }
                withAnimation(Motion.moving(Motion.content, reduceMotion)) { turn?.arriving = false }
            }
    }
}

/// The face picked, as the web UI keeps it.
private struct CurrentFace {
    @MainActor static func of(_ model: AppModel) -> Face {
        model.settings.face(hasTrack: model.store.now != nil)
    }
}

/// One column (`.phone`).
private struct TallPlayer: View {
    let flow: FaceFlow
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let face = CurrentFace.of(model)
        VStack(spacing: 0) {
            // (The mock's 14 under its 38-point keys: the system's keys are 44 and sit lower,
            // so the switch keeps the mock's place, 112 from the top.)
            FaceRow(face: face, pill: flow.pill)
                .padding(.top, -4)
                .arrivesAtLaunch(0, .fade)
            FaceView(face: face, flow: flow)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .arrivesAtLaunch(0, .grow)
            TitleRow(style: .phone(thumb: face != .cover))
                .arrivesAtLaunch(1)
            SeekBar()
                .padding(.top, 18)
                .arrivesAtLaunch(2)
            Transport()
                .padding(.top, 14)
                .arrivesAtLaunch(3)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        // (The small cover beside the title coming and going with the face.)
        .animation(Motion.moving(Motion.content, reduceMotion), value: face)
    }
}

/// A phone on its side: the switch and the face, the title and the keys beside them.
private struct WideShortPlayer: View {
    let flow: FaceFlow
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let face = CurrentFace.of(model)
        HStack(alignment: .center, spacing: 24) {
            VStack(spacing: 4) {
                FaceRow(face: face, pill: flow.pill)
                FaceView(face: face, flow: flow, compact: true)
                    .frame(maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity)
            ViewThatFits(in: .vertical) {
                controls(face)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView { controls(face) }
                    .defaultScrollAnchor(.center)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .animation(Motion.moving(Motion.content, reduceMotion), value: face)
    }

    private func controls(_ face: Face) -> some View {
        VStack(spacing: 8) {
            TitleRow(style: .phone(thumb: face != .cover))
            SeekBar()
            Transport(metrics: .duo)
        }
    }
}

/// The unfolded Duo (`.duo .dmain`): two columns of 427 and 352 a gutter of 40 apart in the
/// mock's window, each as wide as its side of the fold allows.
private struct WideTallPlayer: View {
    let split: CGFloat?
    let size: CGSize
    @Environment(AppModel.self) private var model

    var body: some View {
        let layout = split.map { AnyLayout(MidlineColumns(split: $0, gap: 40, inset: 28, widest: [480, 480])) } ?? AnyLayout(HStackLayout(alignment: .top, spacing: 40))
        layout {
            Record()
                .frame(maxWidth: split == nil ? 480 : .infinity, maxHeight: .infinity, alignment: .top)
                .arrivesAtLaunch(0, .grow)
            Proof()
                .frame(maxWidth: split == nil ? 480 : .infinity, maxHeight: .infinity, alignment: .top)
                .arrivesAtLaunch(1)
        }
        .padding(.horizontal, split == nil ? 28 : 0)
        .padding(.top, 8)
        .padding(.bottom, 24)
        .frame(maxWidth: split == nil ? 1040 : .infinity)
    }
}

/// The record beside the proof: the cover as large as the column and the height leave it, the
/// seek bar 20 under it with the times either side, the keys 16 under that (13 in from the
/// column's sides).
private struct Record: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        GeometryReader { geo in
            let side = max(120, min(geo.size.width, geo.size.height - (20 + 28 + 16 + 68), 400))
            VStack(spacing: 0) {
                Button { model.goToSource() } label: {
                    BigCover(image: store.now == nil ? nil : model.cover, side: side, corner: 14)
                }
                .buttonStyle(.plain)
                .disabled(store.now == nil || store.testing)
                .accessibilityLabel(s.t("common.cover", ["album": store.now?.album ?? store.now?.title ?? ""]))
                .accessibilityHint(s.t("np.openSource"))
                .accessibilityHidden(store.now == nil)
                .contextMenu { if store.now != nil && !store.testing { GoToLibrary(openAlbum: "np.openAlbum", openArtist: "np.openArtist") } }
                SeekBar(beside: true)
                    .padding(.top, 20)
                    .padding(.horizontal, 13)
                Transport(metrics: .duo)
                    .padding(.top, 16)
                    .padding(.horizontal, 13)
            }
            .frame(width: geo.size.width)
        }
    }
}

/// The proof beside the record: the title, the signal card 16 under it (the meters under the
/// readout) and the queue 14 under that, taking the rest and scrolling in itself; with the
/// lyrics on, the words in the queue's place.
private struct Proof: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        let lyrics = model.settings.bool("lyrics", false) && store.now != nil && !store.testing
        VStack(alignment: .leading, spacing: 0) {
            TitleRow(style: .duo)
            SignalFace(metrics: .duo, centred: false)
                .padding(.top, 16)
                .fixedSize(horizontal: false, vertical: true)
            Group {
                if lyrics {
                    LyricsFace()
                } else {
                    QueueList(embedded: true)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 14)
        }
    }
}

/// The face picked, filling the space between the switch and the title.
private struct FaceView: View {
    let face: Face
    let flow: FaceFlow
    var compact = false
    @Environment(AppModel.self) private var model

    var body: some View {
        let noLyrics = model.store.now == nil || model.store.testing
        FaceStage(face: face, flow: flow, unavailable: noLyrics ? [.lyrics] : [], pick: { model.settings.pickFace($0) }) { face in
            one(face)
        }
    }

    @ViewBuilder private func one(_ face: Face) -> some View {
        Group {
            switch face {
            case .cover: CoverFace()
            case .signal: SignalFace(metrics: compact ? .landscape : .phone, centred: true)
            case .lyrics:
                // Under the words the signal in one line, as on the cover (the web UI keeps its
                // strip in view while the words are up).
                VStack(spacing: 12) {
                    LyricsFace()
                        .frame(maxHeight: .infinity)
                    SignalChip(readout: model.readout) { model.settings.pickFace(.signal) }
                }
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
        }
    }
}

/// The faces' switch in the middle of its row and the sleep timer's key at the row's end.
private struct FaceRow: View {
    let face: Face
    var pill: CGFloat?

    var body: some View {
        MiddleAndEnd(outset: (SleepKey.side - 21) / 2) {
            FaceSwitch(face: face, pill: pill)
            SleepKey()
        }
    }
}

/// The first view in the middle of the row, as tall as the row, and the second at its end,
/// `outset` past it (a bare key's icon then ends where the column does, as the heart's). The
/// first is offered what the second leaves it on both sides; where even its narrowest needs more
/// (the largest text sizes), the second goes under it.
private struct MiddleAndEnd: Layout {
    let outset: CGFloat

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (middle: CGSize, end: CGSize, beside: Bool) {
        let end = subviews[1].sizeThatFits(.unspecified)
        let room = max(0, width - 2 * (end.width - outset))
        let middle = subviews[0].sizeThatFits(ProposedViewSize(width: room, height: nil))
        if middle.width <= room { return (middle, end, true) }
        return (subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)), end, false)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews[0].sizeThatFits(.unspecified).width + 2 * subviews[1].sizeThatFits(.unspecified).width
        let (middle, end, beside) = arrange(width, subviews)
        return CGSize(width: width, height: middle.height + (beside ? 0 : end.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (middle, end, beside) = arrange(bounds.width, subviews)
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top, proposal: ProposedViewSize(middle))
        let y = beside ? bounds.minY + middle.height / 2 : bounds.minY + middle.height + end.height / 2
        subviews[1].place(at: CGPoint(x: bounds.maxX + outset, y: y), anchor: .trailing, proposal: ProposedViewSize(end))
    }
}

/// Cover, Signal, Lyrics (`.faces`): the design's switch on the system's glass, 14.5 medium, the
/// chosen face lit. (No lyrics to show with nothing playing, or for the channel test: as the web
/// UI's tab.)
private struct FaceSwitch: View {
    let face: Face
    /// Where the pill stands while a drag pages the faces.
    var pill: CGFloat?
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        ViewThatFits(in: .horizontal) {
            segments(padH: 20)
            segments(padH: 16)
            segments(padH: 12)
            segments(padH: 6)
        }
    }

    private func segments(padH: CGFloat) -> some View {
        let noLyrics = model.store.now == nil || model.store.testing
        return GlassSegments(
            label: s.t("np.faces"),
            items: [(Face.cover, s.t("np.face.cover")), (.signal, s.t("np.face.signal")), (.lyrics, s.t("np.face.lyrics"))],
            selection: Binding(get: { face }, set: { model.settings.pickFace($0) }),
            disabled: noLyrics ? [.lyrics] : [],
            padH: padH,
            position: pill
        )
        .fixedSize()
    }
}

/// The Signal face: the card in the middle of its space (on the phone; at its top beside the
/// record). Where the space is short of the whole card, the card leaves out whole parts (see
/// ``SignalCard``) rather than being cut; at the largest text sizes it scrolls. It is measured
/// again whenever the space changes (a fold, a turn).
private struct SignalFace: View {
    let metrics: CardMetrics
    let centred: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        let readout = model.readout
        // A new track, the channel test, or the signal changed by new processing: the chain's
        // lines light up again (the web UI's `sweepKey`).
        var sweep = Hasher()
        sweep.combine(model.store.now?.rev)
        sweep.combine(model.store.now?.signal)
        let key = sweep.finalize()
        // The way to Bit-perfect mode, under the verdict: something plays, not bit-perfect, on an
        // output that can have the mode and isn't in it.
        let hint = model.store.offersBitPerfectMode ? AnyView(BitPerfectModeLink { model.sheet = .output }) : nil
        return ViewThatFits(in: .vertical) {
            if !metrics.compact {
                SignalCard(readout: readout, parts: 3, sweep: key, metrics: metrics, hint: hint)
                SignalCard(readout: readout, parts: 2, sweep: key, metrics: metrics)
                SignalCard(readout: readout, parts: 1, sweep: key, metrics: metrics)
            }
            SignalCard(readout: readout, parts: 0, sweep: key, metrics: metrics)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                SignalCard(readout: readout, parts: metrics.compact ? 0 : 3, sweep: key, metrics: metrics, hint: hint)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.vertical, centred && !metrics.compact ? 12 : 0)
        .frame(maxHeight: centred ? .infinity : nil, alignment: centred ? .center : .top)
    }
}

/// The Cover face (`.pbody.cov`): the artwork as large as the width allows (a tap opens its
/// album), 10 under the switch, and on its lower edge the signal in one line on a chip of glass,
/// which opens the Signal face.
private struct CoverFace: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        GeometryReader { geo in
            let side = max(0, min(geo.size.width - 12, geo.size.height - 20))
            let store = model.store
            // The error's reason on the chip, unless the title says it (a track that couldn't
            // start): with nothing loaded an output's error is said nowhere else.
            let titleSays = store.now == nil && store.error != nil && store.queue.indices.contains(store.index)
            VStack(spacing: 0) {
                Button { model.goToSource() } label: {
                    BigCover(image: store.now == nil ? nil : model.cover, side: side, corner: 18)
                }
                .buttonStyle(.plain)
                .disabled(store.now == nil || store.testing)
                .help(s.t("np.openSource"))
                .accessibilityLabel(s.t("common.cover", ["album": store.now?.album ?? store.now?.title ?? ""]))
                .accessibilityHint(s.t("np.openSource"))
                .accessibilityHidden(store.now == nil || store.testing)
                .contextMenu { if store.now != nil { GoToLibrary(openAlbum: "np.openAlbum", openArtist: "np.openArtist") } }
                .overlay(alignment: .bottom) {
                    SignalChip(readout: model.readout, showsError: !titleSays, overArt: store.now != nil) { model.settings.pickFace(.signal) }
                        .padding(10)
                }
                .modifier(CoverSwipe(width: side))
            }
            .padding(.top, 10)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
    }
}

/// A horizontal swipe on the cover: the next track (to the leading side) or the one before,
/// the cover following the finger. Let go past a third of its width (or flicked), it carries
/// out as the next cover comes in from the other side in `Motion.content`; short of that it
/// settles back. With no track that way it gives a little
/// and no more. Under Reduce Motion it doesn't move: the track changes and the cover cross-fades.
private struct CoverSwipe: ViewModifier {
    let width: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.trackTurn) private var turn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var dx: CGFloat = 0
    @State private var horizontal: Bool?
    @State private var turns = 0
    @State private var flight: Flight?

    private struct Flight {
        let album: Album?
        let outgoing: CGImage?
        let direction: CGFloat
    }

    func body(content: Content) -> some View {
        let store = model.store
        let active = store.now != nil && !store.testing
        content
            .opacity(flight == nil ? 1 : 0)
            .offset(x: flight == nil ? dx : 0)
            .overlay {
                if let flight {
                    ZStack {
                        if let album = flight.album {
                            AlbumCover(album: album, side: width, corner: 18)
                                .offset(x: dx - flight.direction * width)
                        } else {
                            BigCover(image: flight.outgoing, side: width, corner: 18)
                                .offset(x: dx - flight.direction * width)
                        }
                        BigCover(image: flight.outgoing, side: width, corner: 18)
                            .offset(x: dx)
                    }
                    .clipped()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .highPriorityGesture(DragGesture(minimumDistance: 12).onChanged { gesture in
                guard active, flight == nil else { return }
                let x = gesture.translation.width
                if horizontal == nil { horizontal = abs(x) > abs(gesture.translation.height) * 1.2 }
                guard horizontal == true, !reduceMotion else { return }
                let limit = width * 0.5
                let offset = target(way(x)) == nil ? x * Moves.edgeGive : x
                Moves.underFinger { dx = min(limit, max(-limit, offset)) }
            }.onEnded { gesture in
                defer { horizontal = nil }
                guard active, flight == nil, horizontal == true else { return }
                let x = gesture.translation.width
                let speed = gesture.velocity.width
                let direction = way(x)
                guard let index = target(direction),
                      abs(x) > width * Moves.pageCommit || (abs(speed) > Moves.flick && speed.sign == x.sign)
                else {
                    withAnimation(Motion.content) { dx = 0 }
                    return
                }
                turns += 1
                turn?.heading(direction)
                guard !reduceMotion else {
                    store.playIndex(index)
                    return
                }
                let library = model.library
                let incomingAlbum = library.track(store.queue[index]).flatMap { library.album($0.albumId) }
                let playingAlbum = store.now.flatMap { library.track($0.path)?.albumId }
                let album = incomingAlbum?.id == playingAlbum ? nil : incomingAlbum
                let travel: CGFloat = x < 0 ? -1 : 1
                Moves.underFinger {
                    flight = Flight(album: album, outgoing: model.cover, direction: travel)
                }
                let advancing = store.playIndex(index)
                withAnimation(Motion.content, completionCriteria: .logicallyComplete) {
                    dx = travel * width
                } completion: {
                    Task { @MainActor in
                        await advancing.value
                        Moves.underFinger {
                            dx = 0
                            flight = nil
                        }
                    }
                }
            })
            .sensoryFeedback(.impact(weight: .light), trigger: turns)
    }

    /// +1: the next track (a swipe toward the leading side), -1: the one before.
    private func way(_ x: CGFloat) -> CGFloat {
        let leading = layoutDirection == .rightToLeft ? x > 0 : x < 0
        return leading ? 1 : -1
    }

    private func target(_ way: CGFloat) -> Int? {
        let store = model.store
        if way > 0, !store.canNext { return nil }
        let index = store.index + (way > 0 ? 1 : -1)
        if store.queue.indices.contains(index) { return index }
        guard store.repeatMode == "all", !store.queue.isEmpty else { return nil }
        if way > 0 { return 0 }
        return store.queue.count > 1 ? store.queue.count - 1 : nil
    }
}

/// The playing album's artwork (a deep shadow and a hairline), or with nothing playing the
/// empty cover: quiet glass's colour with the same edge.
struct BigCover: View {
    let image: CGImage?
    let side: CGFloat
    let corner: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        // A new cover fades in over the old, growing a little into place.
        ArtChange(image: image) { image in
            ZStack {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                } else {
                    Color.white.opacity(0.05)
                }
            }
            .frame(width: side, height: side)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        }
        .frame(width: side, height: side)
        .shadow(color: .black.opacity(image == nil ? 0.25 : 0.5), radius: 30, y: 30)
        .contentShape(shape)
        .frame(maxWidth: .infinity)
    }
}

extension AppModel {
    /// The readout of what plays now, in the UI language, with the player's own error first.
    var readout: Readout {
        let s = strings
        return Readout(
            now: store.now, status: store.status, deviceName: store.deviceName,
            playerError: store.error.map(s.errorLine), testing: store.testing,
            restoredTitle: store.waiting != nil && !store.testing ? store.now?.title : nil, strings: s, platform: platform
        )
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
