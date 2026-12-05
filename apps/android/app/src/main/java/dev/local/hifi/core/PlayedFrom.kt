package dev.local.hifi.core

/**
 * Where in the library the queue was started: an album's page, a folder, the track list, a
 * playlist. A tap on the playing track's cover leads back there; a long press offers the album,
 * the artist and the folder whatever it was started from.
 */
data class PlayedFrom(val kind: Kind, val value: String = "") {
    enum class Kind(val id: String) { Album("album"), Folder("folder"), Tracks("tracks"), Playlist("playlist") }

    /** As kept in the settings: "folder\t/storage/…". */
    fun encode(): String = "${kind.id}\t$value"

    companion object {
        fun decode(s: String): PlayedFrom? {
            if (s.isEmpty()) return null
            val kind = Kind.entries.find { it.id == s.substringBefore('\t') } ?: return null
            return PlayedFrom(kind, s.substringAfter('\t', ""))
        }
    }
}

/** Where a tap on the playing track's cover leads. */
sealed interface CoverPlace {
    /** The track's album (also for anything started elsewhere: streaming, a link, the queue). */
    data object Album : CoverPlace

    /** The folder its file is in, in the Folders section. */
    data object Folder : CoverPlace

    /** The Tracks section. */
    data object Tracks : CoverPlace

    /** That playlist's page. */
    data class Playlist(val id: String) : CoverPlace
}

/**
 * Back to where the queue was started, while the track playing still belongs to it: a track
 * from elsewhere (added to the queue later) leads to its album. A folder counts the track's file
 * anywhere below it; a playlist and the track list take what they were given.
 */
fun coverPlace(from: PlayedFrom?, trackPath: String): CoverPlace = when (from?.kind) {
    PlayedFrom.Kind.Folder -> if (from.value.isNotEmpty() && isInside(filePath(trackPath), from.value)) CoverPlace.Folder else CoverPlace.Album
    PlayedFrom.Kind.Tracks -> CoverPlace.Tracks
    PlayedFrom.Kind.Playlist -> if (from.value.isNotEmpty()) CoverPlace.Playlist(from.value) else CoverPlace.Album
    PlayedFrom.Kind.Album, null -> CoverPlace.Album
}
