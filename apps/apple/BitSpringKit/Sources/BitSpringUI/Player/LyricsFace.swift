import BitSpringModel
import SwiftUI

/// The Lyrics face (Lyrics.svelte): the playing track's words, from an .lrc beside it, its tags,
/// or (where the listener allowed it) LRCLIB. Timed words follow the music, the line being sung
/// lit and kept a third of the way down; a tap on a line plays from it; a scroll of the
/// listener's own is left alone for a few seconds before the words follow the music again.
/// Untimed words are shown as they are. While they are looked for, when there are none, and
/// when LRCLIB can't be reached, it says so.
struct LyricsFace: View {
    @Environment(AppModel.self) private var model

    /// What the lookup is asked again on: the track, the online switch, "Try again".
    private struct Key: Hashable {
        let ask: LyricsStore.Ask
        let attempt: Int
    }

    var body: some View {
        let store = model.store
        if let now = store.now, !store.testing {
            let ask = LyricsStore.Ask(path: now.path, title: now.title, artist: now.artist, album: now.album, duration: now.duration, online: model.settingsStore.lyricsOnline)
            LyricsContent(ask: ask)
                .task(id: Key(ask: ask, attempt: model.lyrics.attempt)) { await model.lyrics.look(ask) }
        } else {
            Color.clear
        }
    }
}

