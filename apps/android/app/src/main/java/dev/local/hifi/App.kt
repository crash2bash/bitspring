package dev.local.hifi

import android.app.Application
import android.os.Build
import android.os.Environment
import android.util.Log
import dev.local.hifi.core.CoreException
import dev.local.hifi.core.FakeBackend
import dev.local.hifi.core.Native
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.RustBackend
import dev.local.hifi.core.SettingsBackup
import dev.local.hifi.core.UiSettings
import dev.local.hifi.core.WebImportTries
import dev.local.hifi.core.WebSettingsImport
import dev.local.hifi.ui.library.coverImageLoader
import coil3.ImageLoader
import coil3.PlatformContext
import coil3.SingletonImageLoader
import kotlinx.coroutines.CompletableDeferred
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter

/**
 * The process: the error report it keeps (as the Tauri app's App.kt), the Rust core it starts,
 * and the [AppCore] every screen, the notification's keys and the phone remote share.
 */
class App : Application(), SingletonImageLoader.Factory {
    /** The app on the real engine: there once [awaitStart] returns (the screens wait for it). */
    lateinit var core: AppCore
        private set

    private val started = CompletableDeferred<Unit>()

    /** The UI settings are settled and [core] is made (at once, but for the one start that
     *  takes the old web UI's settings over first: see [settleSettings]). */
    val isStarted: Boolean get() = started.isCompleted

    suspend fun awaitStart() = started.await()

    /** Why the engine didn't start (the error JSON), when it didn't (also in logcat). */
    var coreError: String? = null
        private set

    /** Debug builds: the app on the stand-in engine (`--es backend fake`), made when first asked for. */
    val fakeCore: AppCore by lazy { AppCore(this, FakeBackend(File(cacheDir, "covers"))) }

