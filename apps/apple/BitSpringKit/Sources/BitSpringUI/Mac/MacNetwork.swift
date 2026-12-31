#if os(macOS)
import BitSpringModel
import SwiftUI

/// The Network section on the Mac (docs/network-sources.md), in the Streaming page's frame: the
/// media servers and computers with shared folders on the network as the folders' rows (a click
/// opens one; a saved one's menu forgets it), Search again and Add a computer at the top. A
/// server open has a line with the way back and the path (each step a click back), Play all,
/// Shuffle and the menu; then its folders as rows and its tracks as a table (a double click or
/// Return plays the folder's tracks from that one). Escape and ⌘[ go back a step; ⌘R lists the
/// open folder again. Every list keeps its place: going up lands where the folder below was
/// opened from.
struct MacNetwork: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let network = model.network
        GeometryReader { geo in
            let width = max(0, min(1500, geo.size.width - 80))
            VStack(alignment: .leading, spacing: 16) {
                if let place = network.place {
                    MacNetFolder(place: place)
                        .transition(.opacity)
                } else {
                    MacNetServers()
                        .transition(.opacity)
                }
            }
            .frame(width: width)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 20)
            .animation(Motion.content, value: network.place == nil)
        }
        .task { await network.open().value }
    }
}

/// The list of servers: what the section is, the keys, the servers, the search's state.
private struct MacNetServers: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    private static let top = "net.top"

    var body: some View {
        let network = model.network
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text(s.t("native.netIntro"))
                    .font(Web.font(.regular, 14))
                    .foregroundStyle(Web.mist)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 620, alignment: .leading)
                Spacer(minLength: 12)
                HStack(spacing: 10) {
                    GlassKey(action: { network.discover() }) {
                        HStack(spacing: 7) {
                            if network.searching {
                                ProgressView().controlSize(.small)
                            }
                            Text(s.t("net.searchAgain"))
                        }
                        .font(Web.font(.medium, 14))
                        .foregroundStyle(Web.porcelain)
                    }
                    .disabled(network.searching)
                    GlassKey(action: { network.addComputer() }) {
                        Text(s.t("net.add"))
                            .font(Web.font(.medium, 14))
                            .foregroundStyle(Web.porcelain)
                    }
                }
                .glassTogether(spacing: 10)
            }
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 0).id(Self.top)
                        if !network.pins.isEmpty {
                            heading(s.t("net.pinned"))
                            ForEach(Array(network.pins.enumerated()), id: \.element.id) { i, pin in
                                MacNetPinRow(pin: pin, first: i == 0)
                            }
                            heading(s.t("net.servers")).padding(.top, 22)
                        }
                        ForEach(Array(network.servers.enumerated()), id: \.element.id) { i, server in
                            MacNetServerRow(server: server, first: i == 0)
                        }
                        if network.searching {
                            Text(s.t("net.searching"))
                                .font(Web.font(.regular, 14))
                                .foregroundStyle(Web.mockMistDim)
                                .padding(.vertical, 16)
                                .padding(.leading, 10)
                        } else if network.searched && network.servers.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(s.t("net.none"))
                                    .font(Web.font(.regular, 15))
                                    .foregroundStyle(Web.porcelain)
                                Text(s.t("net.noneHint"))
                                    .font(Web.font(.regular, 14))
                                    .foregroundStyle(Web.mist)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 620, alignment: .leading)
                            .padding(.vertical, 16)
                            .padding(.leading, 10)
                        }
                    }
                    .scrollTargetLayout()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentMargins(.bottom, macFootRoom, for: .scrollContent)
                .softTopEdge()
                .scrollerInMargin()
                .keepsPlace(NetworkStore.serversPlace, in: network)
                .animation(Motion.content, value: network.servers)
                .animation(Motion.content, value: network.pins)
                .onChange(of: model.networkHome) {
                    withAnimation(Motion.content) { scroller.scrollTo(Self.top, anchor: .top) }
                }
            }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(Web.font(.displaySemibold, 15))
            .foregroundStyle(Web.mist)
            .padding(.leading, 10)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A folder pinned, as the servers' rows: a pin in brass, its name, the server and the folders it
