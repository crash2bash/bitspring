package dev.local.hifi.ui.shell

import androidx.compose.ui.input.nestedscroll.nestedScroll
import dev.local.hifi.ui.components.LocalMarqueeClock
import dev.local.hifi.ui.components.rememberMarqueeClock
import dev.local.hifi.ui.components.CountCompositions
import android.content.res.Configuration
import androidx.activity.compose.BackHandler
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import dev.chrisbanes.haze.hazeSource
import dev.chrisbanes.haze.rememberHazeState
import dev.local.hifi.core.AlbumChecks
import dev.local.hifi.core.CrashReports
import dev.local.hifi.ui.abx.AbxSheet
import dev.local.hifi.ui.abx.AbxState
import dev.local.hifi.core.Labels
import dev.local.hifi.ui.library.QualitySheet
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.DSP_DEFAULTS
import dev.local.hifi.ui.library.PlaylistsState
import kotlinx.coroutines.CoroutineScope
import dev.local.hifi.core.UiSettings
import dev.local.hifi.core.Updates
import dev.local.hifi.ui.enhancers.EnhancersSheet
import dev.local.hifi.i18n.Dictionaries
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.i18n.resolveLocale
import dev.local.hifi.ui.player.PlayerScreen
import dev.local.hifi.ui.player.SleepSheetContent
import dev.local.hifi.ui.eq.EqualizerScreen
import dev.local.hifi.ui.eq.EqualizerState
import dev.local.hifi.ui.eq.EqFilePicker
import dev.local.hifi.ui.eq.HeadphonePickerSheet
import dev.local.hifi.ui.eq.PasteSheet
import androidx.compose.runtime.LaunchedEffect
import dev.local.hifi.core.LibraryGoto
import dev.local.hifi.core.LibView
import dev.local.hifi.core.coverPlace
import dev.local.hifi.core.CoverPlace
import dev.local.hifi.core.NowPlaying
import dev.local.hifi.ui.components.ToastHost
import dev.local.hifi.ui.components.Toasts
import dev.local.hifi.ui.library.LibraryNav
import dev.local.hifi.ui.library.PlaylistPickerSheet
import dev.local.hifi.ui.library.SmartEditorSheet
import dev.local.hifi.ui.library.PlaylistPickerState
import androidx.compose.ui.Alignment
import dev.local.hifi.ui.library.LibraryScreen
import dev.local.hifi.ui.library.LocalNowCover
import dev.local.hifi.ui.library.nowCoverModel
import dev.local.hifi.core.LibraryState
import dev.local.hifi.ui.screens.QueueScreen
import dev.local.hifi.ui.network.NetworkScreen
import dev.local.hifi.ui.network.NetworkState
import dev.local.hifi.ui.network.SmbSheet
import dev.local.hifi.core.isNetworkPath
import dev.local.hifi.ui.streaming.SignInSheet
import dev.local.hifi.ui.streaming.StreamingScreen
import dev.local.hifi.ui.streaming.StreamingState
import dev.local.hifi.ui.settings.SettingsScreen
import dev.local.hifi.ui.theme.BitSpringTheme
import dev.local.hifi.ui.theme.LocalGlassBlur
import dev.local.hifi.ui.theme.LocalHazeState
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look

/** Where the app is: the open tab, the settings over it, a sheet. */
class ShellState(private val settings: UiSettings, api: PlayerApi, scope: CoroutineScope, labels: Labels, private val player: PlayerState) {
    // (Streaming too: if the build turns out to have no services, the library is shown instead.)
    var tab by mutableStateOf(Tab.of(settings.string("screen", Tab.Player.id)) ?: Tab.Player)
        private set
    var settingsOpen by mutableStateOf(false)
    var sheet by mutableStateOf<Sheet?>(null)
    val events = TabEvents()
    val library = LibraryNav(settings)
    val picker = PlaylistPickerState()
    val playlists = PlaylistsState(api, scope, labels)
    val toasts = Toasts()
    val eq = EqualizerState(api, player, settings, scope)
    val abx = AbxState(api, player, scope)
    val streaming = StreamingState(api, scope, settings, labels, player).also { it.refresh() }
    val network = NetworkState(api, scope, labels, player, settings)

    /**
     * The Library tab with nothing open over it and nothing being looked for: no settings, sheet,
     * form or notice, no album or playlist, no search. Where a rating may be asked for
     * (MainActivity.offerRating).
     */
    val restsInLibrary: Boolean
        get() = tab == Tab.Library && !settingsOpen && sheet == null &&
            library.album == null && library.query.isEmpty() && !library.foldersOpen && library.folderMenu == null &&
            playlists.open == null && !playlists.pasting && playlists.smartEdit == null && picker.request == null &&
            eq.picking == null && !eq.pasting && eq.hint == null &&
            abx.request == null && streaming.login == null && network.form == null

    /** The Streaming tab was open and the build has no services (the web page's `refreshStreaming`). */
    fun leaveStreaming() {
        if (tab == Tab.Streaming) show(Tab.Library)
    }

    fun open(next: Tab) {
        if (next == tab) events.reselect(next)
        else show(next)
    }

