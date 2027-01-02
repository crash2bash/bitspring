package dev.local.hifi

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.os.Build
import android.hardware.usb.UsbManager
import android.os.Bundle
import android.provider.DocumentsContract
import android.view.View
import android.view.ViewTreeObserver
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.addCallback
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
import dev.local.hifi.core.playOnPlug
import dev.local.hifi.core.entry
import dev.local.hifi.ui.player.Face
import dev.local.hifi.ui.player.pickFace
import dev.local.hifi.ui.shell.AppShell
import dev.local.hifi.ui.shell.Sheet
import dev.local.hifi.ui.shell.Tab
import dev.local.hifi.ui.theme.GlassTuning
import dev.local.hifi.ui.theme.LocalGlassBlur
import dev.local.hifi.ui.theme.LocalGlassTuning
import androidx.compose.runtime.snapshotFlow
import dev.local.hifi.core.DSP_DEFAULTS
import dev.local.hifi.core.DsdStepped
import dev.local.hifi.core.DspSettings
import dev.local.hifi.core.FilterStepped
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.RatingAsk
import dev.local.hifi.i18n.Strings
import dev.local.hifi.i18n.resolveLocale
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull
import java.lang.ref.WeakReference

class MainActivity : ComponentActivity() {
    companion object {
        /** Rust (android_media.rs): storage access was just granted — scan the Music folder. */
        @JvmStatic external fun nativeStorageGranted()

        /** Rust: the folder picker closed. `uri`: the chosen folder's tree URI, null for none. */
        @JvmStatic external fun nativeFolderPicked(uri: String?)

        private const val REQUEST_STORAGE = 1
        private const val REQUEST_FOLDER = 2

        /** How long nothing is touched on the Library tab before a rating is asked for. */
        private const val RATING_CALM_MS = 1_500L

        /** The Play Store's answer is waited for this long. */
        private const val RATING_WAIT_MS = 5_000L
        private var current: WeakReference<MainActivity>? = null

        /**
         * Rust (android_media.rs): show the system's folder picker, opened at `start` (a folder's
         * path) when there is one; the answer comes through [nativeFolderPicked]. False when there
         * is no screen to show it on.
         *
         * The choice is turned into a path, and audio files are read as files under the audio
         * permission. The picker's grant is kept too: it is the only way to the CUE sheets Android
         * hides from an app (see [HiddenSheets]).
         */
        @JvmStatic
        fun pickFolder(start: String?): Boolean {
            val activity = current?.get() ?: return false
            activity.runOnUiThread {
                try {
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                    start?.let { HiddenSheets.documentUri(it) }?.let { intent.putExtra(DocumentsContract.EXTRA_INITIAL_URI, it) }
                    @Suppress("DEPRECATION")
                    activity.startActivityForResult(intent, REQUEST_FOLDER)
                } catch (_: ActivityNotFoundException) {
                    // A device without the system's file picker (some TVs).
                    folderPicked(null)
                }
            }
            return true
        }

        private fun folderPicked(uri: String?) {
            try {
                nativeFolderPicked(uri)
            } catch (_: UnsatisfiedLinkError) {
            }
        }
    }

    private val model: AppViewModel by viewModels()

    /** The debug build's switch for the glass look's no-blur fallback (as on Android 9 to 11). */
    private var blur by mutableStateOf(Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)

    /** Debug and benchmark builds: the panes' blur off, or at another input scale (measuring). */
    private var glassTuning by mutableStateOf(GlassTuning())

