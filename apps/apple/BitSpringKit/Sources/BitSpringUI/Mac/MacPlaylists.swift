#if os(macOS)
import BitSpringModel
import SwiftUI
import UniformTypeIdentifiers

// The Library's playlists on the Mac, in the album page's terms (no mock of their own): the
// playlists as plain rows under the bar, and a playlist's page with the record's place taken by
// a mosaic of its albums' covers (or the playlist's mark), Play, Shuffle and the menu under it,
// the way back, the name (a click renames it), the facts, then its entries as a table that
// reorders by dragging. The rule editor, the picker, the paste sheet and the file panels stay
// the sheets they are (LibrarySheets).

/// The playlists: each with its mark, its name and how many tracks for how long; a click opens
/// it. What the last import found, or a failure, over them.
struct MacPlaylistIndex: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var width: CGFloat = 0

    var body: some View {
        let playlists = model.playlists
        let q = model.library.query.trimmingCharacters(in: .whitespaces)
        let shown = q.isEmpty ? playlists.lists : playlists.lists.filter { $0.name.localizedStandardContains(q) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if playlists.hasMessages {
                    PlaylistMessages()
                        .padding(.bottom, 12)
                }
                if playlists.loaded && playlists.lists.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(s.t("pl.noneTitle"))
                            .font(Web.font(.displaySemibold, 28))
                            .foregroundStyle(Web.porcelain)
                            .accessibilityAddTraits(.isHeader)
                        Text(s.t("pl.noneText"))
                            .font(Web.font(.regular, 15))
                            .foregroundStyle(Web.mist)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 560, alignment: .leading)
                    }
                    .padding(.top, 24)
                } else if playlists.loaded && shown.isEmpty {
                    Text(s.t("lib.nothingFor", ["q": q]))
                        .font(Web.font(.regular, 15))
                        .foregroundStyle(Web.mist)
                        .padding(.vertical, 16)
                }
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, p in
                    PlaylistIndexRow(playlist: p, first: i == 0)
                }
            }
            .frame(width: width > 0 ? width : nil, alignment: .leading)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .contentMargins(.bottom, macFootRoom, for: .scrollContent)
        .visibleWidth($width)
        .scrollerInMargin()
        .task { await playlists.refresh() }
    }
}

/// A playlist in the list: 56 high, its mark (38), the name (15), the facts (13, mist), a chevron.
private struct PlaylistIndexRow: View {
    let playlist: PlaylistSummary
    let first: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let facts = s.list(s.tn("lib.nTracks", Double(playlist.count)), playlist.duration > 0 ? s.longDuration(playlist.duration) : nil)
        Button { model.playlists.openId = playlist.id } label: {
            Hovering { over in
                HStack(spacing: 14) {
                    SVGIcon(layers: playlist.smart ? WebIcon.Mock.smart : WebIcon.Mock.playlist, box: CGSize(width: 20, height: 20), width: 17)
                        .foregroundStyle(playlist.smart ? Web.porcelain : Web.mist)
                        .frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: 7, style: .circular).fill(Web.glassQuiet))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .circular).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(playlist.name)
                            .font(Web.font(.regular, 15))
                            .foregroundStyle(Web.porcelain)
                        Text(facts)
                            .font(Web.font(.regular, 13, num: true))
                            .foregroundStyle(Web.mist)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    SVGIcon(layers: WebIcon.Mock.chevronRight, box: CGSize(width: 16, height: 16), width: 12)
                        .foregroundStyle(over ? Web.mist : Web.mockMistDim)
                }
                .lineLimit(1)
                .padding(.leading, 10)
                .padding(.trailing, 12)
                .frame(height: 56)
                .background(RoundedRectangle(cornerRadius: 9, style: .circular).fill(Color.white.opacity(over ? 0.035 : 0)))
                .overlay(alignment: .top) {
                    if !first { Rectangle().fill(Web.hairline).frame(height: 1) }
                }
                .contentShape(Rectangle())
                .animation(Motion.hover, value: over)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(playlist.smart ? s.list(playlist.name, s.t("sp.title")) : playlist.name)
        .accessibilityValue(facts)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - A playlist's page

