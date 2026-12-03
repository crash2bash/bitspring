import BitSpringModel
import SwiftUI

/// Cover thumbnail, title, "artist · album" and the heart; with nothing playing, what to do;
/// with a track that couldn't start, its name and why.
struct TitleRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let store = model.store
        VStack(alignment: .leading, spacing: 10) {
            row(store)
            // Nothing to play at all: the way to some, under the hint.
            if store.now == nil && store.queue.isEmpty {
                AddFilesButton()
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.on)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 40)
                    .glassPane(in: Capsule(), interactive: true)
                    .padding(.leading, 64)
            }
        }
    }

    private func row(_ store: PlayerStore) -> some View {
        HStack(spacing: 12) {
            // The cover opens the album in the library (the web UI's cover button).
            Button { model.goToLibrary(.album) } label: {
                CoverThumb(image: store.now == nil ? nil : model.cover, size: 52)
            }
            .buttonStyle(.plain)
            .disabled(store.now == nil || store.testing)
            .accessibilityLabel(s.t("np.openAlbum"))
            .accessibilityHidden(store.now == nil)
            VStack(alignment: .leading, spacing: 2) {
                if let now = store.now {
                    Text(now.title)
                        .font(BrandType.title)
                        .foregroundStyle(Palette.on)
                        .lineLimit(1)
                    // (The untagged artist in the UI's language; the channel test's line as it is.)
                    let sub = [now.artist.map { store.testing ? $0 : s.artistLabel($0) }, now.album].compactMap { $0 }.joined(separator: " · ")
                    if !sub.isEmpty {
                        Text(sub)
                            .font(BrandType.body)
                            .foregroundStyle(Palette.mist)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    }
                } else if let error = store.error, store.queue.indices.contains(store.index) {
                    Text(store.label(of: store.queue[store.index]))
                        .font(BrandType.title)
                        .foregroundStyle(Palette.on)
                        .lineLimit(1)
                    Text(s.errorLine(error))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.alarm)
                        .lineLimit(2)
                } else {
                    Text(s.t("np.idle"))
                        .font(BrandType.title)
                        .foregroundStyle(Palette.on)
                        .lineLimit(1)
                    Text(s.sentences(s.t(model.platform == .mac ? "np.hint" : "np.hintIos"), s.t("np.promise")))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            // (Not for the channel test: it is no track of the library.)
            .contextMenu { if store.now != nil && !store.testing { GoToLibrary(openAlbum: "np.openAlbum", openArtist: "np.openArtist") } }
            if store.now != nil {
                let fav = store.isFavorite
                Button { store.toggleFavorite() } label: {
                    Image(systemName: fav ? "heart.fill" : "heart")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Palette.on)
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassPane(in: Circle(), interactive: true)
                .disabled(!store.canMark)
                .accessibilityLabel(s.t(fav ? "fav.remove" : "fav.add"))
                .help(keyHint(s.t(fav ? "fav.remove" : "fav.add"), "F"))
            }
        }
    }
}

/// "Open the album", "Open the artist" in the library: what plays, there (the web UI's links on
/// the title line and the mini player). `openAlbum`, `openArtist`: their keys where they are.
struct GoToLibrary: View {
    let openAlbum: String
    let openArtist: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        if model.store.now != nil {
            Button { model.goToLibrary(.album) } label: { Label(s.t(openAlbum), systemImage: "square.stack") }
        }
        if model.store.now?.artist != nil {
            Button { model.goToLibrary(.artist) } label: { Label(s.t(openArtist), systemImage: "music.mic") }
        }
        if let now = model.store.now, !model.store.testing {
            Button {
                model.playlists.pick([PlaylistEntry(uri: now.path, title: now.title, artist: now.artist, album: now.album, duration: now.duration > 0 ? now.duration : nil)], title: now.title, subtitle: now.artist)
            } label: { Label(s.t("pl.add"), systemImage: "text.badge.plus") }
        }
    }
}

