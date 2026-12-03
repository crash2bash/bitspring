#if os(macOS)
import BitSpringModel
import SwiftUI
import UniformTypeIdentifiers

/// The queue as the design has it (mac-player.html `.next`): plain rows on the backdrop, no panel
/// and no glass. A heading ("Queue" in 17, how many tracks and how long, the save-to-a-playlist
/// key and Clear at the trailing end), then rows of 38: the number, the title and its length,
/// hairlines between them, the playing row on a faint porcelain wash in the signal's colour. It
/// scrolls in itself. As the Mac's queue before it: a click selects, a double click or Return
/// plays, Delete takes the selected one out, ↑ and ↓ move the selection, a drag moves a track,
/// each row has its menu (play, add to a playlist, take out).
struct MacQueueList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var selected: String?
    @FocusState private var focused: Bool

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
        let store = model.store
        let all = entries
        VStack(alignment: .leading, spacing: 0) {
            heading(all)
                .padding(.horizontal, 2)
                .padding(.bottom, 8)
            if all.isEmpty {
                Text(s.t("queue.empty"))
                    .font(Web.font(.regular, 13))
                    .foregroundStyle(Web.mist)
                    .padding(.horizontal, 2)
            } else {
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(all) { entry in
                                row(entry, all: all, current: entry.position == store.index)
                                    .id(entry.id)
                            }
                        }
                    }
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

    private func step(_ by: Int, _ all: [Entry], _ scroller: ScrollViewProxy) -> KeyPress.Result {
        guard !all.isEmpty else { return .ignored }
        let at = all.firstIndex { $0.id == selected } ?? (by > 0 ? -1 : all.count)
        let next = all[min(max(at + by, 0), all.count - 1)]
        selected = next.id
        scroller.scrollTo(next.id)
        return .handled
    }

    private func heading(_ all: [Entry]) -> some View {
        let store = model.store
        let lengths = all.map { length($0.path) }
        let total = lengths.allSatisfy { $0 != nil } ? lengths.reduce(0) { $0 + ($1 ?? 0) } : nil
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(s.t("nav.queue"))
                .font(Web.font(.displaySemibold, 17))
                .foregroundStyle(Web.porcelain)
                .frame(height: 20)
                .accessibilityAddTraits(.isHeader)
            if !all.isEmpty {
                Text(s.list(s.tn("lib.nTracks", Double(all.count)), total.map { s.longDuration($0) }))
                    .font(Web.font(.regular, 13))
                    .foregroundStyle(Web.mockMistDim)
                Spacer(minLength: 0)
                QuietKey(icon: [WebIcon.Layer(d: "M10 4v12M4 10h12", stroke: 1.5, cap: .round)], size: 16, iconSize: 14, colour: Web.mist, label: s.t("pl.saveQueue")) {
                    model.saveQueue()
                }
                .help(s.t("pl.saveQueue"))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                .frame(height: 16)
                Hovering { over in
                    Button(s.t("queue.clear")) { store.clearQueue() }
                        .buttonStyle(.plain)
                        .font(Web.font(.regular, 13))
                        .foregroundStyle(over ? Web.porcelain : Web.mist)
                }
            }
        }
        .lineLimit(1)
    }

    private func length(_ path: String) -> Double? {
        if let d = model.library.track(path)?.duration, d > 0 { return d }
        if let now = model.store.now, now.path == path, now.duration > 0 { return now.duration }
        return nil
    }

    private func row(_ entry: Entry, all: [Entry], current: Bool) -> some View {
        let store = model.store
        let live = Web.live(store.signal == .none ? .bitPerfect : store.signal)
        let name = store.label(of: entry.path)
        let previousIsCurrent = entry.position > 0 && store.index == entry.position - 1
        let artist = model.library.track(entry.path)?.artist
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
                RoundedRectangle(cornerRadius: 9, style: .circular)
                    .fill(Color.white.opacity(current ? 0.07 : selected == entry.id ? (focused ? 0.06 : 0.045) : over ? 0.035 : 0))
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
        .onDrag { NSItemProvider(object: "\(Self.dragPrefix)\(entry.position)" as NSString) }
        .onDrop(of: [.plainText], delegate: QueueDrop(target: entry.position, store: store))
        .help(artist.map { "\($0) — \(name)" } ?? Format.filePath(entry.path))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(name)
        .accessibilityValue(current ? s.t(store.playing ? "common.playing" : "common.pause") : "")
        .accessibilityAddTraits(current || selected == entry.id ? .isSelected : [])
        .accessibilityAction { store.playIndex(entry.position) }
        .accessibilityAction(named: Text(s.t("pl.add"))) { model.playlists.pick([model.queueEntry(entry.path)], title: name) }
        .accessibilityAction(named: Text(s.t("queue.remove", ["name": name]))) { store.remove(at: entry.position) }
    }

    /// What a dragged row carries: its place in the queue.
    nonisolated static let dragPrefix = "bitspring-queue:"
}

/// A row dropped on another: the queue moves it there.
private struct QueueDrop: DropDelegate {
    let target: Int
    let store: PlayerStore

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.plainText]) }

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

// MARK: - The mini player