/// A playlist's page: the album page's two columns.
struct MacPlaylistPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webViewport) private var viewport

    var body: some View {
        GeometryReader { geo in
            let inner = max(0, geo.size.width - 80)
            let content = min(inner, 1500)
            let column = min(max(280, (viewport.width * 0.304).rounded(.down)), 420)
            let side = max(160, min(column, geo.size.height - 20 - 22 - 40 - macFootRoom))
            HStack(alignment: .top, spacing: 44) {
                PlaylistRecord(side: side)
                    .frame(width: column)
                PlaylistProof()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(width: content, alignment: .topLeading)
            .padding(.top, 20)
            .padding(.leading, 44 + (inner - content) / 2)
            .padding(.trailing, 36 + (inner - content) / 2)
        }
        .onExitCommand { model.playlists.openId = nil }
    }
}

/// Where the record is on an album's page: the covers of the playlist's first four albums in a
/// square (one cover alone where it has one album), or the playlist's own mark on quiet glass;
/// Play, Shuffle and the menu under it.
private struct PlaylistRecord: View {
    let side: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let playlists = model.playlists
        let playable = playlists.detail?.anyPlayable ?? false
        VStack(alignment: .leading, spacing: 0) {
            Mosaic(albums: albums, side: side, smart: playlists.detail?.smart != nil)
                .boxShadows(RoundedRectangle(cornerRadius: 14, style: .circular), [.outer(0, 30, 60, 0, .black.opacity(albums.isEmpty ? 0.3 : 0.5)), .outer(0, 0, 0, 1, .white.opacity(0.08))])
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
            HStack(spacing: 10) {
                PlayCapsule(grows: true) { playlists.play() }
                    .disabled(!playable)
                GlassKey(height: 40, padding: 20, grows: true, action: { playlists.shuffle() }) {
                    Text(s.t("common.shuffle"))
                        .font(Web.font(.medium, 14.5))
                        .foregroundStyle(Web.porcelain)
                        .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity)
                .disabled(!playable)
                GlassMenuKey(height: 40, padding: 14) {
                    PlaylistMenu()
                } label: {
                    SVGIcon(layers: WebIcon.Mock.more, box: CGSize(width: 20, height: 20), width: 17)
                        .foregroundStyle(Web.porcelain)
                }
                .help(s.t("native.more"))
                .accessibilityLabel(s.t("native.more"))
            }
            .glassTogether(spacing: 10)
            .padding(.top, 22)
        }
    }

    /// The albums of its entries, in their order, each once.
    private var albums: [Album] {
        let library = model.library
        var seen = Set<String>()
        var out: [Album] = []
        for e in model.playlists.detail?.entries ?? [] {
            guard let uri = e.uri, let t = library.track(uri), let a = library.album(t.albumId), a.hasCover, seen.insert(a.id).inserted else { continue }
            out.append(a)
            if out.count == 4 { break }
        }
        return out
    }
}

/// Four covers in a square, one alone, or the mark.
private struct Mosaic: View {
    let albums: [Album]
    let side: CGFloat
    let smart: Bool

    var body: some View {
        let half = side / 2
        Group {
            if albums.count >= 4 {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        MacArt(album: albums[0], side: half, corner: 0)
                        MacArt(album: albums[1], side: half, corner: 0)
                    }
                    HStack(spacing: 0) {
                        MacArt(album: albums[2], side: half, corner: 0)
                        MacArt(album: albums[3], side: half, corner: 0)
                    }
                }
            } else if let first = albums.first {
                MacArt(album: first, side: side, corner: 0, small: false)
            } else {
                ZStack {
                    Web.glassQuiet
                    SVGIcon(layers: smart ? WebIcon.Mock.smart : WebIcon.Mock.playlist, box: CGSize(width: 20, height: 20), width: side * 0.22)
                        .foregroundStyle(Web.mockMistDim)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .circular))
    }
}