/// The lookup's state, or the words.
private struct LyricsContent: View {
    let ask: LyricsStore.Ask
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let lyrics = model.lyrics
        // (A phase still about the track before is not shown for this one.)
        let phase = lyrics.shown == ask ? lyrics.phase : .loading
        switch phase {
        case .loading:
            Searching()
        case .failed:
            LyricsState(title: s.t("lyrics.offline")) {
                Button(s.t("lyrics.retry")) { lyrics.retry() }
                    .font(BrandType.labelLarge)
                    .glassButton()
                    .foregroundStyle(Palette.on)
            }
        case .done(nil):
            LyricsState(title: s.t("lyrics.none")) {
                if ask.online {
                    HelpText(s.t("lyrics.noneOnline"))
                } else {
                    HelpText(s.t("lyrics.noneHelp"))
                    Button(s.t("lyrics.searchOnline")) { model.settingsStore.lyricsOnline = true }
                        .font(BrandType.labelLarge)
                        .glassButton()
                        .foregroundStyle(Palette.on)
                        .padding(.vertical, 4)
                    HelpText(s.t("lyrics.onlineHelp"), color: Palette.mistDim)
                        .font(BrandType.small)
                }
            }
        case .done(let found?):
            VStack(alignment: .leading, spacing: 6) {
                LyricsLines(lyrics: found, path: ask.path)
                let source = s.t(found.sourceKey())
                Text(found.synced ? source : s.list(source, s.t("lyrics.untimed")))
                    .font(BrandType.caption)
                    .foregroundStyle(Palette.mistDim)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// "Looking for lyrics…", only when the wait is noticeable: a file's own come back before it
/// shows.
private struct Searching: View {
    @Environment(\.strings) private var s
    @State private var shown = false

    var body: some View {
        Text(s.t("lyrics.loading"))
            .font(BrandType.body)
            .foregroundStyle(Palette.mist)
            .opacity(shown ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .task {
                try? await Task.sleep(for: .milliseconds(400))
                withAnimation(LyricsMotion.appear) { shown = true }
            }
    }
}

/// A state of the face without words: a head, then what to do.
private struct LyricsState<Actions: View>: View {
    let title: String
    @ViewBuilder let actions: Actions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(BrandType.section)
                    .foregroundStyle(Palette.on)
                    .accessibilityAddTraits(.isHeader)
                actions
            }
            .frame(maxWidth: 460, alignment: .leading)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
    }
}

/// The words in a column that scrolls, fading in and out at its edges. Timed ones follow the
/// music; a tap on one seeks there.
private struct LyricsLines: View {
    let lyrics: Lyrics
    let path: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The line being sung (-1: before the first).
    @State private var active = -1
    /// The listener scrolled: the view leaves them be until then.
    @State private var handsOffUntil: ContinuousClock.Instant?
    /// The line the keys scrolled to (the Mac's ↑ ↓, Page Up and Down, Home and End).
    @State private var keyLine: Int?
    @State private var box = CGSize(width: 320, height: 400)

    var body: some View {
        let rows = LyricsTiming.rows(lyrics)
        let size = Self.lineSize(box.width)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Room to bring the first line to a third of the way down, and the last up to it.
                    Color.clear.frame(height: lyrics.synced ? box.height * 0.30 : 4)
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        if lyrics.synced {
                            if row.text.isEmpty {
                                Break(on: i == active)
                                    .id(i)
                            } else {
                                SyncedLine(text: row.text, size: size, on: i == active, past: i < active) {
                                    seek(row.time)
                                }
                                .id(i)
                            }
                        } else if row.text.isEmpty {
                            Color.clear.frame(height: 18).accessibilityHidden(true)
                                .id(i)
                        } else {
                            PlainLine(text: row.text)
                                .id(i)
                        }
                    }
                    Color.clear.frame(height: box.height * 0.60)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .mask {
                // The lines come out of and go into the dark at the edges.
                // (Untimed words start at the top, as they are: no fade there.)
                LinearGradient(stops: [
                    .init(color: lyrics.synced ? .clear : .black, location: 0),
                    .init(color: .black, location: lyrics.synced ? 0.14 : 0.01),
                    .init(color: .black, location: 0.78),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
            .modifier(ListenerScroll { handsOff() })
            #if os(macOS)
            // The keyboard scrolls the words too (Lyrics.svelte's focusable region).
            .focusable()
            .onKeyPress(keys: [.upArrow, .downArrow, .pageUp, .pageDown, .home, .end]) { press in
                guard press.modifiers.isEmpty, !rows.isEmpty else { return .ignored }
                let from = keyLine ?? max(active, 0)
                let to = switch press.key {
                case .upArrow: from - 1
                case .downArrow: from + 1
                case .pageUp: from - 6
                case .pageDown: from + 6
                case .home: 0
                default: rows.count - 1
                }
                keyLine = min(max(to, 0), rows.count - 1)
                handsOff()
                let anchor = lyrics.synced ? UnitPoint(x: 0.5, y: LyricsTiming.rest) : .top
                withAnimation(reduceMotion ? nil : LyricsMotion.keyScroll) { proxy.scrollTo(keyLine, anchor: anchor) }
                return .handled
            }
            #endif
            .onGeometry({ $0.size }) { box = $0 }
            .background {
                if lyrics.synced { Follower(rows: rows) { active = $0 } }
            }
            .onChange(of: active) { _, line in
                if !holding { follow(proxy, to: line, animated: true) }
            }
            // The window resized (a fold, a turn): lines wrap anew, so the sung one moved.
            .onChange(of: box) { _, _ in
                if !holding { follow(proxy, to: active, animated: false) }
            }
            // New words: from the top, at once, then to the line being sung.
            .task(id: lyrics) {
                handsOffUntil = nil
                keyLine = nil
                proxy.scrollTo(0, anchor: .top)
                try? await Task.sleep(for: .milliseconds(30))
                follow(proxy, to: active, animated: false)
            }
            // After the listener's own scroll, back to the music once they've left it a while.
            .task(id: handsOffUntil) {
                guard let until = handsOffUntil else { return }
                try? await Task.sleep(until: until, clock: .continuous)
                guard !Task.isCancelled else { return }
                handsOffUntil = nil
                keyLine = nil
                follow(proxy, to: active, animated: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(s.t("lyrics.title"))
    }

    /// The size of the sung words: by the room the column has, not the window (the web UI's
    /// clamp(1.3rem, 0.55rem + 3.6cqi, 2.1rem)); the type size scales it further.
    static func lineSize(_ width: CGFloat) -> CGFloat {
        min(max(8.8 + 0.036 * width, 20.8), 33.6)
    }

    private var holding: Bool {
        guard let until = handsOffUntil else { return false }
        return ContinuousClock.now < until
    }

    private func handsOff() {
        guard lyrics.synced else { return }
        handsOffUntil = .now + LyricsTiming.handsOff
    }

    /// Bring line `line` to a third of the way down, where the eye rests.
    private func follow(_ proxy: ScrollViewProxy, to line: Int, animated: Bool) {
        guard lyrics.synced else { return }
        let target = max(line, 0)
        if animated && !reduceMotion {
            withAnimation(LyricsMotion.follow) { proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: LyricsTiming.rest)) }
        } else {
            proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: LyricsTiming.rest))
        }
    }

    private func seek(_ time: Double?) {
        guard let time else { return }
        handsOffUntil = nil
        model.store.seek(time)
    }
}

/// Works out the line being sung as the music runs (the position runs on between two polls, a
/// moment at most), and hands it on when it changes.
private struct Follower: View {
    let rows: [LyricsLine]
    let changed: (Int) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        let running = store.status.active && !store.status.paused && !store.status.buffering
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !running)) { _ in
            let since = store.statusAt.duration(to: .now)
            let pos = LyricsTiming.position(reported: store.status.position, since: Double(since.components.seconds) + Double(since.components.attoseconds) / 1e18, running: running)
            let line = LyricsTiming.lineAt(rows, pos)
            Color.clear
                .onChange(of: line, initial: true) { _, now in changed(now) }
        }
        .accessibilityHidden(true)
    }
}

