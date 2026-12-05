import BitSpringModel
import SwiftUI

// The library's fifth section (Playlists.svelte): the playlists with what can be done to them,
// and a playlist's page. Beside each other where the library has room (the unfolded Duo, a Mac
// window, see ``LibraryPage``); elsewhere the page pushed over the list. What is open, a name
// being typed and the messages live in ``PlaylistStore``, above every layout.

/// The playlists: New, New smart playlist, Import…, Paste a list; then each playlist with how
/// many tracks and how long. A tap opens it.
struct PlaylistIndex: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let playlists = model.playlists
        let wide = model.libraryWide
        let shown = filtered(playlists.lists)
        List {
            PlaylistActions()
                .id(LibraryBar.top)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            // The messages show on the page; with no page in sight, here.
            if !wide && playlists.openId == nil && playlists.hasMessages {
                PlaylistMessages()
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if playlists.loaded && playlists.lists.isEmpty {
                if !wide {
                    NoPlaylists()
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else if playlists.loaded && shown.isEmpty {
                Text(s.t("lib.nothingFor", ["q": model.library.query.trimmingCharacters(in: .whitespaces)]))
                    .font(BrandType.body)
                    .foregroundStyle(Palette.mist)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            ForEach(shown) { p in
                PlaylistIndexRow(playlist: p, selected: wide && p.id == playlists.openId)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .environment(\.defaultMinListRowHeight, 52)
        // The page came up: the list as it is now.
        .task { await playlists.refresh() }

    }

    /// The playlists whose names hold what is typed in the library's search.
    private func filtered(_ lists: [PlaylistSummary]) -> [PlaylistSummary] {
        let q = model.library.query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return lists }
        // Beside an open playlist (the unfolded Duo) the search finds in that playlist's
        // entries: the playlist itself stays in the list whatever its name.
        let open = model.libraryWide ? model.playlists.openId : nil
        return lists.filter { $0.id == open || $0.name.localizedStandardContains(q) }
    }
}

/// New, New smart playlist, Import…, Paste a list: in a row where they fit, else two by two.
private struct PlaylistActions: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        // (Each key its whole name: in a row where they all fit, else two by two, else one
        // under the other.)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { first }
                HStack(spacing: 8) { second }
            }
            VStack(alignment: .leading, spacing: 8) { buttons }
        }
        .font(BrandType.label)
        .foregroundStyle(Palette.on)
        .lineLimit(1)
        .padding(.vertical, 2)
    }

    @ViewBuilder private var buttons: some View {
        first
        second
    }

    @ViewBuilder private var first: some View {
        let playlists = model.playlists
        Button { playlists.create(name: s.t("pl.defaultName")) } label: {
            Label(s.t("pl.new"), systemImage: "plus").labelStyle(.titleAndIcon).frame(minHeight: 32).fixedSize()
        }
        .glassButton()
        Button { playlists.newSmart(defaultName: s.t("sp.defaultName")) } label: {
            Label(s.t("sp.new"), systemImage: "sparkles").labelStyle(.titleAndIcon).frame(minHeight: 32).fixedSize()
        }
        .glassButton()
    }

    @ViewBuilder private var second: some View {
        let playlists = model.playlists
        Button { playlists.choosingFiles = true } label: {
            Label(s.t("pl.import"), systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon).frame(minHeight: 32).fixedSize()
        }
        .glassButton()
        .disabled(playlists.busy)
        Button { playlists.pasting = true } label: {
            Label(s.t("pl.paste"), systemImage: "list.clipboard").labelStyle(.titleAndIcon).frame(minHeight: 32).fixedSize()
        }
        .glassButton()
    }
}

