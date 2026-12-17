package dev.local.hifi.core

// Folders played through: a queue started in the Folders section goes on, as its last track
// starts, with the next folder in the tree (the next album beside it, say), one folder at a time,
// instead of stopping. The queue stays a folder long, and the next folder is there before the
// last track ends: the engine opens it ahead, with no gap between them.

/** The next folder's tracks to add after the queue's last one, and the folder they are in. */
data class PlayOnNext(val folder: String, val paths: List<String>)

/**
 * Whether the queue goes on into the next folder now: switched on, the queue's last entry
 * playing (or waited at), and that entry still the last one a folder put there ([tail]: a queue
 * added to or changed since ends with something else). Not with repeat (the queue comes round
 * again, or the track does) nor shuffle (a random order has no next folder).
 */
fun playsOn(on: Boolean, index: Int, paths: List<String>, tail: String?, repeat: String, shuffle: Boolean): Boolean =
    on && tail != null && repeat == "off" && !shuffle && paths.isNotEmpty() && index == paths.lastIndex && paths.last() == tail

/**
 * What follows the track at [last] in [tree]: the next folder with files of its own after the
 * one its file is in, those files in [sort]'s order (as "Play" plays them). Null when it is not
 * in the tree any more or nothing follows.
 */
fun playOnAfter(tree: FolderTree, last: String, sort: FolderSort, order: TextOrder): PlayOnNext? {
    val here = tree.folderOf(last) ?: return null
    val next = tree.after(here) ?: return null
    val paths = sortFolderTracks(next.tracks, sort, order).map { it.path }
    return if (paths.isEmpty()) null else PlayOnNext(next.path, paths)
}
