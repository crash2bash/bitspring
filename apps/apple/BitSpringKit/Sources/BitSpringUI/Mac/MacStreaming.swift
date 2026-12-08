#if os(macOS)
import BitSpringModel
import SwiftUI

struct MacStreaming: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    private var stream: StreamingStore { model.streaming }

    var body: some View {
        GeometryReader { geo in
            let width = max(0, min(1500, geo.size.width - 80))
            VStack(alignment: .leading, spacing: 16) {
                toolbar
                content(width: width)
            }
            .frame(width: width)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 20)
        }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                selectors
                if stream.signedIn {
                    Spacer(minLength: 0)
                    accountControls
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) { selectors }
                if stream.signedIn {
                    // On a line of its own the search starts at the left, as the library's does;
                    // the quality and account keys stay at the right.
                    HStack(spacing: 12) {
                        search
                        Spacer(minLength: 0)
                        accountKeys
                    }
                }
            }
        }
        .disabled(stream.signingIn)
    }

    @ViewBuilder private var selectors: some View {
        GlassPills(
            items: streamingServices.map { ($0, serviceName($0)) },
            selection: stream.service, label: s.t("stream.service")
        ) { service in stream.pickService(service) }
        if stream.signedIn {
            GlassPills(
                items: StreamTab.allCases.map { ($0, s.t($0.labelKey)) },
                selection: stream.tab, label: s.t("stream.section"),
                again: { stream.pickTab($0) }
            ) { tab in stream.pickTab(tab) }
        }
    }

    private var accountControls: some View {
        HStack(spacing: 12) {
            search
            accountKeys
        }
    }

    @ViewBuilder private var search: some View {
        if stream.tab == .search {
            MacStreamSearch(stream: stream)
                .frame(minWidth: 130, idealWidth: 210, maxWidth: 260)
        }
    }

    private var accountKeys: some View {
        HStack(spacing: 12) {
            GlassMenuKey {
                ForEach(streamQualities, id: \.self) { quality in
                    Button {
                        stream.setQuality(quality)
                    } label: {
                        if stream.status?.quality == quality {
                            Label(s.t("stream.q.\(quality)"), systemImage: "checkmark")
                        } else {
                            Text(s.t("stream.q.\(quality)"))
                        }
                    }
                }
            } label: {
                Text(s.t("stream.q.\(stream.status?.quality ?? "max")"))
                    .font(Web.font(.medium, 13))
                    .foregroundStyle(Web.porcelain)
            }
            .accessibilityLabel(s.t("stream.quality"))
            .accessibilityValue(s.t("stream.q.\(stream.status?.quality ?? "max")"))

            GlassMenuKey {
                Button(s.t("stream.signOut")) { stream.signOut() }
            } label: {
                Label(stream.account?.user ?? serviceName(stream.service), systemImage: "person.crop.circle")
                    .font(Web.font(.medium, 13))
                    .foregroundStyle(Web.porcelain)
                    .lineLimit(1)
                    .frame(maxWidth: 160)
            }
        }
    }

    private func content(width: CGFloat) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Color.clear.frame(height: 0).id("stream-top")
                    messages
                    if !stream.signedIn {
                        signIn
                    } else if let page = stream.open {
                        MacStreamPage(page: page, width: width, scroll: scroll)
                    } else {
                        catalogue(width: width, scroll: scroll)
                    }
                    if stream.loading || stream.importing {
                        ProgressView(s.t("stream.loading"))
                            .controlSize(.small)
                    }
                }
                .frame(width: width, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .contentMargins(.bottom, macFootRoom, for: .scrollContent)
            .scrollerInMargin()
            .macPageFade()
            .onChange(of: model.streamingHome) { scroll.scrollTo("stream-top", anchor: .top) }
            .onChange(of: stream.open) { scroll.scrollTo("stream-top", anchor: .top) }
            .onChange(of: stream.service) { scroll.scrollTo("stream-top", anchor: .top) }
            .onChange(of: stream.tab) { scroll.scrollTo("stream-top", anchor: .top) }
        }
    }

    @ViewBuilder private var messages: some View {
        if let error = stream.error {
            HStack(spacing: 12) {
                Text(s.errorText(error))
                    .font(Web.font(.regular, 14))
                    .foregroundStyle(Web.alarm)
                if stream.signedIn, error.code == "signInExpired" {
                    Button(s.t("stream.signIn", ["service": serviceName(stream.service)])) { stream.signIn() }
                        .disabled(stream.signingIn)
                }
            }
        }
        if let note = stream.note {
            HStack(spacing: 12) {
                Text(s.tn("stream.savedCopy", Double(note.total), ["name": note.name]))
                    .font(Web.font(.regular, 14))
                GlassKey(height: 30, action: { stream.note = nil }) {
                    Text(s.t("pl.hide")).font(Web.font(.medium, 13)).foregroundStyle(Web.porcelain)
                }
            }
        }
        if let note = stream.account?.note {
            Text(s.t("stream.note.\(note)"))
                .font(Web.font(.regular, 14))
                .foregroundStyle(Web.alarm)
        }
    }

    private var signIn: some View {
        let service = serviceName(stream.service)
        return VStack(alignment: .leading, spacing: 14) {
            Text(service)
                .font(Web.font(.displaySemibold, 36))
                .foregroundStyle(Web.porcelain)
                .accessibilityAddTraits(.isHeader)
            Text(s.sentences(
                s.t("stream.signinText", ["service": service]),
                s.t(stream.service == "qobuz" ? "stream.needPlanQobuz" : "stream.needPlan")
            ))
            .font(Web.font(.regular, 16))
            Text(s.t(stream.service == "qobuz" ? "stream.unofficialWeb" : "stream.unofficialAndroid", ["service": service]))
                .font(Web.font(.regular, 13))
            GlassKey(height: 40, action: { stream.signIn() }) {
                Text(stream.signingIn ? s.t("stream.waiting") : s.t("stream.signIn", ["service": service]))
                    .font(Web.font(.medium, 14))
                    .foregroundStyle(Web.porcelain)
            }
            .disabled(stream.signingIn)
        }
        .foregroundStyle(Web.mist)
        .frame(maxWidth: 560, alignment: .leading)
        .padding(.vertical, 38)
    }

    @ViewBuilder private func catalogue(width: CGFloat, scroll: ScrollViewProxy) -> some View {
        let service = ["service": serviceName(stream.service)]
        switch stream.tab {
        case .search:
            if let results = stream.results {
                if !results.albums.isEmpty {
                    heading("lib.albums")
                    shelf(results.albums, width: width)
                }
                if !results.tracks.isEmpty {
                    heading("lib.tracks")
                    MacStreamTracks(tracks: results.tracks, cells: [.title, .artist, .album, .time, .format], width: width, scroll: scroll)
                }
                if results.albums.isEmpty && results.tracks.isEmpty { hint(s.t("lib.nothing")) }
            } else if !stream.loading && stream.error == nil {
                hint(s.t("stream.searchHint", service))
            }
        case .favorites:
            if let albums = stream.favorites {
                if albums.isEmpty { hint(s.t("stream.noFavorites", service)) }
                else { shelf(albums, width: width) }
            }
        case .playlists:
            if let lists = stream.lists {
                if lists.isEmpty {
                    hint(s.t("stream.noPlaylists", service))
                } else {
                    tileGrid(lists, width: width) { list, side in
                        MacStreamTile(title: list.name, subtitle: s.tn("lib.nTracks", Double(list.trackCount)), cover: list.cover, side: side) {
                            stream.openPlaylist(list)
                        }
                    }
                }
            }
        }
    }

    private func shelf(_ albums: [SAlbum], width: CGFloat) -> some View {
        tileGrid(albums, width: width) { album, side in
            MacStreamTile(title: album.title, subtitle: album.artist, cover: album.cover, side: side) {
                stream.openAlbum(album)
            }
        }
    }

    private func tileGrid<Item: Identifiable, Tile: View>(
        _ items: [Item], width: CGFloat, @ViewBuilder tile: @escaping (Item, CGFloat) -> Tile
    ) -> some View {
        let gap: CGFloat = 22
        let count = max(1, Int((width + gap) / (154 + gap)))
        let side = max(1, (width - CGFloat(count - 1) * gap) / CGFloat(count))
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: gap, alignment: .top), count: count), alignment: .leading, spacing: 26) {
            ForEach(items) { item in tile(item, side) }
        }
    }

    private func heading(_ key: String) -> some View {
        Text(s.t(key))
            .font(Web.font(.displaySemibold, 23))
            .foregroundStyle(Web.porcelain)
            .accessibilityAddTraits(.isHeader)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(Web.font(.regular, 15))
            .foregroundStyle(Web.mist)
    }
}