/// Where the track is, and the way to move in it: the system's slider (glass on iOS 26), with
/// the time under it following the thumb while it is dragged. A timeline: it runs left to right
/// in every language (Apple's guidance for playback), its times too.
struct SeekBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    /// Where the thumb is while it is being dragged; nil otherwise.
    @State private var scrub: Double?

    var body: some View {
        let store = model.store
        let duration = store.duration
        // A quarter of a second while playing moves the thumb smoothly enough on any width.
        TimelineView(.periodic(from: .now, by: store.playing && scrub == nil ? 0.25 : 3600)) { _ in
            let position = scrub ?? store.position()
            VStack(spacing: 2) {
                Slider(
                    value: Binding(get: { min(scrub ?? position, max(duration, 0.1)) }, set: { scrub = $0 }),
                    in: 0...max(duration, 0.1),
                    onEditingChanged: { editing in
                        if !editing, let at = scrub {
                            store.seek(at)
                            scrub = nil
                        }
                    }
                )
                // (Nothing to seek in: nothing loaded, or the channel test.)
                .disabled(store.now == nil || store.testing)
                .accessibilityLabel(s.t("remote.position"))
                .accessibilityValue("\(Format.clock(position)) / \(Format.clock(duration))")
                HStack {
                    Text(store.now == nil ? "–:––" : Format.clock(position))
                        .foregroundStyle(scrub == nil ? Palette.mist : Palette.on)
                    Spacer()
                    Text(store.now == nil ? "–:––" : Format.clock(duration))
                        .foregroundStyle(Palette.mist)
                }
                .font(BrandType.figures)
                .accessibilityHidden(true)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
    }
}

/// The five keys under the seek bar: shuffle, previous, play/pause, next, repeat. They keep
/// their tape direction in right-to-left languages.
struct Transport: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live

    var body: some View {
        let store = model.store
        GlassGroup(spacing: 12) {
            HStack(spacing: 0) {
                // (While the channel test plays, the keys that move through the queue wait.)
                RoundKey(symbol: "shuffle", label: s.t("common.shuffle"), size: 48, on: store.shuffle, enabled: !store.testing) { store.toggleShuffle() }
                    .help(keyHint(s.t("common.shuffle"), "S"))
                Spacer(minLength: 4)
                RoundKey(symbol: "backward.end.fill", label: s.t("common.prev"), size: 60, enabled: store.now != nil && !store.testing) { store.previous() }
                    .help(keyHint(s.t("common.prev"), "⌘←"))
                Spacer(minLength: 4)
                // (A track being started: the key waits for it.)
                PlayKey(playing: store.playing, enabled: !store.loading && (store.now != nil || !store.queue.isEmpty), live: live.live) { store.togglePause() }
                    .accessibilityLabel(s.t(store.playing ? "common.pause" : "common.play"))
                    .help(keyHint(s.t(store.playing ? "common.pause" : "common.play"), s.t("keys.space")))
                Spacer(minLength: 4)
                RoundKey(symbol: "forward.end.fill", label: s.t("common.next"), size: 60, enabled: store.canNext && !store.testing) { store.next() }
                    .help(keyHint(s.t("common.next"), "⌘→"))
                Spacer(minLength: 4)
                RoundKey(
                    symbol: store.repeatMode == "one" ? "repeat.1" : "repeat",
                    label: s.t("repeat.\(store.repeatMode)"), size: 48, on: store.repeatMode != "off", enabled: !store.testing
                ) { store.cycleRepeat() }
                .help(keyHint(s.t("repeat.\(store.repeatMode)"), "R"))
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// A key's name with its shortcut, as the web UI's tooltips say it ("Shuffle (S)"); the key's
/// name alone where there is no keyboard to speak of (the iPhone).
func keyHint(_ label: String, _ keys: String) -> String {
    #if os(macOS)
    "\(label) (\(keys))"
    #else
    label
    #endif
}

/// A round key of glass: shuffle and repeat (lit while on), previous and next.
private struct RoundKey: View {
    let symbol: String
    let label: String
    let size: CGFloat
    var on = false
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(on || size > 50 ? Palette.on : Palette.mist)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassPane(in: Circle(), interactive: true, tint: on ? Palette.porcelain.opacity(0.22) : nil)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.38)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Play and pause: a large disc of glass tinted with the signal's colour (brass untouched,
/// violet processed, porcelain with nothing playing), with a glow of the same colour.
private struct PlayKey: View {
    let playing: Bool
    let enabled: Bool
    let live: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(live.towardWhite(0.45))
                .frame(width: 84, height: 84)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background {
            Circle()
                .fill(RadialGradient(colors: [live.opacity(0.32), live.opacity(0.18), .clear], center: .center, startRadius: 30, endRadius: 78))
                .frame(width: 156, height: 156)
                .allowsHitTesting(false)
        }
        .glassPane(in: Circle(), interactive: true, tint: live.opacity(0.42))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.38)
        .animation(.easeInOut(duration: 0.6), value: live)
    }
}
