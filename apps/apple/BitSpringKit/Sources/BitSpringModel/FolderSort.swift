import Foundation

// The order of a folder's tracks (Android's FolderSort.kt, rule for rule): in the Folders
// section (`lib.folderSort`) and in a folder on a media server (`net.sort`).

/// The orders of a folder's tracks. ``name`` is the folder's own order: the files by name in the
/// Folders section, the server's order on a media server (which may be "recently added", or an
/// album's track order), the files by name on a share. ``added``: the newest files first, by the
/// time the file last changed (as the albums' "recently added"); not on the network, whose tracks
/// carry none. The others are the track list's, the same way up as its column headers start
/// (``nextTrackSort(_:ascending:picked:)``): text and numbers from the first, length and format
/// from the largest.
public enum FolderSort: String, CaseIterable, Sendable {
    case name, number, title, artist, album, year, duration, format, added

    /// The track list's order it sorts by; nil for the folder's own and for ``added``.
    public var track: TrackSort? {
        switch self {
        case .name, .added: nil
        case .number: .number
        case .title: .title
        case .artist: .artist
        case .album: .album
        case .year: .year
        case .duration: .duration
        case .format: .format
        }
    }

    /// The order kept under `id`; the folder's own for none (or one this version doesn't know).
    public static func of(_ id: String?) -> FolderSort {
        id.flatMap(FolderSort.init(rawValue:)) ?? .name
    }

    /// A media server's tracks carry no bits or rate (only "FLAC", "MP3") and no file time: no
    /// format or added order there.
    public static let network: [FolderSort] = allCases.filter { $0 != .format && $0 != .added }

    /// Its name in the menu (`lib.trackSort.*`); `ownOrder` names ``name`` there: "by file name"
    /// (`lib.trackSort.name`), "as on the server" (`lib.trackSort.server`). ``added`` is "recently
    /// added", as the albums' order says it (`lib.sort.added`).
    public func labelKey(ownOrder: String) -> String {
        switch self {
        case .name: ownOrder
        case .added: "lib.sort.added"
        default: "lib.trackSort.\(rawValue)"
        }
    }
}

/// A folder's `tracks` (in the folder's own order) in `sort`'s: ``FolderSort/name`` keeps them as
/// they are; the others sort as the track list does, untagged tracks last, ties in album order.
public func sortFolderTracks(_ tracks: [LibTrack], _ sort: FolderSort, order: TextOrder) -> [LibTrack] {
    guard let places = folderOrder(tracks, sort, order) else { return tracks }
    return places.map { tracks[$0] }
}

/// A folder's tracks on a media server (`entries`: in the server's order) in `sort`'s, by the
/// tags the server sent. The entries themselves come back (what Play and the queue take), each
/// by its place: two with the same tags (or the same address) stay apart.
public func sortNetTracks(_ entries: [NetEntry], _ sort: FolderSort, order: TextOrder) -> [NetEntry] {
    guard sort.track != nil, sort != .added, entries.count > 1, let places = folderOrder(entries.map(\.asLibTrack), sort, order) else { return entries }
    return places.map { entries[$0] }
}

/// The places of `tracks` in `sort`'s order; nil: as they are.
private func folderOrder(_ tracks: [LibTrack], _ sort: FolderSort, _ order: TextOrder) -> [Int]? {
    guard tracks.count > 1 else { return nil }
    // The newest first; files of the same time keep the folder's own order (the place breaks
    // the tie: Swift's sort isn't stable by itself).
    if sort == .added {
        return tracks.indices.sorted { i, j in
            tracks[i].mtime != tracks[j].mtime ? tracks[i].mtime > tracks[j].mtime : i < j
        }
    }
    guard let by = sort.track else { return nil }
    // A folder is mostly one album, maybe of several discs: its numbers go disc by disc (the
    // track list's number column doesn't: there it is the number alone). Untagged ones keep
    // their place, last.
    if sort == .number {
        return tracks.indices.sorted { i, j in
            let a = tracks[i], b = tracks[j]
            if (a.trackNumber == nil) != (b.trackNumber == nil) { return b.trackNumber == nil }
            if a.trackNumber == nil { return i < j }
            if (a.discNumber ?? 1) != (b.discNumber ?? 1) { return (a.discNumber ?? 1) < (b.discNumber ?? 1) }
            if (a.trackNumber ?? 0) != (b.trackNumber ?? 0) { return (a.trackNumber ?? 0) < (b.trackNumber ?? 0) }
            return i < j
        }
    }
    var texts = Set<String>()
    for t in tracks {
        texts.insert(t.title)
        texts.insert(t.artistOf)
        texts.insert(t.album ?? "")
        texts.insert(t.year ?? "")
    }
    let rank = order.ranks(texts)
    func key(_ s: String) -> Int32 { rank[s] ?? 0 }
    let rows = tracks.enumerated().map { i, t in
        LibraryIndex.TrackRow(
            track: t, hay: "", title: key(t.title), artistOf: t.artistOf, artist: key(t.artistOf), album: key(t.album ?? ""),
            year: key(t.year ?? ""), place: i
        )
    }
    let (_, ascending) = nextTrackSort(.fav, ascending: true, picked: by)
    return sortTracks(rows, by, ascending: ascending, marks: MarkSnapshot()).map(\.place)
}