/// A playlist in the list: the smart mark, its name, how many tracks and how long.
private struct PlaylistIndexRow: View {
    let playlist: PlaylistSummary
    let selected: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let facts = s.list(s.tn("lib.nTracks", Double(playlist.count)), playlist.duration > 0 ? s.longDuration(playlist.duration) : nil)
        Button { model.playlists.openId = playlist.id } label: {
            HStack(spacing: 12) {
                Image(systemName: playlist.smart ? "sparkles" : "music.note.list")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(playlist.smart ? Palette.on : Palette.mist)
                    .frame(width: 40, height: 40)
                    .background(Palette.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(playlist.name)
                        .font(selected ? BrandType.labelLarge : BrandType.bodyLarge)
                        .foregroundStyle(Palette.on)
                        .lineLimit(1)
                    Text(facts)
                        .font(BrandType.small)
                        .foregroundStyle(Palette.mist)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !model.libraryWide {
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.mistDim)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Look.rule).frame(height: 1).allowsHitTesting(false)
        }
        .listRowBackground(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? Palette.current : .clear)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
        )
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(playlist.smart ? s.list(playlist.name, s.t("sp.title")) : playlist.name)
        .accessibilityValue(facts)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// No playlists yet: what they are, and the kinds that can be brought over.
private struct NoPlaylists: View {
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(s.t("pl.noneTitle"))
                .font(BrandType.heading)
                .foregroundStyle(Palette.on)
                .accessibilityAddTraits(.isHeader)
            Text(s.t("pl.noneText"))
                .font(BrandType.body)
                .foregroundStyle(Palette.mist)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 520, alignment: .leading)
        .padding(.vertical, 12)
    }
}

/// Beside the list with no playlist selected: the empty state or an invitation to open one.
struct PlaylistPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let playlists = model.playlists
        if playlists.loaded && playlists.lists.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if playlists.hasMessages { PlaylistMessages() }
                    NoPlaylists()
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        } else if playlists.loaded {
            EmptyState(symbol: "music.note.list", title: s.t("lib.playlists"), text: "")
        }
    }
}

/// What the last import found, a failure, where an export went; each with Hide.
struct PlaylistMessages: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        @Bindable var playlists = model.playlists
        VStack(alignment: .leading, spacing: 8) {
            if let report = playlists.report {
                Message {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(report) { r in
                            Text(s.tn("pl.found", Double(r.total), ["name": r.name, "found": s.num(r.found)]))
                                .font(BrandType.body)
                                .foregroundStyle(Palette.on)
                            if !r.missing.isEmpty {
                                DisclosureGroup {
                                    VStack(alignment: .leading, spacing: 4) {
                                        ForEach(Array(r.missing.enumerated()), id: \.offset) { _, line in
                                            Text(line).font(BrandType.small).foregroundStyle(Palette.mist)
                                        }
                                        HelpText(s.t("pl.notFoundHint"))
                                            .padding(.top, 4)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                } label: {
                                    Text(s.t("pl.notFound", ["n": s.num(r.total - r.found)]))
                                        .font(BrandType.body)
                                        .foregroundStyle(Palette.mist)
                                }
                                .tint(Palette.mist)
                            }
                        }
                    }
                } hide: { playlists.report = nil }
            }
            if let error = playlists.error {
                Message {
                    Text(s.errorText(error))
                        .font(BrandType.label)
                        .foregroundStyle(Palette.alarm)
                } hide: { playlists.error = nil }
                .accessibilityAddTraits(.isStaticText)
            }
            if let note = playlists.note {
                Message {
                    Text(noteText(note))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.on)
                        .textSelection(.enabled)
                } hide: { playlists.note = nil }
            }
        }
    }

    private func noteText(_ note: PlaylistNote) -> String {
        switch note {
        case .saved(let path): s.t("pl.saved", ["path": path])
        case .savedFiles(let name): s.t("pl.savedFiles", ["name": name])
        }
    }
}

/// A message in a panel, with Hide.
private struct Message<Content: View>: View {
    @ViewBuilder let content: Content
    let hide: () -> Void
    @Environment(\.strings) private var s

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            content
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(s.t("pl.hide"), action: hide)
                .font(BrandType.label)
                .tint(Palette.on)
                .frame(minHeight: 44)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: A playlist's page

/// A playlist's page: its name (a tap renames it), how many tracks and how long and how many
/// can't play, Play, Shuffle, Add to queue, Export, a smart playlist's rules, Delete; then its
/// entries, each played from with a tap, moved by dragging, taken out by a swipe (Undo puts it
/// back). Entries that can't play are dimmed and say so. `filter`: the library's search, where
/// it shows above the page (beside the list): only the entries it finds, and nothing moves.
struct PlaylistPage: View {
    let filter: String
    var spread = false
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.layoutDirection) private var direction

