package dev.local.hifi.ui.shell

import android.content.res.Configuration
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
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
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import dev.chrisbanes.haze.hazeSource
import dev.chrisbanes.haze.rememberHazeState
import dev.local.hifi.core.Labels
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.PlayerState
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
import dev.local.hifi.ui.eq.EqualizerScreen
import dev.local.hifi.ui.eq.EqualizerState
import dev.local.hifi.ui.eq.HeadphonePickerSheet
import dev.local.hifi.ui.eq.PasteSheet
import androidx.compose.runtime.LaunchedEffect
import dev.local.hifi.core.LibraryGoto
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
import dev.local.hifi.ui.screens.StreamingScreen
import dev.local.hifi.ui.settings.SettingsScreen
import dev.local.hifi.ui.theme.BitSpringTheme
import dev.local.hifi.ui.theme.LocalGlassBlur
import dev.local.hifi.ui.theme.LocalHazeState
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look

/** Where the app is: the open tab, the settings over it, a sheet. */
class ShellState(private val settings: UiSettings, api: PlayerApi, scope: CoroutineScope, labels: Labels, player: PlayerState) {
    var tab by mutableStateOf(Tab.of(settings.string("screen", Tab.Player.id))?.takeIf { it != Tab.Streaming } ?: Tab.Player)
        private set
    var settingsOpen by mutableStateOf(false)
    var sheet by mutableStateOf<Sheet?>(null)
    val events = TabEvents()
    val library = LibraryNav(settings)
    val picker = PlaylistPickerState()
    val playlists = PlaylistsState(api, scope, labels)
    val toasts = Toasts()
    val eq = EqualizerState(api, player, settings, scope)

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

    /** The playing track's album or artist in the library (the player's cover and names, the mini player's). */
    fun goToLibrary(kind: LibraryGoto.Kind, now: NowPlaying) {
        library.requestGoto(kind, now.path, now.artist, now.album)
        settingsOpen = false
        show(Tab.Library)
    }
}

/**
 * The app around the screens: the look and the language, the backdrop in the glass look,
 * the header, the open tab, the mini player and the tabs, the settings and the sheets.
 */
@Composable
fun AppShell(player: PlayerState, library: LibraryState, settings: UiSettings, shell: ShellState, dictionaries: Dictionaries, updates: Updates, streaming: Boolean = false) {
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
            Box(Modifier.fillMaxSize().background(tokens.colors.background)) {
                val cover = remember(player.now, library.albumOfPath) { nowCoverModel(player.now, library.albumOfPath) }
                if (look == Look.Glass) {
                    Backdrop(cover, player.signal, Modifier.hazeSource(haze))
                }
                CompositionLocalProvider(LocalHazeState provides if (look == Look.Glass) haze else null, LocalTabEvents provides shell.events, LocalNowCover provides cover) {
                    Crossfade(shell.settingsOpen, animationSpec = tween(180), label = "settings") { open ->
                        if (open) SettingsScreen(settings, player, updates, systemTags, onClose = { shell.settingsOpen = false })
                        else Main(player, library, settings, shell, streaming)
                    }
                    PlaylistPickerSheet(shell.picker, library.api, shell.toasts)
                    SmartEditorSheet(shell.playlists, player.marks)
                    if (shell.sheet == Sheet.Output) {
                        AppSheet(onDismiss = { shell.sheet = null }) {
                            OutputSheetContent(player) { shell.sheet = null }
                        }
                    }
                    // The equalizer's sheets, over any tab (the headphone hint opens the picker).
                    HeadphonePickerSheet(shell.eq)
                    PasteSheet(shell.eq)
                    // Over the whole screen: the processing is a long read on a phone.
                    EnhancersSheet(
                        shell.sheet == Sheet.Enhancers,
                        player,
                        onClose = { shell.sheet = null },
                        onOpenEq = {
                            shell.settingsOpen = false
                            shell.open(Tab.Equalizer)
                        },
                    )
                }
            }
        }
    }
}

@Composable
private fun Main(player: PlayerState, library: LibraryState, settings: UiSettings, shell: ShellState, streaming: Boolean) {
    val landscape = LocalConfiguration.current.orientation == Configuration.ORIENTATION_LANDSCAPE
    val tabs = Tab.entries.filter { it != Tab.Streaming || streaming }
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
            enhancers = player.dsp to player.eqName,
            onDevice = { shell.sheet = Sheet.Output },
            onEnhancers = { shell.sheet = Sheet.Enhancers },
            onSettings = { shell.settingsOpen = true },
            modifier = Modifier.padding(horizontal = 16.dp),
        )
    }
    val goTo = { kind: LibraryGoto.Kind -> player.now?.let { shell.goToLibrary(kind, it) } ?: Unit }
    val content = @Composable { m: Modifier ->
        Box(m) {
            when (shell.tab) {
                Tab.Player -> PlayerScreen(player, settings, landscape, onGoto = goTo)
                Tab.Library -> LibraryScreen(library, player, shell.library, shell.picker, shell.playlists, shell.toasts)
                Tab.Streaming -> StreamingScreen()
                Tab.Equalizer -> EqualizerScreen(shell.eq, player, landscape)
                Tab.Queue -> QueueScreen(player, shell.picker)
            }
            // The crash and update notices and the headphone hint, one at a time.
            NoticeHost(
                shell.eq,
                onPickHeadphones = { model ->
                    shell.eq.pickFromHint(model)
                    shell.open(Tab.Equalizer)
                },
                modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 12.dp),
            )
            // What a swipe or the playlist picker just did: a short line above the player bar.
            ToastHost(shell.toasts, Modifier.align(Alignment.BottomCenter).padding(bottom = 12.dp))
        }
    }
    val mini = @Composable {
        AnimatedVisibility(shell.tab != Tab.Player && player.now != null, enter = fadeIn(), exit = fadeOut()) {
            MiniPlayer(player, onOpen = { shell.open(Tab.Player) }, onGoto = goTo, Modifier.padding(start = 12.dp, end = 12.dp, bottom = 8.dp))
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
