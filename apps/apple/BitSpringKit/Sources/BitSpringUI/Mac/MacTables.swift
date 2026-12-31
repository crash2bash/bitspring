#if os(macOS)
import BitSpringModel
import SwiftUI

// The Mac's tables of tracks (mac-album.html `.thead`, `.album .row`): plain rows of 38 on the
// backdrop, hairlines between them, the playing one on a faint wash in the signal's colour; a
// header where there are columns (12, mist-dim, a rule under it). As the queue: a click selects,
// a double click or Return plays, ↑ and ↓ move the selection, the row's menu does the rest.

/// A column of a track table.
enum TrackCell: Hashable {
    /// `cover`: the album's cover in place of the number (the track list, a mixed folder on the
    /// network, where rows of every album meet: Android's Tracks tab); its header is still the
    /// number's, and orders by it.
    case number, cover, title, artist, album, format, resolution, dr, time, rating, heart

    /// Its fixed width; nil: it shares what is left (by ``weight``).
    var width: CGFloat? {
        switch self {
        case .number: 22
        case .cover: 28
        case .format: 86
        case .resolution: 70
        case .dr: 44
        case .time: 44
        case .rating: 66
        case .heart: 28
        case .title, .artist, .album: nil
        }
    }

    var weight: CGFloat {
        switch self {
        case .title: 2
        case .artist, .album: 1.25
        default: 0
        }
    }

    /// The order it sorts the track list by (TrackTable.svelte's headers).
    var sort: TrackSort? {
        switch self {
        case .number, .cover: .number
        case .title: .title
        case .artist: .artist
        case .album: .album
        case .format, .resolution: .format
        case .dr: .dr
        case .time: .duration
        case .rating: .rating
        case .heart: .fav
        }
    }

    var trailing: Bool { self == .time || self == .number }
}

/// A table's columns at a width: each one's width, 12 apart, the row 10 in at its leading end
/// and 12 at its trailing one.
struct TrackCols: Equatable {
    let cells: [TrackCell]
    let widths: [CGFloat]
    /// The DR column's own width (the album's table gives it 56, as the design).
    static let gap: CGFloat = 12

    init(_ cells: [TrackCell], width: CGFloat, drWidth: CGFloat = 44) {
        self.cells = cells
        let fixed = cells.reduce(CGFloat(0)) { $0 + ($1 == .dr ? drWidth : $1.width ?? 0) }
        let weights = cells.reduce(CGFloat(0)) { $0 + $1.weight }
        let room = max(0, width - 22 - fixed - Self.gap * CGFloat(max(0, cells.count - 1)))
        widths = cells.map { c in c == .dr ? drWidth : c.width ?? (weights > 0 ? (room * c.weight / weights).rounded(.down) : 0) }
    }

    func width(_ cell: TrackCell) -> CGFloat {
        cells.firstIndex(of: cell).map { widths[$0] } ?? 0
    }
}

/// The header of a table: each column's name, 12 in mist-dim, a rule under it; where `sort` is
/// given, a click on a name orders the list by it (again: the other way round).
struct MacTableHeader: View {
    let cols: TrackCols
    var sort: (key: TrackSort, ascending: Bool)?
    var pick: ((TrackSort) -> Void)?
    @Environment(\.strings) private var s