    /// An entry's identity: what it is and which time it is in the list, so a row stays the same
    /// row when the list is reordered.
    struct Row: Identifiable {
        let id: String
        let position: Int
        let entry: DetailEntry
    }

    static func rows(_ entries: [DetailEntry]) -> [Row] {
        var seen: [String: Int] = [:]
        return entries.enumerated().map { i, e in
            let key = e.uri ?? "missing|\(e.title)|\(e.artist ?? "")"
            let n = seen[key, default: 0]
            seen[key] = n + 1
            return Row(id: "\(n)|\(key)", position: i, entry: e)
        }
    }

    var body: some View {
        GeometryReader { geo in
            if spread, let split = Midline.split(geo, direction: direction, least: MidlineColumns.narrowest) {
                MidlineColumns(split: split, gap: 32, inset: 20, widest: [420, 620]) {
                    ScrollView {
                        VStack(spacing: 22) {
                            PlaylistMosaic(side: min(420, split - 36, max(140, geo.size.height - 190)))
                            PlaylistKeys()
                        }
                        .padding(.vertical, 20)
                        .padding(.horizontal, 3)
                        .frame(maxWidth: .infinity)
                    }
                    entries(coverSide: nil)
                }
            } else {
                let coverShare = geo.size.height < 620 ? 0.34 : 0.43
                let side = max(1, min(340, geo.size.width - 52, max(140, geo.size.height * coverShare)))
                entries(coverSide: side)
            }
        }
    }

