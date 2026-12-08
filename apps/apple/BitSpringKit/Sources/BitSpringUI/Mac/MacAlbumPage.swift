#if os(macOS)
import BitSpringModel
import SwiftUI

/// An album's page (design/mock/mac-album.html): Now Playing's two columns, 44 apart, 20 under
/// the header. The record on the leading side (the cover, clamp(280, 30.4 % of the window, 420),
/// never so tall that its keys would not fit), Play, Shuffle and the menu 22 under it; on the
/// other side the way back, the title, the artist (to the artist's page), the facts with the
/// format, what the checks found, the album's heart at the corner; then its tracks as a table
/// (number, title, format, DR, time, heart), by disc where there are several. That column
/// scrolls under the mini player.
///
/// The menu holds what the page can do beyond the mock's keys: add to the queue, add to a
/// playlist, edit the tags, check the quality, verify the rip, go to the artist, leave the
/// album's folder out of the library. Each row's menu: play, queue, a playlist, the heart, the
/// stars, the tags, the quality report.
struct MacAlbumPage: View {
    let album: Album
    @Environment(AppModel.self) private var model
    @Environment(\.webViewport) private var viewport
    @Environment(\.strings) private var s
    /// The folder about to leave the library ("Don't show this folder"), asked first.
    @State private var hiding: String?

    var body: some View {
        GeometryReader { geo in
            let inner = max(0, geo.size.width - 80)
            let content = min(inner, 1500)
            let column = min(max(280, (viewport.width * 0.304).rounded(.down)), 420)
            let side = max(160, min(column, geo.size.height - 20 - 22 - 40 - macFootRoom))
            HStack(alignment: .top, spacing: 44) {
                AlbumRecord(album: album, side: side, hiding: $hiding)
                    .frame(width: column)
                AlbumProof(album: album)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .macPageFade()
            }
            .frame(width: content, alignment: .topLeading)
            .padding(.top, 20)
            .padding(.leading, 44 + (inner - content) / 2)
            .padding(.trailing, 36 + (inner - content) / 2)
        }
        .onExitCommand { model.library.openAlbum = nil }
        .modifier(HideFolder(folder: $hiding))
    }
}

// MARK: - The record

/// The cover (radius 14, a deep shadow and a hairline) and the keys under it: Play (porcelain),
/// Shuffle (glass), the menu (glass).
private struct AlbumRecord: View {
    let album: Album
    let side: CGFloat
    @Binding var hiding: String?
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        VStack(alignment: .leading, spacing: 0) {
            // (Carried from its tile as the page opens; its shadow and ring come with the page.)
            MacArt(album: album, side: side, corner: 14, small: false, hero: true)
                .background {
                    ZStack {
                        BoxShadow(shape: RoundedRectangle(cornerRadius: 14, style: .circular), y: 30, blur: 60, color: .black.opacity(0.5))
                        BoxShadow(shape: RoundedRectangle(cornerRadius: 14, style: .circular), spread: 1, color: .white.opacity(0.08))
                    }
                    .macPageFade()
                }
                .accessibilityElement()
                .accessibilityLabel(s.t("common.cover", ["album": album.title]))
                .accessibilityAddTraits(.isImage)
                .frame(maxWidth: .infinity)
                .contextMenu { AlbumMenu(album: album, hiding: $hiding) }
            HStack(spacing: 10) {
                PlayCapsule(grows: true) { library.play(album) }
                GlassKey(height: 40, padding: 20, grows: true, action: { library.shuffle(album) }) {
                    Text(s.t("common.shuffle"))
                        .font(Web.font(.medium, 14.5))
                        .foregroundStyle(Web.porcelain)
                        .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity)
                GlassMenuKey(height: 40, padding: 14) {
                    AlbumMenu(album: album, hiding: $hiding)
                } label: {
                    SVGIcon(layers: WebIcon.Mock.more, box: CGSize(width: 20, height: 20), width: 17)
                        .foregroundStyle(Web.porcelain)
                }
                .help(s.t("native.more"))
                .accessibilityLabel(s.t("native.more"))
            }
            .glassTogether(spacing: 10)
            .padding(.top, 22)
            .macPageFade()
        }
    }
}

