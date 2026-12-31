#if os(macOS)
import BitSpringModel
import SwiftUI

/// Now Playing on the Mac (design/mock/mac-player.html `main`): two columns 44 apart, 20 from
/// the header, 44 in from the leading edge, 36 from the trailing one, 30 from the bottom; the two
/// together stop growing at 1500 and stay centred.
/// - The record (leading): the cover, square and as wide as the column (clamp(300, 35.4 % of the
///   window, 480)), never so tall that the seek bar and the keys under it would not fit (then it
///   shrinks and stays centred); the seek bar 26 under it, the transport 26 under that.
/// - The proof (trailing): the title, the artist and "album, year" with the sleep timer's, lyrics
///   and heart keys at its corner; the signal card 22 under them; the queue 20 under that, taking
///   the rest of the height and scrolling in itself. With the lyrics on, the words take the
///   queue's place.
struct MacNowPlaying: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webViewport) private var viewport

    var body: some View {
        GeometryReader { geo in
            let inner = CGSize(width: max(0, geo.size.width - 80), height: max(0, geo.size.height - 50))
            let content = min(inner.width, 1500)
            let record = min(max(300, (viewport.width * 0.354).rounded(.down)), 480)
            let proof = max(0, content - record - 44)
            let side = max(120, min(record, inner.height - (26 + 16 + 26 + 68)))
            HStack(alignment: .top, spacing: 44) {
                MacRecord(side: side)
                    .frame(width: record)
                    .background {
                        GeometryReader { deck in
                            let at = deck.frame(in: .named(MacShell.space))
                            // (The design's glow: 92 under the middle of the keys.)
                            Color.clear.preference(key: RecordGlowKey.self, value: CGPoint(x: at.minX + 0.475 * record, y: at.minY + side + 26 + 16 + 26 + 34 + 92))
                        }
                    }
                MacProof(narrow: proof < 520)
                    .frame(width: proof)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(width: content, height: inner.height, alignment: .topLeading)
            .padding(.top, 20)
            .padding(.bottom, 30)
            // (44 leading and 36 trailing; what a capped width leaves is shared by both sides.)
            .padding(.leading, 44 + (inner.width - content) / 2)
            .padding(.trailing, 36 + (inner.width - content) / 2)
        }
    }
}

// MARK: - Queue beside

/// Now Playing in the Queue beside layout (Settings › Layout; the Tauri app's glass look, as
/// the design's second layout has it), right of the queue's pane: the cover (150, smaller where
/// the window is short) with the title beside it, 48 under the header; the signal card 24 under
/// them with the seek bar closing it (or, with the lyrics on, the words in its place, the seek
/// bar under them); what is above the keys scrolls where the window is too short; the keys
/// centred at the foot, 30 from the bottom, the heart, the lyrics key and the sleep timer's among
/// them. 40 in from either side, at most 1100 wide and centred.
struct MacNowPlayingSide: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webViewport) private var viewport
    @State private var titleHeight: CGFloat = 150
    @State private var upperHeight: CGFloat = 0
    @State private var scrollHeight: CGFloat = 0

    var body: some View {
        let store = model.store
        let lyrics = model.settings.bool("lyrics", false) && store.now != nil && !store.testing
        GeometryReader { geo in
            let top: CGFloat = viewport.short ? 24 : 48
            let content = min(max(0, geo.size.width - 80), 1100)
            let height = max(0, geo.size.height - top - 30)
            // What the card, the keys and the gaps take; the cover gets what is left, up to 150.
            let cover = min(150, max(72, height - (24 + 300 + 20 + 68)))
            VStack(alignment: .leading, spacing: 0) {
                // (Where the window is too short for the title and the card, they scroll above
                // the keys, which stay in view; the words, with the lyrics on, take the height
                // the title leaves.)
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .center, spacing: 24) {
                            CoverKey(side: cover)
                                .macLaunchPart(0, scale: MacMotion.launchScale)
                            MacTitle(lyricsOn: lyrics, cornerKeys: false)
                                .macLaunchPart(2)
                        }
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { titleHeight = $0 }
                        Group {
                            if lyrics {
                                VStack(spacing: 16) {
                                    LyricsFace()
                                        .frame(height: max(120, height - titleHeight - 24 - 16 - 32 - 20 - 68))
                                    // (The seek bar stays: the card that holds it gives way to the words.)
                                    MacSeek()
                                }
                                .transition(.opacity)
                            } else {
                                MacInstrument(readout: model.readout, sweep: MacSweep.key(store), narrow: content < 520, foot: AnyView(MacSeek()))
                                    .transition(.opacity)
                            }
                        }
                        .animation(Motion.content, value: lyrics)
                        .padding(.top, 24)
                        .macLaunchPart(3)
                    }
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { upperHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                // (Where it all fits, nothing is cut at the scroll view's edges: the card's
                // shadow reaches past them.)
                .scrollClipDisabled(upperHeight <= scrollHeight + 0.5)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { scrollHeight = $0 }
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.bottom, 20)
                MacTransport(extras: true)
                    .background {
                        GeometryReader { keys in
                            let at = keys.frame(in: .named(MacShell.space))
                            // (The glow: 92 under the middle of the keys, as in the other layout.)
                            Color.clear.preference(key: RecordGlowKey.self, value: CGPoint(x: at.midX, y: at.midY + 92))
                        }
                    }
                    .macLaunchPart(1)
            }
            .frame(width: content, height: height, alignment: .topLeading)
            .padding(.top, top)
            .padding(.leading, (geo.size.width - content) / 2)
        }
    }
}

