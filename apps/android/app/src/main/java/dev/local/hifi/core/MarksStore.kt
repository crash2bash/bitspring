package dev.local.hifi.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** The streaming service a queue entry belongs to ("qobuz" for qobuz:track:123), or null for a file. */
fun serviceOf(path: String?): String? = path?.let { Regex("^(qobuz|tidal):track:\\d+$").find(it)?.groupValues?.get(1) }

/** A track that can carry a mark: a file, not a streaming service's track (those have that
 *  service's own favourites), not one on the network (browsed, not in the library) and not a
 *  playlist line whose file was never found. */
fun markable(path: String?): Boolean = !path.isNullOrEmpty() && serviceOf(path) == null && !isNetworkPath(path) && !path.startsWith("missing:")

/**
 * What the listener marked: favourite tracks and albums, and ratings (marks.svelte.ts). Kept by
 * the backend (on this device only); a change made here shows at once and is then confirmed by
 * it. Runs on the app's main-thread scope.
 */
class MarksStore(private val api: PlayerApi, private val scope: CoroutineScope, private val settings: UiSettings) {
    var tracks by mutableStateOf<Map<String, Mark>>(emptyMap())
        private set
    var albums by mutableStateOf<Map<String, AlbumMark>>(emptyMap())
        private set

    /** The backend's revision we show (see Marks.rev). */
    private var rev = -1L

    fun fav(path: String): Boolean = tracks[path]?.fav ?: false

    /** 1 to 5 stars; 0: not rated. */
    fun rating(path: String): Int = tracks[path]?.rating ?: 0

    fun album(id: String): Boolean = id in albums

    /** Whether the stars show: off until the listener asks for them in Settings. The hearts are always there. */
    var ratings: Boolean
        get() = settings.bool(RATINGS_KEY, false)
        set(v) = settings.putBool(RATINGS_KEY, v)

    /** Fetch everything marked: at the start, and when the backend says the marks changed
     *  without us (the phone remote, the API, a favourite album renamed by a scan). */
    suspend fun load() {
        // (Nothing to show yet on failure; the next change or announcement asks again.)
        val all = runCatching { api.marks() }.getOrNull() ?: return
        rev = all.rev
        tracks = all.tracks
        albums = all.albums
    }

    /** [load], unless they have been fetched: for what goes by them at the start. */
    suspend fun loadedOnce() {
        if (rev < 0) load()
    }

    /** Wait for the backend's word on a change shown already. Its revision is the one after
     *  ours (or ours: nothing changed) unless something else changed meanwhile — or the change
     *  couldn't be saved: then what it has is fetched and shown instead. */
    private fun settle(change: suspend () -> Long) {
        scope.launch {
            val r = runCatching { change() }.getOrNull()
            if (r != null && (r == rev || r == rev + 1)) rev = r else load()
        }
    }

    private fun put(path: String, m: Mark) {
        tracks = if (m.fav || m.rating != 0) tracks + (path to m) else tracks - path
    }

    private fun nowSecs() = System.currentTimeMillis() / 1000

    fun setFavorite(path: String, on: Boolean) {
        if (!markable(path)) return
        val m = tracks[path] ?: Mark()
        put(path, m.copy(fav = on, at = if (on) nowSecs() else 0))
        settle { api.markFavorite(path, on) }
    }

    /** [rating]: 1 to 5; 0 takes the stars away. */
    fun setRating(path: String, rating: Int) {
        if (!markable(path)) return
        val m = tracks[path] ?: Mark()
        put(path, m.copy(rating = rating))
        settle { api.markRating(path, rating) }
    }

    fun setAlbumFavorite(id: String, on: Boolean) {
        albums = if (on) albums + (id to AlbumMark(nowSecs())) else albums - id
        settle { api.markAlbum(id, on) }
    }

    private companion object {
        const val RATINGS_KEY = "ratings"
    }
}
