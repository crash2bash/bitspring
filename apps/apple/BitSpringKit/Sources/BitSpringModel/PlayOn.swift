import Foundation

// Folders played through (Android's PlayOn.kt, rule for rule): a queue started in the Folders
// section goes on, as its last track starts, with the next folder in the tree (the next album
// beside it, say), one folder at a time, instead of stopping. The queue stays a folder long, and
// the next folder is there before the last track ends: the core opens it ahead, with no gap
// between them.

/// The next folder's tracks to add after the queue's last one, and the folder they are in.
public struct PlayOnNext: Sendable, Hashable {
    public let folder: String
    public let tracks: [LibTrack]

    public init(folder: String, tracks: [LibTrack]) {
        self.folder = folder
        self.tracks = tracks
    }

    public var paths: [String] { tracks.map(\.path) }
}

/// Whether the queue goes on into the next folder now: switched on, the queue's last entry
/// playing (or waited at), and that entry still the last one a folder put there (`tail`: a queue
/// added to or changed since ends with something else). Not with repeat (the queue comes round
/// again, or the track does) nor shuffle (a random order has no next folder).
public func playsOn(on: Bool, index: Int, paths: [String], tail: String?, repeatMode: String, shuffle: Bool) -> Bool {
    guard on, let tail, let last = paths.last else { return false }
    return repeatMode == "off" && !shuffle && index == paths.count - 1 && last == tail
}

/// What follows the track at `last` in `tree`: the next folder with files of its own after the
/// one its file is in, those files in `sort`'s order (as "Play" plays them). Nil when it is not
/// in the tree any more or nothing follows.
public func playOnAfter(_ tree: FolderTree, last: String, sort: FolderSort, order: TextOrder) -> PlayOnNext? {
    guard let here = tree.folderOf(last), let next = tree.after(here) else { return nil }
    return PlayOnNext(folder: next.path, tracks: sortFolderTracks(next.tracks, sort, order: order))
}
