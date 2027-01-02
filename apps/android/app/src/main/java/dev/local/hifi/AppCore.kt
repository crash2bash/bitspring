package dev.local.hifi

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbManager
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import androidx.core.content.ContextCompat
import dev.local.hifi.core.AlbumChecks
import dev.local.hifi.core.Backend
import dev.local.hifi.core.CrashReports
import dev.local.hifi.core.FakeBackend
import dev.local.hifi.core.FolderSort
import dev.local.hifi.core.FolderTree
import dev.local.hifi.core.IcuOrder
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.PlayOnNext
import dev.local.hifi.core.libraryFolderTree
import dev.local.hifi.core.playOnAfter
import dev.local.hifi.core.Labels
import dev.local.hifi.core.LibraryState
import dev.local.hifi.core.MarksStore
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.Plugged
import dev.local.hifi.core.RatingAsk
import dev.local.hifi.core.playOnPlug
import dev.local.hifi.core.ResumeStore
import dev.local.hifi.core.UiSettings
import dev.local.hifi.core.Updates
import dev.local.hifi.core.errorLine
import dev.local.hifi.core.readout
import dev.local.hifi.core.volumeSkip
import dev.local.hifi.i18n.Dictionaries
import dev.local.hifi.i18n.Strings
import dev.local.hifi.i18n.resolveLocale
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.snapshots.Snapshot
import android.content.ComponentCallbacks
import android.content.res.Configuration
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File

/**
 * What the app knows and does, for as long as the process lives: the engine, the UI settings,
 * the player with its queue. Not the activity's: the notification's keys and the phone remote
 * reach it with no screen up, and a screen opened later finds it as it was left.
 */
class AppCore(private val app: App, val backend: Backend) {
    /** The app's own work runs on the main thread, as the web UI's did on its one thread:
     *  state changes in one order, and commands wait off it (PlayerApi moves them to IO). */
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    val settings: UiSettings = sharedSettings(app)
    val api = PlayerApi(backend)
    val labels = Labels()
    val marks = MarksStore(api, scope, settings)
    /** Where listening stopped, kept across starts; not by the stand-in engine, whose demo
     *  queue is no one's (and which shares the settings' folder in a debug build). */
    private val resume = if (backend is FakeBackend) null else ResumeStore(app.filesDir)
    val player = PlayerState(
        api, settings, scope, marks, labels, resume, { library.trackOf(it) },
        usbAccess = { uid -> usbAccessOverride ?: UsbAccess.granted(app, uid) },
        usbRequest = { uid -> UsbAccess.ask(app, uid) },
    )
    val library = LibraryState(api, scope, labels)
    val updates = Updates(api, scope)
    val checks = AlbumChecks(api, scope, library)
    val crashes = CrashReports(api, scope)

    /** When to open Google Play's rating window; null in the builds that have none. */
    val rating: RatingAsk? = if (StoreReview.AVAILABLE && backend !is FakeBackend) RatingAsk(settings) else null

    /** Debug builds (`--es usbAccess denied|granted|real`): what the screens take Android's answer
     *  about a USB DAC to be, to show the refused state without refusing anything. */
    var usbAccessOverride: Boolean? = null

    init {
        if (backend is FakeBackend) player.adoptQueue(backend.sampleQueue, 0)
        val boot = runCatching { Settings.Global.getInt(app.contentResolver, Settings.Global.BOOT_COUNT) }.getOrDefault(0).toString()
        if (settings.string("boot", "") != boot) {
            player.rebooted()
            settings.putString("boot", boot)
        }
        player.load()
        scope.launch {
            // The remembered queue loses what is gone, once the library has been looked at whole
            // (not before: an empty or half-scanned list would take good tracks with it).
            snapshotFlow { library.complete }.first { it }
            player.dropGoneEntries(library.tracks.mapTo(HashSet()) { it.path })
        }
        // Folders played through: the next folder comes from here, the screens open or not.
        player.folderAfter = { last -> folderAfter(last) }
        watchUsb(app)
        watchOutputs(app)
        // Settings' "Skip tracks with volume keys", for the media session (on unless switched off).
        scope.launch { snapshotFlow { settings.volumeSkip }.collect { PlaybackService.volumeSkip(app, it) } }
        // Headphones gone during a call: the music doesn't go on from the speaker after it.
        // (Android says "becoming noisy" only while something plays.)
        player.onOutputGone = { PlaybackService.staysPaused() }
        watchWidgets(app)
        rating?.let { r ->
            player.onPlayedOut = {
                r.trackPlayed()
                Log.i(App.TAG, "rating: ${r.tracks} of ${RatingAsk.TRACKS} tracks played to the end")
            }
            scope.launch { snapshotFlow { player.troubled }.collect { if (it) r.trouble() } }
        }
        crashes.load()
        // (The stand-in has no updates to look for.)
        if (backend !is FakeBackend) updates.start()
        if (BuildConfig.DEBUG && backend !is FakeBackend) scope.launch { probe() }
    }

