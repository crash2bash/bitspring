import BitSpringModel
import SwiftUI

// The Queue tab and its list. (The Player, the Library and the Equalizer have their own
// folders.)

/// The Queue tab: the queue under its heading's line (how many tracks and how long, save to a
/// playlist, Add files, Clear: the header's keys fill the bar), as the design's queue beside the
/// player (design/mock duo-open.html `.next`).
struct QueueScreen: View {
    var body: some View {
        QueueList(embedded: false)
            // A wide window keeps the rows a readable length; the backdrop fills the rest.
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
    }
}

/// The queue (`.next`): plain rows on the backdrop, no glass: the number (13, mist-dim), the name
/// (15) and the length (13, mist), a hairline between rows, the one playing on a faint plate in
/// the signal's colour. A tap plays it (on the
/// Mac a double click or Return; a click selects, Delete takes it out, its menu from the
/// selection: ``TrackListBox``), a swipe takes it out, a drag moves it. `embedded`: beside the player (wide windows), under the
/// keys, with no empty state of its own.
struct QueueList: View {
    let embedded: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live
    @Environment(\.trackTurn) private var turn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Rows going, coming and moving (and the playing row's plate passing from one to the
    /// next): in `Motion.content`.
    private var rowMotion: Animation { Motion.moving(Motion.content, reduceMotion) }

    /// An entry's identity: its path, and which time it is in the queue (a file may be in it
    /// twice), so a row stays the same row when the queue is reordered.
    private struct Entry: Identifiable {
        let id: String
        let position: Int
        let path: String
    }

    private var entries: [Entry] {
        var seen: [String: Int] = [:]
        return model.store.queue.enumerated().map { i, path in
            let n = seen[path, default: 0]
            seen[path] = n + 1
            return Entry(id: "\(n)|\(path)", position: i, path: path)
        }
    }

    var body: some View {
        let store = model.store
        if store.queue.isEmpty {
            if !embedded {
                VStack(spacing: 0) {
                    EmptyState(symbol: AppTab.queue.symbol, title: s.t("tab.queue"), text: s.t(model.platform == .mac ? "queue.empty" : "queue.emptyIos"))
                    AddFilesButton()
                        .buttonStyle(.plain)
                        .font(Look.font(.semibold, 15, .subheadline))
                        .foregroundStyle(Look.ink)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 40)
                        .background(Capsule().fill(Look.porcelain))
                        .contentShape(Capsule())
                        .padding(.bottom, 40)
                }
            }
        } else {
            let all = entries
            TrackListBox { id in
                if let entry = all.first(where: { $0.id == id }) { play(entry) }
            } actions: { id in
                if let entry = all.first(where: { $0.id == id }) { actions(entry) }
            } delete: { id in
                if let entry = all.first(where: { $0.id == id }) { remove(entry) }
            } content: {
                // (Over the list, not in the toolbar: the header's keys fill a phone's.)
                heading(all)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: embedded ? 2 : 18, bottom: 4, trailing: embedded ? 0 : 10))
                    .moveDisabled(true)
                ForEach(all) { entry in
                    row(entry, current: entry.position == store.index, playing: store.playing)
                }
                // (The system lifts, carries and drops the row with its own motion.)
                .onMove { from, to in store.move(from: from, to: to) }
            }
            .listStyle(.plain)
            .animation(rowMotion, value: store.index)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, embedded ? 40 : 44)
        }
    }

    /// The entry played, the cover and the title turning the way it lies from what plays.
    private func play(_ entry: Entry) {
        let store = model.store
        turn?.heading(from: store.index, to: entry.position, count: store.queue.count)
        store.playIndex(entry.position)
    }

    /// The entry taken out, the rows under it closing up.
    private func remove(_ entry: Entry) {
        withAnimation(rowMotion) { model.store.remove(at: entry.position) }
    }

    /// "Queue" (beside the player: on the tab the bar's large title says it), how many tracks
    /// and how long, and the keys: save to a playlist, Add files (the tab), Clear.
    private func heading(_ all: [Entry]) -> some View {
        let lengths = all.map { length($0.path) }
        let total = lengths.allSatisfy { $0 != nil } ? lengths.reduce(0) { $0 + ($1 ?? 0) } : nil
        return HStack(alignment: .center, spacing: 10) {
            if embedded {
                Text(s.t("nav.queue"))
                    .font(Look.font(.displaySemibold, 17, .headline))
                    .foregroundStyle(Look.porcelain)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(s.list(s.tn("lib.nTracks", Double(all.count)), total.map { s.longDuration($0) }))
                .font(Look.font(.regular, 13, .footnote))
                .foregroundStyle(Look.mistDim)
                .lineLimit(1)
            Spacer(minLength: 4)
            BareKey(icon: [DesignIcon.Layer(d: "M3.5 5.5h9M3.5 10h9M3.5 14.5h5.5M14.5 11v6M11.5 14h6")], side: 40, iconSide: 18, colour: Look.mist, label: s.t("pl.saveQueue")) {
                model.saveQueue()
            }
            if !embedded {
                BareKey(icon: [DesignIcon.Layer(d: "M10 4v12M4 10h12")], side: 40, iconSide: 17, colour: Look.mist, label: s.t("common.addFiles")) {
                    model.openFiles()
                }
            }
            Button(s.t("queue.clear")) { withAnimation(rowMotion) { model.store.clearQueue() } }
                .buttonStyle(.plain)
                .font(Look.font(.regular, 13, .footnote))
                .foregroundStyle(Look.mist)
                .frame(minWidth: 44, minHeight: 40)
                .contentShape(Rectangle())
        }
    }

    /// A track's length, from the library, else from what plays.
    private func length(_ path: String) -> Double? {
        if let d = model.library.track(path)?.duration, d > 0 { return d }
        if let now = model.store.now, now.path == path, now.duration > 0 { return now.duration }
        return nil
    }

    /// An entry's menu (the Mac's, from the list's selection): play it, add it to a playlist,
    /// take it out.
    @ViewBuilder private func actions(_ entry: Entry) -> some View {
        let name = model.store.label(of: entry.path)
        Button { play(entry) } label: { Label(s.t("common.play"), systemImage: "play.fill") }
        Button { model.playlists.pick([model.queueEntry(entry.path)], title: name) } label: {
            Label(s.t("pl.add"), systemImage: "text.badge.plus")
        }
        Divider()
        Button(role: .destructive) { remove(entry) } label: {
            Label(s.t("queue.remove", ["name": name]), systemImage: "trash")
        }
    }

    private func row(_ entry: Entry, current: Bool, playing: Bool) -> some View {
        let name = model.store.label(of: entry.path)
        // (The web UI's tooltip: "Artist — Title", else the file's path.)
        let artist = model.library.track(entry.path)?.artist
        return RowPlay { play(entry) } label: {
            HStack(spacing: 12) {
                Text(s.num(entry.position + 1))
                    .font(Look.font(.regular, 13, .footnote, num: true))
                    .foregroundStyle(current ? live.text : Look.mistDim)
                    .frame(minWidth: 22, alignment: .trailing)
                Text(name)
                    .font(Look.font(.regular, 15, .body))
                    .foregroundStyle(current ? live.text : Look.porcelain)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let d = length(entry.path) {
                    Text(Format.clock(d))
                        .font(Look.font(.regular, 13, .footnote, num: true))
                        .foregroundStyle(current ? live.text : Look.mist)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .frame(minHeight: embedded ? 38 : 44)
            .contentShape(Rectangle())
        }
        .help(artist.map { "\($0) — \(name)" } ?? Format.filePath(entry.path))
        .listRowBackground(
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(current ? Palette.current : .clear)
                // The hairline between rows (none round the one playing).
                if !current && entry.position > 0 && entry.position != model.store.index + 1 {
                    Rectangle().fill(Look.rule).frame(height: 1)
                }
            }
            .padding(.horizontal, embedded ? 0 : 12)
        )
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: embedded ? 0 : 12, bottom: 0, trailing: embedded ? 0 : 12))
        .accessibilityLabel(name)
        .accessibilityValue(current ? s.t(playing ? "common.playing" : "common.pause") : "")
        .accessibilityAddTraits(current ? .isSelected : [])
        .swipeActions(edge: .trailing) {
            // The bin alone (the whole sentence doesn't fit a swipe action); said in full to
            // VoiceOver.
            // (The system takes the row out with its own motion: no animation of ours on top.)
            Button(role: .destructive) { model.store.remove(at: entry.position) } label: {
                Image(systemName: "trash")
            }
            .accessibilityLabel(s.t("queue.remove", ["name": name]))
        }
        // (No menu on a long press: that is the drag that moves the entry.)
        .swipeActions(edge: .leading) {
            Button { model.playlists.pick([model.queueEntry(entry.path)], title: name) } label: {
                Label(s.t("swipe.playlist"), systemImage: "text.badge.plus")
            }
            .tint(Palette.raised)
            .accessibilityLabel(s.t("pl.add"))
        }
        .accessibilityActions {
            Button(s.t("pl.add")) { model.playlists.pick([model.queueEntry(entry.path)], title: name) }
        }
    }
}