    private func entries(coverSide: CGFloat?) -> some View {
        let playlists = model.playlists
        let detail = playlists.detail
        let term = filter.trimmingCharacters(in: .whitespaces)
        let all = detail.map { Self.rows($0.entries) } ?? []
        let rows = term.isEmpty ? all : all.filter { r in
            "\(r.entry.title) \(r.entry.artist ?? "") \(r.entry.album ?? "")".localizedStandardContains(term)
        }
        let movable = detail?.smart == nil && term.isEmpty
        return List {
            VStack(alignment: .leading, spacing: 18) {
                if let coverSide {
                    PlaylistMosaic(side: coverSide)
                        .frame(maxWidth: .infinity)
                } else {
                    Button {
                        playlists.openId = nil
                    } label: {
                        Label(s.t("lib.back"), systemImage: "chevron.backward")
                            .font(BrandType.label)
                            .foregroundStyle(Palette.mist)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                PlaylistHead()
                if coverSide != nil { PlaylistKeys() }
            }
            .frame(maxWidth: 580, alignment: .leading)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 16, trailing: 20))
            if playlists.hasMessages {
                PlaylistMessages()
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if let undo = playlists.undo, undo.id == detail?.id {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(s.t("pl.removed", ["title": undo.entry.title]))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.on)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(s.t("pl.undo")) { playlists.putBack() }
                        .font(BrandType.labelLarge)
                        .tint(Palette.on)
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, 14)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if let detail {
                if detail.entries.isEmpty {
                    Text(s.t(detail.smart != nil ? "sp.empty" : "pl.empty"))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else if rows.isEmpty {
                    Text(s.t("lib.nothingFor", ["q": term]))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            ForEach(rows) { row in
                PlaylistRow(row: row, count: all.count, smart: detail?.smart != nil, movable: movable)
            }
            .onMove(perform: movable ? { from, to in playlists.move(from: from, to: to) } : nil)
            .onDelete(perform: detail?.smart == nil && term.isEmpty ? { at in if let i = at.first { playlists.remove(at: i) } } : nil)
        }
        .listStyle(.plain)
        #if os(iOS)
        // Edit: each entry's handle to move it and its sign to take it out (a long press is the
        // entry's menu).
        .environment(\.editMode, .constant(playlists.editing && movable ? .active : .inactive))
        #endif
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .environment(\.defaultMinListRowHeight, 52)
    }
}

/// The page's head: the name (or the field it is typed over in), the facts, and the keys.
private struct PlaylistHead: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @FocusState private var naming: Bool

    var body: some View {
        @Bindable var playlists = model.playlists
        let detail = playlists.detail
        let name = detail?.name ?? playlists.lists.first { $0.id == playlists.openId }?.name ?? ""
        VStack(alignment: .leading, spacing: 10) {
            if playlists.renaming {
                TextField(s.t("pl.name"), text: $playlists.newName)
                    .font(Look.font(.displaySemibold, 36, .largeTitle))
                    .textFieldStyle(.roundedBorder)
                    .focused($naming)
                    .submitLabel(.done)
                    .onSubmit { playlists.rename() }
                    .onAppear { naming = true }
                    .onChange(of: naming) { _, now in
                        // Left (another field, the keyboard put away): saved as typed.
                        if !now && playlists.renaming { playlists.rename() }
                    }
                    .accessibilityLabel(s.t("pl.name"))
            } else {
                Button {
                    playlists.newName = name
                    playlists.renaming = true
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if detail?.smart != nil {
                            Image(systemName: "sparkles")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(Palette.mist)
                                .accessibilityLabel(s.t("sp.title"))
                        }
                        Text(name)
                            .font(Look.font(.displaySemibold, 36, .largeTitle))
                            .foregroundStyle(Palette.on)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
                .accessibilityHint(s.t("pl.rename"))
                .help(s.t("pl.rename"))
            }
            if let detail {
                Text(s.list(
                    s.tn("lib.nTracks", Double(detail.entries.count)),
                    detail.duration > 0 ? s.longDuration(detail.duration) : nil,
                    detail.missing > 0 ? s.t("pl.unavailable", ["n": s.num(detail.missing)]) : nil
                ))
                .font(BrandType.small)
                .foregroundStyle(Palette.mist)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PlaylistMosaic: View {
    let side: CGFloat
    @Environment(AppModel.self) private var model

    private var albums: [Album] {
        let library = model.library
        var result: [Album] = []
        var seen = Set<String>()
        for entry in model.playlists.detail?.entries ?? [] {
            guard let path = entry.uri, let track = library.track(path),
                  let album = library.album(track.albumId), album.hasCover, seen.insert(album.id).inserted
            else { continue }
            result.append(album)
            if result.count == 4 { break }
        }
        return result
    }

    var body: some View {
        let albums = albums
        let smart = model.playlists.detail?.smart != nil
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Group {
            if albums.count > 1 {
                let half = side / 2
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(half), spacing: 0), count: 2), spacing: 0) {
                    ForEach(albums) { album in
                        AlbumCover(album: album, side: half, corner: 0)
                    }
                    ForEach(albums.count..<4, id: \.self) { _ in
                        Palette.raised.frame(width: half, height: half)
                    }
                }
            } else if let first = albums.first {
                AlbumCover(album: first, side: side, small: false, corner: 0)
            } else {
                ZStack {
                    Palette.raised
                    Image(systemName: smart ? "sparkles" : "music.note.list")
                        .font(.system(size: side * 0.22, weight: .light))
                        .foregroundStyle(Palette.mist)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.08), lineWidth: 1) }
        .shadow(color: .black.opacity(0.5), radius: 20, y: 12)
        .accessibilityHidden(true)
    }


}

/// Play, Shuffle, Add to queue; Export, Edit rules, Delete.
private struct PlaylistKeys: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    /// Delete asks in a dialog: the menu closes on the first press.
    @State private var askDelete = false

    var body: some View {
        let playlists = model.playlists
        let detail = playlists.detail
        let playable = detail?.anyPlayable ?? false
        return LibraryDetailKeys(play: { playlists.play() }, shuffle: { playlists.shuffle() }, canPlay: playable) {
            Button { playlists.enqueue() } label: { Label(s.t("lib.enqueue"), systemImage: "text.append") }
                .disabled(!playable)
            ExportMenu(enabled: !(detail?.entries.isEmpty ?? true))
            if detail?.smart != nil {
                Button { playlists.editSmart(defaultName: s.t("sp.defaultName")) } label: {
                    Label(s.t("sp.edit"), systemImage: "slider.horizontal.3")
                }
            } else if !(detail?.entries.isEmpty ?? true) {
                #if os(iOS)
                Button { playlists.editing.toggle() } label: {
                    Label(s.t(playlists.editing ? "pl.editDone" : "pl.edit"), systemImage: "pencil")
                }
                #endif
            }
            Button {
                playlists.newName = detail?.name ?? ""
                playlists.renaming = true
            } label: {
                Label(s.t("pl.rename"), systemImage: "pencil.line")
            }
            Divider()
            Button(role: .destructive) { askDelete = true } label: {
                Label(s.t("pl.delete"), systemImage: "trash")
            }
        }
        .confirmationDialog(s.t("pl.deleteConfirm"), isPresented: $askDelete, titleVisibility: .visible) {
            Button(s.t("pl.delete"), role: .destructive) { playlists.deleteNow() }
        }
    }
}

/// Export: each format to a file (the Mac's save panel; on the iPhone, as the web UI's, into the
/// app's folder in Files, "Saved to Files → BitSpring: …"), and on the iPhone the file to share.
private struct ExportMenu: View {
    let enabled: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let playlists = model.playlists
        Menu {
            ForEach(PlaylistFormat.allCases, id: \.self) { f in
                Button {
                    #if os(macOS)
                    playlists.exporting = f
                    #else
                    Task { await playlists.exportToFiles(f) }
                    #endif
                } label: {
                    Text(f.rawValue.uppercased())
                    Text(s.t("pl.fmt.\(f.rawValue)"))
                }
            }
            #if os(iOS)
            ShareLink(item: PlaylistShared(playlists: playlists, format: .m3u8), preview: SharePreview(playlists.exportName(.m3u8))) {
                Label(s.t("native.share"), systemImage: "square.and.arrow.up")
            }
            #endif
        } label: {
            Label(s.t("pl.export"), systemImage: "square.and.arrow.up")
                .frame(minHeight: 32)
        }
        .disabled(!enabled)
        .help(s.t("pl.export"))
    }
}

/// A streaming service's name as it writes it (api.ts's SERVICE_NAME).
func serviceName(_ service: String) -> String {
    ["qobuz": "Qobuz", "tidal": "TIDAL"][service] ?? service
}

#if os(iOS)
/// The open playlist as a file to share: written by the core when the share sheet asks for it,
/// into the app's temporary folder.
struct PlaylistShared: Transferable {
    let playlists: PlaylistStore
    let format: PlaylistFormat

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .m3uPlaylist) { item in
            let folder = FileManager.default.temporaryDirectory.appending(path: "Shared playlists", directoryHint: .isDirectory)
            let url = try await item.playlists.exportFile(item.format, into: folder)
            return SentTransferredFile(url)
        }
    }
}
#endif

