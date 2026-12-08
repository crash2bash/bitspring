package dev.local.hifi.ui.eq

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.systemGestureExclusion
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.SignalState
import dev.local.hifi.core.StoredPreset
import dev.local.hifi.core.TEMPLATES
import dev.local.hifi.core.errorText
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.aboveKeyboard
import dev.local.hifi.ui.components.ChipText
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.ToolChip
import dev.local.hifi.ui.library.PillButton
import dev.local.hifi.ui.shell.LocalTabEvents
import dev.local.hifi.ui.shell.OnTabReselected
import dev.local.hifi.ui.shell.Tab
import dev.local.hifi.ui.theme.GlassTint
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass
import dev.local.hifi.ui.theme.liveColors
import dev.local.hifi.ui.components.groupLabel

/**
 * The Equalizer tab (Equalizer.svelte, its phone layout): the presets in a row above the editor,
 * whose head binds the shown preset to the picked output, then compare and phase, the curve,
 * preamp, balance and scale, and the bands. One page that scrolls; the curve holds still under a
 * finger on a dot.
 */
@Composable
fun EqualizerScreen(state: EqualizerState, player: PlayerState, landscape: Boolean, modifier: Modifier = Modifier) {
    val list = rememberLazyListState()
    OnTabReselected(Tab.Equalizer, LocalTabEvents.current) { list.animateScrollToItem(0) }
    LaunchedEffect(Unit) { state.open() }
    // Another output picked (or the state just came in): its own preset.
    val editId = state.editId
    LaunchedEffect(editId, state.eqs != null) { state.follow() }

    // What the list is made of changes rarely; the rows read the draft themselves, so a dragged
    // band redraws the curve and its own row, not the page.
    val hasDraft by remember { derivedStateOf { state.draft != null } }
    val bandCount by remember { derivedStateOf { state.draft?.bands?.size ?: 0 } }
    val curvePoints by remember { derivedStateOf { state.draft?.curve?.size ?: 0 } }
    val empty = state.eqs?.presets?.isEmpty() == true

    LazyColumn(
        modifier.fillMaxSize().aboveKeyboard(),
        state = list,
        contentPadding = PaddingValues(bottom = 24.dp),
    ) {
        item(key = "head") { PresetsHead(state, Modifier.padding(horizontal = 16.dp)) }
        if (!empty) item(key = "presets") { PresetStrip(state) }
        if (empty) {
            item(key = "empty") { EmptyEditor(state, Modifier.padding(horizontal = 16.dp)) }
        } else if (hasDraft) {
            item(key = "editorHead") { EditorHead(state, player, Modifier.padding(horizontal = 16.dp)) }
            item(key = "modes") { Modes(state, player, Modifier.padding(horizontal = 16.dp)) }
            item(key = "curve") {
                // The back gesture is kept off the curve's whole band of the screen, its margins
                // too: a thumb reaching for a dot at 20 Hz or 20 kHz starts near the edge.
                Box(Modifier.fillMaxWidth().systemGestureExclusion()) {
                    EqCurve(
                        state,
                        dim = !state.heard || state.eqs?.bypass == true,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp).fillMaxWidth().height(if (landscape) 230.dp else 250.dp),
                    )
                }
            }
            item(key = "strip") { Strip(state, Modifier.padding(horizontal = 16.dp)) }
            if (curvePoints > 0) item(key = "layer") { CurveLayer(state, curvePoints, Modifier.padding(horizontal = 16.dp)) }
            if (bandCount == 0) item(key = "noBands") { Fine(LocalStrings.current.t("eq.noBands"), Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) }
            items(bandCount, key = { "band$it" }) { i -> BandRow(state, i, Modifier.padding(horizontal = 12.dp, vertical = 4.dp)) }
            item(key = "addBand") { AddBand(state, Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) }
            player.ir?.let { ir -> item(key = "ir") { IrRow(player, ir, Modifier.padding(horizontal = 16.dp)) } }
        }
    }
}