private struct MacStreamSearch: View {
    @Bindable var stream: StreamingStore
    @Environment(\.strings) private var s

    var body: some View {
        let label = s.t("stream.searchIn", ["service": serviceName(stream.service)])
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            TextField(label, text: $stream.query)
                .textFieldStyle(.plain)
                .onSubmit { stream.search() }
        }
        .font(Web.font(.regular, 13.5))
        .foregroundStyle(Web.porcelain)
        .padding(.horizontal, 13)
        .frame(height: 34)
        .glassSurface(Capsule(), interactive: true)
    }
}

private struct MacStreamTile: View {
    let title: String
    let subtitle: String
    let cover: String?
    let side: CGFloat
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                MacStreamArt(address: cover, title: title, side: side)
                    .padding(.bottom, 5)
                Text(title)
                    .font(Web.font(.semibold, 14.5))
                    .foregroundStyle(Web.porcelain)
                Text(subtitle)
                    .font(Web.font(.regular, 13.5))
                    .foregroundStyle(Web.mist)
            }
            .lineLimit(1)
            .frame(width: side, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MacKeyStyle())
        .help(title)
    }
}

private struct MacStreamArt: View {
    let address: String?
    let title: String
    let side: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var scale
    @State private var loaded: CGImage?
    @State private var loadedKey: String?

