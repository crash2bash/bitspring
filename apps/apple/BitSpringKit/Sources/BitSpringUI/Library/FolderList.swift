import BitSpringModel
import SwiftUI

/// The Folders section (Android's FoldersPage): where it is (Up and the path, each folder of it
/// a step back), the open folder's facts, Play all, Shuffle and its menu for everything below,
/// then the folders (a tap opens one, a long press or the dots offer its actions) and the files
/// right in it (a tap plays this folder's files from that one). A search looks through
/// everything below the open folder. Each folder keeps its own place in the list: "Up" lands
/// where the folder below was.
struct FolderList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var hiding: FolderNode?
    /// The list's width (where the rows' figures go), kept from one folder's list to the next.
    @State private var width: CGFloat = 400

    var body: some View {
        let _ = BodyCounts.tick("FolderList")
        let library = model.library
        if let tree = library.folderTree {
            let node = library.shownFolder
            let term = searchTerm(library.query)
            let hits = term.isEmpty ? nil : library.folderHits
            // A list of its own for each folder, with its own watch on the rows in sight (one
            // folder's rows going and the next one's coming in one update can't be kept under
            // the other's place): built again, it goes back to that folder's place.
            FolderRows(tree: tree, node: node, term: term, hits: hits, hiding: $hiding, width: $width)
                .id(ListPlace.folder(node?.path))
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

    static let head = "folders.head"
}

/// One folder's list (or the library folders', or a search's finds below the open folder):
/// the path and the keys, then the folders and the files.
private struct FolderRows: View {
    let tree: FolderTree
    let node: FolderNode?
    let term: String
    let hits: FolderHits?
    @Binding var hiding: FolderNode?
    @Binding var width: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var sight = RowsInSight()

    var body: some View {
        let library = model.library
        let folders = term.isEmpty ? node?.folders ?? tree.roots : hits?.folders ?? []
        // In the order chosen (the files by name, unless another is): the one "Play all" plays.
        let tracks = library.inFolderOrder(term.isEmpty ? node?.tracks ?? [] : hits?.tracks ?? [])
        let key = ListPlace.folder(node?.path)
        // (Ranked again for each list shown: another tree or search, and a search's finds coming
        // in later for the same term: the answer's own term and size.)
        let _ = sight.order(
            [FolderList.head] + folders.map(\.path) + tracks.map(\.path),
            revision: [AnyHashable(term), AnyHashable(ObjectIdentifier(tree)), AnyHashable(hits?.term), AnyHashable(folders.count), AnyHashable(tracks.count), AnyHashable(library.folderSort)]
        )
        // The folders the playing track is in, by the tree (not by path: a library folder inside
        // another has its own tracks); only while it plays.
        let playing = model.store.playing ? Set(model.store.now.flatMap { tree.folderOf($0.path) }?.chain().map(\.path) ?? []) : []
        ScrollViewReader { proxy in
            List {
                // The path and the keys scroll with the list: on a short screen the folders stay
                // reachable.
                if let node {
                    FolderPathBar(tree: tree, node: node)
                        .id(FolderList.head)
                        .inSight(FolderList.head, sight, key: key, library: library)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 16))
                    if term.isEmpty {
                        FolderHead(node: node, hiding: $hiding)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 14, trailing: 16))
                    }
                }
                if folders.isEmpty && tracks.isEmpty {
                    // (Nothing said while a search is still looking.)
                    if term.isEmpty || hits != nil {
                        Text(nothingText(s, library))
                            .font(BrandType.body)
                            .foregroundStyle(Palette.mist)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
                ForEach(folders) { f in
                    FolderRow(folder: f, label: node == nil && f.parent == nil ? folderRootLabel(f.path, platform: model.platform) : f.name, playing: playing.contains(f.path), hiding: $hiding)
                        .inSight(f.path, sight, key: key, library: library)
                }
                ForEach(Array(tracks.enumerated()), id: \.element.path) { i, track in
                    TrackRow(track: track, inAlbum: false, showsDr: library.anyDynamics, wide: width >= 520, cover: true) {
                        library.play(inFolders: tracks, from: i)
                    }
                    .inSight(track.path, sight, key: key, library: library)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .environment(\.defaultMinListRowHeight, 52)
            .onGeometry({ $0.size.width }) { width = $0 }
            // Each folder's list opens where it was left (Up lands where the folder below was).
            .returnsToPlace(key, sight, library: library, proxy: proxy)
            .onChange(of: model.libraryHome) {
                withAnimation(Motion.content) { proxy.scrollTo(node == nil ? folders.first?.path : FolderList.head, anchor: .top) }
            }
        }
    }
}

/// A library folder as the top list names it: on the Mac its whole path (the home folder as
/// "~"), on the iPhone the app's own folder by the app's name (Files › On My iPhone shows it so).
func folderRootLabel(_ path: String, platform: Platform) -> String {
    if platform == .iPhone {
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? FolderPlace.name(path)
    }
    // (The user's own home, not the sandbox's container.)
    let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
    if home.count > 1, FolderPlace.isInside(path, home) { return "~" + path.dropFirst(home.count) }
    return path
}

/// Up (where there is a level above), then the path from where the section starts, each folder
/// of it a step back; the open one last, in full. A short path starts at the leading edge; a deep
/// one is scrolled so the open folder is whole in sight at the trailing end.
private struct FolderPathBar: View {
    let tree: FolderTree
    let node: FolderNode
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        let chain = node.chain()
        let atStart = node === tree.start
        HStack(spacing: 2) {
            if !atStart {
                Button { withAnimation(Motion.content) { library.folderUp() } } label: {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Palette.on)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(s.t("lib.up"))
                .help(s.t("lib.up"))
            }
            // A path that fits stands from the leading edge; a longer one scrolls, starting at its
            // end so the open folder is whole in sight. (A new scroller for each folder: the
            // starting place is taken again.)
            ViewThatFits(in: .horizontal) {
                crumbs(chain, atStart: atStart)
                ScrollView(.horizontal, showsIndicators: false) {
                    crumbs(chain, atStart: atStart)
                }
                .defaultScrollAnchor(.trailing)
                .id(node.path)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 48)
    }

    private func crumbs(_ chain: [FolderNode], atStart: Bool) -> some View {
        let library = model.library
        return HStack(spacing: 2) {
            ForEach(Array(chain.enumerated()), id: \.element.path) { i, f in
                let last = i == chain.count - 1
                let name = f.parent == nil ? (tree.start === f ? folderRootLabel(f.path, platform: model.platform) : f.name) : f.name
                if i > 0 {
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.mistDim)
                        .padding(.horizontal, 2)
                        .accessibilityHidden(true)
                }
                if last {
                    Text(name)
                        .font(Look.font(.semibold, 14, .subheadline))
                        .foregroundStyle(Palette.on)
                        .fixedSize()
                        .padding(.vertical, 12)
                        // (Room after it: scrolled to, it isn't cut by the edge.)
                        .padding(.trailing, 12)
                        .id(f.path)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    Button { withAnimation(Motion.content) { library.folder = f.path } } label: {
                        Text(name)
                            .font(BrandType.label)
                            .foregroundStyle(Palette.mist)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(s.t("lib.openFolder", ["name": name]))
                }
            }
        }
        .lineLimit(1)
        .padding(.leading, atStart ? 4 : 0)
    }
}

/// The open folder's facts ("2 folders, 14 tracks, 1 h 2 min"), then Play all, Shuffle and its
/// menu, as an album's page has them.
private struct FolderHead: View {
    let node: FolderNode
    @Binding var hiding: FolderNode?
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        VStack(alignment: .leading, spacing: 12) {
            Text(s.list(s.folderFacts(node), s.longDuration(node.duration)))
                .font(Look.font(.regular, 13.5, .footnote))
                .foregroundStyle(Palette.mist)
                .fixedSize(horizontal: false, vertical: true)
            LibraryDetailKeys(
                play: { library.play(folder: node) },
                shuffle: { library.shuffle(folder: node) },
                canPlay: node.trackCount > 0,
                playLabel: s.t("lib.playAll"),
                moreLabel: s.t("lib.folderActions")
            ) {
                FolderActions(folder: node, hiding: $hiding, playKeys: false)
            }
        }
        .frame(maxWidth: 580, alignment: .leading)
    }
}

