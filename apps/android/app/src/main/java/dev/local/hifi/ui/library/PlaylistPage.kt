package dev.local.hifi.ui.library

import dev.local.hifi.ui.components.MarqueeText
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import dev.local.hifi.R
import dev.local.hifi.core.PlayedFrom
import dev.local.hifi.core.DetailEntry
import dev.local.hifi.core.LibraryState
import dev.local.hifi.core.MarksStore
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.SERVICE_NAME
import dev.local.hifi.core.byline
import dev.local.hifi.core.clock
import dev.local.hifi.core.longDuration
import dev.local.hifi.core.signedIn
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.ChipText
import dev.local.hifi.ui.components.FieldBox
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.SwipeAction
import dev.local.hifi.ui.components.SwipeGroup
import dev.local.hifi.ui.components.SwipeRow
import dev.local.hifi.ui.components.Toasts
import dev.local.hifi.ui.components.ToolChip
import dev.local.hifi.ui.components.sheetColor
import dev.local.hifi.ui.theme.LocalLive
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type

/** The export formats, each with what reads it (pl.fmt.*). */
private val FORMATS = listOf("m3u8", "xspf", "pls", "csv")

/**
 * A playlist's page (Playlists.svelte's main part on a phone): Back, the name (a tap renames
 * it), what it holds, Play / Shuffle / Add to queue / Export, Edit (the order, taking out),
 * a smart one's rules, "Find missing on …" where signed in, Delete (asked twice), and the
 * entries: a tap plays the playlist from one, a swipe left takes it out (Undo puts it back), a
 * swipe right hearts it.
 */
@Composable
fun PlaylistPage(state: PlaylistsState, library: LibraryState, player: PlayerState, nav: LibraryNav, toasts: Toasts) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val d = state.detail
    // Each playlist opens at its top.
    val list = remember(state.open) { LazyListState() }
    LaunchedEffect(list) { snapshotFlow { list.isScrollInProgress }.collect { if (it) nav.swipes.closeAll() } }
    val byPath = remember(library.tracks) { library.tracks.associateBy { it.path } }
    // Which albums have artwork: a track's own `hasCover` is only its embedded picture, and an
    // album with a folder.jpg has its cover all the same.
    val covered = remember(library.albums) { library.albums.filter { it.hasCover }.mapTo(HashSet()) { it.id } }
    val undo = state.undo?.takeIf { it.id == d?.id }

    Box(Modifier.fillMaxSize()) {
        LazyColumn(
            Modifier.fillMaxSize(),
            state = list,
            // (Room under the last entry for the Undo bar.)
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = if (undo != null) 88.dp else 24.dp),
        ) {
            item(key = "back") {
                Row(
                    Modifier.padding(top = 4.dp).height(40.dp).clip(RoundedCornerShape(20.dp))
                        .clickable(role = Role.Button, onClick = state::leavePage).padding(start = 4.dp, end = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Ic(R.drawable.ic_arrow_back, c.on, size = 20.dp)
                    Text(s.t("lib.back"), style = Type.label, color = c.on, modifier = Modifier.padding(start = 6.dp))
                }
            }
            item(key = "messages") { Box(Modifier.padding(top = 8.dp)) { Messages(state) } }
            if (d == null) return@LazyColumn
            item(key = "head") { Head(state, player, toasts) }
            val entries = d.entries
            if (entries.isEmpty()) {
                item(key = "none") {
                    Text(
                        s.t(if (d.smart != null) "sp.empty" else if (state.streaming?.available == true) "pl.emptyStream" else "pl.empty"),
                        style = Type.body,
                        color = c.mist,
                        modifier = Modifier.padding(vertical = 8.dp),
                    )
                }
            } else {
                val current = player.shown?.path
                itemsIndexed(entries, key = { i, e -> "$i\u0000${e.uri ?: e.title}" }, contentType = { _, _ -> "entry" }) { i, e ->
                    EntryRow(
                        e,
                        cover = e.uri?.let(byPath::get)?.albumId?.takeIf { it in covered },
                        current = e.uri != null && e.uri == current,
                        playing = player.playing,
                        editing = state.editing,
                        smart = d.smart != null,
                        first = i == 0,
                        last = i == entries.lastIndex,
                        marks = player.marks,
                        swipes = nav.swipes,
                        onPlay = {
                            val (paths, start) = state.playable(i)
                            if (paths.isNotEmpty()) player.playPaths(paths, start, state.open?.let { PlayedFrom(PlayedFrom.Kind.Playlist, it) })
                        },
                        onRemove = { state.removeEntry(i) },
                        onMove = { by -> state.move(i, by) },
                    )
                }
            }
        }
        AnimatedVisibility(
            undo != null,
            modifier = Modifier.align(Alignment.BottomCenter).padding(start = 12.dp, end = 12.dp, bottom = 12.dp),
            enter = fadeIn() + slideInVertically { it / 3 },
            exit = fadeOut() + slideOutVertically { it / 3 },
        ) {
            // (The last one stays drawn while it slides away.)
            val shown = remember { arrayOfNulls<String>(1) }
            undo?.let { shown[0] = it.entry.title }
            UndoBar(s.t("pl.removed", "title" to shown[0].orEmpty()), onUndo = state::putBackRemoved)
        }
    }
}

