package dev.local.hifi.core

import android.os.SystemClock
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.structuralEqualityPolicy
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * An error the player shows (in the signal readout, where the web UI shows `error`): which
 * message ([key], an `err.*` key), the track it is about ([name]) and the engine's reason.
 * Worded by the screen, in whatever language is on then.
 */
data class UiError(val key: String, val name: String? = null, val cause: EngineError)

/**
 * The player's brain, as the web UI's page has it (apps/desktop/src/routes/+page.svelte): the
 * queue and the playing entry, shuffle and repeat, the outputs and each output's processing,
 * the status polled from the engine and the track it plays. The queue is the UI's: it hands
 * the engine the paths (`set_queue`) and plays one by index (`play_file`); the engine goes on
 * to the next by itself and the player catches up (`nowRev`, `queueIndex`).
 *
 * Runs on the app's main-thread [scope], so its state changes in one order, as on the web UI's
 * one thread; the commands wait off it ([PlayerApi]). It lives as long as the process: the
 * notification's keys and the phone remote reach it with no screen up.
 */
class PlayerState(
    private val api: PlayerApi,
    private val settings: UiSettings,
    private val scope: CoroutineScope,
    val marks: MarksStore,
    val labels: Labels,
    /** Whether the app may open output uid's USB DAC (null: no USB DAC), as Android says. A
     *  call to the system: made off the main thread ([recheckUsbAccess]). */
    private val usbAccess: (String) -> Boolean? = { null },
) {
    var status by mutableStateOf(Status())
        private set

    /** When [status] was read (uptime ms): the position runs on from there while playing. */
    var statusAt by mutableLongStateOf(0L)
        private set
    var now by mutableStateOf<NowPlaying?>(null)
        private set
    var error by mutableStateOf<UiError?>(null)
        private set

    /** A track is being started: play/pause waits for it, from every key ([togglePause]), as
     *  the web page's play key did. A second press would start the track again and open the
     *  DAC twice; one during Next could leave the new track paused. */
    var loading by mutableStateOf(false)
        private set

    /** The channel test plays (the output picker's "Check left and right channels"): [now] is
     *  its stand-in, and what goes by the playing track (marks, lyrics, the keys) waits. */
    var testing by mutableStateOf(false)
        private set

    /** The channel test ended by itself and the queue is being started again. */
    private var advancing = false

    // ---- the queue ---------------------------------------------------------------------------

    private var q by mutableStateOf(QueueState())
    val queue: List<String> get() = q.paths
    val index: Int get() = q.index

    /** Shuffle and repeat stay as they were left, from launch to launch. */
    var shuffle by mutableStateOf(settings.bool("shuffle", false))
        private set
    var repeat by mutableStateOf(settings.choice("repeat", REPEATS, "off"))
        private set

    val canNext: Boolean by derivedStateOf { index < queue.size - 1 || (repeat == "all" && queue.isNotEmpty()) }

    /** The backend's nowRev we are showing; when it moves, the queue went on by itself. */
    private var knownRev = 0L

    // ---- outputs -----------------------------------------------------------------------------

    var devices by mutableStateOf<List<Device>>(emptyList())
        private set

    /** The output picked (its uid), as saved under `device`. */
    var selected by mutableStateOf(settings.string("device", ""))
        private set

    /** Shared or exclusive access; on Android, exclusive is our own USB driver for USB DACs. */
    var exclusive by mutableStateOf(settings.bool("exclusive", true))
        private set

    /** The settings keys of the outputs DoP is switched on for: DSD goes to them as DoP, not PCM. */
    var dopDevices by mutableStateOf(settings.stringList("dopDevices"))
        private set

    /** The settings key of output [uid] (see `Device.key`): the list's, else the uid itself. */
    fun keyOf(uid: String): String = devices.find { it.uid == uid }?.key ?: uid
    val selectedKey: String get() = keyOf(selected)
    val dop: Boolean get() = selectedKey in dopDevices

    /** The output picked, else the system's default. */
    val device: Device? by derivedStateOf { devices.find { it.uid == selected } ?: devices.find { it.isDefault } ?: devices.firstOrNull() }

    /** The name to show for the output: the one playing, else the one picked. */
    val deviceName: String by derivedStateOf { now?.deviceName ?: device?.name.orEmpty() }

    /**
     * The picked output's name when it is a USB DAC, "Bit-perfect for USB DACs" is on, Android
     * hasn't given the app access to the DAC (refused, or never answered), and what plays goes
     * through Android's mixer: the screens say so, with a way to ask again ([askUsbAgain]).
     */
    var usbNoAccess by mutableStateOf<String?>(null)
        private set

    /** Android's answer about the DAC of output [usbAnswerFor] (null: no USB DAC there). */
    private var usbAnswer: Boolean? = null
    private var usbAnswerFor = ""
    private var usbAsking: Job? = null

    /** [usbNoAccess] from what is known: cheap, so it follows every poll (what plays may have
     *  gone through our driver meanwhile); Android itself is asked only by [recheckUsbAccess]. */
    private fun checkUsbAccess() {
        val d = devices.find { it.uid == selected }
        val throughAndroid = now?.signal?.exclusive != true
        val refused = usbAnswerFor == selected && usbAnswer == false
        usbNoAccess = d?.takeIf { it.transport == "Usb" && exclusive && throughAndroid && refused }?.name
    }

    /**
     * Ask Android again whether the app may open the picked output's DAC, off the main thread
     * (UsbManager is a call to the system), only when the answer can have changed: the device
     * list was read again, a USB device came or went, the app came to the front, another output
     * was picked, or "ask again" was used.
     */
    fun recheckUsbAccess() {
        val uid = selected
        usbAsking?.cancel()
        usbAsking = scope.launch {
            val answer = withContext(Dispatchers.IO) { runCatching { usbAccess(uid) }.getOrNull() }
            usbAnswer = answer
            usbAnswerFor = uid
            checkUsbAccess()
        }
    }

    /** Ask Android for the DAC again: the engine forgets the refusal, and what plays starts
     *  again where it was (as it was, paused or not), which brings up Android's question. With
     *  nothing playing, the next track asks. Not during the channel test, which is no track of
     *  the queue's to restart (the queue's track starts after it, and asks then). */
    fun askUsbAgain() {
        scope.launch {
            runCatching { api.usbAskAgain(selected) }
            if (status.active && !testing && q.index >= 0) playIndexNow(q.index, status.position, status.paused)
            recheckUsbAccess()
        }
    }

    // ---- processing, per output ----------------------------------------------------------------

    /** Each output's processing, by settings key. An output without an entry has the defaults. */
    var dspByDevice by mutableStateOf(loadDspByDevice())
        private set

    /** The settings of the output with settings key [key]. */
    fun dspOf(key: String): DspSettings = dspByDevice[key]?.settings ?: DSP_DEFAULTS

    /** What the processing panel shows and edits: the picked output's. */
    val dsp: DspSettings get() = dspOf(selectedKey)

    /** The impulse response loaded for the picked output. */
    var ir by mutableStateOf<IrInfo?>(null)
        private set
    var filterStepped by mutableStateOf<FilterStepped?>(null)
        private set
    var dsdStepped by mutableStateOf<DsdStepped?>(null)
        private set

    /** The settings of the picked output have been sent to the backend since start-up. */
    private var dspPushed = false

    /** The backend's last automatic filter step / DSD step taken over (its seq). */
    private var stepSeen: Long? = null
    private var dsdStepSeen: Long? = null

    // ---- what the screens read --------------------------------------------------------------

    /** (The test signal is neither: the lamp and the halo stay neutral while it plays.) */
    val signal: SignalState by derivedStateOf { if (testing) SignalState.None else signalState(now, status) }

    val playing: Boolean by derivedStateOf { status.active && !status.paused }

    /** [status] without the position and what else moves at every poll ([steady]): for what
     *  only changes with the track or the state, so its readers aren't composed four times a
     *  second while a track plays. */
    val steadyStatus: Status by derivedStateOf(structuralEqualityPolicy()) { status.steady() }

    /** The playing track can carry the listener's heart (a file, not a streaming track). */
    val canMark: Boolean by derivedStateOf { !testing && now?.let { markable(it.path) } == true }
    val isFavorite: Boolean by derivedStateOf { canMark && marks.fav(now!!.path) }

    /** The position now, between two polls. */
    fun positionAt(uptimeMs: Long): Double {
        val s = status
        val p = if (s.active && !s.paused) s.position + (uptimeMs - statusAt) / 1000.0 else s.position
        return p.coerceIn(0.0, maxOf(s.duration, 0.0))
    }

    // ---- start-up ----------------------------------------------------------------------------

    /** The track the queue starts on, from wherever the app got it (the stand-in's demo). */
    fun adoptQueue(paths: List<String>, at: Int) {
        setQueue(QueueState().replace(paths).copy(index = at))
    }

    /** What the page did once, at its start: the outputs and the picked one's processing (with a
     *  step down the backend took while no screen saw it), fades and crossfade, the marks, the
     *  play modes, and from then on the engine's events. */
    fun load() {
        scope.launch {
            refreshDevices()
            // The EQ of an earlier version needs the device list too; nothing here waits for it.
            scope.launch {
                try {
                    loadEq(adoptEq())
                } finally {
                    eqAdopted = true
                }
            }
            runCatching { api.status() }.getOrNull()?.let {
                adoptFilterStep(it.filterStep)
                adoptDsdStep(it.dsdStep)
            }
            applyDsp(dsp)
            dspPushed = true
        }
        // Sent either way: an engine built before the fades went off by default has them on.
        quietly { api.setFades(fadesOn) }
        if (crossfadeSecs > 0) quietly { api.setCrossfade(crossfadeSecs) }
        scope.launch { marks.load() }
        scope.launch {
            // One at a time and the latest only, as an effect re-runs: the queue as it stands
            // when the call goes out (`set_queue` on every change of the queue or the entry playing).
            for (ask in queueMirror) runCatching { api.setQueue(q.paths, q.index.takeIf { it >= 0 }, knownRev) }
        }
        scope.launch {
            // The backend decides what follows a track that ends, so it knows how the keys stand.
            for (ask in modesMirror) runCatching { api.setPlayModes(shuffle, repeat) }
        }
        queueMirror.trySend(Unit)
        modesMirror.trySend(Unit)
        scope.launch {
            api.events.collect { e ->
                when (e.name) {
                    // The player changed by itself (the next track, the end of the queue, a
                    // device gone, a key in the notification): its state now.
                    "player" -> pollNow()
                    // A mark made without the screens (the phone remote, the API, a scan).
                    "marks" -> scope.launch { marks.load() }
                    // The phone remote and the local API: carried out like the player's own keys.
                    "remote" -> runCatching { PlayerApi.json.decodeFromString(RemoteCommand.serializer(), e.payloadJson) }
                        .getOrNull()?.let { c -> scope.launch { onRemote(c) } }
                }
            }
        }
    }

    private val queueMirror = Channel<Unit>(Channel.CONFLATED)
    private val modesMirror = Channel<Unit>(Channel.CONFLATED)

    private fun setQueue(next: QueueState) {
        if (next == q) return
        q = next
        queueMirror.trySend(Unit)
    }

    private fun setIndex(i: Int) = setQueue(q.copy(index = i))

    /** Run a command whose failure the web UI ignores too. */
    private fun quietly(block: suspend () -> Unit) {
        scope.launch { runCatching { block() } }
    }

    // ---- polling -----------------------------------------------------------------------------

    /** The app can be seen: the status is asked for on a timer only then. */
    private var visible = false
    private var polling = false
    private var pollAgain = false
    private var pollTimer: Job? = null

    /**
     * Polls the engine for as long as the caller runs it (while the app can be seen): often
     * while music plays (the position, the lamp), every two seconds at rest, never while the
     * app is out of sight. What the player changes by itself comes at once in between, as a
     * `player` event, seen or not.
     */
    suspend fun poll() {
        visible = true
        // (Access to a USB DAC may have been given or taken in the system's settings meanwhile.)
        recheckUsbAccess()
        pollNow()
        try {
            awaitCancellation()
        } finally {
            visible = false
            pollTimer?.cancel()
        }
    }

    private fun pollEvery(): Long =
        if (loading || testing || advancing || (status.active && (!status.paused || status.buffering))) POLL_PLAYING else POLL_IDLE

    /** The state now (one at a time: asked for while one runs, another follows it at once). */
    fun pollNow() {
        pollTimer?.cancel()
        if (polling) {
            pollAgain = true
            return
        }
        polling = true
        scope.launch {
            try {
                // The backend moved on to the next track (or stopped at one it couldn't play).
                catchUp()
                // The channel test is over: what was playing starts again from the top.
                if (status.finished && testing && !advancing) endTest()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // (Asked again at the next turn.)
            } finally {
                polling = false
            }
            if (pollAgain) {
                pollAgain = false
                pollNow()
            } else if (visible) {
                pollTimer = scope.launch {
                    delay(pollEvery())
                    pollNow()
                }
            }
        }
    }

    /** For the debug extras: the state now, before acting on it. */
    suspend fun refresh() {
        runCatching { catchUp() }
    }

    /** Fetch the status; when the backend has moved on to another track by itself, show it. */
    private suspend fun catchUp() {
        val s = api.status()
        status = s
        statusAt = SystemClock.uptimeMillis()
        checkUsbAccess()
        adoptFilterStep(s.filterStep)
        adoptDsdStep(s.dsdStep)
        if (s.nowRev == knownRev || loading) return
        knownRev = s.nowRev
        val n = api.nowPlaying()
        if (n != null && !testing) showNow(n)
        s.queueIndex?.let(::setIndex)
        s.advanceError?.let { error = UiError("err.play", it.name, it.error) }
    }

    private fun showNow(n: NowPlaying?) {
        val had = now != null
        now = n
        // Nothing loaded any more: the picker goes back to the list's rate, so read the list
        // again (the output stays at what the last track set).
        if (had && n == null) scope.launch { refreshDevices() }
    }

    // ---- playing -----------------------------------------------------------------------------

    private suspend fun playIndexNow(i: Int, startAt: Double = 0.0, paused: Boolean = false) {
        if (i < 0 || i >= q.paths.size || selected.isEmpty()) return
        val path = q.paths[i]
        loading = true
        testing = false
        try {
            api.setQueue(q.paths, i, knownRev)
            val n = api.playFile(path, selected, exclusive, startAt, dop, i, paused)
            showNow(n)
            knownRev = n.rev
            setIndex(i)
            error = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = UiError("err.play", labels.labelOf(path), engineError(e))
            setIndex(i)
        } finally {
            loading = false
        }
        // (The web page follows by the `player` event; this shows the new state at once.)
        pollNow()
    }

    fun playIndex(i: Int) {
        scope.launch { playIndexNow(i) }
    }

    /** Queue track [i] again from [startAt], paused or not: what a blind test interrupted. */
    suspend fun resumeAt(i: Int, startAt: Double, paused: Boolean) = playIndexNow(i, startAt, paused)

    /** What plays now from the queue, as a blind test interrupts it (null: nothing of the queue plays). */
    fun interruption(): Interrupted? {
        val s = status
        val i = q.index
        return if (s.active && !s.finished && !testing && i >= 0 && i < q.paths.size) Interrupted(q.paths[i], i, s.position, s.paused) else null
    }

    /** Replace the queue with [paths] and play from [start] (library "Play"). With shuffle on, the rest follows in a random order. */
    fun playPaths(paths: List<String>, start: Int) {
        scope.launch { playPathsNow(paths, start) }
    }

    private suspend fun playPathsNow(paths: List<String>, start: Int) {
        var from = start
        setQueue(q.replace(paths))
        if (shuffle) {
            setQueue(q.copy(index = -1).let { it.reorder(shuffledOrder(it.paths.size, from)) })
            from = 0
        }
        playIndexNow(from)
    }

    /** Replace the queue with [paths] in a random order and play it (library "Shuffle"): shuffle switches on. */
    fun playShuffled(paths: List<String>) {
        if (paths.isEmpty()) return
        scope.launch {
            setShuffleFlag(true)
            setQueue(q.replace(paths).copy(index = -1).let { it.reorder(shuffledOrder(it.paths.size, -1)) })
            // Before the first track opens: volume levelling treats a shuffled queue track by track.
            runCatching { api.setPlayModes(true, repeat) }
            playIndexNow(0)
        }
    }

    /** Append to the queue; start playing if nothing is. */
    fun enqueue(paths: List<String>) {
        scope.launch { enqueueNow(paths) }
    }

    private suspend fun enqueueNow(paths: List<String>) {
        val first = q.paths.size
        setQueue(q.append(paths))
        if (!status.active || status.finished) playIndexNow(first)
    }

    fun removeAt(i: Int) {
        val r = q.removeAt(i)
        setQueue(r.queue)
        if (r.current) {
            quietly { api.stop() }
            showNow(null)
        }
    }

    fun clearQueue() {
        quietly { api.stop() }
        setQueue(q.replace(emptyList()).copy(index = -1))
        showNow(null)
    }

    /**
     * Something can be heard, or is about to be: a track playing (or buffering) or being
     * started. Not when paused, finished or with nothing loaded.
     */
    val audible: Boolean get() = loading || advancing || (status.active && !status.paused && !status.finished)

    /**
     * The session ends with no screen to come back to (the task swiped away, see
     * AppCore.taskRemoved): playback stops, the DAC goes back to the system at once, and the queue
     * is emptied. Emptied, not kept: the queue lives in this process only (neither the engine nor
     * the screens save it), and Android may end the process at any moment now; a start that finds
     * the old queue only when the process happened to survive would be one the user can't predict.
     */
    suspend fun endSession() {
        setQueue(q.replace(emptyList()).copy(index = -1))
        showNow(null)
        runCatching { api.stop() }
        runCatching { api.releaseOutputs() }
    }

    fun togglePause() {
        scope.launch { togglePauseNow() }
    }

    private suspend fun togglePauseNow() {
        if (loading) return
        if (!status.active) {
            if (q.paths.isNotEmpty()) playIndexNow(maxOf(q.index, 0))
            return
        }
        runCatching { api.setPaused(!status.paused) }
        pollNow()
    }

    /** With the queue on repeat its ends meet: next from the last track is the first, and back. */
    fun next() {
        scope.launch { nextNow() }
    }

    private suspend fun nextNow() {
        if (q.index < q.paths.size - 1) playIndexNow(q.index + 1)
        else if (repeat == "all" && q.paths.isNotEmpty()) playIndexNow(0)
    }

    /** Back to the start of the track past its first 3 seconds, else the track before. */
    fun prev() {
        scope.launch { prevNow() }
    }

    private suspend fun prevNow() {
        if (status.position > 3 || (q.index <= 0 && repeat != "all")) seekNow(0.0)
        else playIndexNow(if (q.index > 0) q.index - 1 else q.paths.size - 1)
    }

    fun seek(seconds: Double) {
        scope.launch { seekNow(seconds) }
    }

    private suspend fun seekNow(seconds: Double) {
        // Shown at once, so the thumb doesn't jump back while the engine catches up.
        status = status.copy(position = seconds)
        statusAt = SystemClock.uptimeMillis()
        runCatching { api.seek(seconds) }
    }

    // ---- shuffle and repeat ------------------------------------------------------------------

    private fun setShuffleFlag(on: Boolean) {
        if (on == shuffle) return
        shuffle = on
        settings.putBool("shuffle", on)
        modesMirror.trySend(Unit)
    }

    fun toggleShuffle() {
        scope.launch { setShuffleNow(!shuffle) }
    }

    /** Shuffle the queue around the playing track, or put it back in the order it was added in. Playback goes on. */
    private suspend fun setShuffleNow(on: Boolean) {
        if (on == shuffle) return
        // The backend may have moved on to the next track a moment ago: go by what plays now.
        runCatching { catchUp() }
        setShuffleFlag(on)
        setQueue(q.reorder(if (on) shuffledOrder(q.paths.size, q.index) else straightOrder(q.straight)))
    }

    private fun pickRepeat(mode: String) {
        if (mode == repeat || mode !in REPEATS) return
        repeat = mode
        settings.putString("repeat", mode)
        modesMirror.trySend(Unit)
    }

    /** off → all → one → off, as the desktop's repeat key. */
    fun cycleRepeat() = pickRepeat(nextRepeat(repeat))

    // ---- marks -------------------------------------------------------------------------------

    fun toggleFavorite() {
        val path = now?.path ?: return
        if (canMark) marks.setFavorite(path, !isFavorite)
    }

    /** The playing track's stars: 1 to 5, 0 takes them away. */
    fun setRating(rating: Int) {
        val path = now?.path ?: return
        if (canMark) marks.setRating(path, rating)
    }

    // ---- outputs -----------------------------------------------------------------------------

    /** Read the outputs again; the picked one gone, the system's default takes its place. */
    suspend fun refreshDevices(search: Boolean = isNetworkUid(selected)) {
        try {
            devices = api.listDevices(search)
            // A network player answers a few seconds after start-up: don't give up on it.
            if (devices.none { it.uid == selected } && !isNetworkUid(selected)) {
                selectOutput((devices.find { it.isDefault } ?: devices.firstOrNull())?.uid ?: "")
            }
            // (The picked output's settings key may only be known now: DoP goes by it.) After
            // the output is settled: a DAC unplugged while it played DSD over DoP must not have
            // its track restarted on the uid that is gone (selectOutput moved the track on).
            dopChanged()
            recheckUsbAccess()
            adoptLegacyDsp()
            // Settings kept for an output take its name as the list has it now (they may have
            // been stored while it was away, or it was renamed).
            var renamed = false
            val byDevice = dspByDevice.toMutableMap()
            for (d in devices) {
                val e = byDevice[d.key]
                if (e != null && e.name != d.name) {
                    byDevice[d.key] = e.copy(name = d.name)
                    renamed = true
                }
            }
            if (renamed) saveDsp(byDevice)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = UiError("err.devices", cause = engineError(e))
        }
    }

    /** An update from a version with one set of processing settings for every output, which the
     *  settings import couldn't give to an output at once (WebSettingsImport.LEGACY_DSP_KEY): they
     *  become the picked output's as soon as it is in the list, as +page.svelte's `legacyDsp`. */
    private suspend fun adoptLegacyDsp() {
        val legacy = settings[WebSettingsImport.LEGACY_DSP_KEY] ?: return
        if (devices.none { it.uid == selected }) return
        settings.remove(WebSettingsImport.LEGACY_DSP_KEY)
        // Settings of its own made meanwhile stay (the web page dropped the old ones at the first change).
        if (dspByDevice.containsKey(selectedKey)) return
        val next = runCatching { PlayerApi.json.decodeFromJsonElement(DspSettings.serializer(), legacy) }.getOrNull() ?: return
        storeDsp(selectedKey, next)
        if (dspPushed) applyDsp(dsp)
    }

    fun refreshDevicesSoon(search: Boolean = false) {
        scope.launch { refreshDevices(search) }
    }

    /** Play on output [uid] from now on (a track playing goes on there). */
    fun pickDevice(uid: String) = selectOutput(uid)

    /** The Android switch "Bit-perfect for USB DACs" (exclusive access elsewhere). */
    fun pickExclusive(on: Boolean) {
        if (on == exclusive) return
        exclusive = on
        outputChanged()
        checkUsbAccess()
    }

    /** DoP for the picked output, by its settings key (on Android the uid changes each time the
     *  DAC is plugged in, the key doesn't). */
    fun setDop(on: Boolean) {
        val key = device?.key ?: return
        val list = dopDevices.filter { it != key }
        dopDevices = if (on) list + key else list
        dopChanged()
    }

    private fun selectOutput(uid: String) {
        if (uid == selected) return
        selected = uid
        outputChanged()
        dopChanged()
        recheckUsbAccess()
    }

    private var lastOutput = "$selected|$exclusive"
    private var lastSelected = selected

    /** Switching device or access mode mid-track: continue the same track on the new output. */
    private fun outputChanged() {
        settings.putString("device", selected)
        settings.putBool("exclusive", exclusive)
        val key = "$selected|$exclusive"
        if (key == lastOutput) return
        lastOutput = key
        val moved = selected != lastSelected
        lastSelected = selected
        val uid = selected
        scope.launch { switchOutput(uid, moved) }
    }

    /** Bumped on every switch of output: only the latest one goes on to restart the track. */
    private var switches = 0

    /** Another output ([moved]) or access mode: on another output, its own processing goes in
     *  first (the old output plays on meanwhile, untouched); then the track continues there. */
    private suspend fun switchOutput(uid: String, moved: Boolean) {
        val mine = ++switches
        if (moved) {
            filterStepped = null
            dsdStepped = null
            applyDsp(dspOf(keyOf(uid)), uid)
            if (mine != switches) return
        }
        // Same position, same pause state: switching outputs while paused stays paused.
        if (status.active && !testing && q.index >= 0) playIndexNow(q.index, status.position, status.paused)
    }

    private var lastDop = dop
    private var lastDopDevice = selected

    /** DoP switched for the current device: only a DSD track needs to restart, or any track while
     *  DSD output is chosen (it goes as DoP too). Not on a switch of output, which restarts the
     *  track itself once that output's settings are in. */
    private fun dopChanged() {
        settings.putStringList("dopDevices", dopDevices)
        val sameDevice = selected == lastDopDevice
        lastDopDevice = selected
        if (dop == lastDop) return
        lastDop = dop
        if (sameDevice && status.active && !testing && q.index >= 0 && (now?.signal?.dsdRate != null || dsp.dsdOut != null)) {
            val (i, at, paused) = Triple(q.index, status.position, status.paused)
            scope.launch { playIndexNow(i, at, paused) }
        }
    }

    /** The output's own volume, when it has one (a USB DAC our driver plays on); null: none. */
    suspend fun outputVolume(uid: String): OutputVolume? = api.outputVolume(uid)

    fun setOutputVolume(uid: String, volume: Int) = quietly { api.setOutputVolume(uid, volume) }

    // ---- processing --------------------------------------------------------------------------

    private fun loadDspByDevice(): Map<String, DspEntry> = decodeDspByDevice(settings["dspByDevice"])

    private fun saveDsp(next: Map<String, DspEntry>) {
        dspByDevice = next
        settings["dspByDevice"] = PlayerApi.json.encodeToJsonElement(DSP_BY_DEVICE, next)
    }

    /** Keep [next] as the output [key]'s own. */
    private fun storeDsp(key: String, next: DspSettings) {
        val name = devices.find { it.key == key }?.name ?: dspByDevice[key]?.name ?: key
        saveDsp(dspByDevice + (key to DspEntry(name, next)))
    }

    /** Apply processing settings to output [uid] (the picked one unless said) and keep them as
     *  its own; a track playing there continues in place with the new chain. */
    suspend fun applyDsp(next: DspSettings, uid: String = selected) {
        // No output at all: nothing to apply them to.
        if (uid.isEmpty()) return
        val key = keyOf(uid)
        val before = dspOf(key)
        if (key == selectedKey) {
            if (next.upsampleFilter != before.upsampleFilter || next.upsampleTaps != before.upsampleTaps) filterStepped = null
            if (next.dsdOut != before.dsdOut || next.dsdOrder != before.dsdOrder) dsdStepped = null
        }
        try {
            val res = api.setDsp(uid, next)
            // Debug builds: what went to the engine and the signal path it answered, in logcat
            // (`adb logcat -s BitSpring`), to check a setting by the engine's own words.
            if (dev.local.hifi.BuildConfig.DEBUG) {
                android.util.Log.i("BitSpring", "set_dsp $uid ${PlayerApi.json.encodeToString(DspSettings.serializer(), next)} → ${res.signal}")
            }
            // An output that has only ever had the defaults gets no entry: nothing to copy from it.
            if (dspByDevice.containsKey(key) || next != DSP_DEFAULTS) storeDsp(key, next)
            // The impulse response shown is the picked output's (it may have changed meanwhile).
            if (keyOf(selected) == key) ir = res.convolution
            val n = now
            if (res.signal != null && n != null && !testing) now = n.copy(signal = res.signal)
            error = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = UiError("err.dsp", cause = engineError(e))
            // An unreadable impulse response shouldn't take the rest of the settings down with it.
            if (next.convolution != null && next.convolution != before.convolution) return
            if (next.convolution != null) applyDsp(next.copy(convolution = null), uid)
        }
    }

    /** The processor couldn't keep up and the backend moved to a cheaper upsampling filter, already
     *  playing: take it into the settings of the output it played on, as they are kept (not sent
     *  back: nothing to restart). The panel says why only if that output is the picked one. */
    private fun adoptFilterStep(step: FilterStep?) {
        if (step == null || step.seq == stepSeen) return
        stepSeen = step.seq
        val cur = dspOf(step.deviceKey)
        val taps = when (step.taps) {
            1048576 -> 1048576
            65536 -> 65536
            else -> cur.upsampleTaps
        }
        storeDsp(step.deviceKey, cur.copy(upsampleFilter = step.filter, upsampleTaps = taps))
        if (step.deviceKey == selectedKey) filterStepped = FilterStepped(step.filter, step.taps)
        followSignal()
    }

    /** The same for the DSD output: the backend went to a lower rate, the 5th-order modulator, or
     *  PCM, already playing. */
    private fun adoptDsdStep(step: DsdStep?) {
        if (step == null || step.seq == dsdStepSeen) return
        dsdStepSeen = step.seq
        val cur = dspOf(step.deviceKey)
        // A lower rate keeps the modulator, so a change of order means the order was the step. What
        // played before tells it (with the setting for a step taken while no page was there).
        val before = now?.signal?.dsdOutOrder ?: cur.dsdOrder
        val kind = when {
            step.dsdOut == null -> "off"
            step.order != null && step.order != before -> "order"
            else -> "rate"
        }
        val dsdOut = step.dsdOut?.takeIf { it == 64 || it == 128 || it == 256 }
        val order = when (step.order) {
            5 -> 5
            7 -> 7
            else -> cur.dsdOrder
        }
        storeDsp(step.deviceKey, cur.copy(dsdOut = dsdOut, dsdOrder = order))
        if (step.deviceKey == selectedKey) dsdStepped = DsdStepped(dsdOut, step.order, kind)
        followSignal()
    }

    /** Debug builds: show the panel's step-down notices as if the engine had stepped down (it
     *  doesn't on an emulator, whose processor keeps up with anything at 48 kHz). Nothing is sent. */
    fun pretendSteps(filter: FilterStepped?, dsd: DsdStepped?) {
        filterStepped = filter
        dsdStepped = dsd
    }

    /** The track restarted with a step's settings: show its new signal path. */
    private fun followSignal() {
        scope.launch {
            val n = runCatching { api.nowPlaying() }.getOrNull() ?: return@launch
            val cur = now
            if (cur != null && !testing && n.path == cur.path) now = cur.copy(signal = n.signal)
        }
    }

    /** Copy another output's processing (not its EQ) to the picked one. */
    fun copyDspFrom(key: String) {
        val from = dspByDevice[key] ?: return
        scope.launch { applyDsp(from.settings) }
    }

    /** Change the picked output's processing (the Enhancers sheet): kept, sent, and a track playing
     *  there continues in place with it. */
    fun changeDsp(next: DspSettings) {
        scope.launch { applyDsp(next) }
    }

    // ---- the equalizer -------------------------------------------------------------------------

    /** The EQ's state: the presets, each output's binding, compare. Null until read. The
     *  Equalizer tab changes it ([eqChanged]); the header and the processing sheet summarise it. */
    var eqState by mutableStateOf<EqState?>(null)
        private set

    /** The start-up adoption of an earlier version's EQ has run (the headphone hint waits for it,
     *  so an earlier version's state isn't taken for an output that never had an EQ). */
    var eqAdopted by mutableStateOf(false)
        private set

    /** The EQ preset that plays on the picked output (null: EQ off there). */
    val eqName: String? get() = eqNameOf(eqState, selectedKey)

    /** The output that was picked when the app was last left, as saved. */
    private val launchDevice = selected

    /** Read the EQ's state again (the processing sheet does as it opens). */
    suspend fun loadEq() {
        eqState = runCatching { api.eqState() }.getOrNull() ?: eqState
    }

    /**
     * Earlier versions had one EQ for every output: it becomes the EQ of the output that was
     * picked when it was set up, as +page.svelte's `adoptEq` does it. On Android the saved uid
     * says nothing after a replug: there it goes to the output picked now. The backend does this
     * once; every later start it does nothing. Answers the output it went to (null: none at all).
     */
    private suspend fun adoptEq(): String? {
        val uid = launchDevice.takeIf { it.isNotEmpty() && !it.startsWith("android:") } ?: selected
        if (uid.isEmpty()) return null
        runCatching { api.eqAdopt(uid) }.getOrNull()?.let { eqState = it.state }
        return uid
    }

    /** The EQ state after the adoption. The versions before those kept one AutoEQ file (`eqPath`
     *  in the stored `dsp`): it becomes the first preset, playing on the same output, once. */
    private suspend fun loadEq(owner: String?) {
        val legacy = settings["dsp"] as? JsonObject
        val path = (legacy?.get("eqPath") as? JsonPrimitive)?.takeIf { it.isString }?.content
        if (legacy != null && path != null) {
            runCatching {
                if (api.eqState().presets.isEmpty()) runCatching { api.eqImportFile(path, owner) }
                settings["dsp"] = JsonObject(legacy - "eqPath")
            }
        }
        loadEq()
    }

    /** What an EQ command answered: the new state, and the signal path when playback restarted. */
    fun eqChanged(res: EqChanged) {
        val before = eqState
        eqState = res.state
        // Debug builds: what the engine plays now, in its own words (`adb logcat -s BitSpring`),
        // when that changed (not at every move of a dragged band).
        if (dev.local.hifi.BuildConfig.DEBUG) {
            val b = res.state.devices[selectedKey]
            val same = before != null && before.devices[selectedKey] == b && before.bypass == res.state.bypass && before.effectiveId == res.state.effectiveId
            if (!same || res.signal != null) {
                android.util.Log.i("BitSpring", "eq ${b?.mode ?: "unbound"} ${b?.id.orEmpty()} bypass=${res.state.bypass} effective=${res.state.effectiveId} on=${res.state.playingOn} → ${res.signal}")
            }
        }
        val n = now
        if (res.signal != null && n != null && !testing) now = n.copy(signal = res.signal)
    }

    /** How much of the library has its loudness measured, for volume levelling. */
    suspend fun loudnessStatus(): LoudnessStatus = api.loudnessStatus()
    suspend fun loudnessAnalyze(start: Boolean) = api.loudnessAnalyze(start)
    /** Writes into the listener's files: the sheet asks first. */
    suspend fun loudnessWriteTags(start: Boolean) = api.loudnessWriteTags(start)

    // ---- the channel test ----------------------------------------------------------------------

    /**
     * A low tone on the left, then a high one on the right, on the picked output, as the page's
     * `channelTest`: [now] becomes a stand-in with the test's own signal path and the words
     * [title] and [subtitle]. When it ends by itself, the queue's track starts again ([endTest]).
     */
    fun channelTest(title: String, subtitle: String) {
        val uid = selected
        if (uid.isEmpty()) return
        scope.launch {
            try {
                val signal = api.channelTest(uid)
                testing = true
                error = null
                now = NowPlaying(
                    path = "", title = title, artist = subtitle, channels = 2, duration = 3.0,
                    deviceName = devices.find { it.uid == uid }?.name ?: "DAC", signal = signal, rev = knownRev,
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = UiError("err.test", cause = engineError(e))
            }
            pollNow()
        }
    }

    /** The test is over: silence, and the queue's track from its start (as the page does). */
    private suspend fun endTest() {
        advancing = true
        testing = false
        try {
            runCatching { api.stop() }
            showNow(null)
            if (q.index >= 0) playIndexNow(q.index)
        } finally {
            advancing = false
        }
    }

    // ---- playback settings --------------------------------------------------------------------

    /** Pause, seek, stop and a change of track fade over 10 ms. Off unless the listener turns
     *  them on (the owner's change of 2 December, feat/fades-off-by-default: a bit-perfect player
     *  changes no sample it isn't asked to); whoever chose keeps the choice. */
    var fadesOn by mutableStateOf(settings.bool("fades", false))
        private set

    /** Seconds tracks of different albums cross into each other over; 0 = off. */
    var crossfadeSecs by mutableStateOf(settings.double("crossfade", 0.0))
        private set

    /** Pause, seek and stop fade over a few milliseconds instead of clicking. */
    fun setFades(on: Boolean) {
        fadesOn = on
        settings.putBool("fades", on)
        quietly { api.setFades(on) }
    }

    /** Tracks of different albums cross into each other over this many seconds; 0 = off. */
    fun setCrossfade(secs: Double) {
        crossfadeSecs = secs
        settings.putDouble("crossfade", secs)
        quietly { api.setCrossfade(secs) }
    }

    // ---- the phone remote ----------------------------------------------------------------------

    private suspend fun onRemote(c: RemoteCommand) {
        // Out of sight the status is as old as the last look at it: look now.
        if (!visible) runCatching { catchUp() }
        when (c.kind) {
            "toggle" -> togglePauseNow()
            // (The API's own: play and pause that say which, and stop.)
            "resume" -> if (!status.active) togglePauseNow() else if (status.paused) runCatching { api.setPaused(false) }
            "pause" -> if (status.active && !status.paused) runCatching { api.setPaused(true) }
            "stop" -> {
                runCatching { api.stop() }
                showNow(null)
            }
            "next" -> nextNow()
            "prev" -> prevNow()
            "shuffle" -> setShuffleNow(c.on ?: !shuffle)
            "repeat" -> pickRepeat(c.mode ?: nextRepeat(repeat))
            "seek" -> c.secs?.let { runCatching { api.seek(it) } }
            "jump" -> c.index?.let { playIndexNow(it) }
            "play" -> c.paths?.let { playPathsNow(it, c.index ?: 0) }
            "enqueue" -> c.paths?.let { enqueueNow(it) }
        }
    }

    suspend fun meter(): List<Double> = runCatching { api.meter() }.getOrDefault(listOf(-200.0, -200.0))

    /** [track]'s lyrics: its own, else (with [online]) LRCLIB's. Throws when LRCLIB can't be reached. */
    suspend fun lyrics(track: NowPlaying, online: Boolean): Lyrics? = api.lyrics(track, online)

    companion object {
        private const val POLL_PLAYING = 250L
        private const val POLL_IDLE = 2000L
        private val DSP_BY_DEVICE = MapSerializer(String.serializer(), DspEntry.serializer())

        /** The uid of a network player (UPnP or Chromecast), which may take a moment to be found. */
        fun isNetworkUid(uid: String): Boolean = uid.startsWith("upnp:") || uid.startsWith("cast:")
    }
}

/** What a command's failure was, as the engine says it (`{"code": ...}`), else its text. */
fun engineError(e: Throwable): EngineError =
    (e as? BackendError)?.let { runCatching { PlayerApi.json.decodeFromString(EngineError.serializer(), it.json) }.getOrNull() }
        // A command that fails with plain text (quality_check's `Result<_, String>`) answers it as
        // a JSON string: the text without its quotes.
        ?: EngineError(code = "other", message = (e as? BackendError)?.json?.let { j -> runCatching { PlayerApi.json.decodeFromString<String>(j) }.getOrDefault(j) } ?: e.message ?: e.toString())