/// What plays, along the bottom of the Library and the Equalizer (the web UI's `.mini`, glass
/// look): a capsule (rgba(14, 20, 26, 0.3), a hairline, light along its top), the cover (a click
/// opens its album), the title (the player) and the artist (the artist's page), the signal in
/// words, previous, play (a ring in the signal's colour), next, the queue in a popover, and how
/// far the track has got as a line along its bottom edge.
struct MacMiniPlayer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var queueOpen = false

    var body: some View {
        let store = model.store
        if let now = store.now {
            let live = Web.live(store.signal)
            let exact = store.signal == .bitPerfect
            HStack(spacing: 20) {
                HStack(spacing: 12) {
                    Button { model.goToLibrary(.album) } label: {
                        ZStack {
                            Web.slate700
                            if let cover = model.cover { Image(decorative: cover, scale: 1).resizable().scaledToFill() }
                        }
                        .frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: Web.rMd, style: .circular))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.testing)
                    .help(s.t("mini.openAlbum"))
                    .accessibilityLabel(now.album.map { s.t("mini.openAlbumNamed", ["album": $0]) } ?? s.t("mini.openAlbum"))
                    VStack(alignment: .leading, spacing: 0) {
                        Button { model.tab = .player } label: {
                            Text(now.title).font(Web.font(.semibold, Web.tSm)).foregroundStyle(Web.porcelain)
                        }
                        .buttonStyle(.plain)
                        .help(s.t("mini.openPlayer"))
                        if let artist = now.artist {
                            Button { model.goToLibrary(.artist) } label: {
                                Text(store.testing ? artist : s.artistLabel(artist)).font(Web.font(.regular, Web.tSm)).foregroundStyle(Web.mist)
                            }
                            .buttonStyle(.plain)
                            .disabled(store.testing)
                            .help(s.t("mini.openArtist"))
                        }
                    }
                    .lineLimit(1)
                    .contextMenu { GoToLibrary(openAlbum: "mini.openAlbum", openArtist: "mini.openArtist") }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 7) {
                    Circle().fill(exact ? Web.brass : Web.violet).frame(width: 7, height: 7)
                    Text(s.miniSignal(now, exact: exact))
                        .font(Web.font(.regular, Web.tSm))
                        .foregroundStyle(exact ? Web.brass : Web.violet)
                        .fixedSize()
                }
                .accessibilityElement(children: .combine)
                HStack(spacing: 14) {
                    QuietKey(icon: WebIcon.previous, size: 22, iconSize: 14 * 20 / 22, colour: Web.porcelain, enabled: !store.testing, label: s.t("common.prev")) { store.previous() }
                        .help(keyHint(s.t("common.prev"), "⌘←"))
                    Button { store.togglePause() } label: {
                        SVGIcon(layers: store.playing ? WebIcon.pause : WebIcon.play, box: CGSize(width: 26, height: 26), width: 16)
                            .foregroundStyle(live)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(Web.mix(Web.liveRGB(store.signal), 0.12, (0, 0, 0, 0))))
                            .overlay(Circle().strokeBorder(live, lineWidth: 1.5))
                            .contentShape(Circle())
                    }
                    .buttonStyle(WebPressStyle())
                    .disabled(store.loading)
                    .accessibilityLabel(s.t(store.playing ? "common.pause" : "common.play"))
                    .help(keyHint(s.t(store.playing ? "common.pause" : "common.play"), s.t("keys.space")))
                    QuietKey(icon: WebIcon.next, size: 22, iconSize: 14 * 20 / 22, colour: Web.porcelain, enabled: store.canNext && !store.testing, label: s.t("common.next")) { store.next() }
                        .help(keyHint(s.t("common.next"), "⌘→"))
                    QuietKey(icon: WebIcon.Design.queue, size: 26, iconSize: 16, colour: Web.mist, on: queueOpen, label: s.t("nav.queue")) { queueOpen.toggle() }
                        .help(s.t("nav.queue"))
                        .popover(isPresented: $queueOpen, arrowEdge: .top) {
                            MacQueueList()
                                .padding(16)
                                .frame(width: 380, height: min(520, 60 + CGFloat(max(store.queue.count, 1)) * 38))
                                .environment(model)
                                .environment(\.strings, s)
                        }
                }
                .environment(\.layoutDirection, .leftToRight)
            }
            .padding(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 14))
            .padding(1)
            .glassSurface(Capsule())
            .overlay(alignment: .bottom) { MiniProgress().padding(.horizontal, 28).offset(y: 1) }
        }
    }
}

/// How far the track has got: a 2-point porcelain line along the capsule's bottom edge.
private struct MiniProgress: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        TimelineView(.periodic(from: .now, by: store.playing ? 0.5 : 3600)) { _ in
            let d = store.status.duration
            let f = d > 0 ? min(max(store.position() / d, 0), 1) : 0
            GeometryReader { geo in
                Capsule().fill(Web.porcelain).frame(width: geo.size.width * f)
            }
            .frame(height: 2)
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

// MARK: - The Library in the Mac's frame

/// The Library tab as it is (its pages pushed over its lists), with what the system's toolbar
/// held before at the top of it: back out of a page, the search, the orders and filters, the
/// folders. (The Library itself is the next step.)
struct MacLibraryFrame: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        @Bindable var library = model.library
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if !model.libraryPath.wrappedValue.isEmpty {
                    Button { model.libraryPath.wrappedValue.removeLast() } label: {
                        Label(s.t("lib.back"), systemImage: "chevron.backward")
                    }
                    .help(s.t("lib.back"))
                }
                TextField(s.t("lib.search"), text: $library.query)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                if library.view != .playlists { SortMenu().fixedSize() }
                Button { model.sheet = .folders } label: { Label(s.t("lib.foldersDialog"), systemImage: "folder") }
                    .help(s.t("lib.foldersDialog"))
                Spacer(minLength: 0)
            }
            .labelStyle(.iconOnly)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            NavigationStack(path: model.libraryPath) {
                LibraryScreen()
            }
        }
        .onGeometry({ LibraryLayout.isWide($0.size) }) { wide in model.libraryWide = wide }
        .onGeometry({ $0.size.width.rounded() }) { width in if width > 0 { model.tabWidth = width } }
    }
}
#endif