/// An entry of the page: its album's cover where the library has it, the title, whose and from
/// which album; its length, or that it can't play. The one playing in the signal's colour.
private struct PlaylistRow: View {
    let row: PlaylistPage.Row
    let count: Int
    let smart: Bool
    let movable: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live

    var body: some View {
        let e = row.entry
        let playlists = model.playlists
        let library = model.library
        let current = e.uri != nil && model.store.now?.path == e.uri
        let track = e.uri.flatMap(library.track)
        let album = track.flatMap { library.album($0.albumId) }
        let fav = e.uri.map { library.marks.isFavorite($0) } ?? false
        PlaylistEntryPlay(available: e.available, play: { playlists.play(from: row.position) }) {
            HStack(spacing: 12) {
                ZStack {
                    if let album {
                        AlbumCover(album: album, side: 46, corner: 8)
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Palette.raised)
                            .frame(width: 46, height: 46)
                        Image(systemName: "music.note")
                            .font(.system(size: 16))
                            .foregroundStyle(Palette.mistDim)
                    }
                    if current {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Palette.ink.opacity(0.6))
                            .frame(width: 46, height: 46)
                        Image(systemName: model.store.playing ? "waveform" : "pause.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(live.text)
                    }
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.title)
                        .font(BrandType.bodyLarge)
                        .foregroundStyle(current ? live.text : e.available ? Palette.on : Palette.mistDim)
                        .lineLimit(1)
                    if !e.byline.isEmpty {
                        Text(e.byline)
                            .font(BrandType.small)
                            .foregroundStyle(e.available ? Palette.mist : Palette.mistDim)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !e.available {
                    // A streaming track (the Apple builds have no streaming yet): its service, as
                    // the web UI names it; anything else wasn't found.
                    Text(serviceOf(e.uri).map { serviceName($0) } ?? s.t("pl.missing"))
                        .font(BrandType.caption)
                        .foregroundStyle(Palette.mistDim)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(Capsule().stroke(Palette.outline, lineWidth: 0.5))
                } else if let d = e.duration, d > 0 {
                    Text(Format.clock(d))
                        .font(BrandType.figures)
                        .foregroundStyle(Palette.mist)
                }
            }
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Look.rule).frame(height: 1).allowsHitTesting(false)
        }
        .listRowBackground(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(current ? Palette.current : .clear)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
        )
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 12))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(s.list(e.title, e.artist, e.album))
        .accessibilityValue(s.list(
            current ? s.t(model.store.playing ? "common.playing" : "common.pause") : nil,
            e.available ? e.duration.map(Format.clock) : s.t("pl.missing")
        ))
        .accessibilityHint(e.available ? s.t("track.play", ["title": e.title]) : "")
        .accessibilityActions {
            if movable {
                if row.position > 0 {
                    Button(s.t("pl.up")) { playlists.move(from: [row.position], to: row.position - 1) }
                }
                if row.position < count - 1 {
                    Button(s.t("pl.down")) { playlists.move(from: [row.position], to: row.position + 2) }
                }
            }
            if !smart {
                Button(s.t("pl.removeEntry", ["title": e.title])) { playlists.remove(at: row.position) }
            }
        }
        .swipeActions(edge: .leading) {
            if let uri = e.uri, markable(uri) {
                Button { library.marks.setFavorite(uri, !fav) } label: {
                    Label(s.t(fav ? "swipe.unfav" : "swipe.fav"), systemImage: fav ? "heart.slash" : "heart")
                }
                .tint(Palette.slate)
            }
        }
        .swipeActions(edge: .trailing) {
            if !smart {
                // The sign alone (the whole sentence doesn't fit a swipe action); said in full to
                // VoiceOver.
                Button(role: .destructive) { playlists.remove(at: row.position) } label: {
                    Label(s.t("pl.removeShort"), systemImage: "minus.circle")
                }
                .tint(Palette.alarm)
                .accessibilityLabel(s.t("pl.removeEntry", ["title": e.title]))
            }
        }
        .contextMenu { PlaylistEntryActions(row: row, smart: smart) }
    }
}

