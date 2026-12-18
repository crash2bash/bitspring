package dev.local.hifi.ui.settings

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.Color
import dev.local.hifi.BuildConfig
import dev.local.hifi.R
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.UiSettings
import dev.local.hifi.core.Updates
import dev.local.hifi.core.errorText
import dev.local.hifi.core.libTabs
import dev.local.hifi.core.libraryTabs
import dev.local.hifi.core.moved
import dev.local.hifi.core.withShown
import dev.local.hifi.ui.library.MoveKey
import dev.local.hifi.core.playOnPlug
import dev.local.hifi.core.volumeSkip
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.library.PillButton
import androidx.compose.ui.platform.LocalUriHandler
import dev.local.hifi.i18n.LOCALES
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.UiLocale
import dev.local.hifi.i18n.pickLocale
import dev.local.hifi.ui.components.Dot
import dev.local.hifi.ui.player.lyricsOnline
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.Segment
import dev.local.hifi.ui.components.SegmentedRow
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Palette
import dev.local.hifi.ui.theme.Type
import kotlinx.serialization.json.JsonPrimitive

/**
 * Settings, over the whole screen (Back closes them): the phone's rows of Settings.svelte (the
 * phone remote is the desktop's: not here). Each switch says what it leaves alone where it
 * touches playback.
 */
@Composable
fun SettingsScreen(settings: UiSettings, player: PlayerState, updates: Updates, systemTags: List<String>, onClose: () -> Unit, modifier: Modifier = Modifier) {
    var page by rememberSaveable { mutableStateOf("main") }
    BackHandler { if (page != "main") page = "main" else onClose() }
    val t = LocalTokens.current
    // Full screen: solid in both looks (no backdrop to blur behind a page of text).
    Box(modifier.fillMaxSize().background(if (t.look == Look.Glass) GlassPage else t.colors.background)) {
        AnimatedContent(page, transitionSpec = { fadeIn(tween(160)) togetherWith fadeOut(tween(120)) }, label = "settingsPage") { p ->
            when (p) {
                "language" -> LanguagePage(settings, systemTags, onBack = { page = "main" })
                "tabs" -> TabsPage(settings, onBack = { page = "main" })
                else -> MainPage(settings, player, updates, systemTags, onBack = onClose, onLanguage = { page = "language" }, onTabs = { page = "tabs" })
            }
        }
    }
}

/** The glass look's settings page: solid, a shade of its backdrop. */
private val GlassPage = Color(0xFF0B121C)

@Composable
private fun TopBar(title: String, onBack: () -> Unit) {
    val c = LocalTokens.current.colors
    val s = LocalStrings.current
    Row(Modifier.fillMaxWidth().height(64.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button, onClick = onBack),
            contentAlignment = Alignment.Center,
        ) { Ic(R.drawable.ic_arrow_back, c.on, label = s.t("lib.back")) }
        Text(title, style = Type.heading, color = c.on, modifier = Modifier.padding(start = 8.dp))
    }
}