    override fun onCreate() {
        super.onCreate()
        noteCrashes()
        // Before anything else of the app can run: loading Native loads libbitspring.so, which
        // also holds the native methods of MainActivity, PlaybackService and UsbAudio, and the
        // service, the USB receiver or the notification's keys may be what started the process.
        // A backup the user restored ([SettingsBackup]): in place before the core and the
        // screens read their settings.
        runCatching { SettingsBackup.applyStaged(dataDir) }.onSuccess { if (it) Log.i(TAG, "settings restored from a backup") }
            .onFailure { Log.e(TAG, "settings backup not restored: $it") }
        val backend = RustBackend()
        // What the library's first scan, which the core starts, will see (MainActivity.onResume).
        AllFilesAccess.granted.value = AllFilesAccess.readsAll(this)
        try {
            Native.start(
                this,
                // The folders Tauri gave the old app (crates/android/README.md), so a user's
                // library, playlists and settings are found again.
                dataDir.absolutePath,
                cacheDir.absolutePath,
                dataDir.absolutePath,
                getExternalFilesDir(Environment.DIRECTORY_DOCUMENTS)?.absolutePath,
                getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)?.absolutePath,
                BuildConfig.VERSION_NAME,
            )
            Log.i(TAG, "core started (${BuildConfig.VERSION_NAME})")
        } catch (e: CoreException) {
            coreError = e.json
            Log.e(TAG, "the core did not start: ${e.json}")
        }
        settleSettings {
            core = AppCore(this, backend)
            started.complete(Unit)
        }
        // The home-screen widgets: a process that died while music played left them saying so.
        PlayerWidget.refresh(this)
        SignalWidget.refresh(this)
    }

    /**
     * The first start of this app where the web UI's app was (the same package, data folder and
     * WebView profile): the settings that UI kept in the WebView's localStorage become this app's
     * `ui-settings.json` before anything reads them, so the first screen already speaks the
     * user's language and the first track already plays with his processing. Every other start
     * (the file is there, or there never was a web UI here) goes on at once.
     *
     * The rest of the app waits for [then]: the screens hold their first frame (MainActivity),
     * so the system's launch screen stays up meanwhile. The engine has started already and
     * nothing of playback waits. It is given [IMPORT_TIMEOUT_MS] at most.
     *
     * A profile that answers (with settings or without) settles it: the file is written and the
     * question is never asked again. A read that fails (no answer in time, no WebView just now)
     * writes nothing and is tried again at the next start, up to [WebImportTries.TRIES] starts
     * (counted in [WebImportTries.COUNTER_FILE]): an upgrader on a slow phone keeps his settings.
     */
    private fun settleSettings(then: () -> Unit) {
        val file = File(filesDir, UiSettings.FILE_NAME)
        val counter = File(filesDir, WebImportTries.COUNTER_FILE)
        if (!WebImportTries.needed(file.exists(), counter.exists())) return then()
        fun write(values: Map<String, JsonElement>) {
            runCatching {
                val tmp = File(filesDir, file.name + ".tmp")
                tmp.writeText(JsonObject(values).toString())
                tmp.renameTo(file)
            }
        }
        // What the app saved while the import was owed (nothing on a true first start).
        fun saved(): Map<String, JsonElement> =
            runCatching { PlayerApi.json.parseToJsonElement(file.readText()) as JsonObject }.getOrNull() ?: emptyMap()
        if (!File(dataDir, "app_webview").isDirectory) {
            if (!file.exists()) write(emptyMap())
            counter.delete()
            return then()
        }
        WebStorageReader.read(this, if (forceImportFailure()) 1L else IMPORT_TIMEOUT_MS) { local ->
            if (local == null) {
                val failed = if (counter.exists()) WebImportTries.count(runCatching { counter.readText() }.getOrNull()) else 0
                val next = WebImportTries.afterFailure(failed)
                if (next != null) {
                    runCatching { counter.writeText(next.toString()) }
                    Log.w(TAG, "web settings not read (try $next of ${WebImportTries.TRIES}): tried again at the next start")
                } else {
                    if (!file.exists()) write(emptyMap())
                    counter.delete()
                    Log.w(TAG, "web settings not read after ${WebImportTries.TRIES} starts: given up")
                }
            } else {
                val values = runCatching { WebSettingsImport.map(local) }.getOrElse { emptyMap() }
                Log.i(TAG, "web settings taken over: ${values.keys.sorted()}")
                write(WebImportTries.merge(saved(), values))
                counter.delete()
            }
            then()
        }
    }

    /**
     * Debug and benchmark builds: make this start's read of the old settings time out, to see a
     * failed import retried. `--es importFail <n>` (MainActivity) leaves a note that the next n
     * starts fail; each start that fails takes one off.
     */
    private fun forceImportFailure(): Boolean {
        if (!BuildConfig.DEBUG && BuildConfig.BUILD_TYPE != "benchmark") return false
        val note = File(filesDir, FORCE_IMPORT_FAILURE_FILE)
        val left = runCatching { note.readText().trim().toInt() }.getOrNull() ?: return false
        if (left <= 1) note.delete() else runCatching { note.writeText((left - 1).toString()) }
        return left >= 1
    }

    /** Coil for every image in the app, with the engine's artwork (covers through `cover_path`). */
    override fun newImageLoader(context: PlatformContext): ImageLoader = coverImageLoader(context, core.api)

    /** Keeps a note of what brought the app down, for the user to read and pass on if they
     *  choose (src-tauri/src/crash.rs: the app itself sends it nowhere). Set up before anything
     *  else of the app runs, so a crash right at launch is noted too. */
    private fun noteCrashes() {
        // The folder Rust knows as the app's data folder.
        val dir = dataDir
        val system = "Android ${Build.VERSION.RELEASE} (SDK ${Build.VERSION.SDK_INT}), ${Build.MANUFACTURER} ${Build.MODEL}"
        // For reports the Rust side writes: it can't ask Android for these itself.
        runCatching { File(dir, "system.txt").writeText(system) }
        val before = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            runCatching {
                val trace = StringWriter().also { error.printStackTrace(PrintWriter(it)) }.toString().take(6000)
                val file = File(dir, "crash.txt")
                // A crash loop mustn't fill the storage.
                if (file.length() > 64 * 1024) file.delete()
                // Paths (a file that couldn't be opened) are taken out when the report is shown.
                file.appendText("BitSpring ${BuildConfig.VERSION_NAME} — error report\nSystem: $system\nThread: ${thread.name}\nError (Android):\n$trace\n----\n")
            }
            before?.uncaughtException(thread, error)
        }
    }

    companion object {
        const val TAG = "BitSpring"

        /** The longest the first start waits for the old settings (a cold WebView takes well
         *  under a second on a phone; this is for one that hangs). */
        private const val IMPORT_TIMEOUT_MS = 4_000L

        /** Debug and benchmark builds: how many coming starts' imports are made to time out. */
        const val FORCE_IMPORT_FAILURE_FILE = "debug-import-fail"
    }
}