    /** To [next] without the second-tap meaning (which would back out of an album). */
    private fun show(next: Tab) {
        if (next == tab) return
        tab = next
        settings.putString("screen", next.id)
    }

    /**
     * The playing track's album, artist or folder in the library (the player's cover and names,
     * the mini player's). [LibraryGoto.Kind.Here], the cover's tap: back to where the queue was
     * started (its folder, the track list, its playlist; else its album).
     */
    fun goToLibrary(kind: LibraryGoto.Kind, now: NowPlaying) {
        settingsOpen = false
        // A track on the network isn't in the library: back to the Network tab, where it was found.
        if (kind == LibraryGoto.Kind.Here && isNetworkPath(now.path)) {
            show(Tab.Network)
            return
        }
        val goto = if (kind != LibraryGoto.Kind.Here) kind else when (val place = coverPlace(player.playedFrom, now.path)) {
            CoverPlace.Album -> LibraryGoto.Kind.Album
            CoverPlace.Folder -> LibraryGoto.Kind.Folder
            CoverPlace.Tracks -> {
                library.leaveAlbum()
                library.view = LibView.Tracks
                show(Tab.Library)
                return
            }
            is CoverPlace.Playlist -> {
                library.leaveAlbum()
                library.view = LibView.Playlists
                playlists.openPage(place.id)
                show(Tab.Library)
                return
            }
        }
        library.requestGoto(goto, now.path, now.artist, now.album)
        show(Tab.Library)
    }
}

/**
 * The app around the screens: the look and the language, the backdrop in the glass look,
 * the header, the open tab, the mini player and the tabs, the settings and the sheets.
 */