/// What else a playlist's page does: add it to the queue, export it, its rules, rename it, find
/// what is missing on a service, delete it (asked first).
private struct PlaylistMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let playlists = model.playlists
        let detail = playlists.detail
        let empty = detail?.entries.isEmpty ?? true
        Button { playlists.enqueue() } label: { Label(s.t("lib.enqueue"), systemImage: "text.append") }
            .disabled(!(detail?.anyPlayable ?? false))
        Menu {
            ForEach(PlaylistFormat.allCases, id: \.self) { f in
                Button { playlists.exporting = f } label: {
                    Text(f.rawValue.uppercased())
                    Text(s.t("pl.fmt.\(f.rawValue)"))
                }
            }
        } label: {
            Label(s.t("pl.export"), systemImage: "square.and.arrow.up")
        }
        .disabled(empty)
        if model.streaming.available, let detail, detail.smart == nil, detail.entries.contains(where: { !$0.available }) {
            ForEach(model.streaming.signedInServices, id: \.self) { service in
                Button {
                    playlists.findMissing(on: service)
                } label: {
                    Label(s.t("pl.findMissing", ["service": serviceName(service)]), systemImage: "magnifyingglass")
                }
                .disabled(playlists.busy)
            }
        }
        if detail?.smart != nil {
            Button { playlists.editSmart(defaultName: s.t("sp.defaultName")) } label: { Label(s.t("sp.edit"), systemImage: "slider.horizontal.3") }
        }
        Button {
            playlists.newName = detail?.name ?? ""
            playlists.renaming = true
        } label: { Label(s.t("pl.rename"), systemImage: "pencil") }
        Divider()
        Button(role: .destructive) { playlists.delete() } label: {
            Label(s.t(playlists.confirmDelete ? "pl.deleteConfirm" : "pl.delete"), systemImage: "trash")
        }
    }
}

/// The way back, the name, the facts, the messages, and the entries.
private struct PlaylistProof: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var width: CGFloat = 0
    @State private var selected: String?
    @FocusState private var focused: Bool

    var body: some View {
        let playlists = model.playlists
        let detail = playlists.detail
        let term = model.library.query.trimmingCharacters(in: .whitespaces)
        let all = detail.map { PlaylistPage.rows($0.entries) } ?? []
        let rows = term.isEmpty ? all : all.filter { r in
            "\(r.entry.title) \(r.entry.artist ?? "") \(r.entry.album ?? "")".localizedStandardContains(term)
        }
        let smart = detail?.smart != nil
        let movable = !smart && term.isEmpty
        let cells: [TrackCell] = [.number, .title, .artist, .album, .time] + (model.library.ratingsShown ? [.rating] : []) + [.heart]
        let cols = TrackCols(cells, width: width)
        let now = model.store.now?.path
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    BackCrumb(title: s.t("lib.playlists")) { playlists.openId = nil }
                        .padding(.bottom, 12)
                    PlaylistHead()
                    if playlists.hasMessages {
                        PlaylistMessages().padding(.top, 14)
                    }
                    if let found = playlists.foundOn {
                        let service = serviceName(found.service)
                        let result = found.found > 0
                            ? s.tn("pl.foundOn", Double(found.found), ["service": service, "missing": s.num(found.missing)])
                            : s.t("pl.foundNone", ["service": service])
                        HStack {
                            Text(result).font(Web.font(.regular, 14)).foregroundStyle(Web.mist)
                            Spacer()
                            Button(s.t("pl.hide")) { playlists.foundOn = nil }
                        }
                        .padding(.top, 14)
                    }
                    if let undo = playlists.undo, undo.id == detail?.id {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(s.t("pl.removed", ["title": undo.entry.title]))
                                .font(Web.font(.regular, 13.5))
                                .foregroundStyle(Web.porcelain)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            GlassKey(height: 30, padding: 12, action: { playlists.putBack() }) {
                                Text(s.t("pl.undo")).font(Web.font(.medium, 13)).foregroundStyle(Web.porcelain)
                            }
                        }
                        .padding(.leading, 14)
                        .padding(.trailing, 6)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 14, style: .circular).fill(Color.white.opacity(0.06)))
                        .padding(.top, 14)
                    }
                    MacTableHeader(cols: cols)
                        .padding(.top, 20)
                    if let detail {
                        if detail.entries.isEmpty {
                            Text(s.t(smart ? "sp.empty" : "pl.empty"))
                                .font(Web.font(.regular, 15))
                                .foregroundStyle(Web.mist)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 14)
                                .padding(.leading, 10)
                        } else if rows.isEmpty {
                            Text(s.t("lib.nothingFor", ["q": term]))
                                .font(Web.font(.regular, 15))
                                .foregroundStyle(Web.mist)
                                .padding(.vertical, 14)
                                .padding(.leading, 10)
                        }
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                            let current = row.entry.uri != nil && row.entry.uri == now
                            let previous = i > 0 ? rows[i - 1] : nil
                            let rule = i > 0 && !current && selected != row.id && (previous?.entry.uri == nil || previous?.entry.uri != now) && previous?.id != selected
                            EntryRow(row: row, cols: cols, current: current, selected: selected == row.id, focused: focused, rule: rule, previous: previous?.id, count: all.count, smart: smart, movable: movable)
                                .id(row.id)
                                .onTapGesture(count: 2) { if row.entry.available { playlists.play(from: row.position) } }
                                .simultaneousGesture(TapGesture().onEnded {
                                    selected = row.id
                                    focused = true
                                })
                                .contextMenu { PlaylistEntryActions(row: row, smart: smart) }
                                .modifier(EntryDrag(row: row, movable: movable))
                        }
                    }
                    // An entry moved, put in or taken out finds its place.
                    .modifier(MacRowChanges(ids: rows.map(\.id), animate: term.isEmpty))
                }
                .frame(width: width > 0 ? width : nil, alignment: .leading)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            .softTopEdge()
            .visibleWidth($width)
            .scrollerInMargin()
            .contentMargins(.bottom, macFootRoom, for: .scrollContent)
            .modifier(RowKeys(ids: rows.map(\.id), selected: $selected, focus: $focused, scroller: scroller, play: { id in
                if let row = rows.first(where: { $0.id == id }), row.entry.available { playlists.play(from: row.position) }
            }, delete: smart || !term.isEmpty ? nil : { id in
                if let row = rows.first(where: { $0.id == id }) { playlists.remove(at: row.position) }
            }))
        }
    }
}

