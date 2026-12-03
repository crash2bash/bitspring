package dev.local.hifi.ui.library

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.PlaylistEntry
import dev.local.hifi.core.PlaylistSummary
import dev.local.hifi.core.engineError
import dev.local.hifi.core.errorText
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.FieldBox
import dev.local.hifi.ui.components.FullSheet
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.Toasts
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** Tracks waiting to go into a playlist: a swiped row's, an album's, the queue. [title] and
 *  [sub] say what they are at the top of the picker. */
class PickRequest(val entries: List<PlaylistEntry>, val title: String, val sub: String?)

/** The one playlist picker of the app (picker.svelte.ts): open while [request] is set. */
class PlaylistPickerState {
    var request by mutableStateOf<PickRequest?>(null)
        private set

    fun open(entries: List<PlaylistEntry>, title: String, sub: String?) {
        if (entries.isNotEmpty()) request = PickRequest(entries, title, sub)
    }

    fun close() {
        request = null
    }
}

/**
 * Which playlist the tracks go into (PlaylistPicker.svelte, with AddToPlaylist.svelte's way with
 * several tracks): the playlists (smart ones pick their own tracks and aren't offered), a mark on
 * those that hold the one track already (a tap takes it out again: a track is in a playlist
 * once), and "New playlist…" with its name. What was done shows as a toast.
 */
@Composable
fun PlaylistPickerSheet(state: PlaylistPickerState, api: PlayerApi, toasts: Toasts) {
    val s = LocalStrings.current
    val request = state.request
    // (The last request stays drawn while the sheet slides away.)
    val shown = remember { arrayOfNulls<PickRequest>(1) }
    if (request != null) shown[0] = request
    FullSheet(request != null, s.t("pl.addDialog"), onClose = state::close) {
        shown[0]?.let { r -> PickerBody(r, api, onDone = { toasts.say(it); state.close() }) }
    }
}

@Composable
private fun PickerBody(request: PickRequest, api: PlayerApi, onDone: (String) -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val scope = rememberCoroutineScope()
    // The one track's file, when one track is added: the playlists holding it say so.
    val single = request.entries.singleOrNull()?.uri
    var lists by remember(request) { mutableStateOf<List<PlaylistSummary>?>(null) }
    var having by remember(request) { mutableStateOf<Set<String>>(emptySet()) }
    var naming by remember(request) { mutableStateOf(false) }
    var name by remember(request) { mutableStateOf("") }
    var busy by remember(request) { mutableStateOf(false) }
    var failed by remember(request) { mutableStateOf<String?>(null) }
    val focus = remember { FocusRequester() }

    LaunchedEffect(request) {
        try {
            val all = api.playlists()
            having = single?.let { api.playlistsWith(it).toSet() } ?: emptySet()
            lists = all.filter { !it.smart }
            if (lists.isNullOrEmpty()) naming = true
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            failed = s.errorText(engineError(e))
            lists = emptyList()
        }
    }
    LaunchedEffect(naming) {
        if (naming) runCatching { focus.requestFocus() }
    }

    fun run(block: suspend () -> String) {
        if (busy) return
        busy = true
        scope.launch {
            try {
                onDone(block())
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                failed = s.errorText(engineError(e))
            } finally {
                busy = false
            }
        }
    }

    fun act(p: PlaylistSummary) = run {
        if (single != null && p.id in having) {
            api.playlistRemoveUri(p.id, single)
            s.t("pl.removedFrom", "name" to p.name)
        } else {
            val after = api.playlistAdd(p.id, request.entries)
            // Everything was there already (an album added twice): nothing new went in.
            if (request.entries.size > 1 && after.count == p.count) s.t("pl.alreadyIn", "name" to p.name) else s.t("pl.added", "name" to p.name)
        }
    }

    fun create() = run {
        val made = api.playlistCreate(name.trim().ifEmpty { s.t("pl.defaultName") }, request.entries)
        s.t("pl.created", "name" to made.name)
    }

    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, bottom = 24.dp)) {
        Text(request.title, style = Type.bodyLarge.copy(fontWeight = FontWeight.SemiBold), color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 4.dp))
        request.sub?.let { Text(it, style = Type.body, color = c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 2.dp)) }
        Box(Modifier.padding(top = 14.dp))
        if (naming) {
            Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                FieldBox(
                    name,
                    { name = it },
                    placeholder = s.t("pl.name"),
                    modifier = Modifier.weight(1f).semantics { contentDescription = s.t("pl.newName") },
                    imeAction = ImeAction.Done,
                    onAction = ::create,
                    focus = focus,
                )
                PillButton(s.t("pl.create"), primary = true, onClick = ::create)
            }
        } else {
            PickRow(onClick = { naming = true }, enabled = true) {
                Mark(dashed = true) { Ic(R.drawable.ic_add, c.on, size = 18.dp) }
                Text(s.t("pl.newEllipsis"), style = Type.bodyLarge.copy(fontWeight = FontWeight.SemiBold), color = c.on, modifier = Modifier.weight(1f))
            }
        }
        lists?.forEach { p ->
            val here = single != null && p.id in having
            HorizontalDivider(color = c.outline.copy(alpha = 0.5f))
            PickRow(
                onClick = { act(p) },
                enabled = !busy,
                label = if (here) s.t("pl.removeFrom", "name" to p.name) else s.t("pl.addTo", "name" to p.name),
            ) {
                Mark(filled = here) { if (here) Ic(R.drawable.ic_check, c.onMark, size = 18.dp) }
                Column(Modifier.weight(1f)) {
                    Text(p.name, style = Type.bodyLarge.copy(fontWeight = FontWeight.Medium), color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(s.tn("lib.nTracks", p.count), style = Type.caption, color = c.mistDim)
                }
                Text(s.t(if (here) "pl.removeShort" else "pl.addShort"), style = Type.body, color = if (here) c.alarm else c.mist)
            }
        }
        failed?.let { Text(it, style = Type.body, color = c.alarm, modifier = Modifier.padding(top = 12.dp)) }
    }
}

@Composable
private fun PickRow(onClick: () -> Unit, enabled: Boolean, label: String? = null, content: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 60.dp)
            .clickable(enabled = enabled, role = Role.Button, onClickLabel = label, onClick = onClick)
            .alpha(if (enabled) 1f else 0.6f)
            .padding(horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
        content = content,
    )
}

/** The circle before a playlist: filled where the track is already, dashed for a new one. */
@Composable
private fun Mark(filled: Boolean = false, dashed: Boolean = false, content: @Composable () -> Unit) {
    val c = LocalTokens.current.colors
    Box(
        Modifier.size(28.dp).clip(CircleShape)
            .then(
                when {
                    filled -> Modifier.background(c.mark)
                    dashed -> Modifier.drawBehind {
                        val w = 1.dp.toPx()
                        drawCircle(c.mist, radius = size.minDimension / 2 - w / 2, center = Offset(size.width / 2, size.height / 2), style = Stroke(w, pathEffect = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 3.dp.toPx()))))
                    }
                    else -> Modifier.border(1.dp, c.outline, CircleShape)
                },
            ),
        contentAlignment = Alignment.Center,
    ) { content() }
}