    /** What a tree for folders played through was built from: the same tree until one of them changes. */
    private class PlayOnInputs(val tracks: List<LibTrack>, val folders: List<String>, val hiResOnly: Boolean, val favs: Set<String>?, val tag: String) {
        fun same(o: PlayOnInputs) = o.tracks === tracks && o.folders == folders && o.hiResOnly == hiResOnly && o.favs == favs && o.tag == tag
    }

    private var playOnTree: Pair<PlayOnInputs, FolderTree>? = null

    /**
     * The folder after the track at [last], by the tree the Folders section shows (the library
     * as it stands, with the section's filters, in the app's language), its files in the order
     * chosen on the section's toolbar. Worked out off the main thread; the tree is kept until
     * the library, the filters or the language change.
     */
    private suspend fun folderAfter(last: String): PlayOnNext? {
        library.loadedOnce()
        val l = app.resources.configuration.locales
        val tag = resolveLocale(settings.string("language", "auto"), (0 until l.size()).map { l[it].toLanguageTag() }).tag
        // (The keys LibraryNav keeps the section's filters and order under.)
        // (The queue kept can come back before the marks do: with the favourites alone shown, none
        // would follow.)
        if (settings.bool("lib.favOnly", false)) marks.loadedOnce()
        val favs = if (settings.bool("lib.favOnly", false)) marks.tracks.filterValues { it.fav }.keys else null
        val inputs = PlayOnInputs(library.tracks, library.status?.folders.orEmpty(), settings.bool("lib.hiResOnly", false), favs, tag)
        val sort = FolderSort.of(settings.string("lib.folderSort", FolderSort.Name.id))
        val kept = playOnTree
        return withContext(Dispatchers.Default) {
            val tree = kept?.takeIf { it.first.same(inputs) }?.second
                ?: libraryFolderTree(inputs.tracks, inputs.folders, inputs.hiResOnly, inputs.favs, IcuOrder(tag)) { false }
            withContext(Dispatchers.Main) { playOnTree = inputs to tree }
            playOnAfter(tree, last, sort, IcuOrder(tag))
        }
    }

    /**
     * The home-screen widgets' share of the player (PlaybackService has the rest): the signal
     * readout, worked out as the Player tab does (SignalWidget), and the play modes (the 4×2
     * player), in the app's language. Pushed as they change, the screens open or not: the
     * engine's events keep the player current either way.
     */
    private fun watchWidgets(app: App) {
        sendStateChanges()
        val dictionaries = Dictionaries(app.assets)
        var words: Strings? = null
        // The system's language, with "auto": a change of it reaches the flows below through this.
        val systemChanged = mutableIntStateOf(0)
        app.registerComponentCallbacks(object : ComponentCallbacks {
            override fun onConfigurationChanged(c: Configuration) { systemChanged.intValue++ }
            @Deprecated("Deprecated in Java") override fun onLowMemory() {}
        })
        fun words(): Strings {
            systemChanged.intValue
            val l = app.resources.configuration.locales
            val locale = resolveLocale(settings.string("language", "auto"), (0 until l.size()).map { l[it].toLanguageTag() })
            return words?.takeIf { it.locale == locale } ?: Strings(locale, dictionaries).also { words = it }
        }
        scope.launch {
            snapshotFlow {
                val s = words()
                val now = player.now
                val testing = player.testing
                val restored = if (now == null && !testing) player.shown?.title else null
                val r = s.readout(now, player.steadyStatus, player.deviceName, player.error?.let { s.errorLine(it) }, testing, restored, player.bitPerfectMode)
                SignalWidget.Line.of(r, s.t("unit.khz"), s.t("unit.bit"))
            }.collect { SignalWidget.show(app, it) }
        }
        scope.launch {
            snapshotFlow {
                val s = words()
                PlayerWidget.Modes(player.shuffle, player.repeat, s.t("common.shuffle"), s.t("repeat.${player.repeat}"))
            }.collect { PlayerWidget.modes(app, it) }
        }
        // What the engine reports without an event (the level near clipping, bit-perfect or not)
        // reaches the player only through its polls, which run while a screen is in sight: with
        // none, and a signal widget out, asked for every few seconds while the music plays.
        scope.launch {
            snapshotFlow { player.status.playing }.collectLatest { playing ->
                while (playing) {
                    delay(SIGNAL_POLL_MS)
                    if (SignalWidget.isOut(app)) player.pollNow()
                }
            }
        }
    }