/// is in (the server away: dimmed). A click opens it; its menu unpins it.
private struct MacNetPinRow: View {
    let pin: NetPin
    let first: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let network = model.network
        Button { withAnimation(Motion.content) { network.open(pin) } } label: {
            Hovering { over in
                HStack(spacing: 14) {
                    Image(systemName: "pin")
                        .font(.system(size: 15))
                        .foregroundStyle(Web.brass)
                        .frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: 7, style: .circular).fill(Web.glassQuiet))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pin.title)
                            .font(Web.font(.regular, 15))
                            .foregroundStyle(Web.porcelain)
                        Text(pin.place)
                            .font(Web.font(.regular, 13))
                            .foregroundStyle(Web.mockMistDim)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    SVGIcon(layers: WebIcon.Mock.chevronRight, box: CGSize(width: 16, height: 16), width: 12)
                        .foregroundStyle(over ? Web.mist : Web.mockMistDim)
                }
                .lineLimit(1)
                .opacity(network.online(pin) ? 1 : 0.55)
                .padding(.leading, 10)
                .padding(.trailing, 12)
                .frame(height: 52)
                .background(RoundedRectangle(cornerRadius: 9, style: .circular).fill(Color.white.opacity(over ? 0.035 : 0)))
                .overlay(alignment: .top) {
                    if !first { Rectangle().fill(Web.hairline).frame(height: 1) }
                }
                .contentShape(Rectangle())
                .animation(Motion.hover, value: over)
            }
        }
        .buttonStyle(.plain)
        .help(pin.folder)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(pin.title)
        .accessibilityValue(pin.place)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(s.t("lib.openFolder", ["name": pin.title]))
        .contextMenu {
            Button(s.t("net.unpin")) { network.unpin(pin) }
        }
    }
}

/// A server, as the folders' rows (52 high): its sign on quiet glass, its name, what and where
/// it is (away: dimmed), a chevron.
private struct MacNetServerRow: View {
    let server: NetServer
    let first: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let network = model.network
        Button { network.open(server) } label: {
            Hovering { over in
                HStack(spacing: 14) {
                    Image(systemName: server.symbol)
                        .font(.system(size: 16))
                        .foregroundStyle(Web.brass)
                        .frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: 7, style: .circular).fill(Web.glassQuiet))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.label)
                            .font(Web.font(.regular, 15))
                            .foregroundStyle(Web.porcelain)
                        Text(s.netFacts(server))
                            .font(Web.font(.regular, 13))
                            .foregroundStyle(Web.mockMistDim)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    SVGIcon(layers: WebIcon.Mock.chevronRight, box: CGSize(width: 16, height: 16), width: 12)
                        .foregroundStyle(over ? Web.mist : Web.mockMistDim)
                }
                .lineLimit(1)
                .opacity(server.online ? 1 : 0.55)
                .padding(.leading, 10)
                .padding(.trailing, 12)
                .frame(height: 52)
                .background(RoundedRectangle(cornerRadius: 9, style: .circular).fill(Color.white.opacity(over ? 0.035 : 0)))
                .overlay(alignment: .top) {
                    if !first { Rectangle().fill(Web.hairline).frame(height: 1) }
                }
                .contentShape(Rectangle())
                .animation(Motion.hover, value: over)
            }
        }
        .buttonStyle(.plain)
        .help(server.detail.isEmpty ? server.id : server.detail)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(server.label)
        .accessibilityValue(s.netFacts(server))
        .accessibilityAddTraits(.isButton)
        .contextMenu {
            if server.saved && server.isShare {
                Button(s.t("net.changeSignIn")) { network.signIn(to: server) }
            }
            if server.saved {
                Button(s.t("net.forget"), role: .destructive) { network.forget(server) }
            }
        }
    }
}

/// A server open: the way back and the path, the folder's keys; its folders and tracks.
private struct MacNetFolder: View {
    let place: NetPlace
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var width: CGFloat = 0
    @State private var outer: CGFloat = 0
    @State private var selected: String?
    @FocusState private var focused: Bool

