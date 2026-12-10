#if os(macOS)
import BitSpringModel
import SwiftUI
import UniformTypeIdentifiers

/// The queue as the design has it (mac-player.html `.next`), set in a pane of glass by its owner
/// (``GlassPane``, `.panel`): under the signal card, or at the side in the Queue beside layout.
/// A heading ("Queue" in 17, how many tracks and how long, the save-to-a-playlist
/// key and Clear at the trailing end), then rows of 38: the number, the title and its length,
/// hairlines between them, the playing row on a faint porcelain wash in the signal's colour. It
/// scrolls in itself. As the Mac's queue before it: a click selects, a double click or Return
/// plays, Delete takes the selected one out, ↑ and ↓ move the selection, a drag moves a track,
/// each row has its menu (play, add to a playlist, take out).
///
/// How it moves: the playing row's wash goes from row to row when the track changes, rows fade
/// their hover in and out, a track put in, taken out or moved finds its place in
/// ``Motion/content``, a dragged row lifts (the system's drag, its picture the row a little
/// larger with a shadow), the count rolls.
struct MacQueueList: View {
    /// Only as tall as its rows, up to the height it is given (under the signal card); otherwise
    /// it takes all of that height (at the side).
    var hug = false
    /// How far in the heading starts, past the rows' own edge (in a pane: 8).
    var headInset: CGFloat = 2
    /// How many tracks and how long, beside the heading (not in the narrow side pane).
    var count = true
    /// How wide its rows are, for what stands under them (the side pane's Add files): the scroll
    /// view may keep a gutter for its scroller, overlay scrollers too; nil while there are none.
    var rowsWidth: Binding<CGFloat?>?
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: String?
    @FocusState private var focused: Bool
    @Namespace private var wash
    /// The rows' own height, for `hug`.
    @State private var rowsHeight: CGFloat?

    /// An entry: its path, and which time it is in the queue (a file may be in it twice).
    struct Entry: Identifiable {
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
        let _ = BodyCounts.tick("MacQueueList")
        let store = model.store
        let all = entries
        VStack(alignment: .leading, spacing: 0) {
            heading(all)
                .padding(.horizontal, headInset)
                .padding(.bottom, 8)
            if all.isEmpty {
                Text(s.t("queue.empty"))
                    .font(Web.font(.regular, 13))
                    .foregroundStyle(Web.mist)
                    .padding(.horizontal, headInset)
                    .padding(.bottom, hug ? 6 : 0)
            } else {
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(all) { entry in
                                row(entry, all: all, current: entry.position == store.index)
                                    .id(entry.id)
                            }
                        }
                        .animation(MacMotion.or(Motion.content, reduceMotion), value: store.index)
                        .modifier(MacRowChanges(ids: all.map(\.id)))
                        .onGeometryChange(for: CGSize.self) { $0.size } action: {
                            rowsHeight = $0.height
                            rowsWidth?.wrappedValue = $0.width
                        }
                    }
                    .onDisappear { rowsWidth?.wrappedValue = nil }
                    .frame(maxHeight: hug ? rowsHeight ?? .infinity : .infinity)
                    .scrollIndicators(.automatic)
                    .focusable()
                    .focused($focused)
                    .focusEffectDisabled()
                    .onKeyPress(.upArrow) { step(-1, all, scroller) }
                    .onKeyPress(.downArrow) { step(1, all, scroller) }
                    .onKeyPress(.return) {
                        guard let id = selected, let e = all.first(where: { $0.id == id }) else { return .ignored }
                        store.playIndex(e.position)
                        return .handled
                    }
                    .onDeleteCommand {
                        guard let id = selected, let e = all.first(where: { $0.id == id }) else { return }
                        selected = nil
                        store.remove(at: e.position)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(s.t("nav.queue"))
    }