    override fun onCreate(savedInstanceState: Bundle?) {
        // The app is dark in both looks: light status and navigation bar icons on every system.
        enableEdgeToEdge(SystemBarStyle.dark(android.graphics.Color.TRANSPARENT), SystemBarStyle.dark(android.graphics.Color.TRANSPARENT))
        super.onCreate(savedInstanceState)
        current = WeakReference(this)
        // Debug and benchmark builds: the screen stays on while the app is in front, so a phone
        // left to automated checks doesn't lock between them. Never in a release build.
        if (debugExtras) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        // With nothing left to go back to, the app goes to the background like any music player,
        // and the music plays on (the screens' own Back handlers come first: a sheet, an album,
        // another tab). Kept with predictive Back on (the manifest's enableOnBackInvokedCallback):
        // left to the system, Back on this singleTask root finished the activity (tried on
        // Android 15), and the screens came back rebuilt, out of the album or sheet they were in.
        // The price is the system's back-to-home preview at this last step only.
        onBackPressedDispatcher.addCallback(this) { moveTaskToBack(true) }
        val app = application as App
        // The one start that takes the old web UI's settings over first (App.settleSettings):
        // no frame until they are in, so the system's launch screen stays up rather than a
        // screen in the wrong language or look. Every other start is ready by now.
        if (!app.isStarted) holdFirstFrame(app)
        // A USB DAC plugged in started the app (the manifest's USB_DEVICE_ATTACHED): too late
        // for the broadcast, so the plug is passed on from here. (Not again when the activity is
        // only made anew, with its state.)
        val usbPlug = intent?.takeIf { savedInstanceState == null && it.action == UsbManager.ACTION_USB_DEVICE_ATTACHED }
        // (Immediate: with the app started, this all runs here and now, inside onCreate.)
        lifecycleScope.launch {
            app.awaitStart()
            usbPlug?.let { app.core.usbAttached(it) }
            // (A task swiped away while music played comes back: the session is the user's again.)
            app.core.screensBack()
            // Before the model is made: which engine a debug build's screens run on.
            if (debugExtras) AppViewModel.useFake = intent?.getStringExtra("backend") == "fake"
            // (Also when the system brings back a task whose process had ended: the extras are new.)
            applyDebugExtras(intent)
            launch {
                // Ask the engine how it stands only while the app can be seen.
                repeatOnLifecycle(Lifecycle.State.STARTED) { model.core.whileVisible() }
            }
            model.core.rating?.let { rating -> launch { repeatOnLifecycle(Lifecycle.State.STARTED) { offerRating(rating) } } }
            setContent {
                CompositionLocalProvider(LocalGlassBlur provides blur, LocalGlassTuning provides glassTuning) {
                    AppShell(model.player, model.core.library, model.settings, model.shell, model.dictionaries, model.core.updates, model.core.checks, model.core.crashes)
                }
            }
        }
        // Restoring the activity (for example after a font-size change) should not repeat
        // permission prompts already shown by this activity.
        if (savedInstanceState == null) requestAccess()
    }

    /** No drawing until [app] has started (its time limit makes sure it does). */
    private fun holdFirstFrame(app: App) {
        val content = findViewById<View>(android.R.id.content)
        content.viewTreeObserver.addOnPreDrawListener(object : ViewTreeObserver.OnPreDrawListener {
            override fun onPreDraw(): Boolean {
                if (!app.isStarted) return false
                content.viewTreeObserver.removeOnPreDrawListener(this)
                return true
            }
        })
    }

    /** Back from the system's "All files access" switch (or anywhere else): when what the app
     *  can read changed since the last scan, the library scans again, now seeing the files
     *  Android hid, or no longer. (App.onCreate notes what the first scan sees.) */
    override fun onResume() {
        super.onResume()
        // (Android's question about a USB DAC only pauses the activity: its answer may be new.)
        // (Once the app has started: the first resume can come before the settings are in.)
        lifecycleScope.launch {
            (application as App).awaitStart()
            model.player.recheckUsbAccess()
        }
        val now = AllFilesAccess.readsAll(this)
        if (now == AllFilesAccess.granted.value) return
        AllFilesAccess.granted.value = now
        try {
            nativeStorageGranted()
        } catch (_: UnsatisfiedLinkError) {
        }
    }

    /** Touches and keys so far: whether someone is busy with the screen ([offerRating]). */
    private var touches = 0

    override fun onUserInteraction() {
        super.onUserInteraction()
        touches++
    }

