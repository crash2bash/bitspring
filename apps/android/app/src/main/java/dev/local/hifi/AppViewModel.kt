package dev.local.hifi

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import dev.local.hifi.core.FakeBackend
import dev.local.hifi.i18n.Dictionaries
import dev.local.hifi.ui.shell.ShellState

/**
 * The screens' composition root: the process's [AppCore] (on the real engine, or the stand-in
 * a debug build was started on) and what belongs to the screens alone.
 */
class AppViewModel(app: Application) : AndroidViewModel(app) {
    val core: AppCore = (app as App).let { if (useFake) it.fakeCore else it.core }
    val player get() = core.player
    val settings get() = core.settings
    val shell = ShellState(core.settings, core.api, core.scope, core.labels, core.player)
    val dictionaries = Dictionaries(app.assets)

    /** The stand-in engine, when this runs on it. */
    val fake: FakeBackend? get() = core.backend as? FakeBackend

    companion object {
        /** Debug builds: run the screens on the stand-in (set by MainActivity before the model is made). */
        var useFake = false
    }
}