    private func step(_ by: Int, _ all: [Entry], _ scroller: ScrollViewProxy) -> SwiftUI.KeyPress.Result {
        guard !all.isEmpty else { return .ignored }
        let at = all.firstIndex { $0.id == selected } ?? (by > 0 ? -1 : all.count)
        let next = all[min(max(at + by, 0), all.count - 1)]
        selected = next.id
        scroller.scrollTo(next.id)
        return .handled
    }

    private func heading(_ all: [Entry]) -> some View {
        let store = model.store
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(s.t("nav.queue"))
                .font(Web.font(.displaySemibold, 17))
                .foregroundStyle(Web.porcelain)
                .frame(height: 20)
                .accessibilityAddTraits(.isHeader)
            if !all.isEmpty {
                if count {
                // (The total only where it shows: the pane at the side leaves it out.)
                let lengths = all.map { length($0.path) }
                let total = lengths.allSatisfy { $0 != nil } ? lengths.reduce(0) { $0 + ($1 ?? 0) } : nil
                Text(s.list(s.tn("lib.nTracks", Double(all.count)), total.map { s.longDuration($0) }))
                    .font(Web.font(.regular, 13, num: true))
                    .foregroundStyle(Web.mockMistDim)
                    .contentTransition(.numericText(value: Double(all.count)))
                    .animation(Motion.content, value: all.count)
                }
                Spacer(minLength: 0)
                QuietKey(icon: [WebIcon.Layer(d: "M10 4v12M4 10h12", stroke: 1.5, cap: .round)], size: 16, iconSize: 14, colour: Web.mist, label: s.t("pl.saveQueue")) {
                    model.saveQueue()
                }
                .help(s.t("pl.saveQueue"))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                .frame(height: 16)
                Hovering { over in
                    Button(s.t("queue.clear")) { store.clearQueue() }
                        .buttonStyle(MacKeyStyle())
                        .font(Web.font(.regular, 13))
                        .foregroundStyle(over ? Web.porcelain : Web.mist)
                        .animation(Motion.hover, value: over)
                }
            }
        }
        .lineLimit(1)
    }

    private func length(_ path: String) -> Double? {
        if let d = model.library.track(path)?.duration, d > 0 { return d }
        if let now = model.store.now, now.path == path, now.duration > 0 { return now.duration }
        if let d = model.store.details[path]?.duration, d > 0 { return d }
        return nil
    }

