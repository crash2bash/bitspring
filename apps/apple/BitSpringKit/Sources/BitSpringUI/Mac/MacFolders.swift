#if os(macOS)
import BitSpringModel
import SwiftUI

/// The Folders section on the Mac (Android's FoldersPage in the Mac's own terms): under the
/// section's bar, a line with the way up and the path (each folder of it a click back, the open
/// one in porcelain), the open folder's facts and its keys (Play all, Shuffle, the menu); then
/// the folders as the artists' rows (its album's cover or the folder sign, its name and facts, a
/// chevron) and the files right in it as a table, built as they scroll. A click opens a folder;
/// a double click (or Return) plays the folder's files from that one; the rows' menus do the
/// rest. Escape, ⌘[ and ⌘↑ go up a level. A search looks through everything below the open
/// folder. Each folder keeps its own place in the list.
struct MacFolderList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var width: CGFloat = 0
    @State private var outer: CGFloat = 0
    @State private var selected: String?
    @FocusState private var focused: Bool
    @State private var hiding: FolderNode?

    var body: some View {
        let _ = BodyCounts.tick("MacFolderList")
        let library = model.library
        if let tree = library.folderTree {
            let node = library.shownFolder
            let term = searchTerm(library.query)
            let hits = term.isEmpty ? nil : library.folderHits
            let folders = term.isEmpty ? node?.folders ?? tree.roots : hits?.folders ?? []
            // In the order chosen (the files by name, unless another is): the one "Play all" plays.
            let tracks = library.inFolderOrder(term.isEmpty ? node?.tracks ?? [] : hits?.tracks ?? [])
            let key = ListPlace.folder(node?.path)
            let paths = tracks.map(\.path)
            // (The search's finds come from anywhere below: whose and from which album say where.
            // The album's cover where the number was, as in the track list.)
            let cells: [TrackCell] = [.cover, .title, .artist] + (term.isEmpty ? [] : [.album]) + [.resolution] + (library.anyDynamics ? [.dr] : []) + [.time] + (library.ratingsShown ? [.rating] : []) + [.heart]
            let cols = TrackCols(cells, width: width > 0 ? width : outer)
            let now = model.store.now?.path
            let playing = model.store.playing ? Set(now.flatMap { tree.folderOf($0) }?.chain().map(\.path) ?? []) : []
            VStack(alignment: .leading, spacing: 0) {
                if let node {
                    MacFolderBar(tree: tree, node: node, searching: !term.isEmpty, hiding: $hiding)
                        .padding(.bottom, 14)
                }
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if folders.isEmpty && tracks.isEmpty {
                                // (Nothing said while a search is still looking.)
                                if term.isEmpty || hits != nil {
                                    Text(nothingText(s, library))
                                        .font(Web.font(.regular, 15))
                                        .foregroundStyle(Web.mist)
                                        .padding(.vertical, 16)
                                        .padding(.leading, 10)
                                }
                            }
                            ForEach(Array(folders.enumerated()), id: \.element.path) { i, f in
                                MacFolderRow(
                                    folder: f,
                                    label: node == nil && f.parent == nil ? folderRootLabel(f.path, platform: model.platform) : f.name,
                                    playing: playing.contains(f.path),
                                    first: i == 0,
                                    hiding: $hiding
                                )
                                .id(f.path)
                            }
                            if !tracks.isEmpty {
                                // (Named: under a header without an id the system doesn't find
                                // its way back to a track.)
                                MacTableHeader(cols: cols)
                                    .padding(.top, folders.isEmpty ? 0 : 22)
                                    .id("folders.header")
                                ForEach(Array(tracks.enumerated()), id: \.element.path) { i, track in
                                    let current = track.path == now
                                    let previous = i > 0 ? tracks[i - 1].path : nil
                                    let rule = i > 0 && !current && selected != track.path && previous != now && previous != selected
                                    MacTrackRow(track: track, cols: cols, current: current, selected: selected == track.path, focused: focused, rule: rule, previous: previous) {
                                        library.play(inFolders: tracks, from: i)
                                    }
                                    .id(track.path)
                                    .onTapGesture(count: 2) { library.play(inFolders: tracks, from: i) }
                                    .simultaneousGesture(TapGesture().onEnded {
                                        selected = track.path
                                        focused = true
                                    })
                                    .contextMenu { TrackActions(track: track, inAlbum: false) { library.play(inFolders: tracks, from: i) } }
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
                    // Each folder opens where it was left: "Up" lands where the folder below was.
                    .keepsPlace(key, in: library)
                    .modifier(RowKeys(ids: paths, selected: $selected, focus: $focused, scroller: scroller) { path in
                        if let i = paths.firstIndex(of: path) { library.play(inFolders: tracks, from: i) }
                    })
                    .onChange(of: model.libraryHome) {
                        let top = folders.first?.path ?? tracks.first?.path
                        if let top { withAnimation(Motion.content) { scroller.scrollTo(top, anchor: .top) } }
                    }
                }
                // A list of its own for each folder.
                .id(key)
            }
            .onGeometry({ $0.size.width }) { outer = $0 }
            .onChange(of: key) { selected = nil }
            .onExitCommand { withAnimation(Motion.content) { library.folderUp() } }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(s.t("lib.folders"))
            .confirmationDialog(
                s.t("lib.hideFolderAsk", ["name": hiding?.name ?? ""]),
                isPresented: Binding(get: { hiding != nil }, set: { if !$0 { hiding = nil } }),
                titleVisibility: .visible
            ) {
                Button(s.t("lib.skip"), role: .destructive) {
                    guard let f = hiding else { return }
                    hiding = nil
                    Task { await library.skip(folder: f) }
                }
                Button(s.t("pl.cancel"), role: .cancel) { hiding = nil }
            }
        } else {
            // (Worked out off the main thread: nothing is said until it is there.)
            Color.clear
        }
    }
}