/// A timed line: lit while it is sung, dim before and after; a tap plays from it. Each line runs
/// its own way (an Arabic line in an English song, and the other way round).
private struct SyncedLine: View {
    let text: String
    let size: CGFloat
    let on: Bool
    let past: Bool
    let seek: () -> Void
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let rtl = LyricsTiming.isRightToLeft(text)
        Button(action: seek) {
            Text(text)
                .font(.custom("BarlowSemiCondensed-SemiBold", size: size, relativeTo: .title))
                .foregroundStyle(Palette.on)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 7)
                .opacity(on ? 1 : 0.3)
                .scaleEffect(on || reduceMotion ? 1 : 0.97, anchor: .leading)
                .contentShape(Rectangle())
                .animation(reduceMotion ? nil : LyricsMotion.line, value: on)
        }
        .buttonStyle(.plain)
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        .accessibilityHint(s.t("lyrics.seek"))
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(s.t("lyrics.seek"))
    }
}

/// An instrumental break: three dots that breathe while it lasts, and fold away after.
private struct Break: View {
    let on: Bool

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(Palette.porcelain)
                    .frame(width: 9, height: 9)
                    .phaseAnimator([0.35, 1.0]) { dot, phase in
                        dot.opacity(phase).scaleEffect(phase > 0.5 ? 1.15 : 1)
                    } animation: { _ in
                        LyricsMotion.breath(i)
                    }
            }
        }
        .padding(.top, on ? 14 : 0)
        .frame(height: on ? 44 : 0, alignment: .top)
        .opacity(on ? 1 : 0)
        .clipped()
        .animation(LyricsMotion.fold, value: on)
        .accessibilityHidden(true)
    }
}

/// An untimed line, as it is.
private struct PlainLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.custom("Barlow-Medium", size: 18, relativeTo: .body))
            .foregroundStyle(Palette.on)
            .lineSpacing(4)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 3)
            .environment(\.layoutDirection, LyricsTiming.isRightToLeft(text) ? .rightToLeft : .leftToRight)
    }
}

/// The listener scrolling the words themselves (a finger, a trackpad, a wheel): not the view
/// following the music, which scrolls by itself.
private struct ListenerScroll: ViewModifier {
    let touched: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollPhaseChange { _, phase in
                if phase == .interacting || phase == .decelerating { touched() }
            }
        } else {
            content.simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { _ in touched() })
        }
    }
}

/// How the words move. On the iPhone from ``Motion`` (the words following the music as content
/// does, an instrumental break's dots breathing as the room's light); the Mac's as they were.
private enum LyricsMotion {
    #if os(iOS)
    static let appear = Motion.fade
    static let keyScroll = Motion.content
    static let follow = Motion.content
    static let line = Motion.content
    static let fold = Motion.content
    static func breath(_ dot: Int) -> Animation { Motion.ambient.delay(Double(dot) * 6 * Motion.stagger) }
    #else
    static let appear = Animation.easeIn(duration: 0.3)
    static let keyScroll = Animation.smooth(duration: 0.25)
    static let follow = Animation.smooth(duration: 0.55)
    static let line = Animation.timingCurve(0.2, 0.7, 0.2, 1, duration: 0.45)
    static let fold = Animation.easeInOut(duration: 0.4)
    static func breath(_ dot: Int) -> Animation { .easeInOut(duration: 0.9).delay(Double(dot) * 0.3) }
    #endif
}