// MARK: - The record

/// The cover, where the track is, and the keys.
private struct MacRecord: View {
    let side: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        VStack(spacing: 0) {
            CoverKey(side: side)
                .macLaunchPart(0, scale: MacMotion.launchScale)
                .frame(maxWidth: .infinity)
            MacSeek()
                .padding(.top, 26)
                .macLaunchPart(1)
            MacTransport()
                .padding(.top, 26)
                .macLaunchPart(1)
        }
    }
}

/// The cover as a key: back to where the queue was started; its menu (a right-click) offers its
/// album, artist and folder.
private struct CoverKey: View {
    let side: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        Button { model.goToSource() } label: {
            RecordCover(image: store.now == nil ? nil : model.cover, side: side)
        }
        .buttonStyle(.plain)
        .disabled(store.now == nil || store.testing)
        .help(s.t("np.openSource"))
        .accessibilityLabel(s.t("common.cover", ["album": store.now?.album ?? store.now?.title ?? ""]))
        .accessibilityHint(s.t("np.openSource"))
        .accessibilityHidden(store.now == nil)
        .contextMenu { if store.now != nil && !store.testing { GoToLibrary(openAlbum: "np.openAlbum", openArtist: "np.openArtist") } }
    }
}

/// The playing album's artwork (radius 14, a deep shadow and a hairline), or the empty cover:
/// quiet glass with the same edge.
/// A new cover fades in over the last growing from a little smaller (``MacMotion/coverScale``), in
/// ``Motion/content``.
private struct RecordCover: View {
    let image: CGImage?
    let side: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .circular)
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .id(ObjectIdentifier(image))
                    .transition(.asymmetric(insertion: reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: MacMotion.coverScale)), removal: .opacity))
            } else {
                Web.glassQuiet
            }
        }
        .animation(MacMotion.or(Motion.content, reduceMotion), value: image.map(ObjectIdentifier.init))
        .frame(width: side, height: side)
        .clipShape(shape)
        .boxShadows(shape, [.outer(0, 30, 60, 0, .black.opacity(image == nil ? 0.3 : 0.5)), .outer(0, 0, 0, 1, .white.opacity(0.08))])
        .contentShape(shape)
    }
}