    private func row(_ entry: Entry, all: [Entry], current: Bool) -> some View {
        let store = model.store
        let live = Web.live(store.signal)
        let name = store.label(of: entry.path)
        let previousIsCurrent = entry.position > 0 && store.index == entry.position - 1
        let artist = model.library.track(entry.path)?.artist ?? store.details[entry.path]?.artist
        return Hovering { over in
            HStack(spacing: 12) {
                Text(s.num(entry.position + 1))
                    .font(Web.font(.regular, 13, num: true))
                    .foregroundStyle(current ? live : Web.mockMistDim)
                    .frame(width: 22, alignment: .trailing)
                Text(name)
                    .font(Web.font(.regular, 15))
                    .foregroundStyle(current ? live : Web.porcelain)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let d = length(entry.path) {
                    Text(Format.clock(d))
                        .font(Web.font(.regular, 13, num: true))
                        .foregroundStyle(Web.mist)
                }
            }
            .lineLimit(1)
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .frame(height: 38)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .circular)
                        .fill(Color.white.opacity(current ? 0 : selected == entry.id ? (focused ? 0.06 : 0.045) : over ? 0.035 : 0))
                        .animation(Motion.hover, value: over)
                    // The playing row's wash: one shape that moves to the new row.
                    if current {
                        RoundedRectangle(cornerRadius: 9, style: .circular)
                            .fill(Color.white.opacity(0.07))
                            .matchedGeometryEffect(id: "wash", in: wash)
                    }
                }
            }
            .overlay(alignment: .top) {
                if entry.position > 0 && !current && !previousIsCurrent && selected != entry.id {
                    Rectangle().fill(Color.white.opacity(0.055)).frame(height: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .onTapGesture(count: 2) { store.playIndex(entry.position) }
        .simultaneousGesture(TapGesture().onEnded {
            selected = entry.id
            focused = true
        })
        .contextMenu {
            Button { store.playIndex(entry.position) } label: { Label(s.t("common.play"), systemImage: "play.fill") }
            Button { model.playlists.pick([model.queueEntry(entry.path)], title: name) } label: { Label(s.t("pl.add"), systemImage: "text.badge.plus") }
            Divider()
            Button(role: .destructive) { store.remove(at: entry.position) } label: { Label(s.t("queue.remove", ["name": name]), systemImage: "trash") }
        }
        .onDrag {
            NSItemProvider(object: "\(Self.dragPrefix)\(entry.position)" as NSString)
        } preview: {
            // The row lifted: a little larger, a shadow under it.
            Text(name)
                .font(Web.font(.regular, 15))
                .foregroundStyle(Web.porcelain)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(width: 320, height: 38, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9, style: .circular).fill(Web.ground.opacity(0.96)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .circular).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                .scaleEffect(Motion.hoverLift)
                .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
                .padding(16)
        }
        .onDrop(of: [.plainText], delegate: QueueDrop(target: entry.position, store: store))
        .help(artist.map { "\($0) — \(name)" } ?? Format.filePath(entry.path))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(name)
        .accessibilityValue(current && store.hasLiveSignal ? s.t(store.playing ? "common.playing" : "common.paused") : "")
        .accessibilityAddTraits(current || selected == entry.id ? .isSelected : [])
        .accessibilityAction { store.playIndex(entry.position) }
        .accessibilityAction(named: Text(s.t("pl.add"))) { model.playlists.pick([model.queueEntry(entry.path)], title: name) }
        .accessibilityAction(named: Text(s.t("queue.remove", ["name": name]))) { store.remove(at: entry.position) }
    }

    /// What a dragged row carries: its place in the queue.
    nonisolated static let dragPrefix = "bitspring-queue:"
}

/// The queue's pane in the Queue beside layout (the Tauri app's `.queue` in its glass look): at
/// the window's leading side under the header on every tab, 10 in from the window's edge and
/// bottom, a quiet pane of glass (``GlassPane``, `.panel`), the queue in it taking its height and
/// Add files at its foot.
struct MacQueueSide: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var rowsWidth: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            MacQueueList(headInset: 10, count: false, rowsWidth: $rowsWidth)
                .frame(maxHeight: .infinity, alignment: .top)
            GlassKey(height: 36, grows: true, action: { model.openFiles() }) {
                Text(s.t("common.addFiles"))
                    .font(Web.font(.regular, 14))
                    .foregroundStyle(Web.mist)
            }
            // As wide as the rows over it, which leave the scroller its room.
            .frame(width: rowsWidth)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
        }
        .padding(EdgeInsets(top: 18, leading: 10, bottom: 12, trailing: 10))
        .frame(maxHeight: .infinity)
        .glassPane(RoundedRectangle(cornerRadius: 22, style: .circular), .panel)
    }
}

/// A row dropped on another: the queue moves it there.
private struct QueueDrop: DropDelegate {
    let target: Int
    let store: PlayerStore

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.plainText]) }

    /// A move, not a copy: the pointer carries no "+".
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        guard let item = info.itemProviders(for: [.plainText]).first else { return false }
        let target = target
        let store = store
        item.loadObject(ofClass: NSString.self) { object, _ in
            guard let text = object as? String, text.hasPrefix(MacQueueList.dragPrefix), let from = Int(text.dropFirst(MacQueueList.dragPrefix.count)) else { return }
            Task { @MainActor in
                guard from != target else { return }
                store.move(from: IndexSet(integer: from), to: target > from ? target + 1 : target)
            }
        }
        return true
    }
}
#endif