/// The name (36; a click renames it, in a field over it), the facts (15, mist).
private struct PlaylistHead: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @FocusState private var naming: Bool

    var body: some View {
        @Bindable var playlists = model.playlists
        let detail = playlists.detail
        let name = detail?.name ?? playlists.lists.first { $0.id == playlists.openId }?.name ?? ""
        VStack(alignment: .leading, spacing: 0) {
            if playlists.renaming {
                TextField(s.t("pl.name"), text: $playlists.newName)
                    .textFieldStyle(.plain)
                    .font(Web.font(.displaySemibold, 36))
                    .foregroundStyle(Web.porcelain)
                    .focused($naming)
                    .onSubmit { playlists.rename() }
                    .onExitCommand { playlists.renaming = false }
                    .onAppear { naming = true }
                    .onChange(of: naming) { _, now in
                        if !now && playlists.renaming { playlists.rename() }
                    }
                    .frame(height: 39)
                    .accessibilityLabel(s.t("pl.name"))
            } else {
                Button {
                    playlists.newName = name
                    playlists.renaming = true
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(name)
                            .font(Web.font(.displaySemibold, 36))
                            .tracking(0.005 * 36)
                            .foregroundStyle(Web.porcelain)
                            .cssLines(36, 1.08)
                            .offset(y: -3)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if detail?.smart != nil {
                            SVGIcon(layers: WebIcon.Mock.smart, box: CGSize(width: 20, height: 20), width: 20)
                                .foregroundStyle(Web.mist)
                                .accessibilityLabel(s.t("sp.title"))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(s.t("pl.rename"))
                .accessibilityAddTraits(.isHeader)
                .accessibilityHint(s.t("pl.rename"))
            }
            if let detail {
                Text(s.list(
                    detail.smart != nil ? s.t("sp.title") : nil,
                    s.tn("lib.nTracks", Double(detail.entries.count)),
                    detail.duration > 0 ? s.longDuration(detail.duration) : nil,
                    detail.missing > 0 ? s.t("pl.unavailable", ["n": s.num(detail.missing)]) : nil
                ))
                .font(Web.font(.regular, 15, num: true))
                .foregroundStyle(Web.mist)
                .frame(height: 18)
                .padding(.top, 6)
            }
        }
    }
}

/// An entry as a row: its place, the title, whose, from which album, how long (or that it can't
/// play), the stars, the heart. Dimmed where it can't play.
private struct EntryRow: View {
    let row: PlaylistPage.Row
    let cols: TrackCols
    let current: Bool
    let selected: Bool
    let focused: Bool
    let rule: Bool
    /// The row above it, for the hairlines under the pointer.
    let previous: String?
    let count: Int
    let smart: Bool
    let movable: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let _ = BodyCounts.tick("MacEntryRow")
        let e = row.entry
        let playlists = model.playlists
        let live = Web.live(model.store.signal == .none ? .bitPerfect : model.store.signal)
        MacRowChrome(current: current, selected: selected, focused: focused, rule: rule, id: row.id, previous: previous) { over in
            HStack(spacing: TrackCols.gap) {
                ForEach(Array(cols.cells.enumerated()), id: \.offset) { i, cell in
                    self.cell(cell, live: live, over: over)
                        .frame(width: cols.widths[i], alignment: cell.trailing ? .trailing : .leading)
                }
            }
            .opacity(e.available ? 1 : 0.55)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(s.list(e.title, e.artist, e.album))
        .accessibilityValue(s.list(current ? s.t(model.store.playing ? "common.playing" : "common.pause") : nil, e.available ? e.duration.map(Format.clock) : s.t("pl.missing")))
        .accessibilityAddTraits(selected || current ? .isSelected : [])
        .accessibilityAction { if e.available { playlists.play(from: row.position) } }
        .accessibilityActions {
            if movable {
                if row.position > 0 { Button(s.t("pl.up")) { playlists.move(from: [row.position], to: row.position - 1) } }
                if row.position < count - 1 { Button(s.t("pl.down")) { playlists.move(from: [row.position], to: row.position + 2) } }
            }
            if !smart { Button(s.t("pl.removeEntry", ["title": e.title])) { playlists.remove(at: row.position) } }
        }
    }

    @ViewBuilder private func cell(_ cell: TrackCell, live: Color, over: Bool) -> some View {
        let e = row.entry
        switch cell {
        case .number:
            Button { if e.available { model.playlists.play(from: row.position) } } label: {
                ZStack(alignment: .trailing) {
                    Text(s.num(row.position + 1))
                        .font(Web.font(.regular, 13, num: true))
                        .foregroundStyle(current ? live : Web.mockMistDim)
                        .opacity(over && !current && e.available ? 0 : 1)
                    SVGIcon(layers: WebIcon.Mock.play, box: CGSize(width: 20, height: 20), width: 10)
                        .foregroundStyle(Web.porcelain)
                        .opacity(over && !current && e.available ? 1 : 0)
                }
                .animation(Motion.hover, value: over)
                .frame(width: 22, height: 22, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(MacKeyStyle())
            .disabled(!e.available)
            .accessibilityLabel(s.t("track.play", ["title": e.title]))
        case .title:
            Text(e.title)
                .font(Web.font(.regular, 15))
                .foregroundStyle(current ? live : Web.porcelain)
        case .artist:
            Text(e.artist ?? "")
                .font(Web.font(.regular, 13.5))
                .foregroundStyle(Web.mist)
        case .album:
            Text(e.album ?? "")
                .font(Web.font(.regular, 13.5))
                .foregroundStyle(Web.mist)
        case .time:
            if !e.available {
                Text(serviceOf(e.uri).map { serviceName($0) } ?? s.t("pl.missing"))
                    .font(Web.font(.medium, 11))
                    .foregroundStyle(Web.mist)
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                    .fixedSize()
            } else if let d = e.duration, d > 0 {
                Text(Format.clock(d))
                    .font(Web.font(.regular, 13, num: true))
                    .foregroundStyle(Web.mist)
            }
        case .rating:
            if let uri = e.uri, markable(uri) { RowStars(path: uri, title: e.title) }
        case .heart:
            if let uri = e.uri, markable(uri) { RowHeart(path: uri, title: e.title) }
        default:
            EmptyView()
        }
    }
}

/// An entry dragged onto another: the playlist moves it there.
private struct EntryDrag: ViewModifier {
    let row: PlaylistPage.Row
    let movable: Bool
    @Environment(AppModel.self) private var model

    nonisolated static let prefix = "bitspring-playlist:"

    func body(content: Content) -> some View {
        if movable {
            content
                .onDrag { NSItemProvider(object: "\(Self.prefix)\(row.position)" as NSString) }
                .onDrop(of: [.plainText], delegate: EntryDrop(target: row.position, playlists: model.playlists))
        } else {
            content
        }
    }
}

private struct EntryDrop: DropDelegate {
    let target: Int
    let playlists: PlaylistStore

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.plainText]) }

    func performDrop(info: DropInfo) -> Bool {
        guard let item = info.itemProviders(for: [.plainText]).first else { return false }
        let target = target
        let playlists = playlists
        item.loadObject(ofClass: NSString.self) { object, _ in
            guard let text = object as? String, text.hasPrefix(EntryDrag.prefix), let from = Int(text.dropFirst(EntryDrag.prefix.count)) else { return }
            Task { @MainActor in
                guard from != target else { return }
                playlists.move(from: IndexSet(integer: from), to: target > from ? target + 1 : target)
            }
        }
        return true
    }
}
#endif
