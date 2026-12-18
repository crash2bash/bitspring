package dev.local.hifi

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import dev.local.hifi.core.FakeBackend
import dev.local.hifi.i18n.Dictionaries
import dev.local.hifi.ui.shell.ShellState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.job
import kotlinx.coroutines.launch

/**
 * The screens' composition root: the process's [AppCore] (on the real engine, or the stand-in
 * a debug build was started on) and what belongs to the screens alone.
 */
class AppViewModel(app: Application) : AndroidViewModel(app) {
    val core: AppCore = (app as App).let { if (useFake) it.fakeCore else it.core }
    val player get() = core.player
    val settings get() = core.settings

    /**
     * What the screens' own state runs on: the core's main thread, as a child of its scope, ended
     * with this model ([onCleared]). The activity can be finished and made again while the
     * process lives on (the notification and the phone remote keep the player going); each new
     * model makes a new [ShellState], whose event collectors and jobs mustn't pile up on the
     * process's scope. The player, the library and the rest of [AppCore] stay on the core's.
     */
    private val screenScope = CoroutineScope(SupervisorJob(core.scope.coroutineContext.job) + Dispatchers.Main)

    val shell = ShellState(core.settings, core.api, screenScope, core.labels, core.player)
    val dictionaries = Dictionaries(app.assets)

    init {
        // Debug builds: what runs on the process's scope as screens come and go (it must not grow).
        if (BuildConfig.DEBUG) android.util.Log.i(App.TAG, "screens up: ${core.scope.coroutineContext.job.children.count()} jobs on the core's scope")
    }

    /** The stand-in engine, when this runs on it. */
    val fake: FakeBackend? get() = core.backend as? FakeBackend

    override fun onCleared() {
        // A sign-in page open as the screens go is closed with them: the core stops waiting.
        if (shell.streaming.signingIn) core.scope.launch { runCatching { core.api.streamingLoginResult(null) } }
        screenScope.cancel()
        // (A blind test open as the screens go ends with them: plugs move the output again.)
        core.player.blindTest = false
    }

    companion object {
        /** Debug builds: run the screens on the stand-in (set by MainActivity before the model is made). */
        var useFake = false
    }
}
