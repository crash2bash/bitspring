package dev.local.hifi.core

import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import android.os.SystemClock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonPrimitive

/**
 * What plays and how, for every screen: the status polled from the engine, the playing track,
 * the outputs, the queue and the play modes. The queue is the UI's, as in the desktop app: it
 * hands the engine the paths (`set_queue`) and plays one by index (`play_file`).
 */
class PlayerState(private val api: PlayerApi, private val settings: UiSettings, private val scope: CoroutineScope) {
    var status by mutableStateOf(Status())
        private set
    var now by mutableStateOf<NowPlaying?>(null)
        private set
    var devices by mutableStateOf<List<Device>>(emptyList())
        private set
    var queue by mutableStateOf<List<String>>(emptyList())
        private set
    var index by mutableStateOf(-1)
        private set
    var marks by mutableStateOf(Marks())
        private set
    var error by mutableStateOf<String?>(null)
        private set

    /** Shuffle and repeat stay as they were left, from launch to launch. */
    var shuffle by mutableStateOf(settings.bool("shuffle", false))
        private set
    var repeat by mutableStateOf(settings.choice("repeat", REPEATS, "off"))
        private set

    val selectedUid: String get() = settings.string("device", "")
    val exclusive: Boolean get() = settings.bool("exclusive", true)

    /** The output picked, else the system's default. */
    val device: Device? by derivedStateOf { devices.find { it.uid == selectedUid } ?: devices.find { it.isDefault } ?: devices.firstOrNull() }

    /** The name to show for the output: the one playing, else the one picked. */
    val deviceName: String by derivedStateOf { now?.deviceName ?: device?.name.orEmpty() }

    val signal: SignalState by derivedStateOf { signalState(now, status) }

    val playing: Boolean by derivedStateOf { status.active && !status.paused }

    val isFavorite: Boolean by derivedStateOf { now?.let { marks.tracks[it.path]?.fav } == true }

    val canNext: Boolean by derivedStateOf { index < queue.size - 1 || (repeat == "all" && queue.isNotEmpty()) }

    private var knownRev = 0L

    /** The track the queue starts on, from wherever the app got it (a restore, a demo). */
    fun adoptQueue(paths: List<String>, at: Int) {
        queue = paths
        index = at
    }

    /** What the app needs once: the outputs, the marks, the play modes the engine goes by. */
    fun load() {
        scope.launch {
            runCatching { devices = api.listDevices() }
            runCatching { marks = api.marks() }
            runCatching { api.setPlayModes(shuffle, repeat) }
        }
    }

    /** Polls the engine for as long as the caller runs it (the app in sight): often while music plays. */
    suspend fun poll() {
        while (currentCoroutineContext().isActive) {
            refresh()
            delay(if (playing) POLL_PLAYING else POLL_IDLE)
        }
    }

    /** When [status] was read (uptime ms): the position runs on from there while playing. */
    var statusAt by mutableLongStateOf(0L)
        private set

    /** The position now, between two polls. */
    fun positionAt(uptimeMs: Long): Double {
        val s = status
        val p = if (s.active && !s.paused) s.position + (uptimeMs - statusAt) / 1000.0 else s.position
        return p.coerceIn(0.0, maxOf(s.duration, 0.0))
    }

    suspend fun refresh() {
        val s = runCatching { api.status() }.getOrNull() ?: return
        status = s
        statusAt = SystemClock.uptimeMillis()
        if (s.nowRev != knownRev) {
            knownRev = s.nowRev
            now = runCatching { api.nowPlaying() }.getOrNull()
            s.queueIndex?.let { index = it }
        }
    }

    private fun act(block: suspend () -> Unit) {
        scope.launch {
            runCatching { block() }.onFailure { error = it.message }
            refresh()
        }
    }

    fun togglePause() = act {
        if (status.active) api.setPaused(!status.paused) else if (queue.isNotEmpty()) playIndexNow(index.coerceAtLeast(0))
    }

    fun seek(seconds: Double) {
        // Shown at once, so the thumb doesn't jump back while the engine catches up.
        status = status.copy(position = seconds)
        statusAt = SystemClock.uptimeMillis()
        act { api.seek(seconds) }
    }

    fun next() = act {
        if (index < queue.size - 1) playIndexNow(index + 1) else if (repeat == "all" && queue.isNotEmpty()) playIndexNow(0)
    }

    fun prev() = act {
        if (status.position > 3 || (index <= 0 && repeat != "all")) api.seek(0.0)
        else playIndexNow(if (index > 0) index - 1 else queue.size - 1)
    }

    fun playIndex(i: Int) = act { playIndexNow(i) }

    private suspend fun playIndexNow(i: Int) {
        val uid = device?.uid ?: return
        if (i !in queue.indices) return
        api.setQueue(queue, i, knownRev)
        val n = api.playFile(queue[i], uid, exclusive, index = i, dop = false)
        now = n
        knownRev = n.rev
        index = i
        error = null
    }

    fun toggleShuffle() {
        shuffle = !shuffle
        settings.putBool("shuffle", shuffle)
        act { api.setPlayModes(shuffle, repeat) }
    }

    /** off → all → one → off, as the desktop's repeat key. */
    fun cycleRepeat() {
        repeat = when (repeat) {
            "off" -> "all"
            "all" -> "one"
            else -> "off"
        }
        settings.putString("repeat", repeat)
        act { api.setPlayModes(shuffle, repeat) }
    }

    fun toggleFavorite() {
        val path = now?.path ?: return
        val on = !isFavorite
        val tracks = marks.tracks.toMutableMap()
        tracks[path] = (tracks[path] ?: Mark()).copy(fav = on)
        marks = marks.copy(tracks = tracks)
        act {
            api.markFavorite(path, on)
            marks = api.marks()
        }
    }

    fun pickDevice(uid: String) {
        settings["device"] = JsonPrimitive(uid)
    }

    suspend fun meter(): List<Double> = runCatching { api.meter() }.getOrDefault(listOf(-200.0, -200.0))

    companion object {
        val REPEATS = listOf("off", "all", "one")
        private const val POLL_PLAYING = 250L
        private const val POLL_IDLE = 2000L
    }
}
