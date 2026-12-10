package dev.local.hifi.core

import kotlinx.serialization.Serializable

// Music on the network, browsed and played where it is (docs/network-sources.md): media servers
// (UPnP/DLNA) and computers with shared folders (SMB), as the network_* commands answer them.

/** A media server or a computer with shares (network.rs NetServer). */
@Serializable
data class NetServer(
    /** "dlna:<udn>" or "smb://<host>". */
    val id: String,
    /** "dlna" | "smb" */
    val kind: String,
    val name: String,
    /** The model ("Synology DS220+"), or the host's address. */
    val detail: String = "",
    /** Kept between runs (a computer added by hand, a media server browsed before). */
    val saved: Boolean = false,
    /** Seen on the network now (a saved media server may not be). */
    val online: Boolean = true,
) {
    val smb: Boolean get() = kind == "smb"

    /** A computer's address, as `network_add_smb` takes it ("smb://nas.local" → "nas.local"). */
    val host: String get() = id.removePrefix("smb://")
}

/** One entry of a folder (network.rs NetEntry): a folder to open, or a track to play. */
@Serializable
data class NetEntry(
    /** "folder" | "track" */
    val kind: String,
    /** A folder's: what `network_browse` takes as `folder`. A track's: its address, the path to play. */
    val id: String,
    val title: String,
    val artist: String? = null,
    val album: String? = null,
    val albumArtist: String? = null,
    val genre: String? = null,
    val year: Int? = null,
    val trackNumber: Int? = null,
    val discNumber: Int? = null,
    /** Seconds (media servers say; shares don't). */
    val duration: Double? = null,
    /** "FLAC 24/96", "DSF", "MP3". */
    val format: String? = null,
    /** A picture to ask `network_art` for. */
    val art: String? = null,
) {
    val folder: Boolean get() = kind == "folder"
}

/** A track on a media server (`http://…`) or a share (`smb://…`): played where it is, never a
 *  file of this phone (network.rs `is_uri`). */
fun isNetworkPath(path: String?): Boolean = path != null && (path.startsWith("http://") || path.startsWith("smb://"))

/** A folder's entries as the section lists them: its folders first, then its tracks, each in the server's order. */
fun foldersFirst(entries: List<NetEntry>): List<NetEntry> = entries.filter { it.folder } + entries.filter { !it.folder }

/** What the queue and its messages call a network track until it plays (the entry's own tags). */
fun NetEntry.label() = LibTrack(
    path = id, title = title, artist = artist ?: albumArtist, albumArtist = albumArtist, album = album, genre = genre,
    year = year?.toString(), trackNumber = trackNumber, discNumber = discNumber, duration = duration ?: 0.0,
    sampleRate = 0, channels = 2, format = format.orEmpty(),
)