@Composable
fun AppShell(player: PlayerState, library: LibraryState, settings: UiSettings, shell: ShellState, dictionaries: Dictionaries, updates: Updates, checks: AlbumChecks, crashes: CrashReports) {
    val configuration = LocalConfiguration.current
    val systemTags = remember(configuration) {
        val list = configuration.locales
        (0 until list.size()).map { list[it].toLanguageTag() }
    }
    val locale = resolveLocale(settings.string("language", "auto"), systemTags)
    val strings = remember(locale, dictionaries) { Strings(locale, dictionaries) }
    val look = Look.of(settings.string("look", Look.Material.id))

    CompositionLocalProvider(
        LocalStrings provides strings,
        LocalLayoutDirection provides if (locale.rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
    ) {
        BitSpringTheme(look, player.signal) {
            val tokens = LocalTokens.current
            val haze = rememberHazeState(blurEnabled = LocalGlassBlur.current)
            // The running names' one clock; any scroll below holds them at their starts.
            val marquee = rememberMarqueeClock()
            Box(Modifier.fillMaxSize().background(tokens.colors.background).nestedScroll(marquee.scrollWatch)) {
                val cover = remember(player.shown, library.albumOfPath) { nowCoverModel(player.shown, library.albumOfPath) }
                if (look == Look.Glass) {
                    Backdrop(cover, player.signal, Modifier.hazeSource(haze))
                }
                CompositionLocalProvider(LocalHazeState provides if (look == Look.Glass) haze else null, LocalTabEvents provides shell.events, LocalNowCover provides cover, LocalMarqueeClock provides marquee) {
                    Crossfade(shell.settingsOpen, animationSpec = tween(180), label = "settings") { open ->
                        if (open) SettingsScreen(settings, player, updates, systemTags, onClose = { shell.settingsOpen = false })
                        else Main(player, library, settings, shell, checks, updates, crashes)
                    }
                    PlaylistPickerSheet(shell.picker, library.api, shell.toasts)
                    SmartEditorSheet(shell.playlists, player.marks)
                    if (shell.sheet == Sheet.Sleep) {
                        AppSheet(onDismiss = { shell.sheet = null }) {
                            SleepSheetContent(player, onPicked = { shell.sheet = null })
                        }
                    }
                    if (shell.sheet == Sheet.Output) {
                        AppSheet(onDismiss = { shell.sheet = null }) {
                            OutputSheetContent(player) { shell.sheet = null }
                        }
                    }
                    // The equalizer's sheets, over any tab (the headphone hint opens the picker).
                    HeadphonePickerSheet(shell.eq)
                    PasteSheet(shell.eq)
                    EqFilePicker(shell.eq)
                    // A track's quality report, from the badges of an album page.
                    QualitySheet(checks, library.dynamics)
                    // Over the whole screen: the processing is a long read on a phone.
                    EnhancersSheet(
                        shell.sheet == Sheet.Enhancers,
                        player,
                        onClose = { shell.sheet = null },
                        onOpenEq = {
                            shell.settingsOpen = false
                            shell.open(Tab.Equalizer)
                        },
                        onAbx = shell.abx::start,
                    )
                    // The blind test, over everything (the Enhancers sheet closes as it opens).
                    AbxSheet(shell.abx)
                    // A streaming service's sign-in page, when the core asks for it.
                    SignInSheet(shell.streaming)
                    // A computer's address and sign-in (the Network tab's "Add a computer", a share asking).
                    SmbSheet(shell.network)
                }
            }
        }
    }
}

@Composable
private fun Main(player: PlayerState, library: LibraryState, settings: UiSettings, shell: ShellState, checks: AlbumChecks, updates: Updates, crashes: CrashReports) {
    CountCompositions("Main")
    val landscape = LocalConfiguration.current.orientation == Configuration.ORIENTATION_LANDSCAPE
    // The Streaming tab only where the build has the services (never in store builds).
    val streaming = shell.streaming.status?.available == true
    val tabs = shownTabs(shell.streaming.status)
    LaunchedEffect(shell.streaming.status) { if (shell.streaming.status != null && !streaming) shell.leaveStreaming() }
    // Back from another tab goes to the player first, then leaves the app.
    BackHandler(enabled = shell.tab != Tab.Player) { shell.open(Tab.Player) }
    // The headphone hint asks the engine about the picked output (a Bluetooth one never set up).
    val hintDevice = shell.eq.hintDevice
    LaunchedEffect(hintDevice?.key, hintDevice?.name) { hintDevice?.let { shell.eq.askHint(it.key, it.name, it.transport) } }
    // What an EQ command did ("2 presets imported", where an export went): a toast.
    val said = shell.eq.said
    LaunchedEffect(said) {
        said?.let {
            shell.toasts.say(it.first, it.second)
            shell.eq.saidShown()
        }
    }

    val header = @Composable {
        Header(
            deviceName = player.deviceName,
            // (Bit-perfect mode passes the output's processing by: nothing is on, as it plays.)
            // (All off in Bit-perfect mode, the lossy headroom too: the engine passes it all by.)
            enhancers = if (player.bitPerfectMode) DSP_DEFAULTS.copy(headroom = false) to null else player.dsp to player.eqName,
            onDevice = { shell.sheet = Sheet.Output },
            onEnhancers = { shell.sheet = Sheet.Enhancers },
            onSettings = { shell.settingsOpen = true },
            modifier = Modifier.padding(horizontal = 16.dp),
        )
    }
    val goTo = { kind: LibraryGoto.Kind -> player.shown?.let { shell.goToLibrary(kind, it) } ?: Unit }
    val content = @Composable { m: Modifier ->
        Box(m) {
            when (shell.tab) {
                Tab.Player -> PlayerScreen(player, settings, landscape, onGoto = goTo, onOutput = { shell.sheet = Sheet.Output }, onSleep = { shell.sheet = Sheet.Sleep })
                Tab.Library -> LibraryScreen(library, player, shell.library, shell.picker, shell.playlists, shell.toasts, checks)
                Tab.Streaming -> StreamingScreen(shell.streaming, player, shell.picker)
                Tab.Network -> NetworkScreen(shell.network, player)
                Tab.Equalizer -> EqualizerScreen(shell.eq, player, landscape)
                Tab.Queue -> QueueScreen(player, shell.picker)
            }
            // The crash and update notices and the headphone hint, one at a time.
            NoticeHost(
                shell.eq,
                crashes,
                updates,
                onPickHeadphones = { model ->
                    shell.eq.pickFromHint(model)
                    shell.open(Tab.Equalizer)
                },
                modifier = Modifier.padding(bottom = 12.dp),
            )
            // What a swipe or the playlist picker just did: a short line above the player bar.
            ToastHost(shell.toasts, Modifier.align(Alignment.BottomCenter).padding(bottom = 12.dp))
        }
    }
    // The player bar takes its room, or gives it up, in the very frame its tab changes or a track
    // first loads; only the bar itself fades in. The screen above is laid out once, in its final
    // size: AnimatedVisibility kept the room for the length of the fade-out, so the Player tab
    // came up shorter and its title, seek bar and keys dropped by the bar's height a moment later.
    val mini = @Composable {
        if (shell.tab != Tab.Player && player.shown != null) {
            val shown = remember { Animatable(0f) }
            LaunchedEffect(Unit) { shown.animateTo(1f, spring(stiffness = Spring.StiffnessMediumLow)) }
            MiniPlayer(player, onOpen = { shell.open(Tab.Player) }, onGoto = goTo, Modifier.graphicsLayer { alpha = shown.value }.padding(start = 12.dp, end = 12.dp, bottom = 8.dp))
        }
    }

    if (landscape) {
        Row(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.displayCutout.union(WindowInsets.navigationBars).only(WindowInsetsSides.Horizontal))) {
            NavBar(tabs, shell.tab, player.queue.size, shell::open, rail = true)
            Column(Modifier.weight(1f).fillMaxHeight().windowInsetsPadding(WindowInsets.statusBars.union(WindowInsets.navigationBars).only(WindowInsetsSides.Vertical))) {
                header()
                content(Modifier.weight(1f).fillMaxWidth())
                mini()
            }
        }
    } else {
        Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.statusBars.union(WindowInsets.displayCutout).only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))) {
            header()
            content(Modifier.weight(1f).fillMaxWidth())
            mini()
            NavBar(tabs, shell.tab, player.queue.size, shell::open, rail = false)
        }
    }
}