    /**
     * The state's changes reach [snapshotFlow] only once they are sent on, which Compose's own
     * manager does from the first screen on: in a process a widget's key started, with no screen
     * ever, the widgets' flows above would see their first values and nothing after. Sent here as
     * that manager does, once per burst of writes on the next turn of the main thread (twice,
     * with a screen up, is harmless).
     */
    private fun sendStateChanges() {
        // (A write may come from any thread: the flag is atomic.)
        val pending = java.util.concurrent.atomic.AtomicBoolean(false)
        Snapshot.registerGlobalWriteObserver {
            if (pending.compareAndSet(false, true)) {
                scope.launch {
                    pending.set(false)
                    Snapshot.sendApplyNotifications()
                }
            }
        }
    }

    /** The screens are in sight for as long as the caller runs this: the player and the library
     *  are kept current on timers only then (events reach them either way). */
    suspend fun whileVisible() = coroutineScope {
        launch { player.poll() }
        launch { library.whileVisible() }
    }

    /** Watches what plays after the task was swiped away (see [taskRemoved]); null otherwise. */
    private var away: Job? = null

    /**
     * The user swiped the app away from Recents (PlaybackService.onTaskRemoved: a session is on).
     * Nothing heard (paused, finished, nothing loaded): the session ends now. Music playing goes
     * on, with its notification and lock-screen controls, and ends the session when it stops for
     * good: at once when nothing is loaded any more (the queue ran out: the core drops its player
     * 5 s after the last track), after [AWAY_PAUSE_MS] when it stays paused (from the lock
     * screen or headphones: time enough to resume there). Opening the app again stops the watch
     * ([screensBack]).
     */
    fun taskRemoved() {
        away?.cancel()
        away = scope.launch {
            // (Out of sight the status is only as fresh as the last event.)
            player.refresh()
            if (player.audible) {
                Log.i(App.TAG, "task removed while playing: the music goes on")
                while (true) {
                    snapshotFlow { player.audible }.first { !it }
                    if (!player.status.active) break
                    val woke = withTimeoutOrNull(AWAY_PAUSE_MS) { snapshotFlow { player.audible || !player.status.active }.first { it } }
                    if (woke == null || !player.status.active) break
                }
            }
            Log.i(App.TAG, "session ended: nothing plays and the app was swiped away")
            away = null
            PlaybackService.end(app)
            player.endSession()
        }
    }

    /** The screens are up again (MainActivity): a session goes on as the user leaves it. */
    fun screensBack() {
        away?.cancel()
        away = null
    }

