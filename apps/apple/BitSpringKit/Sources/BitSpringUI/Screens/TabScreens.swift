import BitSpringModel
import SwiftUI

// The Queue tab and its list. (The Player, the Library and the Equalizer have their own
// folders.)

/// The Queue tab: the queue, "Add files" in the toolbar, and "Clear" while it has something.
struct QueueScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        QueueList(embedded: false)
            // A wide window keeps the rows a readable length; the backdrop fills the rest.
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    AddFilesButton()
                }
                if !model.store.queue.isEmpty {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(s.t("queue.clear")) { model.store.clearQueue() }
                            .font(BrandType.labelLarge)
                    }
                }
            }
    }
}

/// The queue: each track by name, the one playing in the signal's colour. A tap plays it (on the
/// Mac a double click or Return; a click selects, Delete takes it out, its menu from the
/// selection: ``TrackListBox``), a swipe takes it out, a drag moves it. `embedded`: beside the player (wide windows), under the
/// keys, with no empty state of its own.
struct QueueList: View {
    let embedded: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live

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
                EmptyState(symbol: AppTab.queue.symbol, title: s.t("tab.queue"), text: s.t(model.platform == .mac ? "queue.empty" : "queue.emptyIos"))
            }
        } else {
            let all = entries
            TrackListBox { id in
                if let entry = all.first(where: { $0.id == id }) { store.playIndex(entry.position) }
            } actions: { id in
                if let entry = all.first(where: { $0.id == id }) { actions(entry) }
            } delete: { id in
                if let entry = all.first(where: { $0.id == id }) { store.remove(at: entry.position) }
            } content: {
                // (Over the list, not in the toolbar: the header's keys fill a phone's.)
                if !embedded {
                    Button { model.saveQueue() } label: {
                        Label(s.t("pl.saveQueue"), systemImage: "text.badge.plus")
                            .font(BrandType.label)
                            .foregroundStyle(Palette.on)
                            .frame(minHeight: 32)
                    }
                    .glassButton()
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                    .moveDisabled(true)
                }
                ForEach(all) { entry in
                    row(entry, current: entry.position == store.index, playing: store.playing)
                }
                .onMove { from, to in store.move(from: from, to: to) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 52)
        }
    }

    /// An entry's menu (the Mac's, from the list's selection): play it, add it to a playlist,
    /// take it out.
    @ViewBuilder private func actions(_ entry: Entry) -> some View {
        let name = model.store.label(of: entry.path)
        Button { model.store.playIndex(entry.position) } label: { Label(s.t("common.play"), systemImage: "play.fill") }
        Button { model.playlists.pick([model.queueEntry(entry.path)], title: name) } label: {
            Label(s.t("pl.add"), systemImage: "text.badge.plus")
        }
        Divider()
        Button(role: .destructive) { model.store.remove(at: entry.position) } label: {
            Label(s.t("queue.remove", ["name": name]), systemImage: "trash")
        }
    }

    private func row(_ entry: Entry, current: Bool, playing: Bool) -> some View {
        let name = model.store.label(of: entry.path)
        // (The web UI's tooltip: "Artist — Title", else the file's path.)
        let artist = model.library.track(entry.path)?.artist
        return RowPlay { model.store.playIndex(entry.position) } label: {
            HStack(spacing: 12) {
                Text(s.num(entry.position + 1))
                    .font(BrandType.figures)
                    .foregroundStyle(current ? live.text : Palette.mist)
                    .frame(minWidth: 22, alignment: .leading)
                Text(name)
                    .font(BrandType.bodyLarge)
                    .foregroundStyle(current ? live.text : Palette.on)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if current {
                    Image(systemName: playing ? "waveform" : "pause.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(live.text)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .help(artist.map { "\($0) — \(name)" } ?? Format.filePath(entry.path))
        .listRowBackground(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(current ? Palette.well : .clear)
                .padding(.horizontal, embedded ? 0 : 12)
                .padding(.vertical, 2)
        )
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: embedded ? 0 : 12, bottom: 0, trailing: embedded ? 0 : 12))
        .accessibilityLabel(name)
        .accessibilityValue(current ? s.t(playing ? "common.playing" : "common.pause") : "")
        .accessibilityAddTraits(current ? .isSelected : [])
        .swipeActions(edge: .trailing) {
            // The bin alone (the whole sentence doesn't fit a swipe action); said in full to
            // VoiceOver.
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