/// A folder in the list: its cover (a folder of files) or the folder sign, its name and facts
/// (the playing mark while what plays is in it, CUE where a CD image is cut by its sheet), its
/// actions at the end. A tap opens it; a long press offers its actions too.
private struct FolderRow: View {
    let folder: FolderNode
    let label: String
    let playing: Bool
    @Binding var hiding: FolderNode?
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live

    var body: some View {
        let _ = BodyCounts.tick("FolderRow")
        let library = model.library
        HStack(spacing: 4) {
            Button { withAnimation(Motion.content) { library.open(folder: folder) } } label: {
                HStack(spacing: 12) {
                    FolderThumb(folder: folder, side: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(label)
                            .font(BrandType.bodyLarge)
                            .foregroundStyle(playing ? live.text : Palette.on)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            if playing {
                                Image(systemName: "waveform")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(live.text)
                                    #if os(iOS)
                                    .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating, isActive: true)
                                    #endif
                            }
                            if folder.cue { CueBadge() }
                            Text(s.folderFacts(folder))
                                .font(BrandType.small)
                                .foregroundStyle(Palette.mist)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label)
            .accessibilityValue(s.list(playing ? s.t("common.playing") : nil, folder.cue ? "CUE" : nil, s.folderFacts(folder)))
            .accessibilityHint(s.t("lib.openFolder", ["name": folder.name]))
            Menu {
                FolderActions(folder: folder, hiding: $hiding)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Palette.mist)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel(s.t("lib.folderActions"))
        }
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(Look.rule)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 6))
        .contextMenu { FolderActions(folder: folder, hiding: $hiding) }
        .swipeActions(edge: .trailing) {
            Button { library.enqueue(folder: folder) } label: {
                Label(s.t("lib.enqueue"), systemImage: "text.append")
            }
            .tint(Palette.raised)
        }
    }
}