    /** A USB device came or went: whether the app may open the picked output's DAC is asked
     *  again (the player asks Android only when the answer can have changed). A DAC plugged in
     *  becomes the output ([PlayerState.outputPlugged]); one pulled out, the output falls back.
     *  (By the plug itself, not by Android's audio outputs: those also come and go as our own
     *  driver takes a DAC and gives it back, which is no plug. And a DAC our driver holds is no
     *  output of Android's at all: only this tells of it.) */
    private fun watchUsb(app: App) {
        val filter = IntentFilter().apply {
            addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
        }
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, intent: Intent) {
                player.recheckUsbAccess()
                player.outputsChanged()
                if (intent.action == UsbManager.ACTION_USB_DEVICE_ATTACHED) {
                    usbAttached(intent)
                } else {
                    // (A detached device may come without its interfaces: any one counts.)
                    PlaybackService.staysPaused()
                    player.outputUnplugged()
                }
            }
        }
        // (System broadcasts reach a receiver that isn't exported; this one runs on the main thread.)
        runCatching { ContextCompat.registerReceiver(app, receiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED) }
    }

    /** A USB device was plugged in ([intent]: UsbManager's ACTION_USB_DEVICE_ATTACHED): a DAC
     *  becomes the output. Also MainActivity's, when the plug started the app: the broadcast
     *  went out before there was a process to hear it. (Heard twice, the second one takes over
     *  from the first: the same output either way.) */
    fun usbAttached(intent: Intent) {
        // (The device as UsbManager has it: the activity's intent can come from any app.)
        val d = UsbAudio.deviceOf(intent)?.let { UsbAudio.attachedNow(app, it) } ?: return
        if (UsbAudio.canPlay(d)) plugged(Plugged.Usb(UsbAudio.outputUid(app, d)))
    }

    /** An output was plugged in: the player moves to it, and with Settings' "Play when
     *  headphones are connected" plays there. Only with the screens up or a session whose
     *  service is still foreground, asked once the output is there: with neither, Android 12+
     *  wouldn't let the playback service start (or come back) for a track begun now. */
    private fun plugged(p: Plugged) {
        Log.i(App.TAG, "output plugged in: $p")
        player.outputPlugged(p) { settings.playOnPlug && (PlaybackService.keepsPlayingUnseen || player.onScreen) }
    }

    /**
     * Android's own outputs coming and going. Headphones pulled out or Bluetooth ones gone:
     * Android's "becoming noisy" (sent before the sound moves to the speaker) pauses what plays,
     * as in other players. Any output coming or going: the list is read again at once, so it
     * never keeps one that is gone (nor misses one back). Headphones, wired or Bluetooth: the
     * player moves to them ([plugged]; Bluetooth ones not from a wired output); a USB DAC's plug is left to [watchUsb]. See
     * PlayerState.becomingNoisy, refreshDevices and outputPlugged.
     */
    private fun watchOutputs(app: App) {
        if (backend is FakeBackend) return
        val noisy = object : BroadcastReceiver() {
            override fun onReceive(c: Context, intent: Intent) {
                if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                    PlaybackService.staysPaused()
                    player.becomingNoisy()
                }
            }
        }
        runCatching { ContextCompat.registerReceiver(app, noisy, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), ContextCompat.RECEIVER_NOT_EXPORTED) }
        val am = app.getSystemService(AudioManager::class.java) ?: return
        // (Registering reports every device there is as added: no plug, so those ids are known
        // beforehand, and the list is read at start anyway.)
        val known = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS).mapTo(HashSet()) { it.id }
        val callback = object : AudioDeviceCallback() {
            private var first = true
            override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) {
                val headphones = added.filter { known.add(it.id) && it.isSink && (isJack(it) || isBluetooth(it)) }
                if (first) {
                    first = false
                    if (headphones.isEmpty()) return
                }
                if (added.any { it.isSink }) player.outputsChanged()
                for (d in headphones) plugged(Plugged.Headphones(d.id, wireless = isBluetooth(d)))
            }

            override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) {
                for (d in removed) known.remove(d.id)
                if (removed.any { it.isSink }) player.outputsChanged()
                if (removed.any { it.isSink && isJack(it) }) {
                    PlaybackService.staysPaused()
                    player.outputUnplugged()
                }
            }
        }
        // (On the main thread, as the player's state is.)
        runCatching { am.registerAudioDeviceCallback(callback, Handler(Looper.getMainLooper())) }
    }

    /** Debug builds: the first answers from the core, in logcat (`adb logcat -s BitSpring`). */
    private suspend fun probe() {
        scope.launch {
            // The first few of each kind: enough to see they come, not a line per track change.
            val seen = HashMap<String, Int>()
            backend.events.collect { e ->
                val n = seen.merge(e.name, 1, Int::plus)!!
                if (n <= 3) Log.i(App.TAG, "event ${e.name} #$n: ${e.payloadJson.take(200)}")
            }
        }
        for (command in listOf("library_status", "list_devices", "no_such_command")) {
            val answer = runCatching { backend.invoke(command, "{}") }.getOrElse { "failed: ${it.message}" }
            Log.i(App.TAG, "$command → ${answer.take(600)}")
        }
    }

    private companion object {
        /** A headset or headphones in the jack. */
        fun isJack(d: AudioDeviceInfo): Boolean =
            d.type == AudioDeviceInfo.TYPE_WIRED_HEADSET || d.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES

        /** Bluetooth headphones or a speaker, for music: the types the engine lists as Bluetooth
         *  (android_out.rs, classify; not the call profile, SCO). */
        fun isBluetooth(d: AudioDeviceInfo): Boolean =
            d.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP || d.type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                d.type == AudioDeviceInfo.TYPE_BLE_SPEAKER || d.type == AudioDeviceInfo.TYPE_BLE_BROADCAST

        /** With the app swiped away, a pause this long ends the session (see [taskRemoved]). */
        const val AWAY_PAUSE_MS = 10 * 60 * 1000L

        /** How often the signal widget's readout is asked for with no screen up ([watchWidgets]). */
        private const val SIGNAL_POLL_MS = 5_000L

        private var settings: UiSettings? = null

        /** One settings file per process, whichever engine a debug build runs on. */
        fun sharedSettings(app: App): UiSettings =
            settings ?: UiSettings(File(app.filesDir, UiSettings.FILE_NAME)).also { settings = it }
    }
}