/// Where the track is: the times either side (13, mist), the bar (4, white 14 %), what has
/// played in porcelain and the knob at its end; dragged or clicked anywhere along it to move.
/// A timeline: left to right in every language. Under the pointer the bar thickens to 6 and the
/// knob comes up; held, the knob grows and the time counts with it; let go, it settles. A new
/// track runs the fill back to its start rather than jumping there.
private struct MacSeek: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrub: Double?
    @State private var over = false

    var body: some View {
        let store = model.store
        let duration = store.duration
        let enabled = store.now != nil && !store.testing && duration > 0
        let track = store.now?.rev
        // The playing status already supplies a new position every quarter second.
        let position = scrub ?? (store.now == nil ? 0 : store.position())
        let f = duration > 0 ? min(max(position / duration, 0), 1) : 0
        let held = scrub != nil
        let thick = enabled && (over || held)
        HStack(spacing: 12) {
            Text(Format.clock(position))
                .foregroundStyle(held ? Web.porcelain : Web.mist)
                .contentTransition(held || reduceMotion ? .identity : .numericText(value: position))
                .animation(MacMotion.or(Motion.content, reduceMotion), value: track)
            GeometryReader { geo in
                let w = geo.size.width
                let bar = thick ? MacMotion.seekThick : MacMotion.seekThin
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.14)).frame(height: bar)
                    Capsule().fill(Web.porcelain).frame(width: w * f, height: bar)
                    if enabled {
                        Circle()
                            .fill(Web.porcelain)
                            .frame(width: 12, height: 12)
                            .boxShadows(Circle(), [.outer(0, 1, 4, 0, .black.opacity(0.5))])
                            .scaleEffect(reduceMotion ? 1 : held ? MacMotion.knobHeld : thick ? MacMotion.knobHover : 1)
                            .offset(x: w * f - 6)
                    }
                }
                .frame(width: w, height: geo.size.height)
                .animation(MacMotion.or(Motion.press, reduceMotion), value: thick)
                .animation(MacMotion.or(Motion.press, reduceMotion), value: held)
                .animation(MacMotion.or(Motion.content, reduceMotion), value: track)
                .contentShape(Rectangle())
                .onHover { over = $0 }
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    guard enabled, w > 0 else { return }
                    scrub = min(max(g.location.x / w, 0), 1) * duration
                }.onEnded { _ in
                    if let at = scrub { store.seek(at) }
                    scrub = nil
                })
            }
            Text(Format.clock(duration))
                .foregroundStyle(Web.mist)
                .contentTransition(.numericText(value: duration))
                .animation(MacMotion.or(Motion.content, reduceMotion), value: track)
        }
        .font(Web.font(.regular, 13, num: true))
        .lineLimit(1)
        .frame(height: 16)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(s.t("display.scrub"))
        .accessibilityValue("\(Format.clock(store.now == nil ? 0 : store.position())) / \(Format.clock(duration))")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            let at = store.position()
            store.seek(direction == .increment ? min(at + 10, duration) : max(at - 10, 0))
        }
    }
}

