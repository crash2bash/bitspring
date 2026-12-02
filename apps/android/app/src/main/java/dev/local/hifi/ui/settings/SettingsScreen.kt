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
 * Settings, over the whole screen (Back closes them): the rows of the desktop's Settings.
 * Look and Language work; the others keep their state and wait for the engine.
 */
@Composable
fun SettingsScreen(settings: UiSettings, player: PlayerState, systemTags: List<String>, onClose: () -> Unit, modifier: Modifier = Modifier) {
    var page by rememberSaveable { mutableStateOf("main") }
    BackHandler { if (page == "language") page = "main" else onClose() }
    val t = LocalTokens.current
    // Full screen: solid in both looks (no backdrop to blur behind a page of text).
    Box(modifier.fillMaxSize().background(if (t.look == Look.Glass) GlassPage else t.colors.background)) {
        AnimatedContent(page, transitionSpec = { fadeIn(tween(160)) togetherWith fadeOut(tween(120)) }, label = "settingsPage") { p ->
            if (p == "language") LanguagePage(settings, systemTags, onBack = { page = "main" })
            else MainPage(settings, player, systemTags, onBack = onClose, onLanguage = { page = "language" })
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
private fun MainPage(settings: UiSettings, player: PlayerState, systemTags: List<String>, onBack: () -> Unit, onLanguage: () -> Unit) {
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
                SwitchRow(s.t("settings.fades"), s.t("settings.fadesHelp"), s.t("settings.fadesSignal"), settings.bool("fades", true), onChange = player::setFades)
                Divider()
                val crossfade = settings.double("crossfade", 0.0)
                SwitchRow(s.t("settings.crossfade"), s.t("settings.crossfadeHelp"), s.t("settings.crossfadeSignal"), crossfade > 0) {
                    player.setCrossfade(if (it) 4.0 else 0.0)
                }
            }
            Group(s.t("settings.appearance")) {
                val current = if (pref == "auto") s.t("settings.system", "name" to system.name) else LOCALES.find { it.code == pref }?.name ?: pref
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 64.dp).clickable(role = Role.Button, onClick = onLanguage).padding(horizontal = 16.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(s.t("settings.language"), style = Type.bodyLarge, color = c.on, modifier = Modifier.weight(1f))
                    Text(current, style = Type.body, color = c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 12.dp).widthIn(max = 180.dp))
                    Ic(R.drawable.ic_chevron_right, c.mist, Modifier.padding(start = 4.dp), size = 20.dp)
                }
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
            Group(s.t("settings.about")) {
                Column(Modifier.fillMaxWidth().padding(16.dp)) {
                    Text("BitSpring ${BuildConfig.VERSION_NAME}", style = Type.bodyLarge, color = c.on)
                    Text("bitspring.app", style = Type.body, color = c.mist, modifier = Modifier.padding(top = 2.dp))
                }
            }
        }
    }
}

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
