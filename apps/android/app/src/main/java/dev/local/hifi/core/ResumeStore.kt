package dev.local.hifi.core

import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.KSerializer
import java.io.File
import java.io.IOException

/**
 * Where listening stopped ([SavedPlace]), in files of its own beside `ui-settings.json`: it
 * changes every few seconds while music plays, and the settings file is rewritten whole at every
 * change. Two files: `resume.json`, the queue and the place, written when the queue, the entry or
 * the state changes (a track, a pause, a seek); and `resume-position.json`, a hundred bytes or so,
 * written in between while the same entry of the same queue plays on (the ten-second saves: a
 * queue of a whole shuffled library runs to hundreds of kilobytes, too much to write that often).
 *
 * Each file is written whole and renamed into place, as the settings are: a process killed
 * mid-write leaves the one before. A file that can't be read is moved aside as the settings'
 * is ([UiSettings.load]) and the start is empty.
 */
class ResumeStore(private val dir: File, private val warn: (String) -> Unit = { Log.w(TAG, it) }) {
    private val placeFile = File(dir, FILE_NAME)
    private val positionFile = File(dir, POSITION_FILE_NAME)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val writes = Channel<Ask>(Channel.CONFLATED)
    private val lock = Mutex()

    /** The last place written whole (or read): a save of the same queue and entry writes only the position. */
    private var whole: SavedPlace? = null
    private var asked = 0L
    private var written = 0L

    private class Ask(val seq: Long, val place: SavedPlace?)

    init {
        scope.launch {
            for (ask in writes) lock.withLock { write(ask) }
        }
    }

    /** The place kept, checked (see [SavedPlace.checked]); null when there is none. Reads files: off the main thread. */
    fun load(): SavedPlace? {
        val raw = read(placeFile, SavedPlace.serializer()) ?: return null
        whole = raw
        val pos = if (positionFile.exists()) read(positionFile, SavedPosition.serializer()) else null
        return withPosition(raw, pos).checked()
    }

    /** Keep [place] (null: nothing to resume, the files go), soon, off the caller's thread. */
    fun save(place: SavedPlace?) {
        writes.trySend(Ask(next(), place))
    }

    /** Keep [place] now, and return once it is on disk (the session ends: the process may go any moment). */
    suspend fun saveNow(place: SavedPlace?) {
        val ask = Ask(next(), place)
        withContext(Dispatchers.IO) { lock.withLock { write(ask) } }
    }

    @Synchronized
    private fun next(): Long = ++asked

    private fun write(ask: Ask) {
        // (A save asked for before one already written is older than it.)
        if (ask.seq <= written) return
        written = ask.seq
        val place = ask.place
        try {
            val before = whole
            when {
                place == null -> {
                    whole = null
                    positionFile.delete()
                    placeFile.delete()
                }
                before != null && samePlace(before, place) -> {
                    val pos = SavedPosition(of = before.savedAt, index = place.index, position = place.position, duration = place.duration, savedAt = place.savedAt)
                    replace(positionFile, PlayerApi.json.encodeToString(SavedPosition.serializer(), pos))
                }
                else -> {
                    replace(placeFile, PlayerApi.json.encodeToString(SavedPlace.serializer(), place))
                    whole = place
                    // (Its position, if any, was another place's.)
                    positionFile.delete()
                }
            }
        } catch (e: Exception) {
            // (Storage full, say.) The next save writes the place whole again.
            whole = null
            warn("listening place not saved: $e")
        }
    }

    private fun replace(file: File, text: String) {
        val tmp = File(dir, file.name + ".tmp")
        tmp.writeText(text)
        if (!tmp.renameTo(file)) throw IOException("can't rename ${tmp.name} to ${file.name}")
    }

    private fun <T> read(file: File, serializer: KSerializer<T>): T? {
        val json = UiSettings.load(file, warn = warn) ?: return null
        return runCatching { PlayerApi.json.decodeFromJsonElement(serializer, json) }.getOrElse {
            UiSettings.setAside(file, System.currentTimeMillis() / 1000, "not a listening place ($it)", warn)
            null
        }
    }

    companion object {
        const val FILE_NAME = "resume.json"
        const val POSITION_FILE_NAME = "resume-position.json"
        private const val TAG = "BitSpring"

        /** The same queue, entry and words: only the position (and the time) moved. */
        fun samePlace(a: SavedPlace, b: SavedPlace): Boolean =
            a.index == b.index && a.nextPlace == b.nextPlace && a.album == b.album && a.cover == b.cover &&
                a.paths == b.paths && a.straight == b.straight && a.labels == b.labels
    }
}
