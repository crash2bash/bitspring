package dev.local.hifi.core

import android.os.SystemClock
import android.util.Log
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.structuralEqualityPolicy
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.io.File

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
    /** Where listening stopped, kept across starts (null: the stand-in engine keeps nothing). */
    private val resume: ResumeStore? = null,
    /** The library's track at a path (null: not in the library): what a remembered track shows. */
    private val trackOf: (String) -> LibTrack? = { null },
    /** Whether the app may open output uid's USB DAC (null: no USB DAC), as Android says. A
     *  call to the system: made off the main thread ([recheckUsbAccess]). */
    private val usbAccess: (String) -> Boolean? = { null },
    /** Has Android ask the user for access to output uid's USB DAC and waits for the answer (a
     *  minute at most): the USB device it wasn't given for, or null (given, or the DAC is gone).
     *  Blocks: made off the main thread ([askUsbAgain]). */
    private val usbRequest: (String) -> Int? = { null },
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

    /**
     * The player waits to resume (see Resume.kt): the app started, or the session ended, with a
     * place to come back to. The queue's entry [index] is shown as paused at the place, and
     * nothing is loaded in the engine: no output open, no DAC asked for, no media session, until
     * Play starts it there ([togglePause]). [now] stays null meanwhile (nothing plays: the signal,
     * the lamp and what goes by the engine's track see nothing); the screens show [shown].
     */
    var waiting by mutableStateOf<Waiting?>(null)
        private set

    /** The queue played to its end (the last track finished, and its player may be gone since):
     *  what is kept is its first track from the start. Until a track starts again. */
    private var ended by mutableStateOf(false)

    /** The place is kept from now on (after the start's look at the place kept before). */
    private var keeping = false

    // ---- the queue ---------------------------------------------------------------------------

    private var q by mutableStateOf(QueueState())
    val queue: List<String> get() = q.paths
    /** Each queue entry's place in the order it was added in: one of its own, kept as entries
     *  around it go or the queue is shuffled (the queue screen's row keys). */
    val queuePlaces: List<Int> get() = q.straight
    val index: Int get() = q.index

    /** Shuffle and repeat stay as they were left, from launch to launch. */
    var shuffle by mutableStateOf(settings.bool("shuffle", false))
        private set

    /** Where in the library the queue was started (null: elsewhere), kept across starts: where a tap on the cover leads. */
    var playedFrom: PlayedFrom?
        get() = PlayedFrom.decode(settings.string("playedFrom", ""))
        private set(v) = settings.putString("playedFrom", v?.encode() ?: "")

    /** Folders played through: a queue started in the Folders section goes on with the next folder (see [playsOn]). */
    var folderPlayOn by mutableStateOf(settings.bool("folderPlayOn", true))
        private set

    /** The last track a folder put at the end of the queue, kept across starts: while the queue
     *  still ends with it, the next folder follows it (null: the queue came from elsewhere). */
    private var playOnTail by mutableStateOf(settings.string("folderPlayOnTail", "").ifEmpty { null })

    private fun markPlayOnTail(path: String?) {
        playOnTail = path
        settings.putString("folderPlayOnTail", path ?: "")
    }

    /**
     * The next folder after the track at the queue's end, as the library's Folders section
     * orders it (set by the library: the tree and its order are there). Null: nothing follows.
     */
    var folderAfter: (suspend (last: String) -> PlayOnNext?)? = null

    fun switchFolderPlayOn(on: Boolean) {
        folderPlayOn = on
        settings.putBool("folderPlayOn", on)
    }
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

    /** The settings keys of the DACs native DSD is chosen for (our own USB driver, Android): DSD
     *  goes to them natively where they carry the rate, else as PCM (never DoP). Never also in
     *  [dopDevices]. An earlier version reads only that list: such a DAC plays PCM there, safe. */
    var nativeDevices by mutableStateOf(settings.stringList("nativeDsdDevices"))
        private set

    /** The settings key of output [uid] (see `Device.key`): the list's, else the uid itself. */
    fun keyOf(uid: String): String = devices.find { it.uid == uid }?.key ?: uid
    val selectedKey: String get() = keyOf(selected)
    val dop: Boolean get() = dsdMode == "dop"

    /** How DSD goes to output [key] now: "native", "dop" or "pcm". Native while its listening
     *  check plays, else only where it was chosen and the DAC is confirmed for it now (a saved
     *  choice outlives what it was made for: another DAC under the same name, new firmware). */
    fun dsdModeOf(key: String): String {
        // (Trust by the DAC itself: two attached DACs may share a settings key, not their firmware.)
        val dac = device?.takeIf { it.key == key } ?: devices.find { it.key == key }
        val check = listening
        if (check != null && check.started && check.uid == dac?.uid) return "native"
        return when (key) {
            in nativeDevices -> if (dac?.nativeDsd?.confirmed == true) "native" else "pcm"
            in dopDevices -> "dop"
            else -> "pcm"
        }
    }

    /** The mode saved for output [key], as the listener chose it. */
    private fun savedModeOf(key: String): String = when (key) {
        in nativeDevices -> "native"
        in dopDevices -> "dop"
        else -> "pcm"
    }
    val dsdMode: String get() = dsdModeOf(selectedKey)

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

    private val canRestartQueueTrack: Boolean
        get() = status.active && !status.finished && !testing && q.index in q.paths.indices

    /** Ask Android for the DAC again: the engine forgets the refusal, and what plays starts
     *  again where it was (as it was, paused or not), which brings up Android's question. With
     *  no track of the queue's to restart (nothing loaded, the queue's end, the channel test),
     *  the question comes up by itself and nothing starts; a track started while it is up waits
     *  for the same answer. */
    fun askUsbAgain() {
        val uid = selected
        scope.launch {
            runCatching { api.usbAskAgain(uid) }
            if (canRestartQueueTrack) {
                playIndexNow(q.index, status.position, status.paused)
            } else {
                val denied = withContext(Dispatchers.IO) {
                    runCatching { usbRequest(uid) }.onFailure { Log.w(TAG, "asking for access to the USB DAC: $it") }.getOrNull()
                }
                // (Else the next track would put the same question again, over this one if it
                // was left unanswered.)
                if (denied != null) runCatching { api.usbNotAllowed(denied) }
            }
            recheckUsbAccess()
            // (The list has the DAC's own rates again, unless it was refused again.)
            refreshDevicesSoon()
        }
    }

    /** The output log to send us ([PlayerApi.outputLog]); empty when the core couldn't answer. */
    suspend fun outputLog(): String = runCatching { api.outputLog() }.getOrDefault("")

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

    val playing: Boolean by derivedStateOf { status.playing }

    /** [status] without the position and what else moves at every poll ([steady]): for what
     *  only changes with the track or the state, so its readers aren't composed four times a
     *  second while a track plays. */
    val steadyStatus: Status by derivedStateOf(structuralEqualityPolicy()) { status.steady() }

    /**
     * The track the screens show: what the engine plays ([now]), else the one waiting to resume,
     * as the library knows it (else as the queue labels it, with the album and cover kept with
     * it). The stand-in for a waiting one has no signal of its own: [signal] and the readout go
     * by [now] and see nothing playing.
     */
    val shown: NowPlaying? by derivedStateOf {
        now ?: waiting?.let { w ->
            val path = q.paths.getOrNull(q.index) ?: return@let null
            val t = trackOf(path)
            val label = labels[path]
            NowPlaying(
                path = path,
                title = t?.title ?: label?.title ?: trackName(path),
                artist = t?.artist ?: label?.artist,
                album = t?.album ?: w.album ?: label?.album,
                year = t?.year,
                cover = w.cover,
                channels = t?.channels ?: 2,
                duration = w.duration.takeIf { it > 0 } ?: t?.duration ?: 0.0,
                deviceName = "",
                signal = NO_SIGNAL,
                rev = -1,
            )
        }
    }

    /** How long the track shown lasts: the engine's figure while one is loaded, else the track's own. */
    val shownDuration: Double get() = if (status.active) status.duration else shown?.duration ?: 0.0

    /** The playing track can carry the listener's heart (a file, not a streaming track); the one
     *  waiting to resume too (marks go by the file, nothing needs to play). */
    val canMark: Boolean by derivedStateOf { !testing && shown?.let { markable(it.path) } == true }
    val isFavorite: Boolean by derivedStateOf { canMark && marks.fav(shown!!.path) }

    /** The position now, between two polls; waiting to resume, the place. */
    fun positionAt(uptimeMs: Long): Double {
        waiting?.takeIf { !testing }?.let { return it.position }
        val s = status
        val p = if (s.playing) s.position + (uptimeMs - statusAt) / 1000.0 else s.position
        return p.coerceIn(0.0, maxOf(s.duration, 0.0))
    }

    // ---- start-up ----------------------------------------------------------------------------

    /** The track the queue starts on, from wherever the app got it (the stand-in's demo). */
    fun adoptQueue(paths: List<String>, at: Int) {
        markPlayOnTail(null)
        setQueue(QueueState().replace(paths).copy(index = at))
    }

    /** What the page did once, at its start: the outputs and the picked one's processing (with a
     *  step down the backend took while no screen saw it), fades and crossfade, the marks, the
     *  play modes, and from then on the engine's events. (And Android's native-rate choice,
     *  which the page never had.) */
    fun load() {
        // First, before anything can start a track: the engine opens Android's output by it.
        // (In turn with the choices made after it: see [pickNativeRate].) A track or the channel
        // test waits for it ([nativeRateSent]); a failure leaves the engine's default.
        scope.launch {
            try {
                nativeRateSends.withLock { runCatching { api.setNativeRate(nativeRate) } }
                // The outputs in Bit-perfect mode too: a track can't start with their processing.
                bitPerfectSends.withLock { runCatching { api.setBitPerfectOutputs(bitPerfectOutputs) } }
                // And those held at full volume: the first sound is at full level already.
                syncFixedVolume()
            } finally {
                nativeRateSent.complete(Unit)
            }
        }
        scope.launch {
            try {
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
            } finally {
                devicesSettled.complete(Unit)
            }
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
        scope.launch { comeBack() }
        playOnWatch()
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

    // ---- the place listening stopped at -------------------------------------------------------

    /** The start's look at the kept place is over ([comeBack]): what follows it may go on. */
    private val cameBack = CompletableDeferred<Unit>()

    /** The start's first look at the outputs is over ([load]): a DAC kept as the output that is
     *  gone now has been swapped for one that is there, and its processing sent to the engine. */
    private val devicesSettled = CompletableDeferred<Unit>()

    /** A [resumeWhenBack] is opening its track: another tap meanwhile joins it. */
    private var resuming = false

    /**
     * At the start: the place kept last time comes back as a queue waiting to resume, when the
     * engine has nothing loaded and nothing was queued meanwhile. An engine that already plays
     * (a process that lived on) keeps what it plays: the engine wins. From then on the place is
     * kept as it changes ([keepWatch]).
     */
    private suspend fun comeBack() {
        val store = resume
        try {
            if (store == null) return
            val saved = withContext(Dispatchers.IO) { runCatching { store.load() }.getOrNull() }
            val engine = runCatching { api.status() }.getOrNull()
            val untouched = q.paths.isEmpty() && now == null && !loading && !testing
            if (saved != null && untouched && engine?.active != true) {
                labels.restore(saved.labels)
                setQueue(saved.queue)
                waiting = Waiting(saved.position, saved.duration, saved.album, saved.cover)
                Log.i(TAG, "listening place back: entry ${saved.index + 1} of ${saved.paths.size} at ${"%.1f".format(saved.position)} s; nothing is opened until Play")
            }
            keeping = true
            keepWatch()
        } finally {
            cameBack.complete(Unit)
        }
    }

    /**
     * Keep the place whenever it changes: the queue or its entry, the track, playing / paused /
     * finished / nothing loaded, the place waited at, a track done starting (not the position,
     * which moves at every poll: a seek keeps it itself, [seekNow]); and every ten seconds while
     * music plays, as the process can be ended without a word.
     */
    private fun keepWatch() {
        scope.launch {
            snapshotFlow { listOf(q, waiting, now?.rev, status.active, status.paused, status.finished, loading, testing) }
                .collect { keep() }
        }
        scope.launch {
            snapshotFlow { playing && !testing }.collectLatest { on ->
                while (on) {
                    delay(KEEP_EVERY_MS)
                    keep()
                }
            }
        }
    }

    /** Keep the place as it stands. Not while a track starts or the channel test plays: the
     *  status is then not the queue's track's. */
    private fun keep() {
        if (!keeping || loading || testing || advancing) return
        resume?.save(placeNow())
    }

    /** The place as it stands now (see [spotToKeep]), with what the queue calls its entries. */
    private fun placeNow(): SavedPlace? {
        val n = now?.takeIf { !testing }
        val loaded = n != null && status.active && !status.finished && !loading
        val spot = spotToKeep(q, waiting, loaded, ended, positionAt(SystemClock.uptimeMillis()), status.duration.takeIf { it > 0 } ?: n?.duration ?: 0.0) ?: return null
        val path = q.paths[spot.index]
        val w = waiting?.takeIf { spot.index == q.index }
        val track = n?.takeIf { it.path == path && spot.index == q.index }
        val words = HashMap<String, SavedLabel>()
        for (p in q.paths) labels[p]?.let { words[p] = SavedLabel(it.title, it.artist, it.album, it.duration) }
        return SavedPlace(
            paths = q.paths,
            straight = q.straight,
            nextPlace = q.nextPlace,
            index = spot.index,
            position = spot.position,
            duration = spot.duration,
            savedAt = System.currentTimeMillis(),
            labels = words,
            album = track?.album ?: w?.album,
            // (Embedded art is the file's own, read again from it; an address is kept.)
            cover = (track?.cover ?: w?.cover)?.takeIf { !it.startsWith("data:") },
        )
    }

    /**
     * The library's first whole look at this start is in ([known]: its tracks' paths): the
     * remembered queue loses the entries that are gone, quietly (see [dropGone], [stillThere]).
     * Only while it still waits to resume: once something plays, the queue is the listener's,
     * and a track that can't be found says so when it comes.
     */
    suspend fun dropGoneEntries(known: Set<String>) {
        cameBack.await()
        val w = waiting ?: return
        val before = q
        val signedIn = if (before.paths.any { serviceOf(it) != null }) {
            runCatching { api.streamingStatus() }.getOrNull()?.takeIf { it.available }?.accounts.orEmpty().filter { it.signedIn }.map { it.service }.toSet()
        } else {
            emptySet()
        }
        val there = withContext(Dispatchers.IO) { before.paths.toSet().associateWith { stillThere(it, known, signedIn) { f -> File(f).isFile } } }
        // (Changed meanwhile: the listener's doing, which comes first.)
        if (q != before || waiting != w) return
        val kept = dropGone(before, w) { there.getValue(it) }
        when {
            kept == null -> {
                setQueue(QueueState())
                waiting = null
                Log.i(TAG, "listening place gone: none of its ${before.paths.size} tracks is there any more")
            }
            kept.queue != before -> {
                setQueue(kept.queue)
                waiting = kept.waiting
                Log.i(TAG, "listening place: ${before.paths.size - kept.queue.paths.size} of ${before.paths.size} tracks gone, left out")
            }
        }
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
        if (loading || testing || advancing || status.playing || (status.active && status.buffering)) POLL_PLAYING else POLL_IDLE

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
        if (s.finished && !testing) ended = true
        if (s.nowRev == knownRev || loading) return
        knownRev = s.nowRev
        val n = api.nowPlaying()
        if (n != null && !testing) {
            showNow(n)
            // A track the engine started itself: what it plays wins over a place waited at.
            waiting = null
            ended = s.finished
        }
        // (Waiting to resume with nothing loaded, the entry waited at stays the queue's.)
        if (n != null || waiting == null) s.queueIndex?.let(::setIndex)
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

    /** Returns whether the track was opened. */
    private suspend fun playIndexNow(i: Int, startAt: Double = 0.0, paused: Boolean = false): Boolean {
        // (At the start: not before the engine has the native-rate choice, see [load].)
        nativeRateSent.await()
        syncFixedVolume()
        if (i < 0 || i >= q.paths.size || selected.isEmpty()) return false
        val path = q.paths[i]
        val from = q.index
        loading = true
        testing = false
        try {
            api.setQueue(q.paths, i, knownRev)
            val (mode, on) = dsdMode to selected
            val n = api.playFile(path, on, exclusive, startAt, mode == "dop", i, paused, native = mode == "native")
            played = mode to on
            showNow(n)
            knownRev = n.rev
            setIndex(i)
            error = null
            ended = false
            if (waiting != null) {
                waiting = null
                // Until the poll below the status still says nothing is loaded: the seek bar
                // stays at the place meanwhile rather than flick to the start.
                status = status.copy(active = true, paused = paused, finished = false, position = startAt, duration = n.duration)
                statusAt = SystemClock.uptimeMillis()
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = UiError("err.play", labels.labelOf(path), engineError(e))
            // Waiting to resume, the place stays; another entry that didn't start waits in its
            // stead, from its start (as the Play key would try it next).
            if (waiting != null && i != from) waiting = Waiting.START
            setIndex(i)
            pollNow()
            return false
        } finally {
            loading = false
        }
        // (The web page follows by the `player` event; this shows the new state at once.)
        pollNow()
        return true
    }

    fun playIndex(i: Int) {
        scope.launch { playIndexNow(i) }
    }

    /** Queue track [i] again from [startAt], paused or not: what a blind test interrupted. */
    suspend fun resumeAt(i: Int, startAt: Double, paused: Boolean) {
        playIndexNow(i, startAt, paused)
    }

    /** What plays now from the queue, as a blind test interrupts it (null: nothing of the queue plays). */
    fun interruption(): Interrupted? {
        val s = status
        val i = q.index
        return if (s.active && !s.finished && !testing && i >= 0 && i < q.paths.size) Interrupted(q.paths[i], i, s.position, s.paused) else null
    }

    /**
     * The queue goes on into the next folder as its last track starts (or is waited at), while
     * [playsOn] says so: added then, the engine has it to open ahead, with no gap. One folder at
     * a time, and only if the queue is still as it was when the next one was looked for.
     */
    private fun playOnWatch() {
        scope.launch {
            snapshotFlow {
                // (Not while a track starts: a queue just replaced still has the old one's index
                // until the new one plays, and that may point at the new queue's last entry.)
                // (Nor once the queue has ended: the engine lets the output go a little later, and
                // the last track stays shown.)
                val settled = !loading && (waiting != null || (status.active && now?.path == q.paths.getOrNull(q.index)))
                val ask = playsOn(folderPlayOn, q.index, q.paths, playOnTail, repeat, shuffle) && settled && !testing && !status.finished
                if (ask) q else null
            }.collectLatest { asked ->
                val last = asked?.paths?.lastOrNull() ?: return@collectLatest
                val next = runCatching { folderAfter?.invoke(last) }.getOrNull() ?: return@collectLatest
                if (q != asked || playOnTail != last) return@collectLatest
                setQueue(q.append(next.paths))
                markPlayOnTail(next.paths.last())
                // (Its tracks' covers lead into the Folders section; the earlier folders' to their albums,
                // as anything else in the queue does.)
                playedFrom = PlayedFrom(PlayedFrom.Kind.Folder, next.folder)
                Log.i(TAG, "folders played through: ${next.paths.size} tracks of the next folder added")
            }
        }
    }

    /**
     * Replace the queue with [paths] and play from [start] (library "Play"). With shuffle on, the
     * rest follows in a random order. [from]: where in the library it was started (null: elsewhere).
     */
    fun playPaths(paths: List<String>, start: Int, from: PlayedFrom? = null, playOn: Boolean = false) {
        playedFrom = from
        scope.launch { playPathsNow(paths, start, playOn) }
    }

    private suspend fun playPathsNow(paths: List<String>, start: Int, playOn: Boolean = false) {
        // (A folder's tracks in the order shown go on into the next folder; anything else stops at its end.)
        markPlayOnTail(if (playOn) paths.lastOrNull() else null)
        var from = start
        setQueue(q.replace(paths))
        if (shuffle) {
            setQueue(q.copy(index = -1).let { it.reorder(shuffledOrder(it.paths.size, from)) })
            from = 0
        }
        playIndexNow(from)
    }

    /** Replace the queue with [paths] in a random order and play it (library "Shuffle"): shuffle switches on. */
    fun playShuffled(paths: List<String>, from: PlayedFrom? = null) {
        if (paths.isEmpty()) return
        playedFrom = from
        markPlayOnTail(null)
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
        // (Added to by hand, the queue is the listener's: it stops at its end.)
        if (paths.isNotEmpty()) markPlayOnTail(null)
        val first = q.paths.size
        setQueue(q.append(paths))
        // (Waiting to resume, a track is there, paused: what is added waits behind it.)
        if (waiting == null && (!status.active || status.finished)) playIndexNow(first)
    }

    fun removeAt(i: Int) {
        val r = q.removeAt(i)
        if (r.current && waiting != null) {
            // The track waited at taken out: the next one waits in its place, from its start
            // (nothing is loaded to stop).
            val next = waitingAfterRemoval(r.queue, i)
            setQueue(next ?: r.queue)
            waiting = if (next != null) Waiting.START else null
            return
        }
        setQueue(r.queue)
        if (r.current) {
            quietly { api.stop() }
            showNow(null)
        }
    }

    /** The listener empties the queue: the place kept goes with it (that is what he means). */
    fun clearQueue() {
        waiting = null
        markPlayOnTail(null)
        quietly { api.stop() }
        setQueue(q.replace(emptyList()).copy(index = -1))
        showNow(null)
    }

    /**
     * Something can be heard, or is about to be: a track playing (or buffering) or being
     * started. Not when paused, finished or with nothing loaded.
     */
    val audible: Boolean get() = loading || advancing || status.playing

    /**
     * The session ends with no screen to come back to (the task swiped away, see
     * AppCore.taskRemoved): the place is kept first, on disk before anything else happens (Android
     * may end the process any moment now); then playback stops and the DAC goes back to the
     * system at once. The queue stays, waiting to resume where it was, exactly as a later start
     * of a new process finds it ([comeBack]): the same whether the process lives on or not.
     */
    suspend fun endSession() {
        // (A plug still waiting for its output plays nothing after this.)
        plugs++
        val place = placeNow()
        if (keeping) resume?.saveNow(place)
        // (A sleep timer was for this listening: it doesn't pause what is played after it.)
        runCatching { api.setSleepTimer() }
        runCatching { api.stop() }
        runCatching { api.releaseOutputs() }
        showNow(null)
        testing = false
        ended = false
        if (place == null) {
            setQueue(q.replace(emptyList()).copy(index = -1))
            waiting = null
        } else {
            setQueue(q.copy(index = place.index))
            waiting = Waiting(place.position, place.duration, place.album, place.cover)
        }
        // (Out of sight the status is as old as the last look: the play key reads it.)
        runCatching { catchUp() }
    }

    /** The sleep timer while one is set; the core pauses the music and takes it off. */
    val sleep: SleepTimer? by derivedStateOf { status.sleep }

    /** There is a track whose end the timer can wait for (none once the queue has played out,
     *  though its last one is still shown). */
    val canSleepAfterTrack: Boolean get() = shown != null && !ended

    /** The music pauses [minutes] from now. */
    fun sleepIn(minutes: Int) = setSleep { api.setSleepTimer(minutes = minutes) }

    /** The music pauses when the track that plays ends; the one after it waits, paused. */
    fun sleepAfterTrack() = setSleep { api.setSleepTimer(endOfTrack = true) }

    fun sleepOff() = setSleep { api.setSleepTimer() }

    private fun setSleep(set: suspend () -> Unit) = quietly {
        set()
        pollNow()
    }

    fun togglePause() {
        scope.launch { togglePauseNow() }
    }

    /**
     * The home-screen player's Play with no session on (PlayerWidget): as the phone remote's
     * `resume`, once the kept place is back ([comeBack]) and the output settled ([load]). In a
     * process the press itself started, the command through Rust could come before those, or
     * before the engine's events are listened to, and do nothing (or go to a DAC that is gone).
     * Returns once it is under way, not when the track is open (a network one may take long):
     * false when there is nothing to resume. [opened] runs when the start is over, a track
     * playing or not.
     */
    suspend fun resumeWhenBack(opened: () -> Unit): Boolean {
        cameBack.await()
        devicesSettled.await()
        if (q.paths.isEmpty()) return false
        // (A second one would return at once, the engine busy opening the first's track, and its
        // [opened] would cut short the wait the first still needs.)
        if (resuming) return true
        resuming = true
        scope.launch {
            try {
                onRemote(RemoteCommand(kind = "resume"))
            } finally {
                resuming = false
                opened()
            }
        }
        return true
    }

    private suspend fun togglePauseNow() {
        if (loading) return
        // Waiting to resume: the track starts at the place, through the usual start.
        val w = waiting
        if (w != null && !testing) {
            waitingPlay(q, w)?.let { waitingMove(it) }
            return
        }
        if (!status.active || status.finished) {
            if (q.paths.isNotEmpty()) playIndexNow(maxOf(q.index, 0))
            return
        }
        runCatching { api.setPaused(!status.paused) }
        pollNow()
    }

    /** A key's doing while waiting to resume (see [WaitingMove]). */
    private suspend fun waitingMove(m: WaitingMove) {
        if (m.index != null) playIndexNow(m.index, m.at) else seekNow(m.at)
    }

    /** With the queue on repeat its ends meet: next from the last track is the first, and back. */
    fun next() {
        scope.launch { nextNow() }
    }

    private suspend fun nextNow() {
        if (waiting != null && !testing) {
            // Waiting to resume: the track after, from its start.
            waitingNext(q, repeat)?.let { waitingMove(it) }
            return
        }
        if (q.index < q.paths.size - 1) playIndexNow(q.index + 1)
        else if (repeat == "all" && q.paths.isNotEmpty()) playIndexNow(0)
    }

    /** Back to the start of the track past its first 3 seconds, else the track before. */
    fun prev() {
        scope.launch { prevNow() }
    }

    private suspend fun prevNow() {
        if (waiting != null && !testing) {
            // Waiting to resume: the track before, from its start (at the queue's first, the
            // place goes back to its start, still without a sound).
            waitingMove(waitingPrev(q, repeat))
            return
        }
        if (status.position > 3 || (q.index <= 0 && repeat != "all")) seekNow(0.0)
        else playIndexNow(if (q.index > 0) q.index - 1 else q.paths.size - 1)
    }

    fun seek(seconds: Double) {
        scope.launch { seekNow(seconds) }
    }

    private suspend fun seekNow(seconds: Double) {
        // Waiting to resume, the place moves (and is kept), nothing more: no sound.
        val w = waiting
        if (w != null && !testing) {
            waiting = w.seek(seconds, shownDuration)
            return
        }
        // Shown at once, so the thumb doesn't jump back while the engine catches up.
        status = status.copy(position = seconds)
        statusAt = SystemClock.uptimeMillis()
        runCatching { api.seek(seconds) }
        keep()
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

    /** The widget's shuffle key, maybe in a process the press started: once the kept queue is
     *  back (shuffling the empty one before it would leave the flag on and the order as it was),
     *  and done when it returns. */
    suspend fun toggleShuffleWhenBack() {
        cameBack.await()
        setShuffleNow(!shuffle)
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
        val path = shown?.path ?: return
        if (canMark) marks.setFavorite(path, !isFavorite)
    }

    /** The playing track's stars: 1 to 5, 0 takes them away. */
    fun setRating(rating: Int) {
        val path = shown?.path ?: return
        if (canMark) marks.setRating(path, rating)
    }

    // ---- outputs -----------------------------------------------------------------------------

    /**
     * Read the outputs again; the picked one gone, what plays there pauses and the system's
     * default takes its place, until the one gone is back (see [leftBehind]).
     */
    suspend fun refreshDevices(search: Boolean = isNetworkUid(selected)): Unit = deviceReads.withLock {
        try {
            val list = api.listDevices(search)
            // The output we play on went (headphones out, Bluetooth ones in their case): pause
            // before the default takes over, so the music doesn't go on from the speaker.
            val gone = OutputsGone.gone(devices, list, selected)
            if (gone != null) {
                // (A USB DAC's unplugging Android tells of by itself; one given back to Android
                // for a call may leave the list for a moment.)
                if (gone.transport != "Usb") onOutputGone?.invoke()
                pauseForGoneOutput("${gone.name} is gone")
                // (A stand-in gone in turn leaves the first one awaited, not itself.)
                if (leftBehind == null || selected != standIn) {
                    leftBehind = gone.key
                    leftWith = list.filter { it.key == gone.key }.mapTo(HashSet()) { it.uid }
                }
            }
            devices = list
            // A network player answers a few seconds after start-up: don't give up on it.
            if (devices.none { it.uid == selected } && !isNetworkUid(selected)) {
                selectOutput((devices.find { it.isDefault } ?: devices.firstOrNull())?.uid ?: "")
                if (leftBehind != null) standIn = selected
            } else {
                // The one left behind is back, and the stand-in still picked: picked again.
                // (Not under a blind test, which has the player: the next look does it.)
                val back = if (blindTest) null else OutputsGone.back(devices, leftBehind, standIn, selected, leftWith)
                if (back != null) {
                    // (The track goes on there from where it is now: out of sight, the last
                    // status can be long out of date.)
                    runCatching { catchUp() }
                    // (Unless another one was picked during that look, or the user plays on
                    // over the wire that stood in for Bluetooth headphones.)
                    val stays = status.playing && wireKeepsSound(back, devices, selected)
                    Log.i(TAG, "outputs: ${back.name} is back" + if (stays) ", the wired output plays on" else ", picked again")
                    if (selected == standIn && !stays) selectOutput(back.uid)
                }
                if (back != null || selected != standIn) forgetLeftBehind()
            }
            // Headphones connected before the start: no plug will tell of them. (A plug or a
            // pick made meanwhile comes first. Before what follows: an earlier version's
            // settings go to the output picked here.)
            if (!devicesSettled.isCompleted && plugs == 0) {
                headphonesAtStart(devices, selected, settings.stringList(SPEAKER_OVER))?.let {
                    Log.i(TAG, "outputs: ${it.name} connected before the start, picked")
                    selectOutput(it.uid)
                }
            }
            // (The picked output's settings key may only be known now: DoP goes by it.) After
            // the output is settled: a DAC unplugged while it played DSD over DoP must not have
            // its track restarted on the uid that is gone (selectOutput moved the track on).
            dsdModeChanged()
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

    /** The settings key of the picked output that went away ([refreshDevices]): listed again,
     *  it is picked again, while [standIn] (the default that took its place) is still picked. */
    private var leftBehind: String? = null
    private var standIn: String? = null
    /** Outputs under [leftBehind]'s key still there when it went: none of them is it, back. */
    private var leftWith: Set<String> = emptySet()

    /** One reading of the outputs at a time: what went is told by the list before it. */
    private val deviceReads = Mutex()

    private fun forgetLeftBehind() {
        leftBehind = null
        standIn = null
        leftWith = emptySet()
    }

    /** Android's outputs changed (AppCore's AudioDeviceCallback): the list follows at once,
     *  not only when the output sheet opens. */
    fun outputsChanged() = refreshDevicesSoon()

    /**
     * Android is about to send sound to the speaker (wired headphones pulled out, Bluetooth ones
     * gone: ACTION_AUDIO_BECOMING_NOISY, which comes before the output leaves the list): what
     * plays through Android pauses, as in other players. Not on a network player, nor on a DAC
     * our own driver plays (Android's routing isn't theirs; a DAC unplugged pauses by itself).
     */
    fun becomingNoisy() {
        // (Our driver plays only with exclusive access on, and says so in the signal it reports.)
        if (!OutputsGone.noisyPauses(device, driverPlays = exclusive && now?.signal?.exclusive == true)) return
        scope.launch { pauseForGoneOutput("Android: becoming noisy") }
    }

    /** Pause what plays, if anything: its output went or is about to. Paused, it stays so when
     *  the output changes ([switchOutput]); Play goes on from the speaker, as the user chooses. */
    private suspend fun pauseForGoneOutput(why: String) {
        if (!status.active || status.finished || status.paused) return
        Log.i(TAG, "outputs: $why, pausing")
        runCatching { api.setPaused(true) }
        // The place as the engine paused at it, before another output takes the track over
        // from there ([switchOutput]): out of sight, the last status can be long out of date.
        runCatching { catchUp() }.onFailure { status = status.copy(paused = true) }
    }

    /** The phone was started again since the last time (AppCore, before [load]): Android counts
     *  its outputs' ids anew, so the ones kept in [SPEAKER_OVER] could be other headphones'. */
    fun rebooted() = settings.remove(SPEAKER_OVER)

    /** Play on output [uid] from now on (a track playing goes on there). */
    fun pickDevice(uid: String) {
        plugs++
        forgetLeftBehind()
        // The speaker picked with headphones connected stays picked at the next start.
        settings.putStringList(SPEAKER_OVER, headphonesBeside(devices, uid))
        selectOutput(uid)
    }

    /** The output picked went away (not a USB DAC): told before another takes its place (AppCore). */
    var onOutputGone: (() -> Unit)? = null

    /** The screens are up (the timer polls): a track may be started without a session on. */
    val onScreen: Boolean get() = visible

    /** Bumped on every plug, every output picked and the session's end: a plug still waiting
     *  for its output gives way to whatever came after it. */
    private var plugs = 0

    /** The plug ([plugs]) of a wired output still waited for; 0 for none. [afterWire]: Bluetooth
     *  headphones connected meanwhile, looked at once that is over (the wire may never come up). */
    private var wirePlug = 0
    private var afterWire: (() -> Unit)? = null

    /** A blind test (AbxState) has the engine's player: no plug moves the output under it. */
    var blindTest = false

    /**
     * Headphones (wired or Bluetooth) or a USB DAC were plugged in (AppCore): what plays moves
     * to it, its own processing and Bit-perfect choice with it (they are kept per output), as
     * Android itself routes to what was plugged in last. Whatever was picked before: plugging in
     * is the choice, but for Bluetooth, which doesn't take the sound from a wired output
     * ([wireKeepsSound]), nor from one just plugged in and still waited for.
     * Not away from a network player, which the phone only steers, nor during a blind test.
     * With [mayPlay] true once the output is there ("Play when headphones are connected", and a
     * session or the screens to play with), what is paused or stopped plays on there.
     */
    fun outputPlugged(p: Plugged, mayPlay: () -> Boolean) {
        val wireless = p is Plugged.Headphones && p.wireless
        if (wireless && wirePlug != 0 && wirePlug == plugs) {
            afterWire = { outputPlugged(p, mayPlay) }
            return
        }
        // (Another output was picked since they connected: that stands.)
        if (wirePlug != plugs) afterWire = null
        val mine = ++plugs
        if (!wireless) wirePlug = mine
        // (Looking at the outputs below may pick this one already, as the one that went and is
        // back, see [refreshDevices]: that switch is then the one waited for.)
        val before = switching
        scope.launch {
            // (A plug at the start waits for the first look at the outputs, see [load], and
            // for the queue to be back: without it there would be nothing to play.)
            devicesSettled.await()
            cameBack.await()
            var found: Device? = null
            for (wait in PLUG_WAITS_MS) {
                delay(wait)
                if (mine != plugs) return@launch
                refreshDevices()
                found = pluggedOutput(p, devices)
                if (found != null) break
            }
            val d = found ?: return@launch
            // A track being opened goes to the output picked when it started: the switch
            // waits for it, so it moves that track too.
            // (Still being opened after all that time: it stays where it was started.)
            withTimeoutOrNull(START_WAIT_MS) { snapshotFlow { loading }.first { !it } } ?: return@launch
            // (Pulled out again while this waited: the list, read at every change, has lost it.)
            fun there() = mine == plugs && devices.any { it.uid == d.uid }
            if (!there() || isNetworkUid(selected) || blindTest) return@launch
            // The track moves on from where it is now: out of sight the status is as old as
            // the last event, and the switch restarts it at the status's position.
            runCatching { catchUp() }
            if (!there() || blindTest) return@launch
            if (wireKeepsSound(d, devices, selected)) {
                Log.i(TAG, "outputs: ${d.name} connected, the wired output stays")
                return@launch
            }
            if (selected != d.uid) {
                forgetLeftBehind()
                selectOutput(d.uid)
            }
            // The track moves there first (paused as it was), then plays; not if it couldn't
            // be opened there (it stays as it is, rather than start over or play elsewhere).
            val moved = switching.takeIf { it !== before }?.await() ?: true
            if (!moved || !there() || selected != d.uid || !mayPlay()) return@launch
            runCatching { catchUp() }
            // (Gone or another one picked during that look: nothing plays from the speaker.)
            if (!there() || selected != d.uid) return@launch
            // (A track still loaded that wasn't opened on this output is another's.)
            val elsewhere = status.active && !status.finished && played?.second != d.uid
            if (!elsewhere && pausedOnQueue()) {
                onRemote(RemoteCommand(kind = "resume"))
                // (Pulled out while the track was being opened, which nothing pauses: it must
                // not go on from the speaker. Another output picked meanwhile is the user's.)
                if (devices.none { it.uid == d.uid }) pauseForGoneOutput("${d.name} went as it was to play")
            }
        }.invokeOnCompletion {
            if (wirePlug != mine) return@invokeOnCompletion
            wirePlug = 0
            val next = afterWire
            afterWire = null
            // (Not once another output was picked meanwhile.)
            if (mine == plugs) next?.invoke()
        }
    }

    /** Something of the queue's is paused, stopped or waits to resume (not a queue played to its
     *  end, nor during a test). */
    private fun pausedOnQueue(): Boolean {
        if (testing || blindTest || ended || loading || q.paths.isEmpty() || q.index !in q.paths.indices) return false
        val s = status
        return waiting != null || !s.active || (s.paused && !s.finished)
    }

    /**
     * An output went away (AppCore): once the engine has stopped on it (it pauses what played
     * there itself), the picked output, if it was that one, falls back to the system's default
     * ([refreshDevices]), still paused. While something can still be heard (a track opening,
     * the engine not yet told), it is asked again a few times; heard after that, it was another
     * output: nothing to do.
     */
    fun outputUnplugged() {
        scope.launch {
            // (A track being opened meanwhile fails or plays first: either way, then it's known.)
            withTimeoutOrNull(START_WAIT_MS) { snapshotFlow { loading }.first { !it } }
            repeat(UNPLUG_CHECKS) {
                // (Not under a blind test, which has the player: the next look at the list does it.)
                if (blindTest) return@launch
                delay(UNPLUG_WAIT_MS)
                runCatching { catchUp() }
                if (!audible) {
                    refreshDevices()
                    return@launch
                }
            }
        }
    }

    /** The Android switch "Bit-perfect for USB DACs" (exclusive access elsewhere). */
    fun pickExclusive(on: Boolean) {
        if (on == exclusive) return
        exclusive = on
        // Bit-perfect mode on a USB DAC is our driver: without it, the mode is off there too.
        if (!on) {
            val usb = bitPerfectOutputs.filter(::isUsbKey)
            if (usb.isNotEmpty()) {
                val next = bitPerfectOutputs - usb.toSet()
                bitPerfectOutputs = next
                settings.putStringList("bitPerfectOutputs", next)
                sendBitPerfect(next)
            }
        }
        // Native DSD goes only over our own driver: a listening check can't go on without it.
        // (The output switch below restarts what plays: the cancel doesn't too.)
        if (!on) cancelListeningCheck(restart = false)
        outputChanged()
        checkUsbAccess()
    }

    /** DoP for the picked output, by its settings key (on Android the uid changes each time the
     *  DAC is plugged in, the key doesn't). */
    fun setDop(on: Boolean) = setDsdMode(if (on) "dop" else "pcm")

    /** How DSD goes to the picked output: "pcm", "dop" or "native", by its settings key. */
    fun setDsdMode(mode: String) {
        val key = device?.key ?: return
        storeMode(key, mode)
        dsdModeChanged()
    }

    private fun storeMode(key: String, mode: String) {
        dopDevices = dopDevices.filter { it != key } + listOfNotNull(key.takeIf { mode == "dop" })
        nativeDevices = nativeDevices.filter { it != key } + listOfNotNull(key.takeIf { mode == "native" })
        settings.putStringList("dopDevices", dopDevices)
        settings.putStringList("nativeDsdDevices", nativeDevices)
    }

    /** The one-time listening check of native DSD on a DAC not confirmed yet, while it runs: the
     *  DAC ([uid], [key]), its saved mode (what stays if the check doesn't end clean), whether
     *  native plays yet ([started]: only once the listener said the volume is down). The DAC's
     *  own volume is the engine's: capped while the check runs, put back when it ends. Native
     *  is saved only on a clean answer: a check cut short (the app killed) leaves the choice as
     *  it was. */
    data class ListeningCheck(
        val uid: String,
        val key: String,
        val before: String,
        /** This check's own: the engine lifts the cap only for the check that set it. */
        val token: Long = nextListeningToken(),
        val started: Boolean = false,
        /** [beginListening] is under way: a second tap starts nothing. */
        val starting: Boolean = false,
        /** An answer is on its way to the engine: a second one isn't sent. */
        val answering: Boolean = false,
    )

    var listening by mutableStateOf<ListeningCheck?>(null)
        private set

    /** Native picked for a DAC not confirmed for it: the check opens, and nothing plays
     *  differently until the listener starts it ([beginListening]). */
    fun startListeningCheck() {
        val d = device ?: return
        if (listening?.uid == d.uid) return
        listening?.let { cancelListeningCheck() }
        listening = ListeningCheck(d.uid, d.key, savedModeOf(d.key))
    }

    /** The listener turned the volume down (or has nothing to turn): every stream on the DAC
     *  starts with its own volume no higher than [LISTENING_LEVEL] where it has one, then what
     *  plays starts again natively. A layout the DAC doesn't take plays as loud noise. */
    fun beginListening() {
        // Marked before anything suspends: only this start owns the cap and the level it saves.
        val check = listening?.takeIf { !it.started && !it.starting }?.copy(starting = true) ?: return
        listening = check
        scope.launch {
            // Every stream on the DAC from now on starts no louder, from its first byte (the engine
            // sends DSD idle until it is set). Nothing is turned down here: the level remembered
            // for the DAC stays the listener's own, even if the app ends before the answer.
            val capped = runCatching { api.setListeningCap(check.uid, LISTENING_LEVEL, check.token) }.getOrDefault(false)
            if (listening != check) {
                // Called off meanwhile.
                endListening(check)
                return@launch
            }
            if (!capped) {
                // Not on our driver now (no access, or another output): nothing native would
                // play. The check waits to be started again.
                listening = check.copy(starting = false)
                return@launch
            }
            val started = check.copy(started = true, starting = false)
            listening = started
            restartForMode()
        }
    }

    /** The listener's answer ("clean" | "noise" | "oneSide" | "silent"). Clean saves native for
     *  the DAC; anything else takes native away from it, and its mode before the check plays
     *  again before its volume comes back. */
    fun answerListeningCheck(answer: String) {
        val check = listening?.takeIf { it.started && !it.answering } ?: return
        listening = check.copy(answering = true)
        scope.launch {
            val saved = runCatching { api.setNativeHeard(check.uid, answer) }.getOrDefault(false)
            // Called off or replaced meanwhile: what this check settles is settled already.
            if (listening?.token != check.token) return@launch
            if (!saved) {
                listening = check
                return@launch
            }
            if (answer == "clean") {
                // (Confirmed here at once, so the mode stays native while the list is read again.)
                devices = devices.map { if (it.uid == check.uid) it.copy(nativeDsd = it.nativeDsd?.copy(confirmed = true)) else it }
                storeMode(check.key, "native")
                listening = null
                // What plays is confirmed now too: the Signal card says so without a restart.
                followSignal()
            } else {
                listening = null
                storeMode(check.key, if (check.before == "native") "pcm" else check.before)
                restartForMode()
            }
            endListening(check)
            refreshDevices()
        }
    }

    /** The check is over: the volume goes back, but only once nothing native plays on the DAC
     *  any more (a rejected layout plays noise: if what plays couldn't start again another way,
     *  the volume stays down). */
    private suspend fun endListening(check: ListeningCheck) {
        val uid = check.uid
        // What the checked DAC plays is what it was last started with ([played]), not what is
        // selected: an output switch or a restart finishes on its own time, so wait for it.
        fun nativePlays() = now?.signal?.native != null && played == ("native" to uid)
        var waited = 0
        while (nativePlays() && dsdModeOf(keyOf(uid)) != "native" && waited < END_WAIT_MS) {
            delay(100)
            waited += 100
        }
        // (Clean: native plays on, as confirmed. Lifting the cap puts the DAC's level back.
        // The engine holds it while native DSD not confirmed on the DAC still plays, whatever
        // this side last heard, and lifts it once that stops.)
        runCatching { api.setListeningCap(uid, null, check.token) }
    }

    /** The check called off: what was chosen before it plays again, then the volume. */
    fun cancelListeningCheck(restart: Boolean = true) {
        val check = listening ?: return
        listening = null
        if (!check.started) return
        scope.launch {
            if (restart) restartForMode()
            endListening(check)
        }
    }

    private fun selectOutput(uid: String) {
        if (uid == selected) return
        selected = uid
        outputChanged()
        dsdModeChanged()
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
        switching = scope.async { switchOutput(uid, moved) }
    }

    /** The latest [switchOutput] under way (or done): whether what played went on there. */
    private var switching: Deferred<Boolean>? = null

    /** Bumped on every switch of output: only the latest one goes on to restart the track. */
    private var switches = 0

    /** Another output ([moved]) or access mode: on another output, its own processing goes in
     *  first (the old output plays on meanwhile, untouched); then the track continues there. */
    private suspend fun switchOutput(uid: String, moved: Boolean): Boolean {
        val mine = ++switches
        if (moved) {
            filterStepped = null
            dsdStepped = null
            applyDsp(dspOf(keyOf(uid)), uid)
            if (mine != switches) return false
        }
        // Same position, same pause state: switching outputs while paused stays paused.
        return if (canRestartQueueTrack) playIndexNow(q.index, status.position, status.paused) else true
    }

    /** The DSD mode what plays was started with, and the output it was started on. */
    private var played: Pair<String, String>? = null
    private var lastModeDevice = selected
    private var modeTaps = 0
    private val modeRestart = Mutex()

    /** The DSD mode of the current output may have changed (a tap, or its settings key known
     *  only now). Not on a switch of output, which restarts the track itself once that output's
     *  settings are in. Only the latest of quick taps restarts, and it restarts whenever the mode
     *  what plays was *started with* differs from the one chosen now: two taps that each saw
     *  their own save as no change would leave PCM playing under DoP. */
    private fun dsdModeChanged() {
        settings.putStringList("dopDevices", dopDevices)
        settings.putStringList("nativeDsdDevices", nativeDevices)
        // A check whose DAC is no longer the one picked, or gone, ends.
        // (Also one whose DAC no longer offers native DSD: its controls go with the mode row.)
        listening?.let { c ->
            val dac = devices.find { it.uid == c.uid }
            if (c.uid != selected || dac == null || dac.nativeDsd == null) cancelListeningCheck()
        }
        val sameDevice = selected == lastModeDevice
        lastModeDevice = selected
        if (!sameDevice) return
        val tap = ++modeTaps
        scope.launch { if (tap == modeTaps) restartForMode() }
    }

    /** What plays starts again if it was started with another DSD mode than the one chosen now:
     *  a DSD track, or any track while DSD output is chosen (it goes as DSD too). */
    private suspend fun restartForMode() = modeRestart.withLock {
        val (mode, on) = played ?: return@withLock
        if (on != selected || mode == dsdMode) return@withLock
        if (canRestartQueueTrack && (now?.signal?.dsdRate != null || dsp.dsdOut != null)) {
            playIndexNow(q.index, status.position, status.paused)
        } else {
            // Nothing to start again (a PCM track): the queue's next DSD track goes the new way.
            val next = dsdMode
            if (runCatching { api.setDsdWire(on, next == "dop", next == "native") }.isSuccess) played = next to on
        }
    }

    /** The DAC report of a USB DAC our driver opened (see [PlayerApi.dacReport]). */
    suspend fun dacReport(uid: String, mode: String): String? = api.dacReport(uid, mode)

    /** The output's own volume, when it has one (a USB DAC our driver plays on); null: none. (As
     *  it is with the latest choice of full volume, not one the engine has yet to hear of.) */
    suspend fun outputVolume(uid: String): OutputVolume? {
        syncFixedVolume()
        return api.outputVolume(uid)
    }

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
                nativeRateSent.await()
                syncFixedVolume()
                val signal = api.channelTest(uid, exclusive)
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
            // (Waiting to resume, nothing played before the test: the place goes on waiting.)
            if (q.index >= 0 && waiting == null) playIndexNow(q.index)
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

    /** "Track's own rate on the built-in DAC": "off" | "auto" | "always" ([NATIVE_RATE_MODES]),
     *  saved as `nativeRate`. "auto" by default: it changes nothing where Android can't confirm
     *  the output runs at the file's rate. */
    var nativeRate by mutableStateOf(nativeRateMode(settings.string("nativeRate", "auto")))
        private set

    /** Another native-rate choice: the engine takes it for the next track it opens, so what
     *  plays on an output the setting is for starts again where it was (as [pickExclusive] does),
     *  once the engine has it. */
    fun pickNativeRate(mode: String) {
        if (mode == nativeRate || mode !in NATIVE_RATE_MODES) return
        nativeRate = mode
        settings.putString("nativeRate", mode)
        val restart = canRestartQueueTrack && offersNativeRate(device)
        val i = q.index
        val rev = now?.rev
        val path = now?.path
        val out = selected
        val mine = ++nativeRateChoices
        scope.launch {
            // The engine gets the choices in the order they were made (the lock is fair), so
            // the last one stays.
            nativeRateSends.withLock { runCatching { api.setNativeRate(mode) } }
            // Only the latest choice restarts, and only the playback it was made on, on the
            // same output, as it is now.
            val same = q.index == i && now?.rev == rev && now?.path == path && selected == out
            if (restart && mine == nativeRateChoices && same && canRestartQueueTrack) {
                playIndexNow(i, status.position, status.paused)
            }
        }
    }

    // ---- Bit-perfect mode, per output ------------------------------------------------------

    /**
     * The outputs (settings keys) in Bit-perfect mode, saved as `bitPerfectOutputs`. The engine
     * passes their processing and EQ by while they are in it, and keeps them as they are, for
     * when the mode is off again; Android's own outputs then play at the file's own rate
     * wherever Android takes it (see [bitPerfectOffer]).
     */
    var bitPerfectOutputs by mutableStateOf(
        // (A USB DAC's mode is our driver: one saved without it, the app stopped between the
        // two, is off, and stays off when the driver is turned on again.)
        settings.stringList("bitPerfectOutputs").let { saved ->
            saved.filter { exclusive || !isUsbKey(it) }.also { if (it != saved) settings.putStringList("bitPerfectOutputs", it) }
        },
    )
        private set

    private fun isUsbKey(key: String) = key.startsWith("android:Usb:")

    /** Every file of [backup] reads as the core reads its own ([SettingsBackup.read] checks their
     *  shape only): one that wouldn't is set aside at the next start, its settings gone. */
    suspend fun backupReads(backup: SettingsBackup.Backup): Boolean = withContext(Dispatchers.IO) {
        // (Off the main thread: a store can be megabytes of JSON to write out. The UI's own
        // settings are no store of the core's.)
        backup.files.all { (name, e) ->
            e == null || name !in SettingsBackup.CORE_STORES || runCatching { api.storeReads(name, e.toString()) }.getOrDefault(false)
        }
    }

    /** The output picked, while it is listed: a network player not found yet has none. Bit-perfect
     *  mode goes by it, as the output sheet's switch does, not by [device] (which falls back to
     *  the system's default meanwhile: a switch shown there would act on another output). */
    val picked: Device? get() = devices.find { it.uid == selected }

    /** The picked output is in Bit-perfect mode. */
    val bitPerfectMode: Boolean get() = picked?.let { it.key in bitPerfectOutputs } == true

    /**
     * Bit-perfect mode on or off for the picked output, where it can be had ([bitPerfectOffer]).
     * On a USB DAC it turns "Bit-perfect for USB DACs" on as well (off leaves it be). What plays
     * there goes on in place without its processing, or with it again.
     */
    fun setBitPerfectMode(on: Boolean) {
        val d = picked ?: return
        if (on && !bitPerfectOffer(d).possible) return
        val next = if (on) bitPerfectOutputs.filter { it != d.key } + d.key else bitPerfectOutputs.filter { it != d.key }
        if (next == bitPerfectOutputs) return
        bitPerfectOutputs = next
        settings.putStringList("bitPerfectOutputs", next)
        val driver = on && d.transport == "Usb" && !exclusive
        // (Not if the mode left it meanwhile: the driver turned off again took it out. What plays
        // restarts once, on the driver, not on Android's mixer first.)
        // (The engine's own restart is left out only where the driver's will happen: see switchOutput.)
        sendBitPerfect(next, restart = !(driver && canRestartQueueTrack), then = { if (driver && d.key in bitPerfectOutputs) pickExclusive(true) })
    }

    /** The outputs in Bit-perfect mode to the engine, in the order changed (the lock is fair: the
     *  last is the engine's). What plays restarts there if its output came in or left; a restart
     *  that failed says why, as a processing change does. [then] runs after, on success or not;
     *  [restart] false leaves the restart to it. */
    private fun sendBitPerfect(next: List<String>, restart: Boolean = true, then: () -> Unit = {}) {
        scope.launch {
            try {
                val restarted = bitPerfectSends.withLock { api.setBitPerfectOutputs(next, restart) } != null
                if (next == bitPerfectOutputs) {
                    // The signal as the engine has it after the restart, for the track shown if
                    // that is the one it restarted (one that began meanwhile has its own rev:
                    // the next poll brings it, with this signal).
                    val fresh = if (restarted) api.nowPlaying() else null
                    val n = now
                    if (fresh != null && n != null && fresh.rev == n.rev && !testing) now = n.copy(signal = fresh.signal)
                    error = null
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = UiError("err.dsp", cause = engineError(e))
            }
            // (After the engine has the mode: the switch to our driver restarts what plays.)
            then()
        }
    }

    /** Bit-perfect mode's sends to the engine, one at a time in the order made. */
    private val bitPerfectSends = Mutex()

    /** Native-rate sends to the engine, one at a time in the order made. */
    private val nativeRateSends = Mutex()

    /** The first native-rate send at the start ([load]) is over, whatever came of it. */
    private val nativeRateSent = CompletableDeferred<Unit>()

    /** Bumped on every native-rate choice: only the latest one restarts the track. */
    private var nativeRateChoices = 0

    // ---- fixed volume, per DAC -----------------------------------------------------------------

    private val fixedVolumes = FixedVolume(
        settings.stringList("fixedVolumeOutputs"),
        save = { settings.putStringList("fixedVolumeOutputs", it) },
        send = api::setFixedVolumeOutputs,
    )

    /** The picked output can be held at full volume (see [canFixVolume]). */
    val canFixVolume: Boolean get() {
        val d = picked
        val n = now
        val androidPlays = status.active && !testing && n != null && n.deviceName == d?.name && !n.signal.usbDriver
        return canFixVolume(d, exclusive, throughAndroid = usbNoAccess != null || androidPlays)
    }

    /** The picked output is held at full volume while something plays on it. */
    val fixedVolume: Boolean get() = canFixVolume && picked?.fixedVolumeKey?.let { it in fixedVolumes } == true

    /** [dac], the one the listener was asked about, held at full volume from now on, or let go (back
     *  at the level last set for it). Nothing unless it is still the output picked. On only when
     *  asked for: with no volume control of its own, a DAC is at its loudest there. */
    fun setFixedVolume(dac: Device, on: Boolean) {
        if (!stillAsked(dac, picked) || (on && !canFixVolume)) return
        fixedVolumes.set(dac.fixedVolumeKey ?: return, on)
        scope.launch { syncFixedVolume() }
    }

    private suspend fun syncFixedVolume() {
        try {
            fixedVolumes.sync()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w("BitSpring", "fixed volume: the engine wasn't told", e)
        }
    }

    // ---- the phone remote ----------------------------------------------------------------------

    private suspend fun onRemote(c: RemoteCommand) {
        // MediaSession may ask to resume as the track ends, before the last UI poll.
        if (!visible || c.kind == "resume") runCatching { catchUp() }
        when (c.kind) {
            "toggle" -> togglePauseNow()
            // (The API's own: play and pause that say which, and stop.)
            "resume" -> if (waiting != null || !status.active || status.finished) togglePauseNow() else if (status.paused) runCatching { api.setPaused(false) }
            "pause" -> if (status.playing) runCatching { api.setPaused(true) }
            "stop" -> {
                runCatching { api.stop() }
                showNow(null)
            }
            "next" -> nextNow()
            "prev" -> prevNow()
            "shuffle" -> setShuffleNow(c.on ?: !shuffle)
            "repeat" -> pickRepeat(c.mode ?: nextRepeat(repeat))
            "seek" -> c.secs?.let { if (waiting != null && !testing) seekNow(it) else runCatching { api.seek(it) } }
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
        private const val TAG = "BitSpring"
        /** The DAC's own volume (%) while the listening check plays native DSD for the first time. */
        private const val LISTENING_LEVEL = 20
        /** How long the end of a listening check waits for the checked DAC to stop playing
         *  natively before it leaves its volume down. */
        private const val END_WAIT_MS = 10_000

        private val listeningTokens = java.util.concurrent.atomic.AtomicLong()

        /** A token no other listening check in this process has had. */
        private fun nextListeningToken(): Long = listeningTokens.incrementAndGet()

        /** While music plays the place is kept this often too: the process can be ended without
         *  a word (the system, a force stop, a crash). */
        private const val KEEP_EVERY_MS = 10_000L

        /** The signal of a track waiting to resume: none (never read: see [shown]). */
        private val NO_SIGNAL = Signal(sourceRate = 0, deviceRate = 0.0, transport = "", bitPerfect = false)
        private val DSP_BY_DEVICE = MapSerializer(String.serializer(), DspEntry.serializer())

        /** The uid of a network player (UPnP or Chromecast), which may take a moment to be found. */
        fun isNetworkUid(uid: String): Boolean = uid.startsWith("upnp:") || uid.startsWith("cast:")

        /** After a plug, the output list is read again at these gaps until it has the output
         *  (a USB DAC: Android lists it about a second later; ours lists it after 3 s alone). */
        val PLUG_WAITS_MS = listOf(200L, 500L, 800L, 1_000L, 1_500L, 2_000L)

        /** After an unplug: time for the engine to stop on the output that went, asked this
         *  many times. */
        const val UNPLUG_WAIT_MS = 400L
        const val UNPLUG_CHECKS = 8

        /** How long a plug or an unplug waits for a track being opened (a USB DAC's access
         *  question can take a minute). */
        const val START_WAIT_MS = 90_000L

        /** Setting: the headphones the speaker was picked over, by uid ([headphonesAtStart]). */
        const val SPEAKER_OVER = "speakerOver"
    }
}

/** What a command's failure was, as the engine says it (`{"code": ...}`), else its text. */
fun engineError(e: Throwable): EngineError =
    (e as? BackendError)?.let { runCatching { PlayerApi.json.decodeFromString(EngineError.serializer(), it.json) }.getOrNull() }
        // A command that fails with plain text (quality_check's `Result<_, String>`) answers it as
        // a JSON string: the text without its quotes.
        ?: EngineError(code = "other", message = (e as? BackendError)?.json?.let { j -> runCatching { PlayerApi.json.decodeFromString<String>(j) }.getOrDefault(j) } ?: e.message ?: e.toString())
