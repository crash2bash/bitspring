package dev.local.hifi

import android.util.Log
import dev.local.hifi.core.Backend
import dev.local.hifi.core.FakeBackend
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.UiSettings
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.io.File

/**
 * What the app knows and does, for as long as the process lives: the engine, the UI settings,
 * the player with its queue. Not the activity's: the notification's keys and the phone remote
 * reach it with no screen up, and a screen opened later finds it as it was left.
 */
class AppCore(app: App, val backend: Backend) {
    /** The app's own work runs on the main thread, as the web UI's did on its one thread:
     *  state changes in one order, and commands wait off it (PlayerApi moves them to IO). */
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    val settings: UiSettings = sharedSettings(app)
    val api = PlayerApi(backend)
    val player = PlayerState(api, settings, scope)

    init {
        if (backend is FakeBackend) player.adoptQueue(backend.sampleQueue, 0)
        player.load()
        if (BuildConfig.DEBUG && backend !is FakeBackend) scope.launch { probe() }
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
        private var settings: UiSettings? = null

        /** One settings file per process, whichever engine a debug build runs on. */
        fun sharedSettings(app: App): UiSettings =
            settings ?: UiSettings(File(app.filesDir, UiSettings.FILE_NAME)).also { settings = it }
    }
}