/// Everything else the album page does.
private struct AlbumMenu: View {
    let album: Album
    @Binding var hiding: String?
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        let checks = model.checks
        let tracks = library.tracks(of: album)
        let folders = library.status?.folders ?? []
        let folder = FolderPlace.albumFolder(tracks.map(\.path), folders: folders)
        Button { library.enqueue(album) } label: { Label(s.t("lib.enqueue"), systemImage: "text.append") }
        Button {
            model.playlists.pick(tracks.map(PlaylistEntry.init(track:)), title: album.title, subtitle: s.tn("lib.nTracks", Double(album.trackCount)))
        } label: { Label(s.t("pl.add"), systemImage: "text.badge.plus") }
        Button { model.editTags(tracks) } label: { Label(s.t("tags.edit"), systemImage: "tag") }
        Divider()
        Button { checks.checkQuality(album) } label: { Label(s.t("q.check"), systemImage: "waveform.badge.magnifyingglass") }
            .disabled(checks.checking != nil || checks.checked(album))
        if ripOffer(fit: ripFit(tracks), checks.rips[album.id]) {
            Button { checks.ripAsking = album.id } label: { Label(s.t("rip.check"), systemImage: "opticaldisc") }
                .disabled(checks.ripping != nil || checks.ripAsking == album.id)
        }
        Divider()
        let favorite = library.marks.isAlbumFavorite(album.id)
        Button { library.marks.setAlbumFavorite(album.id, !favorite) } label: {
            Label(s.t(favorite ? "fav.removeAlbum" : "fav.addAlbum"), systemImage: favorite ? "heart.slash" : "heart")
        }
        Button { library.showArtist(album.artist) } label: { Label(s.t("mini.openArtist"), systemImage: "music.mic") }
        // "Show in Folders": the folder all its files are in (a library folder itself too).
        if let place = FolderPlace.common(tracks.map(\.path)) {
            Button { library.showInFolders(album) } label: { Label(s.t("lib.showInFolders"), systemImage: "folder") }
                .help(FolderPlace.label(place, folders: folders, platform: model.platform))
        }
        if let folder {
            Divider()
            Button { hiding = folder } label: {
                Label(s.t("lib.hideFolder"), systemImage: "eye.slash")
            }
            .help(FolderPlace.label(folder, folders: folders, platform: model.platform))
        }
    }
}

// MARK: - The proof

/// The way back, the head, what the checks found, and the tracks: one column that scrolls.
private struct AlbumProof: View {
    let album: Album
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var width: CGFloat = 0
    @State private var selected: String?
    @FocusState private var focused: Bool

    var body: some View {
        let library = model.library
        let tracks = library.tracks(of: album)
        let parts = discs(tracks)
        let flat = parts.flatMap(\.tracks)
        // Each track's place in play order, looked up once (a box set's rows asked it of the
        // whole album each).
        let places = Dictionary(flat.enumerated().map { ($1.path, $0) }) { first, _ in first }
        let cells: [TrackCell] = [.number, .title, .resolution, .dr, .time] + (library.ratingsShown ? [.rating] : []) + [.heart]
        let cols = TrackCols(cells, width: width, drWidth: 56)
        let now = model.store.now?.path
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    BackCrumb(title: backTitle) { back() }
                        .padding(.bottom, 12)
                    AlbumHead(album: album)
                    AlbumFindings(album: album)
                    MacTableHeader(cols: cols)
                        .padding(.top, 20)
                    // The rows made as they come into sight (a box set runs to hundreds).
                    LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(parts.enumerated()), id: \.element.id) { d, disc in
                        if parts.count > 1 {
                            Text(s.t("native.libDisc", ["n": s.num(disc.number ?? d + 1)]))
                                .font(Web.font(.semibold, 13))
                                .foregroundStyle(Web.mist)
                                .frame(height: 16)
                                .padding(.leading, 10)
                                .padding(.top, d == 0 ? 12 : 20)
                                .padding(.bottom, 6)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(Array(disc.tracks.enumerated()), id: \.element.path) { k, track in
                            let i = places[track.path] ?? 0
                            let current = track.path == now
                            let previous = k > 0 ? disc.tracks[k - 1].path : nil
                            let rule = k > 0 && !current && selected != track.path && previous != now && previous != selected
                            MacTrackRow(track: track, cols: cols, current: current, selected: selected == track.path, focused: focused, rule: rule, previous: previous, marks: (album, i)) {
                                library.play(album, from: i)
                            }
                            .id(track.path)
                            .onTapGesture(count: 2) { library.play(album, from: i) }
                            .simultaneousGesture(TapGesture().onEnded {
                                selected = track.path
                                focused = true
                            })
                            .contextMenu { TrackActions(track: track, inAlbum: true) { library.play(album, from: i) } }
                        }
                    }
                    }
                }
                .frame(width: width > 0 ? width : nil, alignment: .leading)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            .softTopEdge()
            .visibleWidth($width)
            .scrollerInMargin()
            .contentMargins(.bottom, macFootRoom, for: .scrollContent)
            .modifier(RowKeys(ids: flat.map(\.path), selected: $selected, focus: $focused, scroller: scroller) { path in
                if let i = flat.firstIndex(where: { $0.path == path }) { library.play(album, from: i) }
            })
            // `-scrollTo checks` (screenshots): the findings and the first tracks in view.
            .task(id: album.id) {
                guard model.sheet == nil, model.sheetScroll == "checks", let first = flat.first else { return }
                try? await Task.sleep(for: .milliseconds(900))
                scroller.scrollTo(first.path, anchor: UnitPoint(x: 0.5, y: 0.55))
            }
        }
    }

    /// Where the way back goes: the artist's or the genre's page it was opened from, else the
    /// section.
    private var backTitle: String {
        let library = model.library
        switch library.browse.last {
        case .artist(let name): return s.artistLabel(name)
        case .genre(let name): return s.groupLabel(name)
        case .all(let byGenre): return s.t(byGenre ? "lib.allGenres" : "lib.allArtists")
        default: return s.t("lib.\(library.view.rawValue)")
        }
    }

    private func back() {
        model.library.openAlbum = nil
    }
}