/** The name, the facts, the keys. */
@Composable
private fun Head(state: PlaylistsState, player: PlayerState, toasts: Toasts) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val d = state.detail ?: return
    val entries = d.entries
    val missing = entries.count { !it.available }
    val total = entries.sumOf { it.duration ?: 0.0 }
    val canPlay = entries.any { it.available }
    Column(Modifier.fillMaxWidth().padding(top = 8.dp, bottom = 12.dp)) {
        if (state.renaming) {
            val focus = remember { FocusRequester() }
            LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
            FieldBox(
                state.newName,
                { state.newName = it },
                placeholder = s.t("pl.name"),
                modifier = Modifier.semantics { contentDescription = s.t("pl.name") },
                onAction = state::rename,
                focus = focus,
                height = 52.dp,
                onFocusLost = state::rename,
            )
        } else {
            Text(
                if (d.smart != null) "$SMART_MARK ${d.name}" else d.name,
                style = Type.title,
                color = c.on,
                modifier = Modifier.clip(RoundedCornerShape(8.dp))
                    .clickable(role = Role.Button, onClickLabel = s.t("pl.rename"), onClick = state::startRename)
                    .padding(vertical = 4.dp),
            )
        }
        Text(
            s.list(s.tn("lib.nTracks", entries.size), if (total > 0) s.longDuration(total) else null, if (missing > 0) s.t("pl.unavailable", "n" to s.num(missing)) else null),
            style = Type.body,
            color = c.mist,
            modifier = Modifier.padding(top = 4.dp),
        )
        // Two to a row, Play first (as on an album's page).
        Column(Modifier.padding(top = 18.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                PillButton(s.t("common.play"), primary = true, Modifier.weight(1f).alphaIf(!canPlay)) {
                    if (canPlay) state.playable().let { (paths, start) -> player.playPaths(paths, start, state.open?.let { PlayedFrom(PlayedFrom.Kind.Playlist, it) }) }
                }
                PillButton(s.t("common.shuffle"), primary = false, Modifier.weight(1f).alphaIf(!canPlay)) {
                    if (canPlay) player.playShuffled(state.playable().first, state.open?.let { PlayedFrom(PlayedFrom.Kind.Playlist, it) })
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                PillButton(s.t("lib.enqueue"), primary = false, Modifier.weight(1f).alphaIf(!canPlay)) {
                    if (canPlay) player.enqueue(state.playable().first)
                }
                ExportButton(state, toasts, enabled = entries.isNotEmpty(), modifier = Modifier.weight(1f))
            }
        }
        FlowRow(Modifier.padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (d.smart == null && entries.isNotEmpty()) {
                ToolChip(onClick = { state.editing = !state.editing }, on = state.editing, role = Role.Switch) {
                    ChipText(s.t(if (state.editing) "pl.editDone" else "pl.edit"), state.editing)
                }
            }
            if (d.smart != null) {
                ToolChip(onClick = { state.smartEdit = SmartEdit(d.id, d.name, d.smart) }) {
                    Text(SMART_MARK, style = Type.label, color = c.mist)
                    ChipText(s.t("sp.edit"), false)
                }
            }
            if (missing > 0) {
                state.streaming.signedIn().forEach { svc ->
                    ToolChip(onClick = { state.findMissing(s, svc) }, enabled = !state.busy) {
                        ChipText(s.t("pl.findMissing", "service" to (SERVICE_NAME[svc] ?: svc)), false)
                    }
                }
            }
            ToolChip(onClick = state::delete, on = state.confirmDelete) {
                Text(s.t(if (state.confirmDelete) "pl.deleteConfirm" else "pl.delete"), style = Type.label, color = if (state.confirmDelete) c.alarm else c.mist, maxLines = 1)
            }
        }
    }
}