    var body: some View {
        HStack(spacing: TrackCols.gap) {
            ForEach(Array(cols.cells.enumerated()), id: \.offset) { i, cell in
                header(cell)
                    .frame(width: cols.widths[i], alignment: cell.trailing ? .trailing : .leading)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .padding(.bottom, 7)
        .frame(height: 21, alignment: .top)
        .overlay(alignment: .bottom) { Rectangle().fill(Web.rule).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func header(_ cell: TrackCell) -> some View {
        let name = label(cell)
        if let pick, let key = cell.sort, !name.isEmpty || cell == .heart {
            let on = sort?.key == key
            Button { pick(key) } label: {
                Hovering { over in
                    HStack(spacing: 4) {
                        if cell == .heart {
                            SVGIcon(layers: WebIcon.Mock.heart, box: CGSize(width: 20, height: 20), width: 12)
                        } else {
                            Text(name)
                        }
                        if on {
                            SVGIcon(layers: [WebIcon.Layer(d: sort?.ascending == true ? "M4 10l4-4 4 4" : "M4 6l4 4 4-4", stroke: 1.5, cap: .round, join: .round)], box: CGSize(width: 16, height: 16), width: 9)
                        }
                    }
                    .font(Web.font(on ? .medium : .regular, 12))
                    .foregroundStyle(on || over ? Web.mist : Web.mockMistDim)
                    .lineLimit(1)
                    .frame(height: 14)
                    .contentShape(Rectangle())
                    .animation(Motion.hover, value: over)
                }
            }
            .buttonStyle(.plain)
            .help(s.t("native.libSortTracks"))
            .accessibilityLabel(cell == .heart ? s.t("col.fav") : name)
            .accessibilityAddTraits(on ? .isSelected : [])
        } else {
            Text(name)
                .font(Web.font(.regular, 12))
                .foregroundStyle(Web.mockMistDim)
                .lineLimit(1)
                .frame(height: 14)
        }
    }

    private func label(_ cell: TrackCell) -> String {
        switch cell {
        case .number, .cover: pick == nil ? "" : s.t("col.number")
        case .title: s.t("col.title")
        case .artist: s.t("col.artist")
        case .album: s.t("col.album")
        case .format, .resolution: s.t("col.format")
        case .dr: s.t("col.dr")
        case .time: s.t("col.duration")
        case .rating: s.t("col.rating")
        case .heart: ""
        }
    }
}

/// A row's look: 38 high, 10 in and 12 at the end, radius 9; the playing one on white 7 %, the
/// selected one on 4.5 % (6 % while the list has the keys), 3.5 % under the pointer; a hairline
/// over it where `rule`.
struct MacRowChrome<Content: View>: View {
    let current: Bool
    let selected: Bool
    let focused: Bool
    let rule: Bool
    /// The row's and the one's above it, for ``MacRowHover``: the hairlines either side of the
    /// row under the pointer go, as they do beside the playing and the selected one.
    var id: String?
    var previous: String?
    @ViewBuilder let content: (Bool) -> Content
    @Environment(\.macRowHover) private var hover

    var body: some View {
        Hovering { over in
            content(over)
                .lineLimit(1)
                .padding(.leading, 10)
                .padding(.trailing, 12)
                .frame(height: 38)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .circular)
                        .fill(Color.white.opacity(current ? 0.07 : selected ? (focused ? 0.06 : 0.045) : over ? 0.035 : 0))
                        .animation(Motion.hover, value: over)
                }
                .overlay(alignment: .top) {
                    MacRowRule(on: rule, id: id, previous: previous)
                }
                .contentShape(Rectangle())
                .onChange(of: over) { _, now in
                    guard let hover, let id else { return }
                    if now {
                        hover.id = id
                    } else if hover.id == id {
                        hover.id = nil
                    }
                }
        }
    }
}

/// The keys of a list of rows: ↑ and ↓ move the selection (and keep it in sight), Return plays
/// it, Delete takes it out where rows can be.
struct RowKeys: ViewModifier {
    let ids: [String]
    @Binding var selected: String?
    let focus: FocusState<Bool>.Binding
    let scroller: ScrollViewProxy
    let play: (String) -> Void
    var delete: ((String) -> Void)?

    func body(content: Content) -> some View {
        content
            .focusable()
            .focused(focus)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { step(-1) }
            .onKeyPress(.downArrow) { step(1) }
            .onKeyPress(.return) {
                guard let id = selected else { return .ignored }
                play(id)
                return .handled
            }
            .onDeleteCommand {
                guard let id = selected, let delete else { return }
                selected = nil
                delete(id)
            }
    }

    private func step(_ by: Int) -> SwiftUI.KeyPress.Result {
        guard !ids.isEmpty else { return .ignored }
        let at = ids.firstIndex { $0 == selected } ?? (by > 0 ? -1 : ids.count)
        let next = ids[min(max(at + by, 0), ids.count - 1)]
        selected = next
        withAnimation(Motion.control) { scroller.scrollTo(next) }
        return .handled
    }
}

/// Which row of a table the pointer is over (its id), kept by the table: the rows' hairlines
/// read it, so the pointer moving from row to row redraws the hairlines, not the rows.
@MainActor
@Observable
final class MacRowHover {
    var id: String?
}

extension EnvironmentValues {
    @Entry var macRowHover: MacRowHover?
}

/// A row's hairline (over it), gone where the row or the one above it is under the pointer.
private struct MacRowRule: View {
    let on: Bool
    let id: String?
    let previous: String?
    @Environment(\.macRowHover) private var hover

    var body: some View {
        let lit = hover?.id.map { $0 == id || $0 == previous } ?? false
        Rectangle()
            .fill(Web.hairline)
            .frame(height: 1)
            .opacity(on && !lit ? 1 : 0)
            .animation(Motion.hover, value: lit)
            .accessibilityHidden(true)
    }
}

/// A library track in a table: the cells `cols` has, the one playing in the signal's colour.
/// The number is a key that plays it (a ▶ under the pointer); the heart and the stars are keys
/// of their own.
struct MacTrackRow: View {
    let track: LibTrack
    let cols: TrackCols
    let current: Bool
    let selected: Bool
    let focused: Bool
    let rule: Bool
    /// The row above it (its track's path), for the hairlines under the pointer.
    var previous: String?
    /// The album's page: its place there, for the checks' marks after the title.
    var marks: (album: Album, place: Int)?
    /// A track on the network: its picture there (``NetEntry/art``), for the cover's cell.
    var art: String?
    let play: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let _ = BodyCounts.tick("MacTrackRow")
        let live = Web.live(model.store.signal == .none ? .bitPerfect : model.store.signal)
        MacRowChrome(current: current, selected: selected, focused: focused, rule: rule, id: track.path, previous: previous) { over in
            HStack(spacing: TrackCols.gap) {
                ForEach(Array(cols.cells.enumerated()), id: \.offset) { i, cell in
                    self.cell(cell, live: live, over: over)
                        .frame(width: cols.widths[i], alignment: cell.trailing ? .trailing : .leading)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(s.list(track.title, cols.cells.contains(.artist) ? track.artist.map(s.artistLabel) : nil, cols.cells.contains(.album) ? track.album : nil))
        .accessibilityValue(s.list(
            current ? s.t(model.store.playing ? "common.playing" : "common.pause") : nil,
            model.library.dynamics[track.path]?.dr != nil && cols.cells.contains(.dr) ? s.t("dyn.dr", ["n": s.drFigure(model.library.dynamics[track.path])]) : nil,
            Format.clock(track.duration)
        ))
        .accessibilityAddTraits(selected || current ? .isSelected : [])
        .accessibilityAction { play() }
    }

    @ViewBuilder private func cell(_ cell: TrackCell, live: Color, over: Bool) -> some View {
        let library = model.library
        switch cell {
        case .number:
            Button(action: play) {
                // Under the pointer the number gives way to the play mark (a cross-fade).
                ZStack(alignment: .trailing) {
                    Text(track.trackNumber.map { s.num($0) } ?? "–")
                        .font(Web.font(.regular, 13, num: true))
                        .foregroundStyle(current ? live : Web.mockMistDim)
                        .opacity(over && !current ? 0 : 1)
                    SVGIcon(layers: WebIcon.Mock.play, box: CGSize(width: 20, height: 20), width: 10)
                        .foregroundStyle(Web.porcelain)
                        .opacity(over && !current ? 1 : 0)
                }
                .animation(Motion.hover, value: over)
                .frame(width: 22, height: 22, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(MacKeyStyle())
            .accessibilityLabel(s.t("track.play", ["title": track.title]))
        case .cover:
            Button(action: play) {
                MacRowCover(track: track, art: art, current: current, over: over, live: live)
            }
            .buttonStyle(MacKeyStyle())
            .accessibilityLabel(s.t("track.play", ["title": track.title]))
        case .title:
            HStack(spacing: 8) {
                Text(track.title)
                    .font(Web.font(.regular, 15))
                    .foregroundStyle(current ? live : Web.porcelain)
                    .layoutPriority(1)
                if let marks { CheckMarks(track: track, place: marks.place, album: marks.album) }
            }
        case .artist:
            Text(track.artist.map(s.artistLabel) ?? "")
                .font(Web.font(.regular, 13.5))
                .foregroundStyle(Web.mist)
        case .album:
            Text(track.album ?? "")
                .font(Web.font(.regular, 13.5))
                .foregroundStyle(Web.mist)
        case .format:
            Text(s.trackFormat(track))
                .font(Web.font(.regular, 13, num: true))
                .foregroundStyle(track.hiRes ? Web.porcelain : track.lossless ? Web.mist : Web.mockMistDim)
        case .resolution:
            Text(track.lossless && track.bits != nil && track.sampleRate > 0 ? s.resolution(track.bits, track.sampleRate) : track.format)
                .font(Web.font(.regular, 13, num: true))
                .foregroundStyle(track.lossless ? Web.mist : Web.mockMistDim)
        case .dr:
            let measured = library.dynamics[track.path]
            Text(s.drFigure(measured))
                .font(Web.font(.regular, 13, num: true))
                .foregroundStyle(measured?.dr == nil ? Web.mockMistDim : Web.mist)
                .help(s.t("dyn.help"))
        case .time:
            Text(Format.clock(track.duration))
                .font(Web.font(.regular, 13, num: true))
                .foregroundStyle(Web.mist)
        case .rating:
            RowStars(path: track.path, title: track.title)
        case .heart:
            RowHeart(path: track.path, title: track.title)
        }
    }
}

/// A track's heart at the row's end (15): outlined in mist-dim, filled in porcelain.
struct RowHeart: View {
    let path: String
    let title: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let marks = model.library.marks
        let on = marks.isFavorite(path)
        MacHeartKey(on: on, size: 24, iconSize: 15, colour: Web.mockMistDim, onColour: Web.porcelain, hoverColour: Web.mist, disabledColour: Web.mockMistDim, enabled: markable(path), label: s.t(on ? "fav.removeNamed" : "fav.addNamed", ["title": title])) {
            marks.setFavorite(path, !on)
        }
        .help(s.t(on ? "fav.remove" : "fav.add"))
    }
}

/// A track's stars in a row (where Settings › Star ratings has them): five small ones, a click
/// gives that many (the same again takes them off).
struct RowStars: View {
    let path: String
    let title: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let marks = model.library.marks
        let rating = marks.rating(path)
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { n in
                Button { marks.setRating(path, n == rating ? 0 : n) } label: {
                    SVGIcon(layers: WebIcon.star, box: CGSize(width: 14, height: 14), width: 11)
                        .foregroundStyle(n <= rating ? Web.porcelain : Color.white.opacity(0.14))
                        .frame(width: 12, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(n == rating ? s.t("rate.clear") : s.t("rate.give", ["n": s.num(n)]))
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .disabled(!markable(path))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(s.t("rate.of", ["title": title]))
        .accessibilityValue(rating > 0 ? s.t("rate.give", ["n": s.num(rating)]) : "")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if rating < 5 { marks.setRating(path, rating + 1) }
            case .decrement: if rating > 0 { marks.setRating(path, rating - 1) }
            @unknown default: break
            }
        }
    }
}

/// After a title on an album's page: the quality check's verdict where it isn't genuine (in
/// alarm where the file is less than it claims; a click opens the report), and the rip check's
/// "differs".
struct CheckMarks: View {
    let track: LibTrack
    let place: Int
    let album: Album
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let checks = model.checks
        HStack(spacing: 6) {
            if ripMiss(checks.rips[album.id], place) {
                badge(s.t("rip.track"), Web.alarm)
                    .help(s.t("rip.trackHelp"))
                    .accessibilityLabel(s.t("rip.trackHelp"))
            }
            if let r = checks.quality[track.path], BadgeTone(r.verdict.kind) != .ok {
                let tone = BadgeTone(r.verdict.kind)
                Button { checks.shown = track } label: {
                    if tone == .ok {
                        SVGIcon(layers: WebIcon.Mock.check, box: CGSize(width: 16, height: 16), width: 13)
                            .foregroundStyle(Web.mist)
                            .frame(height: 18)
                    } else {
                        badge(s.verdictLabel(r.verdict.kind), tone == .suspect ? Web.alarm : Web.mist)
                    }
                }
                .buttonStyle(.plain)
                .help(s.sentences(s.verdictLabel(r.verdict.kind), s.t("q.dialog")))
                .accessibilityLabel(s.verdictLabel(r.verdict.kind))
                .accessibilityHint(s.t("q.dialog"))
            }
        }
        .fixedSize()
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(Web.font(.medium, 11))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .frame(height: 18)
            .background(Capsule().fill(color.opacity(0.13)))
    }
}

// MARK: - The track list

/// Every track (or what the search and the filters leave) as a table: number, title, artist,
/// album, format, DR once something is measured, time, the stars where they are on, the heart;
/// a click on a column's name orders the list by it. Built as it scrolls.
struct MacTrackTable: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var width: CGFloat = 0
    /// The width the table is offered (measured on an empty line, which a wide row never
    /// widens), for the header's columns before the scroll view has told its own.
    @State private var offered: CGFloat = 0
    @State private var selected: String?
    @FocusState private var focused: Bool
    /// A new order asked for from the header and not come yet (the list is sorted off the main
    /// thread): when it comes, the rows move to their places.
    @State private var sorting = false

    var body: some View {
        let _ = BodyCounts.tick("MacTrackTable")
        let library = model.library
        let tracks = library.shownTracks
        let paths = tracks.map(\.path)
        let cells: [TrackCell] = [.cover, .title, .artist, .album, .format] + (library.anyDynamics ? [.dr] : []) + [.time] + (library.ratingsShown ? [.rating] : []) + [.heart]
        let cols = TrackCols(cells, width: width > 0 ? width : offered)
        let now = model.store.now?.path
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(height: 0)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width.rounded(.down) }) { offered = $0 }
            MacTableHeader(cols: cols, sort: (library.trackSort, library.trackAscending)) { key in
                // The rows find their new places in ``Motion/content`` once the order comes.
                sorting = true
                library.sortTracks(by: key)
            }
            if tracks.isEmpty {
                if library.tracksReady {
                    Text(nothingText(s, library))
                        .font(Web.font(.regular, 15))
                        .foregroundStyle(Web.mist)
                        .padding(.vertical, 16)
                        .padding(.leading, 10)
                }
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(tracks.enumerated()), id: \.element.path) { i, track in
                                let current = track.path == now
                                let previous = i > 0 ? tracks[i - 1].path : nil
                                let rule = i > 0 && !current && selected != track.path && previous != now && previous != selected
                                MacTrackRow(track: track, cols: cols, current: current, selected: selected == track.path, focused: focused, rule: rule, previous: previous) { play(track) }
                                    .id(track.path)
                                    .onTapGesture(count: 2) { play(track) }
                                    .simultaneousGesture(TapGesture().onEnded {
                                        selected = track.path
                                        focused = true
                                    })
                                    .contextMenu { TrackActions(track: track, inAlbum: false) { play(track) } }
                            }
                        }
                        .scrollTargetLayout()
                        .frame(width: width > 0 ? width : nil)
                        // (minWidth 0: the frame takes the scroll view's width, never the rows'
                        // last one, so the scroll view narrows with the window and tells it.)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .modifier(MacRowChanges(ids: paths, animate: sorting))
                    }
                    .contentMargins(.bottom, macFootRoom, for: .scrollContent)
                    .softTopEdge()
                    .visibleWidth($width)
                    .scrollerInMargin()
                    // (Another section and back: it opens where it was.)
                    .keepsPlace(ListPlace.of(LibView.tracks), in: library)
                    .modifier(RowKeys(ids: paths, selected: $selected, focus: $focused, scroller: scroller) { path in
                        if let t = library.track(path) { play(t) }
                    })
                    .onChange(of: model.libraryHome) {
                        if let first = library.shownTracks.first { withAnimation(Motion.content) { scroller.scrollTo(first.path, anchor: .top) } }
                    }
                }
            }
        }
        .onChange(of: paths) { sorting = false }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(s.t("lib.tracks"))
    }

    /// The list as it shows, from `track` on.
    private func play(_ track: LibTrack) {
        let library = model.library
        let tracks = library.shownTracks
        guard let i = tracks.firstIndex(where: { $0.path == track.path }) else { return }
        library.play(tracks, from: i, source: PlayedFrom(.tracks))
    }
}