/// The title (36, Barlow Semi Condensed 600), the artist (17, to the artist's page), the facts
/// (15, mist) with the format in porcelain; at the corner the album's heart (21).
private struct AlbumHead: View {
    let album: Album
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        let favorite = library.marks.isAlbumFavorite(album.id)
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 0) {
                Text(album.title)
                    .font(Web.font(.displaySemibold, 36))
                    .tracking(0.005 * 36)
                    .foregroundStyle(Web.porcelain)
                    .cssLines(36, 1.08)
                    .offset(y: -3)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(3)
                    .accessibilityAddTraits(.isHeader)
                Hovering { over in
                    Button { library.showArtist(album.artist) } label: {
                        Text(s.artistLabel(album.artist)).underline(over)
                    }
                    .buttonStyle(.plain)
                }
                .font(Web.font(.regular, 17))
                .foregroundStyle(Web.porcelain)
                .frame(height: 20)
                .padding(.top, 5)
                .help(s.t("mini.openArtist"))
                .accessibilityHint(s.t("mini.openArtist"))
                (Text(s.albumFacts(album)).foregroundStyle(Web.mist)
                    + Text(verbatim: "   ")
                    + Text(s.albumFormat(album)).font(Web.font(.medium, 15)).foregroundStyle(album.hiRes ? Web.porcelain : Web.mist))
                    .font(Web.font(.regular, 15))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 18)
                    .padding(.top, 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            MacHeartKey(on: favorite, size: 21, iconSize: 21, label: s.t(favorite ? "fav.removeAlbum" : "fav.addAlbum")) {
                library.marks.setAlbumFavorite(album.id, !favorite)
            }
            .help(s.t(favorite ? "fav.removeAlbum" : "fav.addAlbum"))
            .padding(.top, 4)
        }
    }
}

