package dev.local.hifi

import android.content.Intent
import android.content.pm.ActivityInfo
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import dev.local.hifi.ui.player.Face
import dev.local.hifi.ui.player.pickFace
import dev.local.hifi.ui.shell.AppShell
import dev.local.hifi.ui.shell.Sheet
import dev.local.hifi.ui.shell.Tab
import dev.local.hifi.ui.theme.LocalGlassBlur
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val model: AppViewModel by viewModels()

    /** The debug build's switch for the glass look's no-blur fallback (as on Android 9 to 11). */
    private var blur by mutableStateOf(Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)

    override fun onCreate(savedInstanceState: Bundle?) {
        // The app is dark in both looks: light status and navigation bar icons on every system.
        enableEdgeToEdge(SystemBarStyle.dark(android.graphics.Color.TRANSPARENT), SystemBarStyle.dark(android.graphics.Color.TRANSPARENT))
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) applyDebugExtras(intent)
        lifecycleScope.launch {
            // Ask the engine how it stands only while the app can be seen.
            repeatOnLifecycle(Lifecycle.State.STARTED) { model.player.poll() }
        }
        setContent {
            CompositionLocalProvider(LocalGlassBlur provides blur) {
                AppShell(model.player, model.settings, model.shell, model.dictionaries)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        applyDebugExtras(intent)
    }

    /**
     * Debug and benchmark builds only: put the app in a given state from the command line, so the screens can be
     * looked at without touching the phone. For example
     * `adb shell am start -n dev.local.hifi.native/dev.local.hifi.MainActivity --es look glass --es face signal`.
     * Extras: look (material|glass), language (auto|en|ru|ar|…), tab (player|library|eq|queue),
     * face (cover|signal|lyrics), signal (bitperfect|processed|lossy|none|empty), settings (true|false),
     * sheet (output|enhancers|none), blur (true|false), seek (seconds), paused (true|false),
     * orientation (landscape|portrait|auto: the app's own request, the phone's rotation setting is left alone).
     */
    private fun applyDebugExtras(intent: Intent?) {
        if (!(BuildConfig.DEBUG || BuildConfig.BUILD_TYPE == "benchmark") || intent == null) return
        val x = intent.extras ?: return
        val settings = model.settings
        x.getString("look")?.let { settings.putString("look", it) }
        x.getString("language")?.let { settings.putString("language", it) }
        x.getString("face")?.let { f -> Face.entries.find { it.id == f }?.let(settings::pickFace) }
        x.getString("signal")?.let { s ->
            model.fake.demo(s)
            if (s == "empty") model.player.adoptQueue(emptyList(), -1)
            else model.player.adoptQueue(model.fake.sampleQueue, if (s == "processed") 1 else if (s == "lossy") 2 else 0)
        }
        x.getString("tab")?.let { Tab.of(it)?.let(model.shell::open) }
        if (x.containsKey("settings")) model.shell.settingsOpen = x.getString("settings") == "true"
        x.getString("sheet")?.let { s -> model.shell.sheet = Sheet.entries.find { it.name.equals(s, ignoreCase = true) } }
        x.getString("blur")?.let { blur = it == "true" && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S }
        x.getString("orientation")?.let {
            requestedOrientation = when (it) {
                "landscape" -> ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
                "portrait" -> ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                else -> ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            }
        }
        x.getString("seek")?.toDoubleOrNull()?.let(model.player::seek)
        x.getString("paused")?.let { p ->
            lifecycleScope.launch {
                model.player.refresh()
                if (model.player.playing == (p == "true")) model.player.togglePause()
            }
        }
        lifecycleScope.launch { model.player.refresh() }
    }
}