/// A track's album cover in a table's first column (28, radius 6): the grid's small copy, the
/// album's letter on the slate where it has none. Under the pointer it darkens under the play
/// mark; the current track's goes dark under a ring in the signal's colour, with the playing or
/// paused mark on it.
struct MacRowCover: View {
    let track: LibTrack
    /// A network track's picture, instead of a library album's.
    var art: String?
    let current: Bool
    let over: Bool
    let live: Color
    @Environment(AppModel.self) private var model

    static let side: CGFloat = 28
    private static let corner: CGFloat = 6

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.corner, style: .circular)
        ZStack {
            if let art {
                NetArtView(art: art, side: Self.side, corner: Self.corner) { Web.slate700 }
            } else if let album = model.library.album(track.albumId) {
                MacArt(album: album, side: Self.side, corner: Self.corner)
            } else {
                Web.slate700
            }
            if current {
                shape.fill(Color.black.opacity(0.5))
                shape.strokeBorder(live, lineWidth: 1.5)
                SVGIcon(layers: model.store.playing ? WebIcon.Mock.play : WebIcon.Mock.pause, box: CGSize(width: 20, height: 20), width: 10)
                    .foregroundStyle(live)
            } else {
                shape.fill(Color.black.opacity(0.45))
                    .opacity(over ? 1 : 0)
                SVGIcon(layers: WebIcon.Mock.play, box: CGSize(width: 20, height: 20), width: 10)
                    .foregroundStyle(Web.porcelain)
                    .opacity(over ? 1 : 0)
            }
        }
        .animation(Motion.hover, value: over)
        .frame(width: Self.side, height: Self.side)
        .clipShape(shape)
        .boxShadows(shape, [.outer(0, 0, 0, 1, .white.opacity(0.07))])
        .contentShape(shape)
    }
}
#endif