/// What the checks found (mac-album.html `.verdict`, 12 under the facts, 13 in mist): a tick
/// (all genuine) or a warning, "Quality: …" and the dynamics; the rip's verdict; a check under
/// way with its progress; the rip check's question before it goes online; a check that failed.
private struct AlbumFindings: View {
    let album: Album
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let checks = model.checks
        let library = model.library
        let tracks = library.tracks(of: album)
        let reports = checks.reports(album)
        let running = checks.checking?.album == album.id ? checks.checking : nil
        let reading = checks.ripping?.album == album.id ? checks.ripping : nil
        let rip = reading == nil ? checks.rips[album.id] : nil
        let quality = running != nil || reports.isEmpty ? "" : s.qualitySummary(reports)
        let dynamics = s.dynamicsLine(library.albumDynamics[album.id])
        let suspect = reports.contains { BadgeTone($0.verdict.kind) == .suspect }
        let genuine = !reports.isEmpty && reports.allSatisfy { BadgeTone($0.verdict.kind) == .ok }
        let ripError = checks.ripError?.album == album.id ? checks.ripError?.error : nil
        let qualityError = checks.qualityError?.album == album.id ? checks.qualityError : nil
        VStack(alignment: .leading, spacing: 8) {
            if let running {
                progress(s.t("q.checking", ["done": s.num(running.done), "total": s.num(running.total)]), running)
            }
            if let reading {
                progress(s.t("rip.reading", ["done": s.num(reading.done), "total": s.num(reading.total)]), reading)
            }
            if !quality.isEmpty || !dynamics.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if !quality.isEmpty {
                        SVGIcon(layers: suspect ? WebIcon.Mock.alarm : WebIcon.Mock.check, box: CGSize(width: suspect ? 20 : 16, height: suspect ? 20 : 16), width: 14)
                            .foregroundStyle(suspect ? Web.alarm : genuine ? Web.porcelain : Web.mist)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    }
                    Text([quality.isEmpty ? nil : "\(s.t("q.summary")): \(quality)", dynamics.isEmpty ? nil : dynamics].compactMap { $0 }.joined(separator: "   "))
                        .font(Web.font(.regular, 13))
                        .foregroundStyle(suspect ? Web.alarm : Web.mist)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(s.t("dyn.help"))
                }
                .accessibilityElement(children: .combine)
            }
            if let rip {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    SVGIcon(layers: ripBad(rip) ? WebIcon.Mock.alarm : WebIcon.Mock.check, box: CGSize(width: 16, height: 16), width: 14)
                        .foregroundStyle(ripBad(rip) ? Web.alarm : Web.mist)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    Text("\(s.t("rip.label")): \(s.ripText(rip, numbers: tracks.map(\.trackNumber)))")
                        .font(Web.font(.regular, 13))
                        .foregroundStyle(ripBad(rip) ? Web.alarm : Web.mist)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if checks.ripAsking == album.id {
                VStack(alignment: .leading, spacing: 10) {
                    Text(s.t("rip.ask"))
                        .font(Web.font(.regular, 13.5))
                        .foregroundStyle(Web.porcelain)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button { checks.checkRip(album) } label: {
                            Text(s.t("rip.go"))
                                .font(Web.font(.semibold, 13.5))
                                .foregroundStyle(Web.ink)
                                .frame(height: 30)
                                .padding(.horizontal, 16)
                                .background(Capsule().fill(Web.porcelain))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(MacKeyStyle())
                        GlassKey(height: 32, action: { checks.ripAsking = nil }) {
                            Text(s.t("pl.cancel")).font(Web.font(.medium, 13.5)).foregroundStyle(Web.porcelain)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: 520, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14, style: .circular).fill(Color.white.opacity(0.06)))
            }
            if let ripError {
                alarm(s.t("rip.error", ["error": s.errorText(ripError)]))
            }
            if let qualityError {
                alarm(s.t("q.error", ["name": qualityError.title, "error": s.errorText(qualityError.error)]))
            }
        }
        .padding(.top, 12)
    }

    private func progress(_ text: String, _ p: CheckProgress) -> some View {
        HStack(spacing: 8) {
            ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                .progressViewStyle(.circular)
                .controlSize(.mini)
                .tint(Web.porcelain)
            Text(text)
                .font(Web.font(.regular, 13, num: true))
                .foregroundStyle(Web.mist)
        }
        .accessibilityElement(children: .combine)
    }

    private func alarm(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            SVGIcon(layers: WebIcon.Mock.alarm, box: CGSize(width: 20, height: 20), width: 14)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(Web.font(.regular, 13))
        .foregroundStyle(Web.alarm)
        .accessibilityElement(children: .combine)
    }
}

/// "Don't show this folder", asked before the folder leaves the library.
private struct HideFolder: ViewModifier {
    @Binding var folder: String?
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    func body(content: Content) -> some View {
        let library = model.library
        content.confirmationDialog(s.t("lib.hideFolderAsk", ["name": folder.map(FolderPlace.name) ?? ""]), isPresented: Binding(get: { folder != nil }, set: { if !$0 { folder = nil } }), titleVisibility: .visible) {
            Button(s.t("lib.skip"), role: .destructive) {
                guard let chosen = folder else { return }
                folder = nil
                Task {
                    await library.skipFolder(chosen)
                    library.openAlbum = nil
                }
            }
            Button(s.t("pl.cancel"), role: .cancel) { folder = nil }
        }
    }
}
#endif