@Composable
private fun MainPage(settings: UiSettings, player: PlayerState, updates: Updates, systemTags: List<String>, onBack: () -> Unit, onLanguage: () -> Unit, onTabs: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val look = Look.of(settings.string("look", Look.Material.id))
    val pref = settings.string("language", "auto")
    val system = pickLocale(systemTags)
    Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))) {
        TopBar(s.t("settings.label"), onBack)
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                .windowInsetsPadding(WindowInsets.navigationBars)
                .padding(start = 16.dp, end = 16.dp, bottom = 32.dp)
                .widthIn(max = 720.dp),
        ) {
            Group(s.t("settings.playback")) {
                SwitchRow(s.t("settings.fades"), s.t("settings.fadesHelp"), s.t("settings.fadesSignal"), player.fadesOn, onChange = player::setFades)
                Divider()
                Crossfade(player)
                Divider()
                SwitchRow(s.t("settings.volumeSkip"), s.t("settings.volumeSkipHelp"), null, settings.volumeSkip) { settings.volumeSkip = it }
                Divider()
                SwitchRow(s.t("settings.folderPlayOn"), s.t("settings.folderPlayOnHelp"), null, player.folderPlayOn, onChange = player::switchFolderPlayOn)
                Divider()
                SwitchRow(s.t("settings.playOnPlug"), s.t("settings.playOnPlugHelp"), null, settings.playOnPlug) { settings.playOnPlug = it }
            }
            Group(s.t("settings.appearance")) {
                val current = if (pref == "auto") s.t("settings.system", "name" to system.name) else LOCALES.find { it.code == pref }?.name ?: pref
                PageRow(s.t("settings.language"), current, onLanguage)
                Divider()
                PageRow(s.t("settings.libTabs"), settings.libraryTabs.filter { it.shown }.joinToString(", ") { s.t("lib.${it.view.id}") }, onTabs)
                Divider()
                Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp)) {
                    Text(s.t("settings.look"), style = Type.bodyLarge, color = c.on, modifier = Modifier.padding(bottom = 10.dp))
                    SegmentedRow(
                        segments = listOf(Segment(Look.Material, s.t("settings.lookMaterial")), Segment(Look.Glass, s.t("settings.lookGlass"))),
                        selected = look,
                        onSelect = { settings.putString("look", it.id) },
                        modifier = Modifier.fillMaxWidth(),
                        height = 44.dp,
                    )
                }
                Divider()
                SwitchRow(s.t("settings.ratings"), s.t("settings.ratingsHelp"), null, player.marks.ratings) { player.marks.ratings = it }
            }
            Group(s.t("settings.network")) {
                SwitchRow(s.t("lyrics.setting"), s.t("lyrics.settingHelp"), null, settings.lyricsOnline) { settings.lyricsOnline = it }
            }
            Group(s.t("settings.backup")) { BackupRows(player) }
            Group(s.t("settings.about")) { About(updates) }
        }
    }
}

/** A row that opens a page of its own, with what is set there now. */
@Composable
private fun PageRow(label: String, value: String, onClick: () -> Unit) {
    val c = LocalTokens.current.colors
    Row(
        Modifier.fillMaxWidth().heightIn(min = 64.dp).clickable(role = Role.Button, onClick = onClick).padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, style = Type.bodyLarge, color = c.on, modifier = Modifier.weight(1f))
        Text(value, style = Type.body, color = c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 12.dp).widthIn(max = 180.dp))
        Ic(R.drawable.ic_chevron_right, c.mist, Modifier.padding(start = 4.dp), size = 20.dp)
    }
}

/**
 * The library's tabs: each shown or hidden, and moved up or down the row's order (the row reads
 * left to right as this list reads down). The last one shown can't be hidden. A section hidden
 * is still reached from elsewhere (an album's artist, "Show in folder"): its tab shows while it
 * is open.
 */
@Composable
private fun TabsPage(settings: UiSettings, onBack: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val tabs = settings.libraryTabs
    val lastShown = tabs.count { it.shown } <= 1
    Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))) {
        TopBar(s.t("settings.libTabs"), onBack)
        LazyColumn(contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 32.dp), modifier = Modifier.windowInsetsPadding(WindowInsets.navigationBars).widthIn(max = 720.dp)) {
            item { Text(s.t("settings.libTabsHelp"), style = Type.body, color = c.mist, modifier = Modifier.padding(start = 8.dp, end = 8.dp, bottom = 12.dp)) }
            itemsIndexed(tabs, key = { _, t -> t.view.id }) { i, tab ->
                val name = s.t("lib.${tab.view.id}")
                Row(
                    Modifier.animateItem().fillMaxWidth().heightIn(min = 56.dp).clip(RoundedCornerShape(16.dp))
                        .toggleable(tab.shown, enabled = !(tab.shown && lastShown), role = Role.Switch) { settings.libraryTabs = withShown(tabs, tab.view, it) }
                        .padding(start = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Switch(
                        checked = tab.shown,
                        onCheckedChange = null,
                        enabled = !(tab.shown && lastShown),
                        colors = SwitchDefaults.colors(
                            checkedThumbColor = c.onMark,
                            checkedTrackColor = c.mark,
                            checkedBorderColor = c.mark,
                            uncheckedThumbColor = c.mist,
                            uncheckedTrackColor = c.control,
                            uncheckedBorderColor = c.outline,
                        ),
                    )
                    Text(name, style = Type.bodyLarge, color = if (tab.shown) c.on else c.mist, modifier = Modifier.weight(1f).padding(start = 16.dp))
                    MoveKey(R.drawable.ic_move_up, s.t("settings.libTabUp", "name" to name), enabled = i > 0) { settings.libraryTabs = moved(tabs, tab.view, -1) }
                    MoveKey(R.drawable.ic_move_down, s.t("settings.libTabDown", "name" to name), enabled = i < tabs.lastIndex) { settings.libraryTabs = moved(tabs, tab.view, 1) }
                }
            }
            item {
                val default = libTabs(emptyList())
                Box(Modifier.fillMaxWidth().padding(top = 16.dp), contentAlignment = Alignment.CenterStart) {
                    PillButton(s.t("settings.libTabsReset"), primary = false, enabled = tabs != default) { settings.libraryTabs = default }
                }
            }
        }
    }
}