/// Shuffle, previous, play, next, repeat in a row, 16 apart and centred: each key in a round key
/// of glass (shuffle and repeat 40 with their icons in mist, previous and next 48 in porcelain),
/// play a ring of 68 in the signal's colour with a faint fill and glow (glass.css `.keys`).
/// `extras` (the Queue beside layout): the heart before them, the lyrics key and the sleep
/// timer's after, 40 each.
/// They keep their tape direction in right-to-left languages.
private struct MacTransport: View {
    var extras = false
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let store = model.store
        HStack(spacing: 16) {
            if extras {
                // (As much on this side as the sleep timer takes on the other: play stays in the
                // middle, over the backdrop's glow.)
                Color.clear.frame(width: 40, height: 40)
                let fav = store.isFavorite
                MacHeartKey(on: fav, size: 40, iconSize: 17, enabled: store.canMark && store.now != nil, glass: true, label: s.t(fav ? "fav.remove" : "fav.add")) {
                    store.toggleFavorite()
                }
                .help(keyHint(s.t(fav ? "fav.remove" : "fav.add"), "F"))
            }
            QuietKey(icon: WebIcon.Design.shuffle, size: 40, iconSize: 17, colour: Web.mist, on: store.shuffle, enabled: !store.testing, glass: true, label: s.t("common.shuffle"), answer: .cross) { store.toggleShuffle() }
                .help(keyHint(s.t("common.shuffle"), "S"))
            QuietKey(icon: WebIcon.Design.previous, size: 48, iconSize: 20, colour: Web.porcelain, enabled: store.now != nil && !store.testing, glass: true, label: s.t("common.prev"), answer: .nudge(-MacMotion.nudge)) { store.previous() }
                .help(keyHint(s.t("common.prev"), "⌘←"))
            PlayRing(playing: store.playing, enabled: !store.loading && (store.now != nil || !store.queue.isEmpty), signal: store.signal) { store.togglePause() }
                .accessibilityLabel(s.t(store.playing ? "common.pause" : "common.play"))
                .help(keyHint(s.t(store.playing ? "common.pause" : "common.play"), s.t("keys.space")))
            QuietKey(icon: WebIcon.Design.next, size: 48, iconSize: 20, colour: Web.porcelain, enabled: store.canNext && !store.testing, glass: true, label: s.t("common.next"), answer: .nudge(MacMotion.nudge)) { store.next() }
                .help(keyHint(s.t("common.next"), "⌘→"))
            QuietKey(icon: store.repeatMode == "one" ? WebIcon.Design.repeatOne : WebIcon.Design.repeatAll, size: 40, iconSize: 17, colour: Web.mist, on: store.repeatMode != "off", enabled: !store.testing, glass: true, label: s.t("repeat.\(store.repeatMode)"), answer: .nudge(2)) { store.cycleRepeat() }
                .help(keyHint(s.t("repeat.\(store.repeatMode)"), "R"))
            if extras {
                let lyricsOn = model.settings.bool("lyrics", false)
                QuietKey(icon: WebIcon.Design.lyrics, size: 40, iconSize: 17, colour: Web.mist, on: lyricsOn, enabled: store.now != nil && !store.testing, glass: true, label: s.t(lyricsOn ? "lyrics.hide" : "lyrics.show")) {
                    model.settings.put("lyrics", !lyricsOn)
                }
                .help("\(s.t(lyricsOn ? "lyrics.hide" : "lyrics.show")) (L)")
                MacSleepKey(size: 40, iconSize: 17, above: true)
            }
        }
        .frame(height: 68)
        .frame(maxWidth: .infinity)
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// How a quiet key's icon answers a change it made.
enum MacKeyAnswer {
    case none
    /// Previous and next: the icon nudges that many points its own way and back.
    case nudge(CGFloat)
    /// Shuffle: its arrows cross (the icon flips through itself).
    case cross
}

/// A key that is its icon alone: porcelain under the pointer (``Motion/hover``); on (shuffle,
/// repeat, the lyrics), porcelain with a dot under it that grows in; pressed, it gives as every
/// bare key does (``MacKeyStyle``). `answer`: what its icon does when it is used. `glass`: set
/// in a round key of glass its own size (``GlassDisc``), as the player's keys are.
struct QuietKey: View {
    let icon: [WebIcon.Layer]
    let size: CGFloat
    let iconSize: CGFloat
    let colour: Color
    var on = false
    var enabled = true
    var glass = false
    let label: String
    var answer = MacKeyAnswer.none
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How many times it has been used (what the icon's answer follows).
    @State private var uses = 0

    var body: some View {
        Button {
            uses += 1
            action()
        } label: {
            Hovering { over in
                answered(SVGIcon(layers: icon, box: CGSize(width: 20, height: 20), width: iconSize))
                    .foregroundStyle(!enabled ? Color.white.opacity(0.3) : on || over ? Web.porcelain : colour)
                    .frame(width: size, height: size)
                    .background { if glass { GlassDisc(size: size, over: over && enabled) } }
                    .overlay(alignment: .bottom) {
                        if on {
                            Circle().fill(Web.porcelain).frame(width: 4, height: 4)
                                .transition(reduceMotion ? .opacity : .scale(scale: 0.01).combined(with: .opacity))
                                .padding(.bottom, size > 30 ? (size - iconSize) / 2 - 8 : 0)
                        }
                    }
                    .animation(MacMotion.or(Motion.control, reduceMotion), value: on)
                    .contentShape(Circle())
                    .animation(Motion.hover, value: over)
            }
        }
        .buttonStyle(MacKeyStyle())
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private func answered(_ icon: SVGIcon) -> some View {
        switch answer {
        case .none:
            icon
        case .nudge(let by):
            icon.macNudge(by, trigger: uses)
        case .cross:
            // (Flipped through itself the arrows cross; the mark is its own mirror, so it is put
            // back the right way up at once, unseen.)
            if reduceMotion {
                icon
            } else {
                icon.phaseAnimator([false, true], trigger: uses) { view, crossed in
                    view.scaleEffect(y: crossed ? -1 : 1)
                } animation: { crossed in
                    crossed ? Motion.control : nil
                }
            }
        }
    }
}

/// Play and pause: a ring of 68 (1.5) in the signal's colour over a faint fill of it (9 % into
/// a dark glass), a glow of it around (34), a line of light along its top. The glyph turns from
/// one sign into the other (``MacPlayGlyph``); on the change the ring's glow swells once and
/// settles; its colour follows the signal in ``Motion/signal``. Dimmed with nothing to play.
private struct PlayRing: View {
    let playing: Bool
    let enabled: Bool
    let signal: SignalState
    let action: () -> Void

    var body: some View {
        let live = Web.live(signal)
        let base = (22.0, 30.0, 38.0, 0.5)
        Button(action: action) {
            Hovering { over in
                MacPlayGlyphView(playing: playing, colour: enabled ? live : Color.white.opacity(0.3), size: 22)
                    .frame(width: 68, height: 68)
                    .background {
                        Circle().fill(enabled ? Web.mix(Web.liveRGB(signal), over ? 0.16 : 0.09, base) : Web.glassQuiet)
                    }
                    .overlay(Circle().strokeBorder(enabled ? live : Web.glassEdge, lineWidth: 1.5))
                    .boxShadows(Circle(), enabled ? [.outer(0, 0, 34, 0, live.opacity(0.28)), .inset(0, 1, 0, 0, .white.opacity(0.12))] : [])
                    .background { if enabled { MacRingSwell(colour: live, trigger: playing) } }
                    .contentShape(Circle())
                    .animation(Motion.hover, value: over)
                    .animation(Motion.signal, value: signal)
            }
        }
        .buttonStyle(MacKeyStyle())
        .disabled(!enabled)
    }
}

/// The ring's glow swelling once when play turns to pause or back: a second glow of the same
/// size that comes up quickly and fades slowly; never a bounce, nothing under Reduce Motion.
struct MacRingSwell: View {
    let colour: Color
    let trigger: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !reduceMotion {
            BoxShadow(shape: Circle(), blur: 34, color: colour.opacity(0.32))
                .phaseAnimator([false, true], trigger: trigger) { glow, up in
                    glow.opacity(up ? 1 : 0)
                } animation: { up in
                    up ? Motion.press : Motion.ambient
                }
        }
    }
}

// MARK: - The proof

private struct MacProof: View {
    let narrow: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        let lyrics = model.settings.bool("lyrics", false) && store.now != nil && !store.testing
        VStack(alignment: .leading, spacing: 0) {
            MacTitle(lyricsOn: lyrics)
                .macLaunchPart(2)
            MacInstrument(readout: model.readout, sweep: sweepKey, narrow: narrow)
                .padding(.top, 22)
                .macLaunchPart(3)
            Group {
                if lyrics {
                    LyricsFace()
                        .transition(.opacity)
                } else {
                    MacQueueList(hug: true, headInset: 8)
                        .padding(EdgeInsets(top: 14, leading: 10, bottom: 10, trailing: 10))
                        .glassPane(RoundedRectangle(cornerRadius: 22, style: .circular), .panel)
                        .transition(.opacity)
                }
            }
            .animation(Motion.content, value: lyrics)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 20)
            .macLaunchPart(4)
        }
    }

