package dev.local.hifi.core

import java.util.IdentityHashMap

/**
 * The orders of a folder's tracks: in the Folders section ("lib.folderSort") and in a folder on
 * the network ("net.sort"). [Name] is the folder's own order: the files by name in the Folders
 * section, the server's order on a media server (which may be "recently added", or an album's
 * track order), the files by name on a share. [Added]: the newest files first, by the time the
 * file last changed (as the albums' "recently added"); not on the network, whose tracks carry
 * none. The others are the Tracks list's, the same way up as its column headers start
 * ([nextTrackSort]): text and numbers from the first, length and format from the largest.
 */
enum class FolderSort(val id: String, val track: TrackSort?) {
    Name("name", null),
    Number("number", TrackSort.Number),
    Title("title", TrackSort.Title),
    Artist("artist", TrackSort.Artist),
    Album("album", TrackSort.Album),
    Year("year", TrackSort.Year),
    Duration("duration", TrackSort.Duration),
    Format("format", TrackSort.Format),
    Added("added", null);

    companion object {
        fun of(id: String?): FolderSort = entries.find { it.id == id } ?: Name

        /** A media server's tracks carry no bits or rate (only "FLAC", "MP3") and no file time: no
         *  Format or Added order there. */
        val network: List<FolderSort> = entries - Format - Added
    }
}

/**
 * A folder's [tracks] (in the folder's own order) in [sort]'s: [FolderSort.Name] keeps them as
 * they are; the others sort as the Tracks list does, untagged tracks last, ties in album order.
 */
fun sortFolderTracks(tracks: List<LibTrack>, sort: FolderSort, order: TextOrder): List<LibTrack> {
    if (tracks.size < 2) return tracks
    // (Stable: files of the same time keep the folder's own order.)
    if (sort == FolderSort.Added) return tracks.sortedByDescending { it.mtime }
    val by = sort.track ?: return tracks
    // A folder is mostly one album, maybe of several discs: its numbers go disc by disc (the
    // Tracks list's number column doesn't: there it is the number alone). Untagged ones keep their place, last.
    if (sort == FolderSort.Number) {
        return tracks.sortedWith(compareBy<LibTrack>({ it.trackNumber == null }, { if (it.trackNumber == null) 0 else it.discNumber ?: 1 }, { it.trackNumber ?: 0 }))
    }
    val keys = HashMap<String, SortKey>()
    fun key(s: String) = keys.getOrPut(s) { order.key(s) }
    val rows = tracks.map { t ->
        val artistOf = t.albumArtist ?: t.artist ?: ""
        TrackRow(t, "", key(t.title), artistOf, key(artistOf), key(t.album ?: ""), key(t.year ?: ""))
    }
    val (_, asc) = nextTrackSort(TrackSort.Fav, true, by)
    return sortTracks(rows, by, asc, order, fav = { false }, rating = { 0 }).map { it.track }
}

/** A folder's tracks on a media server ([tracks]: in the server's order) in [sort]'s, by the tags the server sent. */
fun sortNetTracks(tracks: List<NetEntry>, sort: FolderSort, order: TextOrder): List<NetEntry> {
    if (sort.track == null || sort == FolderSort.Added || tracks.size < 2) return tracks
    val of = IdentityHashMap<LibTrack, NetEntry>(tracks.size)
    val labels = tracks.map { e -> e.label().also { of[it] = e } }
    return sortFolderTracks(labels, sort, order).map { of.getValue(it) }
}