    /**
     * While the screens are in sight: Google Play's rating window, when its time has come
     * ([RatingAsk]) and the listener arrives at the Library tab (opens the app there, or comes
     * from another tab) and leaves it alone for a moment. Never over the player, nor into the
     * middle of choosing something: then it waits for the next arrival.
     */
    private suspend fun offerRating(rating: RatingAsk) {
        val shell = model.shell
        rating.opened()
        try {
            snapshotFlow { shell.tab == Tab.Library }.collectLatest { arrived ->
                if (!arrived || !rating.due) return@collectLatest
                val before = touches
                fun calm() = touches == before && rating.due && shell.restsInLibrary && !model.player.loading && !model.player.troubled &&
                    model.core.crashes.report == null && !model.core.updates.noticeShown && lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
                    // (Not under the notification shade, a menu, or beside another app being used.)
                    hasWindowFocus()
                delay(RATING_CALM_MS)
                if (!calm()) return@collectLatest
                val open = withTimeoutOrNull(RATING_WAIT_MS) { StoreReview.prepare(this@MainActivity) } ?: return@collectLatest rating.refused()
                if (!calm()) return@collectLatest
                // (First: the window may outlive this screen, or the process end under it.)
                rating.asked()
                android.util.Log.i(App.TAG, "rating: Google Play is asked to show its window")
                open(this@MainActivity)
            }
        } finally {
            rating.hidden()
        }
    }

    override fun onDestroy() {
        if (current?.get() === this) current = null
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        lifecycleScope.launch {
            (application as App).awaitStart()
            applyDebugExtras(intent)
        }
    }