    private var sweepKey: Int { MacSweep.key(model.store) }
}

/// A new track, the channel test, or the signal changed: the chain's lines light up again.
enum MacSweep {
    @MainActor
    static func key(_ store: PlayerStore) -> Int {
        var sweep = Hasher()
        sweep.combine(store.now?.rev)
        sweep.combine(store.now?.signal)
        return sweep.finalize()
    }
}

/// The title (36, Barlow Semi Condensed 600), the artist (17) and "album, year" (15, mist), each
/// name a link to its page in the library; at the corner the sleep timer's, lyrics and heart keys
/// (round keys of glass, 36), unless `cornerKeys` is off (the Queue beside layout has them in its
/// key row). With nothing playing, what the web UI says and its Add files, and of the keys the
/// sleep timer's alone.
private struct MacTitle: View {
    let lyricsOn: Bool
    var cornerKeys = true
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var travel = MacTrackTravel()

    var body: some View {
        let store = model.store
        let _ = travel.follow(track: store.now?.rev, index: store.index, count: store.queue.count)
        HStack(alignment: .top, spacing: 16) {
            ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                if let now = store.now {
                    Text(now.title)
                        .font(Web.font(.displaySemibold, 36))
                        .tracking(0.005 * 36)
                        .foregroundStyle(Web.porcelain)
                        .cssLines(36, 1.08)
                        // (The system sets a line's spare height above the glyphs; CSS halves it.)
                        .offset(y: -3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let artist = now.artist {
                        link(store.testing ? artist : s.artistLabel(artist), .artist, "np.openArtist")
                            .font(Web.font(.regular, 17))
                            .foregroundStyle(Web.porcelain)
                            .lineLimit(1)
                            .frame(height: 20)
                            .padding(.top, 5)
                    }
                    if let album = now.album {
                        HStack(spacing: 0) {
                            link(album, .album, "np.openAlbum")
                            if let year = now.year, !year.isEmpty { Text(s.t("list.sep") + year) }
                        }
                        .font(Web.font(.regular, 15))
                        .foregroundStyle(Web.mist)
                        .lineLimit(1)
                        .frame(height: 18)
                        .padding(.top, 1)
                    }
                    if model.library.ratingsShown && store.canMark {
                        StarsPicker(path: now.path, title: now.title).padding(.top, 4)
                    }
                } else {
                    Text(s.t("np.idle"))
                        .font(Web.font(.displaySemibold, 36))
                        .foregroundStyle(Web.mist)
                        .cssLines(36, 1.08)
                        .offset(y: -3)
                    Text(s.sentences(s.t("np.hint"), s.t("np.promise")))
                        .font(Web.font(.regular, 15))
                        .foregroundStyle(Web.mist)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 5)
                    Button { model.openFiles() } label: {
                        Text(s.t("common.addFiles"))
                            .font(Web.font(.semibold, 15))
                            .foregroundStyle(Web.ink)
                            .frame(height: 18)
                            .padding(.vertical, 9)
                            .padding(.horizontal, 20)
                            .background(Capsule().fill(Web.porcelain))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(MacKeyStyle())
                    .padding(.top, 14)
                }
            }
            .lineLimit(store.now == nil ? nil : 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            // A new track's words arrive from the side it comes from as the last ones leave to
            // the other (previous: the mirror), in ``Motion/content``.
            .id(store.now.map { "\($0.rev)" } ?? "")
            .transition(MacTrackChange.both(travel, reduceMotion))
            }
            .animation(MacMotion.or(Motion.content, reduceMotion), value: store.now?.rev)
            .accessibilityElement(children: .contain)
            if cornerKeys {
                HStack(spacing: 10) {
                    MacSleepKey(size: 36, iconSize: 18)
                    if store.now != nil {
                        QuietKey(icon: WebIcon.Design.lyrics, size: 36, iconSize: 18, colour: Web.mist, on: lyricsOn, enabled: !store.testing, glass: true, label: s.t(lyricsOn ? "lyrics.hide" : "lyrics.show")) {
                            model.settings.put("lyrics", !lyricsOn)
                        }
                        .help("\(s.t(lyricsOn ? "lyrics.hide" : "lyrics.show")) (L)")
                        let fav = store.isFavorite
                        MacHeartKey(on: fav, size: 36, iconSize: 18, enabled: store.canMark, glass: true, label: s.t(fav ? "fav.remove" : "fav.add")) {
                            store.toggleFavorite()
                        }
                        .help(keyHint(s.t(fav ? "fav.remove" : "fav.add"), "F"))
                    }
                }
            }
        }
    }

    /// A name that opens its page; plain text during the channel test.
    @ViewBuilder private func link(_ text: String, _ kind: LibraryGoto.Kind, _ hint: String) -> some View {
        if model.store.testing {
            Text(text)
        } else {
            Hovering { over in
                Button { model.goToLibrary(kind) } label: { Text(text).underline(over) }
                    .buttonStyle(.plain)
            }
            .help(s.t(hint))
            .accessibilityHint(s.t(hint))
        }
    }
}
#endif
