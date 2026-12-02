package dev.local.hifi

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import dev.local.hifi.core.FakeBackend
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.UiSettings
import dev.local.hifi.i18n.Dictionaries
import dev.local.hifi.ui.shell.ShellState
import java.io.File

/**
 * The app's one composition root: the backend, the settings and the state every screen reads.
 * This is the only place that knows the backend is the stand-in; the Rust core takes its place
 * here.
 */
class AppViewModel(app: Application) : AndroidViewModel(app) {
    val fake = FakeBackend(File(app.cacheDir, "covers"))
    val settings = UiSettings(File(app.filesDir, UiSettings.FILE_NAME))
    val player = PlayerState(PlayerApi(fake), settings, viewModelScope)
    val shell = ShellState(settings)
    val dictionaries = Dictionaries(app.assets)

    init {
        player.adoptQueue(fake.sampleQueue, 0)
        player.load()
    }
}
