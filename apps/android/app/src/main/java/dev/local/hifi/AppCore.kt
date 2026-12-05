package dev.local.hifi

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbManager
import android.util.Log
import androidx.core.content.ContextCompat
import dev.local.hifi.core.AlbumChecks
import dev.local.hifi.core.Backend
import dev.local.hifi.core.CrashReports
import dev.local.hifi.core.FakeBackend
import dev.local.hifi.core.Labels
import dev.local.hifi.core.LibraryState
import dev.local.hifi.core.MarksStore
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.ResumeStore
import dev.local.hifi.core.UiSettings
import dev.local.hifi.core.Updates
import dev.local.hifi.core.volumeSkip
import androidx.compose.runtime.snapshotFlow
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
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
    val player = PlayerState(api, settings, scope, marks, labels, resume, { library.trackOf(it) }) { uid -> usbAccessOverride ?: UsbAccess.granted(app, uid) }
    val library = LibraryState(api, scope, labels)
    val updates = Updates(api, scope)
    val checks = AlbumChecks(api, scope, library)
    val crashes = CrashReports(api, scope)

    /** Debug builds (`--es usbAccess denied|granted|real`): what the screens take Android's answer
     *  about a USB DAC to be, to show the refused state without refusing anything. */
    var usbAccessOverride: Boolean? = null

    init {
        if (backend is FakeBackend) player.adoptQueue(backend.sampleQueue, 0)
        player.load()
        scope.launch {
            // The remembered queue loses what is gone, once the library has been looked at whole
            // (not before: an empty or half-scanned list would take good tracks with it).
            snapshotFlow { library.complete }.first { it }
            player.dropGoneEntries(library.tracks.mapTo(HashSet()) { it.path })
        }
        watchUsb(app)
        // Settings' "Skip tracks with volume keys", for the media session (on unless switched off).
        scope.launch { snapshotFlow { settings.volumeSkip }.collect { PlaybackService.volumeSkip(app, it) } }
        crashes.load()
        // (The stand-in has no updates to look for.)
        if (backend !is FakeBackend) updates.start()
        if (BuildConfig.DEBUG && backend !is FakeBackend) scope.launch { probe() }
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
     *  again (the player asks Android only when the answer can have changed). */
    private fun watchUsb(app: App) {
        val filter = IntentFilter().apply {
            addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
        }
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, intent: Intent) = player.recheckUsbAccess()
        }
        // (System broadcasts reach a receiver that isn't exported; this one runs on the main thread.)
        runCatching { ContextCompat.registerReceiver(app, receiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED) }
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
        /** With the app swiped away, a pause this long ends the session (see [taskRemoved]). */
        const val AWAY_PAUSE_MS = 10 * 60 * 1000L

        private var settings: UiSettings? = null

        /** One settings file per process, whichever engine a debug build runs on. */
        fun sharedSettings(app: App): UiSettings =
            settings ?: UiSettings(File(app.filesDir, UiSettings.FILE_NAME)).also { settings = it }
    }
}
