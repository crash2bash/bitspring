package dev.local.hifi.ui.library

import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.local.hifi.R
import dev.local.hifi.core.LibraryState
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.PlaylistSummary
import dev.local.hifi.core.errorText
import dev.local.hifi.core.longDuration
import dev.local.hifi.core.searchTerm
import dev.local.hifi.core.signedIn
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.ChipText
import dev.local.hifi.ui.components.FieldBox
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.components.TextArea
import dev.local.hifi.ui.components.ToolChip
import dev.local.hifi.ui.components.Toasts
import dev.local.hifi.ui.theme.BarlowSemiCondensed
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.LocalDensity
import dev.local.hifi.ui.components.aboveKeyboard

/** The mark of a smart playlist (the web's ✦): its tracks pick themselves from the library. */
const val SMART_MARK = "✦"

/**
 * The library's Playlists section (Playlists.svelte on a phone): the playlists with "New",
 * "New smart playlist" and "Paste a list"; a tap opens one on its own page. The search above
 * narrows the playlists by name.
 */
@Composable
fun PlaylistsSection(state: PlaylistsState, library: LibraryState, player: PlayerState, nav: LibraryNav, toasts: Toasts) {
    // The section shown, or the library changed (an entry's file came or went): fetched again.
    LaunchedEffect(state, library.tracks) { state.load() }
    LaunchedEffect(state) { state.loadStreaming() }
    Crossfade(state.open, animationSpec = tween(180), modifier = Modifier.fillMaxSize(), label = "playlists") { id ->
        if (id == null) PlaylistsList(state, nav)
        else PlaylistPage(state, library, player, nav, toasts)
    }
}

@Composable
private fun PlaylistsList(state: PlaylistsState, nav: LibraryNav) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val lists = state.lists
    val q = searchTerm(nav.query)
    val shown = remember(lists, q) { lists?.filter { q.isEmpty() || searchTerm(it.name).contains(q) } }
    LazyColumn(Modifier.fillMaxSize().aboveKeyboard(), contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 24.dp)) {
        item(key = "actions") {
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(top = 2.dp, bottom = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                ToolChip(onClick = { state.create(s) }, enabled = !state.busy) {
                    Ic(R.drawable.ic_add, c.mist, size = 18.dp)
                    ChipText(s.t("pl.new"), false)
                }
                ToolChip(onClick = { state.smartEdit = SmartEdit(null, s.t("sp.defaultName"), null) }) {
                    Text(SMART_MARK, style = Type.label, color = c.mist)
                    ChipText(s.t("sp.new"), false)
                }
                ToolChip(onClick = { state.pasting = !state.pasting }, on = state.pasting) {
                    ChipText(s.t("pl.paste"), state.pasting)
                }
            }
        }
        item(key = "messages") { Messages(state) }
        if (state.pasting) item(key = "paste") { PasteForm(state) }
        when {
            shown == null -> Unit
            lists.isNullOrEmpty() -> if (!state.pasting) item(key = "none") {
                Column(Modifier.fillMaxWidth().padding(top = 24.dp, start = 8.dp, end = 8.dp)) {
                    Ic(R.drawable.ic_queue_music, c.mistDim, size = 40.dp)
                    Text(s.t("pl.noneTitle"), style = Type.heading, color = c.on, modifier = Modifier.padding(top = 16.dp))
                    Text(s.t("pl.noneText"), style = Type.body, color = c.mist, modifier = Modifier.padding(top = 8.dp))
                }
            }
            shown.isEmpty() -> item(key = "nothing") {
                Text(s.t("lib.nothingFor", "q" to nav.query.trim()), style = Type.body, color = c.mist, modifier = Modifier.padding(vertical = 16.dp))
            }
            else -> items(shown, key = { it.id }) { p -> PlaylistRow(p) { state.openPage(p.id) } }
        }
    }
}

/** A playlist in the list: its tile, its name (✦ before a smart one's), how many tracks and how long. */
@Composable
private fun PlaylistRow(p: PlaylistSummary, onOpen: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Row(
        Modifier.fillMaxWidth().heightIn(min = 68.dp).clip(RoundedCornerShape(16.dp))
            .clickable(role = Role.Button, onClick = onOpen).padding(horizontal = 4.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.size(52.dp).clip(RoundedCornerShape(12.dp)).background(c.raised), contentAlignment = Alignment.Center) {
            if (p.smart) Text(SMART_MARK, fontFamily = BarlowSemiCondensed, fontSize = 24.sp, color = c.on)
            else Ic(R.drawable.ic_queue_music, c.mist, size = 24.dp)
        }
        Column(Modifier.weight(1f).padding(start = 14.dp)) {
            Text(
                p.name,
                style = Type.bodyLarge.copy(fontWeight = FontWeight.Medium),
                color = c.on,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = if (p.smart) Modifier.semantics { contentDescription = "${s.t("sp.title")}: ${p.name}" } else Modifier,
            )
            Text(
                s.list(s.tn("lib.nTracks", p.count), if (p.duration > 0) s.longDuration(p.duration) else null),
                style = Type.body,
                color = c.mist,
                modifier = Modifier.padding(top = 2.dp),
            )
        }
        Ic(R.drawable.ic_chevron_right, c.mistDim, Modifier.padding(start = 8.dp), size = 20.dp)
    }
}