/// The open folder's line: the way up (where there is a level above) and the path, each folder
/// of it a click back; at its end how much is below, Play all, Shuffle and the folder's menu.
private struct MacFolderBar: View {
    let tree: FolderTree
    let node: FolderNode
    let searching: Bool
    @Binding var hiding: FolderNode?
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    private static let back: [WebIcon.Layer] = [WebIcon.Layer(d: "M10 3L5 8l5 5", stroke: 1.5, cap: .round, join: .round)]

    var body: some View {
        let library = model.library
        let chain = node.chain()
        let atStart = node === tree.start
        HStack(spacing: 12) {
            if !atStart {
                GlassKey(padding: 10, action: { withAnimation(Motion.content) { library.folderUp() } }) {
                    SVGIcon(layers: Self.back, box: CGSize(width: 16, height: 16), width: 13)
                        .foregroundStyle(Web.porcelain)
                }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .help(keyHint(s.t("lib.up"), "⌘↑"))
                .accessibilityLabel(s.t("lib.up"))
                .background {
                    // ⌘[, as the album's way back has it.
                    Button("") { withAnimation(Motion.content) { library.folderUp() } }
                        .keyboardShortcut("[", modifiers: .command)
                        .hidden()
                        .accessibilityHidden(true)
                }
            }
            // A path that fits stands from the leading edge; a longer one scrolls, starting at its
            // end so the open folder is whole in sight. (A new scroller for each folder: the
            // starting place is taken again.)
            ViewThatFits(in: .horizontal) {
                crumbs(chain)
                ScrollView(.horizontal, showsIndicators: false) {
                    crumbs(chain)
                }
                .defaultScrollAnchor(.trailing)
                .id(node.path)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !searching {
                // (Where the line is short of room, the facts give way, as the bar's count does.)
                ViewThatFits(in: .horizontal) {
                    Text(s.list(s.folderFacts(node), s.longDuration(node.duration)))
                        .font(Web.font(.regular, 13, num: true))
                        .foregroundStyle(Web.mockMistDim)
                        .lineLimit(1)
                        .fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
                HStack(spacing: 10) {
                    PlayCapsule(height: 34, label: s.t("lib.playAll")) { library.play(folder: node) }
                    GlassKey(action: { library.shuffle(folder: node) }) {
                        Text(s.t("common.shuffle")).font(Web.font(.medium, 14)).foregroundStyle(Web.porcelain)
                    }
                    GlassMenuKey(padding: 10) {
                        FolderActions(folder: node, hiding: $hiding, playKeys: false)
                    } label: {
                        SVGIcon(layers: WebIcon.Mock.more, box: CGSize(width: 20, height: 20), width: 17)
                            .foregroundStyle(Web.porcelain)
                    }
                    .help(s.t("lib.folderActions"))
                    .accessibilityLabel(s.t("lib.folderActions"))
                }
                .glassTogether(spacing: 10)
                .disabled(node.trackCount == 0)
            }
        }
        .frame(height: 35)
    }

    private func crumbs(_ chain: [FolderNode]) -> some View {
        let library = model.library
        return HStack(spacing: 6) {
            ForEach(Array(chain.enumerated()), id: \.element.path) { i, f in
                let last = i == chain.count - 1
                let name = f.parent == nil && f === tree.start ? folderRootLabel(f.path, platform: model.platform) : f.name
                if i > 0 {
                    SVGIcon(layers: WebIcon.Mock.chevronRight, box: CGSize(width: 16, height: 16), width: 10)
                        .foregroundStyle(Web.mockMistDim)
                        .accessibilityHidden(true)
                }
                if last {
                    Text(name)
                        .font(Web.font(.semibold, 15))
                        .foregroundStyle(Web.porcelain)
                        .fixedSize()
                        // (Room after it: scrolled to, it isn't cut by the edge.)
                        .padding(.trailing, 12)
                        .id(f.path)
                        .help(f.path)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    Button { withAnimation(Motion.content) { library.folder = f.path } } label: {
                        Hovering { over in
                            Text(name)
                                .font(Web.font(.regular, 13.5))
                                .foregroundStyle(over ? Web.porcelain : Web.mist)
                                .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .help(f.path)
                    .accessibilityHint(s.t("lib.openFolder", ["name": name]))
                }
            }
        }
        .lineLimit(1)
        .frame(height: 34)
    }
}

/// A folder in the list, as the artists' rows (52 high): its album's cover (a folder of files)
/// or the folder sign (38), its name (15; in the signal's colour while what plays is in it), its
/// facts (13, mist-dim; CUE where a CD image is cut by its sheet) and a chevron. A click opens
/// it; its menu plays it, shuffles it, queues it, adds it to a playlist, opens its album, leaves
/// it out of the library.
private struct MacFolderRow: View {
    let folder: FolderNode
    let label: String
    let playing: Bool
    let first: Bool
    @Binding var hiding: FolderNode?
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let _ = BodyCounts.tick("MacFolderRow")
        let library = model.library
        let live = Web.live(model.store.signal == .none ? .bitPerfect : model.store.signal)
        Button { withAnimation(Motion.content) { library.open(folder: folder) } } label: {
            Hovering { over in
                HStack(spacing: 14) {
                    MacFolderThumb(folder: folder, side: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(label)
                            .font(Web.font(.regular, 15))
                            .foregroundStyle(playing ? live : Web.porcelain)
                        HStack(spacing: 6) {
                            if playing {
                                Text(s.t("common.playing"))
                                    .foregroundStyle(live)
                            }
                            if folder.cue {
                                Text("CUE")
                                    .font(Web.font(.medium, 10.5))
                                    .foregroundStyle(Web.mist)
                                    .padding(.horizontal, 5)
                                    .frame(height: 15)
                                    .overlay(RoundedRectangle(cornerRadius: 4, style: .circular).strokeBorder(Web.rule, lineWidth: 1))
                            }
                            Text(s.folderFacts(folder))
                                .foregroundStyle(Web.mockMistDim)
                        }
                        .font(Web.font(.regular, 13, num: true))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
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
        .help(folder.path)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue(s.list(playing ? s.t("common.playing") : nil, folder.cue ? "CUE" : nil, s.folderFacts(folder)))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(s.t("common.play"))) { library.play(folder: folder) }
        .contextMenu { FolderActions(folder: folder, hiding: $hiding) }
    }
}

/// A folder of files shows its album's cover; a folder of folders (or one without a cover) the
/// folder sign in brass on quiet glass, as "All artists" has its sign.
private struct MacFolderThumb: View {
    let folder: FolderNode
    let side: CGFloat
    @Environment(AppModel.self) private var model

    var body: some View {
        if !folder.tracks.isEmpty, let id = folder.coverAlbum, let album = model.library.album(id) {
            MacArt(album: album, side: side, corner: 7)
        } else {
            SVGIcon(layers: WebIcon.Mock.folder, box: CGSize(width: 20, height: 20), width: 18)
                .foregroundStyle(Web.brass)
                .frame(width: side, height: side)
                .background(RoundedRectangle(cornerRadius: 7, style: .circular).fill(Web.glassQuiet))
                .accessibilityHidden(true)
        }
    }
}
#endif