/// A folder of files shows its album's cover; a folder of folders (or one without a cover) the
/// folder sign on the quiet square the "All artists" row has.
struct FolderThumb: View {
    let folder: FolderNode
    let side: CGFloat
    @Environment(AppModel.self) private var model

    var body: some View {
        if !folder.tracks.isEmpty, let id = folder.coverAlbum, let album = model.library.album(id) {
            AlbumCover(album: album, side: side, corner: 8)
        } else {
            Image(systemName: "folder.fill")
                .font(.system(size: side * 0.42))
                .foregroundStyle(Palette.brass)
                .frame(width: side, height: side)
                .background(Palette.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}

/// "CUE": the folder's album is a CD image its sheet cuts into tracks.
private struct CueBadge: View {
    var body: some View {
        Text("CUE")
            .font(Look.font(.semibold, 10.5, .caption2))
            .foregroundStyle(Palette.mist)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Palette.outline, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// A folder's actions (its long press, its dots, the open folder's menu): play, shuffle, add to
/// the queue or a playlist, everything below in the order shown; its album's page when it is one
/// album; "Don't show this folder" (not for a library folder itself: those are removed in the
/// library's folders).
struct FolderActions: View {
    let folder: FolderNode
    @Binding var hiding: FolderNode?
    /// Play and Shuffle too (the open folder's menu has them as keys beside it).
    var playKeys = true
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        if playKeys {
            Button { library.play(folder: folder) } label: { Label(s.t("common.play"), systemImage: "play.fill") }
            Button { library.shuffle(folder: folder) } label: { Label(s.t("common.shuffle"), systemImage: "shuffle") }
        }
        Button { library.enqueue(folder: folder) } label: { Label(s.t("lib.enqueue"), systemImage: "text.append") }
        Button {
            model.playlists.pick(library.inOrder(folder).map(PlaylistEntry.init(track:)), title: folder.name, subtitle: s.tn("lib.nTracks", Double(folder.trackCount)))
        } label: { Label(s.t("pl.add"), systemImage: "text.badge.plus") }
        if let id = folder.albumId, let album = library.album(id) {
            Button { library.open(album) } label: { Label(s.t("lib.openAlbum"), systemImage: "square.stack") }
        }
        if folder.parent != nil {
            Divider()
            Button(role: .destructive) { hiding = folder } label: { Label(s.t("lib.hideFolder"), systemImage: "eye.slash") }
        }
    }
}
