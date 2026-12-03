package dev.local.hifi.core

import kotlinx.serialization.Serializable

// A playlist as `playlist_get` answers it, the import report, the streaming accounts (api.ts
// PlaylistDetail, Imported, StreamingStatus), and the pure parts of Playlists.svelte's editing.

/** An entry as the playlist page gets it: the entry and whether it can play now. */
@Serializable
data class DetailEntry(
    val uri: String? = null,
    val title: String,
    val artist: String? = null,
    val album: String? = null,
    val duration: Double? = null,
    val isrc: String? = null,
    /** The file is there (or the streaming track is, in a build with that service). */
    val available: Boolean = false,
) {
    /** The entry as it is saved (Playlists.svelte's `strip`). */
    fun entry() = PlaylistEntry(uri, title, artist, album, duration, isrc)
}

@Serializable
data class PlaylistDetail(
    val id: String,
    val name: String,
    val entries: List<DetailEntry> = emptyList(),
    /** Its rules, for a smart playlist: its entries are picked from the library each time. */
    val smart: SmartRules? = null,
)

/** What an import found: of [total] lines, [found] are in the library; [missing] names the others. */
@Serializable
data class Imported(
    val id: String,
    val name: String,
    val total: Int,
    val found: Int,
    val missing: List<String> = emptyList(),
)

@Serializable
data class StreamingAccount(
    /** "qobuz" | "tidal" */
    val service: String,
    val signedIn: Boolean = false,
    val user: String? = null,
    val note: String? = null,
)

@Serializable
data class StreamingStatus(
    /** This build has the services at all. */
    val available: Boolean = false,
    val accounts: List<StreamingAccount> = emptyList(),
    /** "max" | "hires96" | "cd" */
    val quality: String = "max",
)

/** The services' names as they write them (api.ts SERVICE_NAME). */
val SERVICE_NAME = mapOf("qobuz" to "Qobuz", "tidal" to "TIDAL")

/** The services signed in to, in the order the status lists them. */
fun StreamingStatus?.signedIn(): List<String> = this?.accounts.orEmpty().filter { it.signedIn }.map { it.service }

/** Only what can play now, from entry [from] on: the paths, and where in them [from] landed
 *  (Playlists.svelte's `playable`; the queue skips nothing it is given). */
fun playableFrom(entries: List<DetailEntry>, from: Int = 0): Pair<List<DetailEntry>, Int> {
    val ok = entries.withIndex().filter { (_, e) -> e.available && e.uri != null }
    val start = ok.indexOfFirst { it.index >= from }.coerceAtLeast(0)
    return ok.map { it.value } to start
}

/** The entries with entry [i] moved [by] places, or null when that leaves the list. */
fun movedEntries(entries: List<PlaylistEntry>, i: Int, by: Int): List<PlaylistEntry>? {
    val j = i + by
    if (i !in entries.indices || j !in entries.indices) return null
    return entries.toMutableList().apply { this[i] = entries[j]; this[j] = entries[i] }
}

/** An entry taken out, to be put back by "Undo" where it was (if the playlist is still [id]). */
data class Removed(val id: String, val at: Int, val entry: PlaylistEntry)

/** The entries with [r]'s entry back at its place (at the end, if the list got shorter meanwhile). */
fun putBack(entries: List<PlaylistEntry>, r: Removed): List<PlaylistEntry> =
    entries.toMutableList().apply { add(r.at.coerceAtMost(size), r.entry) }

/** "Artist — Album", as far as known (the phone list's second line). */
fun DetailEntry.byline(): String = listOfNotNull(artist, album).filter { it.isNotEmpty() }.joinToString(" — ")