/** The lengths offered (the backend takes anything else to the nearest of them). */
private val CROSSFADES = listOf(2.0, 4.0, 6.0, 8.0, 12.0)

/** The crossfade switch, and its length while it is on. The switch brings back the length last
 *  picked (6 s the first time). */
@Composable
private fun Crossfade(player: PlayerState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val crossfade = player.crossfadeSecs
    var length by rememberSaveable { mutableStateOf(if (crossfade in CROSSFADES) crossfade else 6.0) }
    SwitchRow(s.t("settings.crossfade"), s.t("settings.crossfadeHelp"), s.t("settings.crossfadeSignal"), crossfade > 0) {
        player.setCrossfade(if (it) length else 0.0)
    }
    if (crossfade > 0) {
        Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 16.dp)) {
            Text(s.t("settings.crossfadeLength"), style = Type.label, color = c.on, modifier = Modifier.padding(bottom = 10.dp))
            SegmentedRow(
                segments = CROSSFADES.map { Segment(it, s.t("settings.crossfadeSecs", "n" to s.num(it))) },
                selected = crossfade,
                onSelect = {
                    length = it
                    player.setCrossfade(it)
                },
                modifier = Modifier.fillMaxWidth(),
                height = 44.dp,
            )
        }
    }
}

/**
 * The version, and for the builds that update themselves (`update_check` says `enabled`) what the
 * last check found and a way to check now, or back to the update notice put away with "Later";
 * the website and its privacy policy open in the browser. (Installing is the update notice's.)
 */
@Composable
private fun About(updates: Updates) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val uri = LocalUriHandler.current
    Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.Top) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text("BitSpring ${updates.current.ifEmpty { BuildConfig.VERSION_NAME }}", style = Type.bodyLarge, color = c.on)
            if (updates.enabled) {
                val update = updates.update
                when {
                    update != null -> Text(s.t("upd.available", "version" to update.version), style = Type.body, color = c.on, modifier = Modifier.padding(top = 4.dp))
                    updates.upToDate -> Text(s.t("upd.upToDate"), style = Type.body, color = c.mist, modifier = Modifier.padding(top = 4.dp))
                }
                val error = updates.error
                if (error != null && update == null) Text(s.errorText(error), style = Type.body, color = c.alarm, modifier = Modifier.padding(top = 4.dp))
            }
            // The privacy policy beside the site (Google Play asks for a link to it inside the app),
            // under it where a long translation leaves no room.
            FlowRow(Modifier.padding(top = 2.dp)) {
                QuietLink("bitspring.app", { runCatching { uri.openUri(SITE) } })
                QuietLink(s.t("about.privacy"), { runCatching { uri.openUri("$SITE/privacy/") } }, Modifier.padding(start = 8.dp))
            }
        }
        if (updates.enabled) {
            val update = updates.update
            when {
                // "Later" put the notice away: the way back to it.
                update != null && updates.dismissed == update.version -> PillButton(s.t("upd.show"), primary = false) { updates.dismissed = null }
                update == null -> PillButton(s.t(if (updates.checking) "upd.checking" else "upd.check"), primary = false, enabled = !updates.checking) { updates.check(manual = true) }
            }
        }
    }
}

