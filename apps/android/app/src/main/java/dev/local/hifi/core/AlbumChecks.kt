package dev.local.hifi.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** How far a check of an album has come. */
data class Progress(val album: String, val done: Int, val total: Int)

/**
 * What the album pages found out about their files (Library.svelte's quality and rip checks):
 * the quality check's answers by path, the rip check's by album, and the one of each that runs.
 * Kept for as long as the app runs, as the web page keeps them while the library is up, so an
 * album opened again shows what was found.
 */
class AlbumChecks(private val api: PlayerApi, private val scope: CoroutineScope, private val library: LibraryState) {
    val quality = mutableStateMapOf<String, QualityReport>()
    var checking by mutableStateOf<Progress?>(null)
        private set
    /** A track that couldn't be checked: its album, its title and why. */
    var qualityError by mutableStateOf<Triple<String, String, EngineError>?>(null)
        private set

    val rips = mutableStateMapOf<String, RipResult>()
    var ripping by mutableStateOf<Progress?>(null)
        private set
    /** Why the rip check of an album failed. */
    var ripError by mutableStateOf<Pair<String, EngineError>?>(null)
        private set
    /** "Verify the rip" was pressed for this album and waits for a yes: it is the one thing here that goes online. */
    var ripAsking by mutableStateOf<String?>(null)

    /** The track whose quality report is open (its dialog). */
    var shown by mutableStateOf<LibTrack?>(null)

    /** Results from earlier checks show as soon as the album opens. */
    suspend fun loadCached(album: Album, tracks: List<LibTrack>) {
        val paths = tracks.map { it.path }.filter { it !in quality }
        if (paths.isNotEmpty()) {
            runCatching { api.qualityCached(paths) }.getOrNull()?.forEachIndexed { i, r -> if (r != null) quality[paths[i]] = r }
        }
        if (ripFit(tracks) && album.id !in rips) {
            runCatching { api.ripCached(tracks.map { it.path }) }.getOrNull()?.let { rips[album.id] = it }
        }
    }

    /** Check the album's tracks not checked (or measured) yet: three at once, as the web page does
     *  (each decodes a whole file, and the storage may be slow). */
    fun checkQuality(album: Album, tracks: List<LibTrack>) {
        if (checking != null) return
        val dynamics = library.dynamics
        val todo = tracks.filter { it.path !in quality || it.path !in dynamics }
        checking = Progress(album.id, 0, todo.size)
        if (qualityError?.first == album.id) qualityError = null
        scope.launch {
            var next = 0
            // (All on the main thread: `next` and the count need no lock.)
            val worker = suspend {
                while (next < todo.size) {
                    val tr = todo[next++]
                    try {
                        quality[tr.path] = api.qualityCheck(tr.path)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        qualityError = Triple(album.id, tr.title, engineError(e))
                    }
                    checking = checking?.let { it.copy(done = it.done + 1) }
                }
            }
            try {
                (1..3).map { async { worker() } }.awaitAll()
                library.loadDynamics()
            } finally {
                checking = null
            }
        }
    }

    /** Read the album and ask the CUETools database, after the yes; its progress is asked for while it runs. */
    fun checkRip(album: Album, tracks: List<LibTrack>) {
        if (ripping != null) return
        ripAsking = null
        if (ripError?.first == album.id) ripError = null
        val paths = tracks.map { it.path }
        ripping = Progress(album.id, 0, paths.size)
        scope.launch {
            val watch = launch {
                while (true) {
                    delay(400)
                    val p = runCatching { api.ripProgress() }.getOrNull()
                    if (p != null && p.size == 2) ripping = ripping?.copy(done = p[0], total = p[1])
                }
            }
            try {
                rips[album.id] = api.ripCheck(paths)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                ripError = album.id to engineError(e)
            } finally {
                watch.cancel()
                ripping = null
            }
        }
    }
}