    var body: some View {
        let network = model.network
        // A media server's tracks in the order chosen (its own, unless another is): the one Play
        // all plays.
        let entries = network.entries.map { network.shown($0, order: model.library.textOrder) }
        let folders = entries?.filter(\.isFolder) ?? []
        let tracks = entries?.filter { !$0.isFolder } ?? []
        let rows = rows(of: tracks)
        // Tracks of several albums have their pictures where one album's have their numbers.
        let cols = TrackCols([tracks.ofSeveralAlbums ? .cover : .number, .title, .artist, .album, .format, .time], width: width > 0 ? width : outer)
        let now = model.store.now?.path
        VStack(alignment: .leading, spacing: 14) {
            bar(entries: entries, playable: !tracks.isEmpty)
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let entries {
                            if entries.isEmpty { note(s.t("net.empty")) }
                        } else if let error = network.error {
                            note(s.errorText(error), color: Web.alarm)
                            HStack(spacing: 10) {
                                if error.code == "networkLogin" {
                                    MacPrimaryKey(label: s.t("net.signInTitle", ["server": place.server.label]), height: 34) {
                                        network.signIn(to: place.server)
                                    }
                                }
                                GlassKey(action: { network.reload() }) {
                                    Text(s.t("lyrics.retry")).font(Web.font(.medium, 14)).foregroundStyle(Web.porcelain)
                                }
                            }
                            .padding(.leading, 10)
                        } else {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text(s.t("stream.loading"))
                            }
                            .font(Web.font(.regular, 14))
                            .foregroundStyle(Web.mockMistDim)
                            .padding(.vertical, 16)
                            .padding(.leading, 10)
                        }
                        ForEach(Array(folders.enumerated()), id: \.element.id) { i, f in
                            MacNetFolderRow(entry: f, first: i == 0)
                        }
                        if !tracks.isEmpty {
                            // (Named: under a header without an id the system doesn't find its
                            // way back to a track.)
                            MacTableHeader(cols: cols)
                                .padding(.top, folders.isEmpty ? 0 : 22)
                                .id("net.header")
                            ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                                let entry = row.entry
                                let current = entry.id == now
                                let previous = i > 0 ? tracks[i - 1].id : nil
                                let rule = i > 0 && !current && selected != row.id && previous != now && rows[i - 1].id != selected
                                MacTrackRow(track: entry.asLibTrack, cols: cols, current: current, selected: selected == row.id, focused: focused, rule: rule, previous: previous, art: entry.art) {
                                    network.play(tracks, from: i)
                                }
                                .onTapGesture(count: 2) { network.play(tracks, from: i) }
                                .simultaneousGesture(TapGesture().onEnded {
                                    selected = row.id
                                    focused = true
                                })
                                .contextMenu {
                                    Button(s.t("common.play")) { network.play(tracks, from: i) }
                                    Button(s.t("lib.enqueue")) { network.enqueue([entry]) }
                                }
                            }
                        }
                    }
                    .scrollTargetLayout()
                    .frame(width: width > 0 ? width : nil, alignment: .leading)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                .contentMargins(.bottom, macFootRoom, for: .scrollContent)
                .softTopEdge()
                .visibleWidth($width)
                .scrollerInMargin()
                .keepsPlace(place.key, in: network)
                .modifier(RowKeys(ids: rows.map(\.id), selected: $selected, focus: $focused, scroller: scroller) { id in
                    if let i = rows.firstIndex(where: { $0.id == id }) { network.play(tracks, from: i) }
                })
            }
            // A list of its own for each folder.
            .id(place.key)
        }
        .onGeometry({ $0.size.width }) { outer = $0 }
        .onChange(of: place.key) { selected = nil }
        .onExitCommand { withAnimation(Motion.content) { network.back() } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(place.title)
    }

    /// The tracks with their rows' ids: a track's address, and for one listed again (a server's
    /// playlist may hold it twice) its place too.
    private func rows(of tracks: [NetEntry]) -> [(id: String, entry: NetEntry)] {
        var seen = Set<String>()
        return tracks.enumerated().map { i, t in (id: seen.insert(t.id).inserted ? t.id : "\(t.id)\n\(i)", entry: t) }
    }

    /// The way back (to the step above, or the servers), the path, the order of a media
    /// server's tracks, the folder's keys.
    private func bar(entries: [NetEntry]?, playable: Bool) -> some View {
        let network = model.network
        let above = place.steps.count > 1 ? place.steps[place.steps.count - 2].title : s.t("nav.network")
        return HStack(spacing: 12) {
            BackCrumb(title: above) { withAnimation(Motion.content) { network.back() } }
            ViewThatFits(in: .horizontal) {
                crumbs
                ScrollView(.horizontal, showsIndicators: false) { crumbs }
                    .defaultScrollAnchor(.trailing)
                    .id(place.key)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // What a folder holds is kept for the session: this lists it again.
            GlassKey(padding: 11, action: { network.reload() }) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13))
                    .foregroundStyle(Web.porcelain)
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(network.loading)
            .help(keyHint(s.t("common.rescan"), "⌘R"))
            .accessibilityLabel(s.t("common.rescan"))
            if let pinned = network.pinned() {
                let label = s.t(pinned ? "net.unpin" : "net.pin")
                GlassKey(padding: 11, action: { network.togglePin() }) {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .font(.system(size: 13))
                        .foregroundStyle(pinned ? Web.brass : Web.porcelain)
                }
                .help(label)
                .accessibilityLabel(label)
            }
            if playable, let entries {
                if network.sortable(entries) {
                    @Bindable var bound = network
                    FolderSortKey(selection: $bound.sort, choices: FolderSort.network, ownOrder: "lib.trackSort.server")
                }
                HStack(spacing: 10) {
                    PlayCapsule(height: 34, label: s.t("lib.playAll")) { network.playAll(entries) }
                    GlassKey(action: { network.shuffle(entries) }) {
                        Text(s.t("common.shuffle")).font(Web.font(.medium, 14)).foregroundStyle(Web.porcelain)
                    }
                    GlassMenuKey(padding: 10) {
                        Button(s.t("lib.enqueue")) { network.enqueue(entries) }
                    } label: {
                        SVGIcon(layers: WebIcon.Mock.more, box: CGSize(width: 20, height: 20), width: 17)
                            .foregroundStyle(Web.porcelain)
                    }
                    .help(s.t("lib.folderActions"))
                    .accessibilityLabel(s.t("lib.folderActions"))
                }
                .glassTogether(spacing: 10)
            }
        }
        .frame(height: 38)
    }

    private var crumbs: some View {
        let network = model.network
        return HStack(spacing: 6) {
            ForEach(Array(place.steps.enumerated()), id: \.offset) { i, step in
                let last = i == place.steps.count - 1
                if i > 0 {
                    SVGIcon(layers: WebIcon.Mock.chevronRight, box: CGSize(width: 16, height: 16), width: 10)
                        .foregroundStyle(Web.mockMistDim)
                        .accessibilityHidden(true)
                }
                if last {
                    Text(step.title)
                        .font(Web.font(.semibold, 15))
                        .foregroundStyle(Web.porcelain)
                        .fixedSize()
                        .padding(.trailing, 12)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    Button { withAnimation(Motion.content) { network.go(to: i) } } label: {
                        Hovering { over in
                            Text(step.title)
                                .font(Web.font(.regular, 13.5))
                                .foregroundStyle(over ? Web.porcelain : Web.mist)
                                .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(s.t("lib.openFolder", ["name": step.title]))
                }
            }
        }
        .lineLimit(1)
        .frame(height: 34)
    }

    private func note(_ text: String, color: Color = Web.mist) -> some View {
        Text(text)
            .font(Web.font(.regular, 15))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.vertical, 16)
            .padding(.leading, 10)
    }
}