private const val SITE = "https://bitspring.app"

/** A group of rows under its name, on one panel. */
@Composable
private fun Group(title: String, content: @Composable ColumnScope.() -> Unit) {
    val t = LocalTokens.current
    val fill = if (t.look == Look.Glass) Color.White.copy(alpha = 0.06f) else t.colors.panel
    Text(title, style = Type.section, color = t.colors.mist, modifier = Modifier.padding(start = 8.dp, top = 20.dp, bottom = 8.dp))
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(fill), content = content)
}

@Composable
private fun Divider() = HorizontalDivider(Modifier.padding(horizontal = 16.dp), thickness = 1.dp, color = LocalTokens.current.colors.outline.copy(alpha = 0.5f))

/**
 * A switch with what it does; [signal] says what it leaves alone, by the brass lamp that marks
 * an untouched signal everywhere in the app.
 */
@Composable
fun SwitchRow(label: String, help: String?, signal: String?, checked: Boolean, padded: Boolean = true, onChange: (Boolean) -> Unit) {
    val c = LocalTokens.current.colors
    Row(
        Modifier.fillMaxWidth().toggleable(checked, role = Role.Switch, onValueChange = onChange).padding(horizontal = if (padded) 16.dp else 0.dp, vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(end = 16.dp)) {
            Text(label, style = Type.bodyLarge, color = c.on)
            if (help != null) Text(help, style = Type.body, color = c.mist, modifier = Modifier.padding(top = 4.dp))
            if (signal != null) Row(Modifier.padding(top = 6.dp)) {
                Dot(Palette.Brass, Modifier.padding(top = 6.dp))
                Text(signal, style = Type.small, color = c.mist, modifier = Modifier.padding(start = 8.dp))
            }
        }
        Switch(
            checked = checked,
            onCheckedChange = null,
            colors = SwitchDefaults.colors(
                checkedThumbColor = c.onMark,
                checkedTrackColor = c.mark,
                checkedBorderColor = c.mark,
                uncheckedThumbColor = c.mist,
                uncheckedTrackColor = c.control,
                uncheckedBorderColor = c.outline,
            ),
        )
    }
}

/** The languages, each in its own words; "System" follows the phone's. */
@Composable
private fun LanguagePage(settings: UiSettings, systemTags: List<String>, onBack: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val pref = settings.string("language", "auto")
    val system = pickLocale(systemTags)
    Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))) {
        TopBar(s.t("settings.language"), onBack)
        val rows: List<Pair<String, UiLocale?>> = listOf("auto" to null) + LOCALES.map { it.code to it }
        LazyColumn(contentPadding = PaddingValues(start = 8.dp, end = 8.dp, bottom = 24.dp), modifier = Modifier.windowInsetsPadding(WindowInsets.navigationBars)) {
            items(rows, key = { it.first }) { (code, locale) ->
                val on = code == pref
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 56.dp).clip(RoundedCornerShape(16.dp))
                        .selectable(on, role = Role.RadioButton) { settings.putString("language", code) }
                        .padding(horizontal = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    RadioButton(selected = on, onClick = null, colors = RadioButtonDefaults.colors(selectedColor = c.mark, unselectedColor = c.mist))
                    val name = locale?.name ?: s.t("settings.system", "name" to system.name)
                    // each name in its own direction: العربية reads right to left in an English list
                    CompositionLocalProvider(LocalLayoutDirection provides if (locale?.rtl == true) LayoutDirection.Rtl else LocalLayoutDirection.current) {
                        Text(name, style = Type.bodyLarge, color = c.on, modifier = Modifier.padding(start = 16.dp))
                    }
                    Spacer(Modifier.weight(1f))
                }
            }
        }
    }
}