private struct PlaylistEntryPlay<Label: View>: View {
    let available: Bool
    let play: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: play) { label }
            .buttonStyle(.plain)
            .disabled(!available)
    }
}

/// What can be done with an entry: play it, queue it, add it to a playlist, its heart, its tags,
/// its album; take it out (not of a smart playlist).
struct PlaylistEntryActions: View {
    let row: PlaylistPage.Row
    let smart: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let e = row.entry
        let playlists = model.playlists
        let library = model.library
        let track = e.uri.flatMap(library.track)
        let album = track.flatMap { library.album($0.albumId) }
        let fav = e.uri.map { library.marks.isFavorite($0) } ?? false
        if e.available {
            Button { playlists.play(from: row.position) } label: { Label(s.t("common.play"), systemImage: "play.fill") }
            if let uri = e.uri {
                Button {
                    model.store.remember(labels: [uri: e.title])
                    model.store.enqueue([uri])
                } label: { Label(s.t("lib.enqueue"), systemImage: "text.append") }
            }
        }
        if let uri = e.uri {
            Button {
                playlists.pick([e.entry], title: e.title, subtitle: e.artist)
            } label: { Label(s.t("pl.add"), systemImage: "text.badge.plus") }
            if markable(uri) {
                Button { library.marks.setFavorite(uri, !fav) } label: {
                    Label(s.t(fav ? "fav.remove" : "fav.add"), systemImage: fav ? "heart.slash" : "heart")
                }
                RatingMenu(path: uri)
            }
        }
        if let track {
            Button { model.editTags([track]) } label: { Label(s.t("tags.edit"), systemImage: "tag") }
            if let album {
                Button {
                    library.view = .albums
                    library.open(album)
                } label: { Label(s.t("mini.openAlbum"), systemImage: "square.stack") }
            }
            OpenArtistButton(artist: track.artist, albumArtist: album?.artist)
        }
        if !smart {
            Divider()
            Button(role: .destructive) { playlists.remove(at: row.position) } label: {
                Label(s.t("pl.removeEntry", ["title": e.title]), systemImage: "minus.circle")
            }
        }
    }
}