    /** The shared Music folder (and folder.jpg covers) needs the media permissions; the media
     *  notification needs the notification one on Android 13+. Only those the manifest declares:
     *  the Google Play build goes without the images one (src/play/AndroidManifest.xml). */
    private fun requestAccess() {
        val wanted = if (Build.VERSION.SDK_INT >= 33) {
            listOf(Manifest.permission.READ_MEDIA_AUDIO, Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.POST_NOTIFICATIONS)
        } else {
            listOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
        val declared = declaredPermissions()
        val missing = wanted.filter { (declared == null || it in declared) && checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isNotEmpty()) requestPermissions(missing.toTypedArray(), REQUEST_STORAGE)
    }

    /** The permissions this build's manifest asks for; null if the system won't say. */
    private fun declaredPermissions(): Set<String>? = runCatching {
        val info = if (Build.VERSION.SDK_INT >= 33) {
            packageManager.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(PackageManager.GET_PERMISSIONS.toLong()))
        } else {
            @Suppress("DEPRECATION")
            packageManager.getPackageInfo(packageName, PackageManager.GET_PERMISSIONS)
        }
        info.requestedPermissions?.toSet().orEmpty()
    }.getOrNull()

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_FOLDER) return
        val uri = if (resultCode == RESULT_OK) data?.data else null
        if (uri != null) {
            // Kept across restarts (HiddenSheets reads the folder's CUE sheets through it).
            try {
                contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } catch (_: SecurityException) {
            }
        }
        folderPicked(uri?.toString())
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_STORAGE) return
        val storage = setOf(Manifest.permission.READ_MEDIA_AUDIO, Manifest.permission.READ_EXTERNAL_STORAGE)
        val granted = permissions.indices.any { permissions[it] in storage && grantResults[it] == PackageManager.PERMISSION_GRANTED }
        if (granted) {
            try {
                nativeStorageGranted()
            } catch (_: UnsatisfiedLinkError) {
            }
        }
    }

    /** The equalizer's debug extras (see [applyDebugExtras]). */
    private fun applyEqExtras(x: Bundle) {
        val eq = model.shell.eq
        val player = model.player
        val tags = resources.configuration.locales.let { l -> (0 until l.size()).map { l[it].toLanguageTag() } }
        val words = Strings(resolveLocale(model.settings.string("language", "auto"), tags), model.dictionaries)
        // (Each waits for the EQ state, which comes a moment after a cold start.)
        fun withEq(block: suspend () -> Unit) = lifecycleScope.launch {
            withTimeoutOrNull(10_000) { snapshotFlow { player.eqState }.filterNotNull().first() }
            block()
        }
        x.getString("eqTemplate")?.let { key ->
            dev.local.hifi.core.TEMPLATES.find { it.first == key }?.let { (k, make) -> withEq { eq.create(make(eq.freshName(words.t("eq.tpl.$k")))) } }
        }
        x.getString("eqPreset")?.let { q ->
            withEq {
                val p = player.eqState?.presets?.let { l -> l.find { it.id == q } ?: l.find { it.name.contains(q, ignoreCase = true) } }
                p?.let { eq.choose(it.id) }
            }
        }
        if (x.getString("eqOff") == "true") withEq { if (eq.heard) eq.toggleOn() }
        x.getString("eqEdit")?.let { patch ->
            withEq {
                delay(600)
                eq.follow()
                val d = eq.draft ?: return@withEq
                runCatching {
                    val json = PlayerApi.json
                    val merged = json.encodeToJsonElement(dev.local.hifi.core.EqPreset.serializer(), d).jsonObject + json.parseToJsonElement(patch).jsonObject
                    eq.edit(json.decodeFromJsonElement(dev.local.hifi.core.EqPreset.serializer(), JsonObject(merged)), true)
                }
            }
        }
        x.getString("eqBand")?.toIntOrNull()?.let { eq.selectedBand = it.takeIf { i -> i >= 0 } }
        x.getString("eqRange")?.toIntOrNull()?.takeIf { it in dev.local.hifi.core.EQ_RANGES }?.let { eq.range = it }
        x.getString("eqCompare")?.let { want -> withEq { if ((player.eqState?.bypass == true) != (want == "true")) eq.toggleCompare() } }
        x.getString("eqPick")?.let { eq.picking = if (it == "-") null else if (it == "_") "" else it }
        x.getString("eqPaste")?.let { text ->
            eq.pasting = text != "-"
            if (text != "-") eq.pasteText = text.replace(" | ", "\n")
        }
        x.getString("eqPasteName")?.let { eq.pasteName = it }
        x.getString("eqHint")?.let { eq.hintForced = it.takeIf { m -> m != "-" } }
    }

    /** The quality report, the blind test, the update and crash notices (see [applyDebugExtras]). */
    private fun applyLaterExtras(x: Bundle) {
        val core = model.core
        x.getString("quality")?.let { q ->
            if (q == "-") core.checks.shown = null
            else lifecycleScope.launch {
                val tr = withTimeoutOrNull(10_000) {
                    snapshotFlow {
                        val album = model.shell.library.album?.let { id -> core.library.albums.find { it.id == id } }
                        album?.let { a -> core.library.tracksOf(a).find { it.title.contains(q, ignoreCase = true) && it.path in core.checks.quality } }
                    }.filterNotNull().first()
                }
                core.checks.shown = tr
            }
        }
        x.getString("abx")?.let { k ->
            if (k == "-") model.shell.abx.close()
            else lifecycleScope.launch {
                val now = withTimeoutOrNull(10_000) { snapshotFlow { model.player.now }.filterNotNull().first() } ?: return@launch
                val kind = if (k == "filters") dev.local.hifi.core.AbxRequest.Kind.Filters else dev.local.hifi.core.AbxRequest.Kind.Processing
                model.shell.abx.start(dev.local.hifi.core.AbxRequest(kind, now.path, now.title))
            }
        }
        x.getString("abxTrials")?.toIntOrNull()?.let { n ->
            lifecycleScope.launch {
                withTimeoutOrNull(30_000) { snapshotFlow { model.shell.abx.view.ready }.first { it } }
                model.shell.abx.setTrials(n)
            }
        }
        x.getString("update")?.let { core.updates.pretend(it) }
        val streaming = model.shell.streaming
        x.getString("streamService")?.let { streaming.pickService(it) }
        x.getString("streamTab")?.let { streaming.pickTab(it) }
        x.getString("streamQuery")?.let { q ->
            streaming.query = q
            streaming.search()
        }
        x.getString("signInTest")?.let { v ->
            streaming.pretendLogin(if (v == "-") null else dev.local.hifi.ui.streaming.LoginPage(SIGN_IN_TEST_PAGE, SIGN_IN_TEST_REDIRECT))
        }
        if (x.getString("crashReload") == "true") core.crashes.load()
        when (x.getString("recomp")) {
            "reset" -> dev.local.hifi.ui.components.Recompositions.reset()
            "dump" -> android.util.Log.i(App.TAG, "recompositions: ${dev.local.hifi.ui.components.Recompositions.dump()}")
        }
        x.getString("importFail")?.toIntOrNull()?.let { n ->
            val note = java.io.File(filesDir, App.FORCE_IMPORT_FAILURE_FILE)
            if (n > 0) note.writeText(n.toString()) else note.delete()
        }
    }

    private val SIGN_IN_TEST_REDIRECT = "https://redirect.invalid/signed-in"

    /** The sign-in screen's test page (`signInTest`): shows a line, then sends itself on to the
     *  made-up redirect (a host that can't exist, so nothing leaves the phone). */
    private val SIGN_IN_TEST_PAGE = "data:text/html;charset=utf-8," + android.net.Uri.encode(
        "<!doctype html><meta name=viewport content='width=device-width'><body style='font:18px sans-serif;padding:24px'>" +
            "<h2>Sign-in test page</h2><p>Going on to the redirect in two seconds…</p>" +
            "<script>setTimeout(function(){location.href='$SIGN_IN_TEST_REDIRECT?code=test123'},2000)</script>",
    )
    private val debugExtras get() = BuildConfig.DEBUG || BuildConfig.BUILD_TYPE == "benchmark"

    /**
     * Debug and benchmark builds only: put the app in a given state from the command line, so the screens can be
     * looked at without touching the phone (`update`, the pretend update, is the debug build's
     * alone: Updates.pretend keeps it out of anything minified like a release). For example
     * `adb shell am start -n dev.local.hifi.native/dev.local.hifi.MainActivity --es look glass --es face signal`
     * (the website flavor's; the Play and 4PDA flavors' are app.bitspring.player.native).
     * Extras: backend (fake: the stand-in engine, at a cold start only), look (material|glass),
     * language (auto|en|ru|ar|…), tab (player|library|streaming|network|eq|queue), face (cover|signal|lyrics),
     * signal (bitperfect|processed|lossy|none|empty: the stand-in only), fakeDac (the stand-in's DAC
     * name, e.g. "USB-Audio - FiiO Q7"; shown from the next `signal`), settings (true|false),
     * sheet (output|enhancers|sleep|none), sleep (minutes|track|off: the sleep timer), blur (true|false: the no-blur fallback's fill), paneBlur (true|false:
     * the glass panes' blur on or left out entirely, nothing in its place, to measure its cost),
     * blurScale (0 < s <= 1: the resolution the panes blur the backdrop at, 1 = full; the build's
     * own is PANE_BLUR_INPUT_SCALE), glassShadows (true|false: the glass panes' and keys' shadows, for
     * measuring their cost), seek (seconds), paused (true|false),
     * orientation (landscape|portrait|auto: the app's own request, the phone's rotation setting is left alone),
     * album (an album's id, or part of its title or artist: its page opens), playAlbum (the same: it plays,
     * from track number `--ei track n`, 0-based), play (a file's path: the queue is that file),
     * output (an output's uid or part of its name), exclusive (true|false: "Bit-perfect for USB DACs"),
     * usbAccess (denied|granted|real: what the screens take Android's answer about a USB DAC to be).
     * The library: libView (albums|artists|tracks|genres|playlists), libQuery (the search), libArtist /
     * libGenre (the index's chip, "" for all), albumSort (artist|title|year|added), trackSort (number|
     * title|artist|…|fav) with trackAsc (true|false), hiResOnly / favOnly (true|false), folders
     * (true|false: the Folders sheet), pick (an album, as for `album`: the playlist picker opens with
     * its first track, or with all of it for `--es pickAll true`), toast (a line to show), goto
     * (album|artist: the playing track's, as the player's links do).
     * Playlists (with libView playlists): playlist (a playlist's id or part of its name: its page
     * opens; "-" back to the list), plEdit (true|false: the page's edit mode), paste (text, its lines
     * apart by " | ": the paste form, filled) with pasteName, smart (new, or a playlist as for `playlist`: the smart playlist editor), and
     * lyricsOnline (true|false: Settings' "Find lyrics online"), volumeSkip (true|false: Settings'
     * "Skip tracks with volume keys"), playOnPlug (true|false: Settings' "Play when headphones
     * are connected").
     * Processing and playback settings: dsp (a JSON object of DspSettings fields, put over the
     * picked output's, e.g. `{"upsampleKhz":192,"upsampleFilter":"minimum"}`; with dspReset true
     * over the defaults), stepped (the panel's step-down notices without a step:
     * `filter:<linear|minimum|apodizing|standard>:<taps>`, `dsd:<rate|order|off>:<64|128|256|->:<5|7|->`,
     * `none`), fades / ratings / dop (true|false), nativeRate (off|auto|always: the built-in output's
     * native-rate choice, for every output), bitPerfect (true|false: Bit-perfect mode for the
     * picked output, without the question older Android asks first), crossfade (seconds, 0 = off), test (true: the
     * channel test, as the output sheet starts it).
     * The equalizer (with tab eq): eqTemplate (a template's key, e.g. headphone: a new preset from it,
     * playing on the picked output), eqPreset (a preset's id or part of its name: picked, so it plays
     * there), eqOff (true: the output's EQ off), eqEdit (a JSON object of EqPreset fields put over
     * the preset shown, written as an edit, e.g. `{"autoPreamp":false,"preamp":0}`), eqBand (the
     * selected band's index, -1 none), eqRange (6|12|24), eqCompare (true|false), eqPick (the
     * headphone picker, with that typed in, "_" for nothing; "-" closes it), eqPaste (text, lines apart by " | ":
     * the paste sheet, filled; "-" closes it) with eqPasteName, eqHint (a model: the headphone hint
     * as if the engine had found it; "-" takes it away).
     * The rest: quality (a track's title or part of it, on the open album page: its quality report
     * opens, if it was checked; "-" closes it), abx (processing|filters: the blind test of what
     * plays, as the Enhancers sheet starts it; "-" closes it), abxTrials (8|12|16|24), update
     * (ok|notAllowed|failed: a pretend update to install, with a pretend download that ends as
     * that; "-" takes it away: the real installer is never called), crashReload (true: the
     * crash report read again, after one was planted in the app's folder), importFail (n: the
     * next n starts' reads of the old web UI's settings time out, as on a slow phone; 0 clears it),
     * recomp (reset|dump: the debug build's counts of the player's compositions, dump to logcat).
     * Streaming (with tab streaming): streamService (qobuz|tidal), streamTab (search|favorites|
     * playlists), streamQuery (typed in the search and searched), signInTest (true: the sign-in
     * screen opens at a local test page that sends itself on to a made-up redirect address, as if
     * the core had asked; nothing is signed in to: logcat says when the redirect is caught; "-"
     * closes the screen).
     */
    private fun applyDebugExtras(intent: Intent?) {
        if (!debugExtras || intent == null) return
        val x = intent.extras ?: return
        val settings = model.settings
        val player = model.player
        x.getString("look")?.let { settings.putString("look", it) }
        x.getString("language")?.let { settings.putString("language", it) }
        x.getString("face")?.let { f -> Face.entries.find { it.id == f }?.let(settings::pickFace) }
        model.fake?.let { fake ->
            x.getString("fakeDac")?.let { fake.dacName = it }
            x.getString("signal")?.let { s ->
                fake.demo(s)
                if (s == "empty") player.adoptQueue(emptyList(), -1)
                else player.adoptQueue(fake.sampleQueue, if (s == "processed") 1 else if (s == "lossy") 2 else 0)
            }
        }
        x.getString("tab")?.let { Tab.of(it)?.let(model.shell::open) }
        if (x.containsKey("settings")) model.shell.settingsOpen = x.getString("settings") == "true"
        x.getString("sheet")?.let { s -> model.shell.sheet = Sheet.entries.find { it.name.equals(s, ignoreCase = true) } }
        x.getString("sleep")?.let {
            when (it) {
                "track" -> player.sleepAfterTrack()
                "off" -> player.sleepOff()
                else -> it.toIntOrNull()?.let(player::sleepIn)
            }
        }
        x.getString("blur")?.let { blur = it == "true" && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S }
        x.getString("paneBlur")?.let { glassTuning = glassTuning.copy(paneBlur = it == "true") }
        x.getString("glassShadows")?.let { glassTuning = glassTuning.copy(shadows = it == "true") }
        x.getString("blurScale")?.toFloatOrNull()?.takeIf { it > 0f && it <= 1f }?.let { glassTuning = glassTuning.copy(inputScale = it) }
        x.getString("orientation")?.let {
            requestedOrientation = when (it) {
                "landscape" -> ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
                "portrait" -> ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                else -> ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            }
        }
        // The output, by uid or part of its name, and the "Bit-perfect for USB DACs" switch.
        x.getString("exclusive")?.let { player.pickExclusive(it == "true") }
        x.getString("usbAccess")?.let {
            model.core.usbAccessOverride = when (it) {
                "denied" -> false
                "granted" -> true
                else -> null
            }
            player.recheckUsbAccess()
        }
        x.getString("output")?.let { q ->
            lifecycleScope.launch {
                val d = withTimeoutOrNull(10_000) {
                    snapshotFlow { player.devices.find { it.uid == q } ?: player.devices.find { it.name.contains(q, ignoreCase = true) } }.filterNotNull().first()
                }
                d?.let { player.pickDevice(it.uid) }
            }
        }
        // The library's albums, by id or by a part of the title: open one, or play it from a track.
        val library = model.core.library
        fun withAlbum(query: String, use: (dev.local.hifi.core.Album) -> Unit) = lifecycleScope.launch {
            val album = withTimeoutOrNull(15_000) {
                snapshotFlow {
                    library.albums.find { it.id == query }
                        ?: library.albums.find { it.title.contains(query, ignoreCase = true) || it.artist.contains(query, ignoreCase = true) }
                }
                    .filterNotNull().first()
            }
            album?.let(use)
        }
        x.getString("album")?.let { q -> withAlbum(q) { model.shell.library.album = it.id } }
        val nav = model.shell.library
        x.getString("libView")?.let { nav.view = dev.local.hifi.core.LibView.of(it); nav.leaveAlbum() }
        x.getString("libFolder")?.let { nav.folder = it.ifEmpty { null } }
        x.getString("libQuery")?.let { nav.query = it }
        x.getString("libArtist")?.let { nav.artist = it.ifEmpty { null } }
        x.getString("libGenre")?.let { nav.genre = it.ifEmpty { null } }
        x.getString("albumSort")?.let { nav.albumSort = dev.local.hifi.core.AlbumSort.of(it) }
        x.getString("trackSort")?.let { nav.trackSort = dev.local.hifi.core.TrackSort.of(it) }
        x.getString("trackAsc")?.let { nav.trackAsc = it == "true" }
        x.getString("hiResOnly")?.let { nav.hiResOnly = it == "true" }
        x.getString("favOnly")?.let { nav.favOnly = it == "true" }
        x.getString("folders")?.let { nav.foldersOpen = it == "true" }
        x.getString("toast")?.let { model.shell.toasts.say(it) }
        x.getString("pick")?.let { q ->
            withAlbum(q) { a ->
                val tracks = library.tracksOf(a)
                if (x.getString("pickAll") == "true") model.shell.picker.open(tracks.map { it.entry() }, a.title, a.artist)
                else tracks.firstOrNull()?.let { tr -> model.shell.picker.open(listOf(tr.entry()), tr.title, tr.artist) }
            }
        }
        x.getString("goto")?.let { k ->
            lifecycleScope.launch {
                val now = withTimeoutOrNull(10_000) { snapshotFlow { player.shown }.filterNotNull().first() }
                val kind = when (k) {
                    "artist" -> dev.local.hifi.core.LibraryGoto.Kind.Artist
                    "folder" -> dev.local.hifi.core.LibraryGoto.Kind.Folder
                    "here" -> dev.local.hifi.core.LibraryGoto.Kind.Here
                    else -> dev.local.hifi.core.LibraryGoto.Kind.Album
                }
                now?.let { model.shell.goToLibrary(kind, it) }
            }
        }
        val playlists = model.shell.playlists
        x.getString("lyricsOnline")?.let { model.settings.putBool("lyricsOnline", it == "true") }
        x.getString("volumeSkip")?.let { model.settings.putBool("volumeSkip", it == "true") }
        x.getString("playOnPlug")?.let { model.settings.playOnPlug = it == "true" }
        x.getString("paste")?.let { text ->
            playlists.pasting = true
            // (" | " between lines: a shell can't pass a line break.)
            playlists.pasteText = text.replace(" | ", "\n")
        }
        x.getString("pasteName")?.let { playlists.pasteName = it }
        fun withPlaylist(query: String, use: (dev.local.hifi.core.PlaylistSummary) -> Unit) = lifecycleScope.launch {
            val p = withTimeoutOrNull(10_000) {
                snapshotFlow { playlists.lists?.let { l -> l.find { it.id == query } ?: l.find { it.name.contains(query, ignoreCase = true) } } }.filterNotNull().first()
            }
            p?.let(use)
        }
        x.getString("playlist")?.let { q ->
            if (q.isEmpty() || q == "-") playlists.leavePage()
            else withPlaylist(q) { p ->
                playlists.openPage(p.id)
                x.getString("plEdit")?.let { e -> playlists.editing = e == "true" }
            }
        }
        x.getString("smart")?.let { q ->
            if (q == "new") playlists.smartEdit = dev.local.hifi.ui.library.SmartEdit(null, "Smart playlist", null)
            else withPlaylist(q) { p ->
                lifecycleScope.launch {
                    val d = runCatching { model.core.api.playlist(p.id) }.getOrNull() ?: return@launch
                    playlists.smartEdit = dev.local.hifi.ui.library.SmartEdit(d.id, d.name, d.smart)
                }
            }
        }
        x.getString("playAlbum")?.let { q ->
            withAlbum(q) { a -> player.playPaths(library.tracksOf(a).map { it.path }, x.getInt("track", 0)) }
        }
        x.getString("play")?.let { path -> player.playPaths(listOf(path), 0) }
        x.getString("dsp")?.let { patch ->
            runCatching {
                val json = PlayerApi.json
                val base = if (x.getString("dspReset") == "true") DSP_DEFAULTS else player.dsp
                val merged = json.encodeToJsonElement(DspSettings.serializer(), base).jsonObject + json.parseToJsonElement(patch).jsonObject
                player.changeDsp(json.decodeFromJsonElement(DspSettings.serializer(), JsonObject(merged)))
            }
        }
        x.getString("stepped")?.let { st ->
            val p = st.split(":")
            fun int(i: Int) = p.getOrNull(i)?.toIntOrNull()
            when (p[0]) {
                "filter" -> player.pretendSteps(FilterStepped(p.getOrNull(1)?.takeIf { it != "standard" }, int(2)), player.dsdStepped)
                "dsd" -> player.pretendSteps(player.filterStepped, DsdStepped(int(2), int(3), p.getOrNull(1) ?: "rate"))
                else -> player.pretendSteps(null, null)
            }
        }
        x.getString("fades")?.let { player.setFades(it == "true") }
        x.getString("ratings")?.let { player.marks.ratings = it == "true" }
        x.getString("dop")?.let { player.setDop(it == "true") }
        x.getString("nativeRate")?.let { player.pickNativeRate(it) }
        x.getString("bitPerfect")?.let { player.setBitPerfectMode(it == "true") }
        x.getString("crossfade")?.toDoubleOrNull()?.let(player::setCrossfade)
        if (x.getString("test") == "true") {
            val tags = resources.configuration.locales.let { l -> (0 until l.size()).map { l[it].toLanguageTag() } }
            val words = Strings(resolveLocale(settings.string("language", "auto"), tags), model.dictionaries)
            player.channelTest(words.t("test.title"), words.t("test.subtitle"))
        }
        applyEqExtras(x)
        applyLaterExtras(x)
        x.getString("seek")?.toDoubleOrNull()?.let(player::seek)
        x.getString("paused")?.let { p ->
            lifecycleScope.launch {
                player.refresh()
                if (player.playing == (p == "true")) player.togglePause()
            }
        }
        lifecycleScope.launch { player.refresh() }
    }
}