/** The import report, the error and the note, each with "Hide" (the web's lines above the page). */
@Composable
fun Messages(state: PlaylistsState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val report = state.report
    val error = state.error
    val note = state.note
    if (report == null && error == null && note == null) return
    Column(Modifier.fillMaxWidth().padding(bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (report != null) Line {
            report.forEach { r ->
                Text(s.tn("pl.found", r.total, "name" to r.name, "found" to s.num(r.found)), style = Type.body, color = c.on)
                if (r.missing.isNotEmpty()) MissingList(r.total - r.found, r.missing, streamingHint = state.streaming.signedIn().isNotEmpty())
            }
            QuietLink(s.t("pl.hide"), onClick = { state.report = null })
        }
        if (error != null) Line {
            Text(s.errorText(error), style = Type.body, color = c.alarm)
            QuietLink(s.t("pl.hide"), onClick = { state.error = null })
        }
        if (note != null) Line {
            Text(note, style = Type.body, color = c.on)
            QuietLink(s.t("pl.hide"), onClick = { state.note = null })
        }
    }
}

@Composable
private fun Line(content: @Composable () -> Unit) {
    val c = LocalTokens.current.colors
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(c.raised).padding(start = 14.dp, end = 10.dp, top = 10.dp)) { content() }
}

/** "Not found (3)": opens to the lines that weren't found and what becomes of them. */
@Composable
private fun MissingList(n: Int, missing: List<String>, streamingHint: Boolean) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    var open by remember(missing) { mutableStateOf(false) }
    Row(
        Modifier.padding(top = 4.dp).heightIn(min = 40.dp).clip(RoundedCornerShape(8.dp))
            .clickable(role = Role.Button) { open = !open },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(s.t("pl.notFound", "n" to s.num(n)), style = Type.body, color = c.mist)
        Ic(R.drawable.ic_keyboard_arrow_down, c.mist, Modifier.padding(start = 4.dp).rotate(if (open) 180f else 0f), size = 18.dp)
    }
    if (open) {
        Column(Modifier.padding(start = 4.dp, bottom = 4.dp)) {
            missing.forEach { Text("• $it", style = Type.body, color = c.mist, modifier = Modifier.padding(vertical = 1.dp)) }
            Text(s.sentences(s.t("pl.notFoundHint"), if (streamingHint) s.t("pl.notFoundHintStream") else null), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 6.dp))
        }
    }
}

/** "Paste a list": the lines, an optional name, Import (the web's paste form). */
@Composable
private fun PasteForm(state: PlaylistsState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    // Links to Qobuz or TIDAL only where this build has streaming.
    val stream = state.streaming?.available == true
    Column(Modifier.fillMaxWidth().padding(bottom = 16.dp)) {
        Text(s.t(if (stream) "pl.pasteHint" else "pl.pasteHintLocal"), style = Type.body, color = c.mist, modifier = Modifier.padding(bottom = 10.dp))
        TextArea(
            state.pasteText,
            { state.pasteText = it },
            placeholder = if (stream) "Miles Davis — So What\nhttps://open.qobuz.com/track/19512574" else "Miles Davis — So What\nJohn Coltrane — Naima",
            modifier = Modifier.semantics { contentDescription = s.t("pl.trackList") },
        )
        // The name is the last thing typed: Import under it comes into sight with it, above the
        // keyboard (again as the keyboard slides up and the page shrinks).
        var naming by remember { mutableStateOf(false) }
        val actions = remember { BringIntoViewRequester() }
        val keyboard = WindowInsets.ime.getBottom(LocalDensity.current)
        LaunchedEffect(naming, keyboard) { if (naming) actions.bringIntoView() }
        FieldBox(
            state.pasteName,
            { state.pasteName = it },
            placeholder = s.t("pl.name"),
            modifier = Modifier.padding(top = 10.dp).onFocusChanged { naming = it.isFocused }.semantics { contentDescription = s.t("pl.name") },
        )
        FlowRow(Modifier.bringIntoViewRequester(actions).padding(top = 10.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.Center) {
            val ready = !state.busy && state.pasteText.isNotBlank()
            PillButton(s.t("pl.importButton"), primary = true, Modifier.alphaIf(!ready)) { if (ready) state.importText(s) }
            QuietLink(s.t("pl.cancel"), onClick = { state.pasting = false })
        }
    }
}

/** A button shown dimmed while it can't be used yet (PillButton has no disabled state of its own). */
fun Modifier.alphaIf(dim: Boolean) = if (dim) alpha(0.45f) else this