/** "Export", opening the four formats; the file goes into the app's folder and a toast says where. */
@Composable
private fun ExportButton(state: PlaylistsState, toasts: Toasts, enabled: Boolean, modifier: Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    var open by remember { mutableStateOf(false) }
    Box(modifier) {
        PillButton(s.t("pl.export"), primary = false, Modifier.fillMaxWidth().alphaIf(!enabled)) { if (enabled) open = true }
        DropdownMenu(open, onDismissRequest = { open = false }, containerColor = sheetColor(), shape = RoundedCornerShape(16.dp)) {
            FORMATS.forEach { ext ->
                DropdownMenuItem(
                    text = {
                        Column(Modifier.padding(vertical = 6.dp).width(260.dp)) {
                            Text(ext.uppercase(), style = Type.label.copy(fontWeight = FontWeight.SemiBold), color = c.on)
                            Text(s.t("pl.fmt.$ext"), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 2.dp))
                        }
                    },
                    onClick = {
                        open = false
                        state.export(s, ext) { toasts.say(it, lines = 3) }
                    },
                    colors = MenuDefaults.itemColors(textColor = c.on),
                )
            }
        }
    }
}

/**
 * An entry (the web's phone list): the album's cover (the play mark over it while it plays),
 * the title, whose and from which album, the length. An entry that can't play now (its file
 * is gone, a service this build lacks, never found) is dimmed and doesn't play. In edit mode:
 * the red remove key before it and the move keys after it, and no swipes.
 */