    var body: some View {
        let url = address.flatMap { URL(string: $0) }
        let pixels = CoverCache.pixels(side, scale: scale)
        let key = url.map { "\(CoverCache.remoteKey($0))/\(pixels)" }
        let image = url.flatMap { model.covers.cached(CoverCache.remoteKey($0), pixels: pixels) }
            ?? (loadedKey == key ? loaded : nil)
        Web.slate700
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    Text(String(title.prefix(1)))
                        .font(Web.font(.displaySemibold, max(14, side * 0.3)))
                        .foregroundStyle(Web.mockMistDim)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
            .task(id: key) {
                guard let url, image == nil else { return }
                let picture = await model.covers.loadRemote(url, pixels: pixels, allowDemoFile: model.demo != nil)
                guard !Task.isCancelled, let picture else { return }
                loaded = picture
                loadedKey = key
            }
    }
}

private struct MacStreamPage: View {
    let page: StreamPage
    let width: CGFloat
    let scroll: ScrollViewProxy
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    private var stream: StreamingStore { model.streaming }

    var body: some View {
        let side = min(320, width * 0.34)
        let split: CGFloat = 32
        let playable = page.tracks.contains(where: \.streamable)
        return HStack(alignment: .top, spacing: split) {
            VStack(spacing: 18) {
                MacStreamArt(address: cover, title: title, side: side)
                    .accessibilityElement()
                    .accessibilityLabel(s.t("common.cover", ["album": title]))
                    .accessibilityAddTraits(.isImage)
                    .accessibilityHidden(cover == nil)
                HStack(spacing: 8) {
                    PlayCapsule(grows: true) {
                        if let first = page.tracks.firstIndex(where: \.streamable) {
                            stream.play(page.tracks, from: first)
                        }
                    }
                    .disabled(!playable)
                    GlassMenuKey {
                        Button(s.t("common.shuffle")) { stream.shuffle(page.tracks) }.disabled(!playable)
                        Button(s.t("lib.enqueue")) { stream.enqueue(page.tracks) }.disabled(!playable)
                        if case .playlist(let list, _) = page {
                            Button(s.t("stream.saveToMine")) {
                                stream.importPlaylist(list) { Task { await model.playlists.refresh() } }
                            }
                            .disabled(stream.importing)
                            .help(s.t("stream.saveToMineTitle"))
                        } else {
                            Button(s.t("pl.add")) { model.playlists.pick(page.tracks.map(\.entry), title: title) }
                                .disabled(page.tracks.isEmpty)
                        }
                    } label: {
                        Image(systemName: "ellipsis").foregroundStyle(Web.porcelain)
                    }
                    .accessibilityLabel(s.t("native.more"))
                }
                .glassTogether(spacing: 8)
            }
            .frame(width: side)

            VStack(alignment: .leading, spacing: 9) {
                BackCrumb(title: serviceName(stream.service)) { stream.back() }
                Text(title)
                    .font(Web.font(.displaySemibold, 36))
                    .foregroundStyle(Web.porcelain)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(Web.font(.medium, 17)).foregroundStyle(Web.mist)
                }
                Text(facts)
                    .font(Web.font(.regular, 13.5))
                    .foregroundStyle(Web.mockMistDim)
                if page.tracks.isEmpty {
                    Text(s.t("lib.nothing")).foregroundStyle(Web.mist).padding(.top, 12)
                } else {
                    MacStreamTracks(tracks: page.tracks, cells: columns, width: width - side - split, scroll: scroll)
                        .padding(.top, 12)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onExitCommand { stream.back() }
    }

    private var title: String {
        switch page {
        case .album(let album, _): album.title
        case .playlist(let list, _): list.name
        }
    }

    private var cover: String? {
        switch page {
        case .album(let album, _): album.cover
        case .playlist(let list, _): list.cover
        }
    }

    private var subtitle: String? {
        switch page {
        case .album(let album, _): album.artist
        case .playlist(let list, _): list.owner
        }
    }

    private var facts: String {
        let count = s.tn("lib.nTracks", Double(page.tracks.count))
        guard case .album(let album, _) = page else { return count }
        let length = album.duration > 0 ? s.longDuration(album.duration) : nil
        let resolution = album.rate.map { s.resolution(album.bits, $0) }
        return s.list(album.year, album.genre, count, length, resolution)
    }

    private var columns: [TrackCell] {
        switch page {
        case .album: [.number, .title, .time, .format]
        case .playlist: [.number, .title, .artist, .album, .time]
        }
    }
}

private struct MacStreamTracks: View {
    let tracks: [STrack]
    let cells: [TrackCell]
    let width: CGFloat
    let scroll: ScrollViewProxy
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var selected: String?
    @FocusState private var focused: Bool

    var body: some View {
        let cols = TrackCols(cells, width: max(0, width))
        let rows = Self.rows(tracks)
        let now = model.store.now?.path
        VStack(alignment: .leading, spacing: 0) {
            MacTableHeader(cols: cols)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    MacTrackRow(
                        track: row.track.asLibTrack, cols: cols, current: row.track.uri == now,
                        selected: selected == row.id, focused: focused, rule: row.index > 0
                    ) { play(row) }
                    .opacity(row.track.streamable ? 1 : 0.6)
                    .onTapGesture(count: 2) { play(row) }
                    .simultaneousGesture(TapGesture().onEnded {
                        selected = row.id
                        focused = true
                    })
                    .contextMenu {
                        Button(s.t("common.play")) { play(row) }.disabled(!row.track.streamable)
                        Button(s.t("lib.enqueue")) { model.streaming.enqueue([row.track]) }.disabled(!row.track.streamable)
                        Button(s.t("pl.add")) { model.playlists.pick([row.track.entry], title: row.track.title) }
                    }
                    .id(row.id)
                }
            }
            .modifier(RowKeys(ids: rows.map(\.id), selected: $selected, focus: $focused, scroller: scroll) { id in
                if let row = rows.first(where: { $0.id == id }) { play(row) }
            })
        }
        .onChange(of: tracks) { selected = nil }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(s.t("lib.tracks"))
    }

    private func play(_ row: Row) {
        guard row.track.streamable else { return }
        model.streaming.play(tracks, from: row.index)
    }

    private struct Row: Identifiable {
        let id: String
        let index: Int
        let track: STrack
    }

    private static func rows(_ tracks: [STrack]) -> [Row] {
        var occurrences: [String: Int] = [:]
        return tracks.enumerated().map { index, track in
            let occurrence = occurrences[track.uri, default: 0]
            occurrences[track.uri] = occurrence + 1
            return Row(id: "\(track.uri)#\(occurrence)", index: index, track: track)
        }
    }
}
#endif