/** The tab's title, Import and New. */
@Composable
private fun PresetsHead(state: EqualizerState, modifier: Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    // The copy the app kept in its own folder (0.28.x, or a device with no save dialog), which
    // the picker can't reach: offered by name, apart from "Restore from backup". Looked up again
    // after a toast.
    val backup by rememberEqBackup(state.said)
    val restore = @Composable { close: () -> Unit ->
        backup?.let { f ->
            MenuItem(s.t("eq.restoreAppBackup")) {
                close()
                state.importFile({ f }, temporary = false, s)
            }
        }
    }
    Row(modifier.fillMaxWidth().padding(top = 8.dp, bottom = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(s.t("eq.title"), style = Type.heading, color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(end = 8.dp))
        MenuChip(s.t("eq.import")) { close ->
            MenuItem(s.t("eq.importHeadphones")) {
                close()
                state.picking = ""
            }
            // A preset file from anywhere the system's picker reaches.
            MenuItem(s.t("eq.importFile")) {
                close()
                state.openFile()
            }
            restore(close)
            MenuItem(s.t("eq.importPaste")) {
                close()
                state.pasting = true
            }
            MenuNote(s.t("eq.importHelp"))
        }
        MenuChip(null, icon = R.drawable.ic_add, label = s.t("eq.new"), modifier = Modifier.padding(start = 8.dp)) { close ->
            MenuTitle(s.t("eq.newFrom"))
            TEMPLATES.forEach { (key, make) ->
                MenuItem(s.t("eq.tpl.$key")) {
                    close()
                    state.create(make(state.freshName(s.t("eq.tpl.$key"))))
                }
            }
            MenuDivider()
            // On the web's phone layout the preset column's "Back up all presets" link is
            // hidden; here it is the last of the new-preset menu's neighbours: a copy of them all.
            MenuItem(s.t("eq.backup")) {
                close()
                state.exportAs(dev.local.hifi.core.EqFormat.Hifi, all = true, s)
            }
            // Its way back, as on the other platforms: the picker, for the backup wherever it was
            // saved; then the copy the app kept, if there is one.
            MenuItem(s.t("eq.restoreBackup")) {
                close()
                state.openFile()
            }
            restore(close)
        }
    }
}

/** The presets in a row: the one shown marked, a violet dot on it while it plays here. */
@Composable
private fun PresetStrip(state: EqualizerState) {
    val presets = state.eqs?.presets.orEmpty()
    val editId = state.editId
    val heard = state.heard
    val row = rememberLazyListState()
    LaunchedEffect(editId) {
        val i = presets.indexOfFirst { it.id == editId }
        if (i >= 0) row.animateScrollToItem(i)
    }
    LazyRow(state = row, contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(bottom = 8.dp).groupLabel(LocalStrings.current.t("eq.presets"))) {
        items(presets, key = { it.id }) { p -> PresetTile(p, p.id == editId, p.id == editId && heard) { state.choose(p.id) } }
    }
}

@Composable
private fun PresetTile(p: StoredPreset, selected: Boolean, live: Boolean, onClick: () -> Unit) {
    val s = LocalStrings.current
    val t = LocalTokens.current
    val c = t.colors
    val shape = RoundedCornerShape(18.dp)
    val surface = when {
        t.look == Look.Glass -> Modifier.glass(shape, if (selected) GlassTint.Lit else GlassTint.Clear, lift = false, blur = false)
        selected -> Modifier.clip(shape).background(c.raised).border(1.5.dp, c.selected, shape)
        else -> Modifier.clip(shape).background(c.control)
    }
    Box(
        Modifier.widthIn(min = 140.dp, max = 230.dp).then(surface).clip(shape)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(start = 14.dp, end = 14.dp, top = 10.dp, bottom = 10.dp),
    ) {
        Column(Modifier.padding(end = if (live) 14.dp else 0.dp)) {
            Text(p.name, style = Type.label, color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(s.presetMeta(p), style = Type.small, color = c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 2.dp))
        }
        if (live) LiveDot(Modifier.align(Alignment.TopEnd).padding(top = 5.dp), s.t("eq.playing"))
    }
}

/** "Playing here": the processed signal's violet, glowing (the web's `.p-live`). */
@Composable
fun LiveDot(modifier: Modifier = Modifier, label: String? = null) {
    val violet = liveColors(LocalTokens.current.look, SignalState.Processed).live
    Box(
        modifier.size(8.dp)
            .dropShadow(CircleShape, Shadow(radius = 8.dp, color = violet))
            .clip(CircleShape).background(violet)
            .then(if (label != null) Modifier.semantics { this.contentDescription = label } else Modifier),
    )
}

/** "7 bands, curve, linear phase". */
fun Strings.presetMeta(p: StoredPreset): String = list(
    tn("eq.bandsCount", p.bands.size),
    if (p.curve.isNotEmpty()) t("eq.withCurve") else null,
    if (p.phase == "linear") t("eq.phase.linearShort") else null,
)

/** No presets yet: the templates, the headphone profiles and pasting. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun EmptyEditor(state: EqualizerState, modifier: Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val backup by rememberEqBackup(state.said)
    Column(modifier.fillMaxWidth().padding(top = 24.dp)) {
        Text(s.t("eq.emptyTitle"), style = Type.title, color = c.on)
        Text(s.t("eq.emptyText"), style = Type.body, color = c.mist, modifier = Modifier.padding(top = 10.dp))
        // 12 dp between the rows: each chip's touch area (its 36 dp grown to 48) ends where the
        // next row's begins, rather than both being cut to 44.
        FlowRow(Modifier.padding(top = 18.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            TEMPLATES.forEach { (key, make) ->
                ToolChip(onClick = { state.create(make(s.t("eq.tpl.$key"))) }) { ChipText(s.t("eq.tpl.$key"), on = false) }
            }
        }
        FlowRow(Modifier.padding(top = 18.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            PillButton(s.t("eq.importHeadphones"), primary = true) { state.picking = "" }
            PillButton(s.t("eq.importFile"), primary = false) { state.openFile() }
            backup?.let { f -> PillButton(s.t("eq.restoreAppBackup"), primary = false) { state.importFile({ f }, temporary = false, s) } }
            PillButton(s.t("eq.importPaste"), primary = false) { state.pasting = true }
        }
        Fine(s.t("eq.importHelp"), Modifier.padding(top = 12.dp))
        ErrorLine(state)
    }
}

/** Quiet help under a part. */
@Composable
fun Fine(text: String, modifier: Modifier = Modifier) {
    Text(text, style = Type.small, color = LocalTokens.current.colors.mist, modifier = modifier)
}

/** The last command's failure, in the alarm colour, read out as it appears. */
@Composable
fun ErrorLine(state: EqualizerState, modifier: Modifier = Modifier) {
    val e = state.error ?: return
    val s = LocalStrings.current
    Text(
        s.errorText(e),
        style = Type.body,
        color = LocalTokens.current.colors.alarm,
        modifier = modifier.padding(top = 8.dp).semantics { liveRegion = LiveRegionMode.Assertive },
    )
}

/** A round key with an icon (undo, redo, duplicate). */
@Composable
fun IconKey(icon: Int, label: String, enabled: Boolean = true, tint: Color? = null, onClick: () -> Unit) {
    val c = LocalTokens.current.colors
    Box(
        Modifier.size(44.dp).clip(CircleShape).clickable(enabled = enabled, role = Role.Button, onClickLabel = label, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Ic(icon, (tint ?: c.on).copy(alpha = if (enabled) 1f else 0.3f), size = 22.dp, label = label)
    }
}