/// A folder of the server, as the library's folders' rows: its picture (or the folder sign in
/// brass on quiet glass), its name with the artist under it (a media server's album folder says
/// whose it is), a chevron. A click walks into it.
private struct MacNetFolderRow: View {
    let entry: NetEntry
    let first: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let network = model.network
        let pinned = network.pinned(entry) ?? false
        let artist = (entry.artist ?? entry.albumArtist).map(s.artistLabel)
        Button { withAnimation(Motion.content) { network.open(folder: entry) } } label: {
            Hovering { over in
                HStack(spacing: 14) {
                    NetArtView(art: entry.art, side: 38) {
                        SVGIcon(layers: WebIcon.Mock.folder, box: CGSize(width: 20, height: 20), width: 18)
                            .foregroundStyle(Web.brass)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(RoundedRectangle(cornerRadius: 7, style: .circular).fill(Web.glassQuiet))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.label)
                            .font(Web.font(.regular, 15))
                            .foregroundStyle(Web.porcelain)
                        if let artist {
                            Text(artist)
                                .font(Web.font(.regular, 13))
                                .foregroundStyle(Web.mockMistDim)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if pinned {
                        Image(systemName: "pin.fill").font(.system(size: 11)).foregroundStyle(Web.brass)
                    }
                    SVGIcon(layers: WebIcon.Mock.chevronRight, box: CGSize(width: 16, height: 16), width: 12)
                        .foregroundStyle(over ? Web.mist : Web.mockMistDim)
                }
                .lineLimit(1)
                .padding(.leading, 10)
                .padding(.trailing, 12)
                .frame(height: 52)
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
        .accessibilityLabel(entry.label)
        .accessibilityValue(s.list(artist, pinned ? s.t("net.pinnedOne") : nil))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(s.t("lib.openFolder", ["name": entry.label]))
        .contextMenu {
            Button(s.t(pinned ? "net.unpin" : "net.pin")) { network.togglePin(entry) }
        }
    }
}
#endif