@Composable
private fun EntryRow(
    e: DetailEntry,
    cover: String?,
    current: Boolean,
    playing: Boolean,
    editing: Boolean,
    smart: Boolean,
    first: Boolean,
    last: Boolean,
    marks: MarksStore,
    swipes: SwipeGroup,
    onPlay: () -> Unit,
    onRemove: () -> Unit,
    onMove: (Int) -> Unit,
) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val live = LocalLive.current
    val uri = e.uri
    val fav = uri != null && marks.fav(uri)
    val right = remember(uri, fav, s, editing) { if (editing || uri == null) null else heartSwipe(s, marks, uri, fav) }
    val left = remember(s, editing, smart, onRemove) {
        if (editing || smart) null else SwipeAction(s.t("pl.removeShort"), R.drawable.ic_swipe_remove, SwipeAction.Tone.Danger, onRemove)
    }
    val off = !e.available
    val label = if (current) "${s.t(if (playing) "common.playing" else "common.paused")}: ${e.title}" else s.t("track.play", "title" to e.title)
    SwipeRow(swipes, right = right, left = left, onTap = if (editing || off) null else onPlay) {
        Row(
            Modifier.fillMaxWidth().height(TRACK_ROW_HEIGHT).semantics { if (!editing) contentDescription = label },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (editing) {
                Box(
                    Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button, onClickLabel = s.t("pl.removeEntry", "title" to e.title), onClick = onRemove),
                    contentAlignment = Alignment.Center,
                ) { Ic(R.drawable.ic_remove_circle, c.alarm, size = 22.dp, label = s.t("pl.removeEntry", "title" to e.title)) }
            }
            EntryArt(cover, current, playing, Modifier.padding(start = if (editing) 2.dp else 0.dp))
            Column(Modifier.weight(1f).padding(start = 12.dp)) {
                MarqueeText(
                    e.title,
                    Type.bodyLarge.copy(fontWeight = FontWeight.Medium),
                    color = when {
                        off -> c.mistDim
                        current -> live.text
                        else -> c.on
                    },
                )
                val by = e.byline()
                if (by.isNotEmpty()) Text(by, style = Type.body, color = if (off) c.mistDim else c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 2.dp))
            }
            if (editing) {
                MoveKey(R.drawable.ic_move_up, s.t("pl.up"), enabled = !first) { onMove(-1) }
                MoveKey(R.drawable.ic_move_down, s.t("pl.down"), enabled = !last) { onMove(1) }
            } else if ((e.duration ?: 0.0) > 0) {
                Text(clock(e.duration!!), style = Type.figures, color = if (off) c.mistDim else c.mist, modifier = Modifier.padding(start = 8.dp, end = 4.dp))
            }
        }
    }
}

/** The entry's album cover (the album's id, when it has one), or a note on the tile; darkened under the play mark while it plays. */
@Composable
private fun EntryArt(cover: String?, current: Boolean, playing: Boolean, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val live = LocalLive.current
    Box(modifier.size(46.dp).clip(RoundedCornerShape(8.dp)).background(c.raised), contentAlignment = Alignment.Center) {
        Ic(R.drawable.ic_music_note, c.mistDim, size = 18.dp)
        if (cover != null) {
            AsyncImage(model = AlbumCover(cover, small = true), contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        }
        if (current) {
            Box(Modifier.fillMaxSize().background(Color(0x99121D23)), contentAlignment = Alignment.Center) {
                Ic(if (playing) R.drawable.ic_graphic_eq else R.drawable.ic_pause_fill, live.text, size = 18.dp, label = s.t(if (playing) "common.playing" else "common.paused"))
            }
        }
    }
}

@Composable
internal fun MoveKey(icon: Int, label: String, enabled: Boolean, onClick: () -> Unit) {
    val c = LocalTokens.current.colors
    Box(
        Modifier.size(width = 40.dp, height = 44.dp).clip(RoundedCornerShape(12.dp))
            .clickable(enabled = enabled, role = Role.Button, onClickLabel = label, onClick = onClick)
            .alpha(if (enabled) 1f else 0.3f),
        contentAlignment = Alignment.Center,
    ) { Ic(icon, c.mist, size = 18.dp, label = label) }
}

/** "Removed “Hurt”   Undo": over the bottom of the page until the next change. */
@Composable
private fun UndoBar(text: String, onUndo: () -> Unit) {
    val c = LocalTokens.current.colors
    val s = LocalStrings.current
    val shape = RoundedCornerShape(18.dp)
    Row(
        Modifier.fillMaxWidth().heightIn(min = 56.dp).clip(shape).background(sheetColor()).border(1.dp, c.outline, shape).padding(start = 16.dp, end = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(text, style = Type.body, color = c.on, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        Text(
            s.t("pl.undo"),
            style = Type.label.copy(fontWeight = FontWeight.SemiBold),
            color = c.on,
            modifier = Modifier.padding(start = 8.dp).heightIn(min = 44.dp).clip(RoundedCornerShape(12.dp))
                .clickable(role = Role.Button, onClick = onUndo).padding(horizontal = 12.dp, vertical = 13.dp),
        )
    }
}
