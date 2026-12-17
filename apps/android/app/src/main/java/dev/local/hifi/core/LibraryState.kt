package dev.local.hifi.core

import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * The library as Library.svelte loads it: its status (folders, scan progress, counts), and the
 * albums and tracks, fetched again only when the library's revision moves. Asked for every
 * second while a scan runs and every ten seconds at rest, while the app can be seen; a `library`
 * event (a scan starting or ending) asks at once. Runs on the app's main-thread scope.
 */
class LibraryState(val api: PlayerApi, private val scope: CoroutineScope, private val labels: Labels) {
    var status by mutableStateOf<LibraryStatus?>(null)
        private set
    var albums by mutableStateOf<List<Album>>(emptyList())
        private set
    var tracks by mutableStateOf<List<LibTrack>>(emptyList())
        private set

    /** Each track's album, by path: which album plays, for the grid's "Playing" and the cover. */
    var albumOfPath by mutableStateOf<Map<String, String>>(emptyMap())
        private set

    private val trackByPath by derivedStateOf { tracks.associateBy { it.path } }

    /** The library's track at [path] (null: not in the library). */
    fun trackOf(path: String): LibTrack? = trackByPath[path]

    /** The library has been looked at whole since the start: a look with no scan running (the
     *  core scans at every start), so [tracks] is what the folders hold, not the list before the
     *  first answer or one half-way through a scan. */
    var complete by mutableStateOf(false)
        private set

    /** The dynamics measured so far (DR, loudness range), by track path and by album id: with the
     *  quality check and with volume levelling's measuring. */
    var dynamics by mutableStateOf<Map<String, Dynamics>>(emptyMap())
        private set
    var albumDynamics by mutableStateOf<Map<String, Dynamics>>(emptyMap())
        private set
    private var dynamicsRev: Long? = null
    private var ticks = 0

    /** Why the folder picker's choice couldn't be added (the engine's error). */
    var pickError by mutableStateOf<EngineError?>(null)
        private set

    private var revision = -1L
    private var visible = false
    private var busy = false
    private var again = false
    private var timer: Job? = null

    init {
        scope.launch {
            api.events.collect { if (it.name == "library") turn() }
        }
    }

    /** Keeps the library current for as long as the caller runs it (while the app can be seen). */
    suspend fun whileVisible() {
        visible = true
        turn()
        try {
            awaitCancellation()
        } finally {
            visible = false
            timer?.cancel()
        }
    }

    /** Look again now (one at a time: asked for while one runs, another follows it). Out of
     *  sight nothing is fetched: the library's answer runs to megabytes, and the next look comes
     *  when the app is seen again. */
    fun turn() {
        if (!visible) return
        timer?.cancel()
        if (busy) {
            again = true
            return
        }
        busy = true
        scope.launch {
            try {
                refresh()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // (Asked again at the next turn.)
            } finally {
                busy = false
            }
            if (again) {
                again = false
                turn()
            } else if (visible) {
                timer = scope.launch {
                    delay(if (status?.scanning != null) REFRESH_SCANNING else REFRESH_IDLE)
                    turn()
                }
            }
        }
    }

    /**
     * The library looked at once, if it has not been since the start: out of sight nothing is
     * fetched ([turn]), and something then needs its tracks (folders played through, the queue
     * going on from a widget or the notification with no screen up). A failure leaves the
     * library as it was.
     */
    suspend fun loadedOnce() {
        if (revision >= 0) return
        try {
            refresh()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
        }
    }

    private suspend fun refresh() {
        val s = api.libraryStatus()
        status = s
        // What was measured meanwhile (a background analysis stores a track every moment or so):
        // looked at every few seconds while a scan runs, else at every turn; only fetched when
        // something changed.
        if (s.revision != revision) dynamicsRev = null
        if (s.scanning == null || ticks++ % 4 == 0 || dynamicsRev == null) loadDynamics()
        if (s.revision != revision) {
            revision = s.revision
            val a = api.libraryAlbums()
            val t = api.libraryTracks()
            albums = a
            tracks = t
            albumOfPath = t.associate { it.path to it.albumId }
            // The queue names tracks by their files; a CUE track's file is its whole album.
            labels.remember(t.filter { "#cue:" in it.path })
        }
        if (s.scanning == null) complete = true
    }

    /** Fetch the dynamics again, if anything new was measured (after a quality check too). */
    suspend fun loadDynamics() {
        // (An older backend, or the stand-in without it: the figures simply stay away.)
        val d = runCatching { api.dynamics(dynamicsRev) }.getOrNull() ?: return
        dynamicsRev = d.rev
        if (d.tracks != null) {
            dynamics = d.tracks
            albumDynamics = d.albums.orEmpty()
        }
    }

    /** The tracks of [album], in play order. */
    fun tracksOf(album: Album): List<LibTrack> = album.tracks.mapNotNull { tracks.getOrNull(it) }

    fun rescan() {
        scope.launch {
            runCatching { api.libraryRescan() }.getOrNull()?.let { status = it }
            turn()
        }
    }

    /** Android: the system's folder picker; the folder chosen joins the library. */
    fun pickFolder() {
        pickError = null
        scope.launch {
            try {
                api.libraryPickFolder()?.let { status = it }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                pickError = engineError(e)
            }
            turn()
        }
    }

    /**
     * A change to the library's folders (the Folders sheet, the album page's "Don't show this
     * folder", "Allow access"): the status it answers is shown at once, and the albums follow
     * when the scan it starts moves the revision. Throws the engine's error for the caller to show.
     */
    suspend fun change(command: suspend PlayerApi.() -> LibraryStatus?) {
        api.command()?.let { status = it }
        turn()
    }

    /** The folders holding library tracks right inside [path] (the library's own for null). */
    suspend fun subfolders(path: String?): List<LibrarySubfolder> = api.librarySubfolders(path)

    private companion object {
        // Asked for every second while a scan runs (its progress shows), else every ten seconds: a
        // scan starting or ending arrives in between as a "library" event.
        const val REFRESH_SCANNING = 1000L
        const val REFRESH_IDLE = 10_000L
    }
}
