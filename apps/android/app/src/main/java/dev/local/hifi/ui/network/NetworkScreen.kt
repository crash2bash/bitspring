package dev.local.hifi.ui.network

import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.ui.platform.LocalContext
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import dev.local.hifi.R
import dev.local.hifi.core.NetEntry
import dev.local.hifi.core.NetPin
import dev.local.hifi.core.NetServer
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.clock
import dev.local.hifi.core.errorText
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.MarqueeText
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.components.sheetColor
import dev.local.hifi.ui.library.NetworkArt
import dev.local.hifi.ui.library.PillButton
import dev.local.hifi.ui.library.TrackSortChip
import dev.local.hifi.core.FolderSort
import dev.local.hifi.core.IcuOrder
import dev.local.hifi.core.sortNetTracks
import dev.local.hifi.ui.library.TRACK_ROW_HEIGHT
import dev.local.hifi.ui.shell.LocalTabEvents
import dev.local.hifi.ui.shell.OnTabReselected
import dev.local.hifi.ui.shell.Tab
import dev.local.hifi.ui.theme.LocalLive
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Palette
import dev.local.hifi.ui.theme.Type

/**
 * The Network tab (docs/network-sources.md): the media servers and computers with shared folders
 * on this network, found when the tab opens and on "Search again", with "Add a computer" for one
 * that isn't found by itself; a saved one's long press offers to forget it. A server opens at
 * its top; each folder is a page over the one above it (Up, Back, or a folder of the path above
 * the list returns, the tab again goes back to the servers). A track's tap plays the folder's
 * tracks from it on; "Play all", "Shuffle" and "Add to queue" take them all. Nothing here goes
 * into the library.
 */
@Composable
fun NetworkScreen(state: NetworkState, player: PlayerState, modifier: Modifier = Modifier) {
    // Android 17 keeps an app off the local network until the listener lets it: asked here,
    // where it's needed, and the search runs after the answer (refused: nothing is found).
    val ctx = LocalContext.current
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { state.opened() }
    LaunchedEffect(Unit) {
        if (Build.VERSION.SDK_INT >= 37 && ctx.checkSelfPermission(LOCAL_NETWORK) != PackageManager.PERMISSION_GRANTED) {
            ask.launch(LOCAL_NETWORK)
        } else {
            state.opened()
        }
    }
    val server = state.server
    BackHandler(enabled = server != null) { state.up() }
    if (server == null) Servers(state, modifier) else Folder(state, server, player, modifier)
}

private const val LOCAL_NETWORK = "android.permission.ACCESS_LOCAL_NETWORK"

// ---- the servers ----

@Composable
private fun Servers(state: NetworkState, modifier: Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val list = remember { LazyListState(state.scrolls[""]?.first ?: 0, state.scrolls[""]?.second ?: 0) }
    DisposableEffect(list) { onDispose { state.scrolls[""] = list.firstVisibleItemIndex to list.firstVisibleItemScrollOffset } }
    OnTabReselected(Tab.Network, LocalTabEvents.current) { list.animateScrollToItem(0) }
    LazyColumn(modifier.fillMaxSize(), state = list, contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 24.dp)) {
        item(key = "head", contentType = "head") {
            Column(Modifier.fillMaxWidth().padding(top = 8.dp, bottom = 8.dp)) {
                Text(s.t("tab.network"), style = Type.heading, color = c.on)
                Text(s.t("net.about"), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 6.dp))
                FlowRow(Modifier.padding(top = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    PillButton(s.t("net.add"), primary = true, icon = R.drawable.ic_add, onClick = state::addComputer)
                    PillButton(s.t("net.searchAgain"), primary = false, icon = R.drawable.ic_refresh, enabled = !state.searching, onClick = state::search)
                }
            }
        }
        item(key = "status", contentType = "status") {
            Column(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                if (state.searching) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(Modifier.size(16.dp), color = c.mist, strokeWidth = 2.dp)
                        Text(s.t("net.searching"), style = Type.body, color = c.mist, modifier = Modifier.padding(start = 10.dp))
                    }
                }
                state.error?.let { Text(s.errorText(it), style = Type.body, color = c.alarm) }
            }
        }
        val pins = state.pins
        if (pins.isNotEmpty()) {
            item(key = "pinsHead", contentType = "heading") { Heading(s.t("net.pinned")) }
            items(pins, key = { "p:" + it.server + "|" + it.folder }, contentType = { "pin" }) { pin ->
                PinRow(pin, state)
            }
            if (state.servers.isNotEmpty()) item(key = "serversHead", contentType = "heading") { Heading(s.t("net.servers")) }
        }
        items(state.servers, key = { "s:" + it.id }, contentType = { "server" }) { srv ->
            ServerRow(srv, state)
        }
        if (state.servers.isEmpty() && state.searched && !state.searching) {
            item(key = "none", contentType = "none") {
                Text(s.t("net.none"), style = Type.body, color = c.mist, modifier = Modifier.padding(vertical = 16.dp))
            }
        }
    }
}

@Composable
private fun Heading(text: String) {
    Text(text, style = Type.section, color = LocalTokens.current.colors.mist, modifier = Modifier.padding(start = 8.dp, top = 16.dp, bottom = 6.dp))
}

/** A folder pinned: its name, and the server and folders it is in. A tap opens it; a long press or
 *  the dots offer to unpin it. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun PinRow(pin: NetPin, state: NetworkState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    var menu by remember { mutableStateOf(false) }
    // (Not listed now: a media server not found this time.)
    val online = state.servers.find { it.id == pin.server }?.online ?: false
    val where = (listOf(pin.serverName) + pin.path.dropLast(1).map { it.title }).joinToString(" › ")
    Box {
        Row(
            Modifier.fillMaxWidth().height(TRACK_ROW_HEIGHT).clip(RoundedCornerShape(16.dp))
                .combinedClickable(
                    role = Role.Button,
                    onClickLabel = s.t("lib.openFolder", "name" to pin.title),
                    onLongClickLabel = s.t("net.actions", "name" to pin.title),
                    onLongClick = { menu = true },
                    onClick = { state.openPin(pin) },
                )
                .padding(start = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(48.dp).clip(RoundedCornerShape(8.dp)).background(c.raised).alpha(if (online) 1f else 0.5f), contentAlignment = Alignment.Center) {
                Ic(R.drawable.ic_folder, Palette.Brass, size = 24.dp)
            }
            Column(Modifier.weight(1f).padding(start = 12.dp).alpha(if (online) 1f else 0.6f)) {
                Text(pin.title, style = Type.bodyLarge.copy(fontWeight = FontWeight.Medium), color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(s.list(where, if (!online) s.t("net.offline") else null), style = Type.small, color = c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Box(Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button) { menu = true }, contentAlignment = Alignment.Center) {
                Ic(R.drawable.ic_more_vert, c.mist, size = 20.dp, label = s.t("net.actions", "name" to pin.title))
            }
        }
        DropdownMenu(menu, onDismissRequest = { menu = false }, containerColor = sheetColor(), shape = RoundedCornerShape(16.dp)) {
            PinItem(pinned = true) {
                menu = false
                state.unpin(pin)
            }
        }
    }
}

/** "Pin to Network" or "Unpin", as a menu's item. */
@Composable
private fun PinItem(pinned: Boolean, onClick: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    DropdownMenuItem(
        text = { Text(s.t(if (pinned) "net.unpin" else "net.pin"), style = Type.bodyLarge, color = c.on) },
        leadingIcon = { Ic(if (pinned) R.drawable.ic_push_pin_fill else R.drawable.ic_push_pin, c.mist, size = 20.dp) },
        onClick = onClick,
        colors = MenuDefaults.itemColors(textColor = c.on),
    )
}

/** A server: its kind's sign, its name, what it is (or its address), "offline" when a saved
 *  one isn't seen now. A tap opens it; a saved one's long press or dots offer to forget it (and
 *  a computer's, to change its sign-in). */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ServerRow(srv: NetServer, state: NetworkState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    var menu by remember { mutableStateOf(false) }
    val kind = s.t(if (srv.smb) "net.kind.smb" else "net.kind.dlna")
    val detail = s.list(srv.detail.takeIf { it.isNotEmpty() && it != srv.name } ?: kind, if (!srv.online) s.t("net.offline") else null)
    Box {
        Row(
            Modifier.fillMaxWidth().height(TRACK_ROW_HEIGHT).clip(RoundedCornerShape(16.dp))
                .combinedClickable(
                    role = Role.Button,
                    onClickLabel = s.t("net.open", "name" to srv.name),
                    onLongClickLabel = if (srv.saved) s.t("net.actions", "name" to srv.name) else null,
                    onLongClick = if (srv.saved) ({ menu = true }) else null,
                    onClick = { state.open(srv) },
                )
                .padding(start = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(48.dp).clip(RoundedCornerShape(8.dp)).background(c.raised).alpha(if (srv.online) 1f else 0.5f), contentAlignment = Alignment.Center) {
                Ic(if (srv.smb) R.drawable.ic_computer else R.drawable.ic_dns, Palette.Brass, size = 24.dp, label = kind)
            }
            Column(Modifier.weight(1f).padding(start = 12.dp).alpha(if (srv.online) 1f else 0.6f)) {
                Text(srv.name, style = Type.bodyLarge.copy(fontWeight = FontWeight.Medium), color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(detail, style = Type.small, color = c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (srv.saved) {
                Box(Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button) { menu = true }, contentAlignment = Alignment.Center) {
                    Ic(R.drawable.ic_more_vert, c.mist, size = 20.dp, label = s.t("net.actions", "name" to srv.name))
                }
            } else {
                Ic(R.drawable.ic_chevron_right, c.mistDim, Modifier.padding(end = 12.dp), size = 20.dp)
            }
        }
        DropdownMenu(menu, onDismissRequest = { menu = false }, containerColor = sheetColor(), shape = RoundedCornerShape(16.dp)) {
            if (srv.smb) {
                DropdownMenuItem(
                    text = { Text(s.t("net.editSignIn"), style = Type.bodyLarge, color = c.on) },
                    leadingIcon = { Ic(R.drawable.ic_edit, c.mist, size = 20.dp) },
                    onClick = {
                        menu = false
                        state.signIn(srv)
                    },
                    colors = MenuDefaults.itemColors(textColor = c.on),
                )
            }
            DropdownMenuItem(
                text = { Text(s.t("net.forget"), style = Type.bodyLarge, color = c.alarm) },
                leadingIcon = { Ic(R.drawable.ic_delete, c.alarm, size = 20.dp) },
                onClick = {
                    menu = false
                    state.forget(srv)
                },
                colors = MenuDefaults.itemColors(textColor = c.alarm),
            )
        }
    }
}

// ---- a folder ----

@Composable
private fun Folder(state: NetworkState, server: NetServer, player: PlayerState, modifier: Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val level = state.level ?: return
    val entries = level.entries
    val folders = entries.orEmpty().filter { it.folder }
    val listed = entries.orEmpty().filter { !it.folder }
    // A media server's tracks in the order chosen (its own, unless another is). A share's are
    // files by name, with no tags to sort by: no choice there.
    val sort = if (server.smb) FolderSort.Name else state.sort
    val tag = s.locale.tag
    val tracks = remember(listed, sort, tag) { sortNetTracks(listed, sort, IcuOrder(tag)) }
    // Tracks of several albums (a server's "All tracks", a mixed folder) show their pictures;
    // one album's show their numbers, its picture being on the folder that led here.
    val covers = remember(tracks) { tracks.mapNotNullTo(HashSet()) { it.art }.size > 1 }
    val current = player.shown?.takeIf { !player.testing }?.path

    // Each folder keeps its place in the list: Up lands where the folder below was opened from.
    val key = level.key(server)
    val list = remember(key) {
        val (i, o) = state.scrolls[key] ?: (0 to 0)
        LazyListState(i, o)
    }
    DisposableEffect(list) { onDispose { state.scrolls[key] = list.firstVisibleItemIndex to list.firstVisibleItemScrollOffset } }
    OnTabReselected(Tab.Network, LocalTabEvents.current) { state.close() }

    LazyColumn(modifier.fillMaxSize(), state = list, contentPadding = PaddingValues(start = 8.dp, end = 8.dp, bottom = 24.dp)) {
        item(key = "path", contentType = "path") { PathBar(state) }
        if (tracks.isNotEmpty()) {
            item(key = "actions", contentType = "actions") {
                FlowRow(
                    Modifier.fillMaxWidth().padding(start = 8.dp, end = 8.dp, top = 2.dp, bottom = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    PillButton(s.t("lib.playAll"), primary = true) { state.play(tracks, 0) }
                    PillButton(s.t("common.shuffle"), primary = false) { state.shuffle(tracks) }
                    PillButton(s.t("lib.enqueue"), primary = false) { state.enqueue(tracks) }
                    if (!server.smb && tracks.size > 1) TrackSortChip(sort, FolderSort.network, "lib.trackSort.server", onSelect = { state.sort = it })
                }
            }
        }
        item(key = "messages", contentType = "messages") {
            Column(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                state.error?.let { e ->
                    Text(s.errorText(e), style = Type.body, color = c.alarm, modifier = Modifier.padding(top = 8.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        if (e.code == "networkLogin" && server.smb) QuietLink(s.t("net.signIn"), { state.signIn(server) })
                        QuietLink(s.t("net.retry"), state::load)
                    }
                }
                if (state.loading) Text(s.t("stream.loading"), style = Type.body, color = c.mist, modifier = Modifier.padding(vertical = 16.dp))
                else if (entries != null && entries.isEmpty()) Text(s.t("net.empty"), style = Type.body, color = c.mist, modifier = Modifier.padding(vertical = 16.dp))
            }
        }
        val pinnedHere = state.pinnedHere()
        items(folders, key = { "f:" + it.id }, contentType = { "folder" }) { f ->
            FolderRow(f, pinned = f.id in pinnedHere, onPin = { state.togglePin(f) }) { state.openFolder(f) }
        }
        itemsIndexed(tracks, key = { i, tr -> "t$i:" + tr.id }, contentType = { _, _ -> "track" }) { i, tr ->
            TrackRow(tr, covers, tr.id == current, player.playing) { state.play(tracks, i) }
        }
    }
}

/** Up, then the server and the folders opened in it, each a step back; the open one last, in full. */
@Composable
private fun PathBar(state: NetworkState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val path = state.path
    val scroll = rememberScrollState()
    // The open folder in sight: a deep path runs off the start, not the end.
    LaunchedEffect(path.size, scroll.maxValue) { scroll.scrollTo(scroll.maxValue) }
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button, onClick = state::up),
            contentAlignment = Alignment.Center,
        ) { Ic(R.drawable.ic_arrow_back, c.on, size = 22.dp, label = s.t(if (path.size > 1) "lib.up" else "lib.back")) }
        Row(Modifier.weight(1f).horizontalScroll(scroll), verticalAlignment = Alignment.CenterVertically) {
            path.forEachIndexed { i, lv ->
                val last = i == path.lastIndex
                if (i > 0) Ic(R.drawable.ic_chevron_right, c.mistDim, Modifier.padding(horizontal = 2.dp), size = 16.dp)
                Text(
                    lv.title,
                    style = if (last) Type.label.copy(fontWeight = FontWeight.SemiBold) else Type.label,
                    color = if (last) c.on else c.mist,
                    maxLines = 1,
                    modifier = if (last) Modifier.padding(vertical = 12.dp)
                    else Modifier.clip(RoundedCornerShape(8.dp)).clickable(role = Role.Button) { state.goTo(i) }.padding(horizontal = 4.dp, vertical = 12.dp),
                )
            }
        }
        // The open folder pinned to the top of the server list, or unpinned (not a server's top).
        state.pinned()?.let { on ->
            Box(
                Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button) { state.togglePin() },
                contentAlignment = Alignment.Center,
            ) { Ic(if (on) R.drawable.ic_push_pin_fill else R.drawable.ic_push_pin, if (on) Palette.Brass else c.mist, size = 20.dp, label = s.t(if (on) "net.unpin" else "net.pin")) }
        }
    }
}

/** A folder: its picture (an album's art, a share's cover) or the folder sign, and its name; the
 *  pin when it is pinned. A long press offers to pin it, or unpin it. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FolderRow(f: NetEntry, pinned: Boolean, onPin: () -> Unit, onOpen: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    var menu by remember { mutableStateOf(false) }
    Box {
        Row(
            Modifier.fillMaxWidth().height(TRACK_ROW_HEIGHT).clip(RoundedCornerShape(16.dp))
                .combinedClickable(
                    role = Role.Button,
                    onClickLabel = s.t("lib.openFolder", "name" to f.title),
                    onLongClickLabel = s.t("net.actions", "name" to f.title),
                    onLongClick = { menu = true },
                    onClick = onOpen,
                )
                .padding(start = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Thumb(f.art, 48.dp, RoundedCornerShape(8.dp)) { Ic(R.drawable.ic_folder, Palette.Brass, size = 24.dp) }
            Column(Modifier.weight(1f).padding(start = 12.dp)) {
                Text(f.title, style = Type.bodyLarge.copy(fontWeight = FontWeight.Medium), color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis)
                // A media server's album folder names its artist.
                (f.artist ?: f.albumArtist)?.let { Text(it, style = Type.small, color = c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }
            if (pinned) Ic(R.drawable.ic_push_pin_fill, Palette.Brass, Modifier.padding(end = 4.dp), size = 16.dp, label = s.t("net.pinnedOne"))
            Ic(R.drawable.ic_chevron_right, c.mistDim, Modifier.padding(end = 12.dp), size = 20.dp)
        }
        DropdownMenu(menu, onDismissRequest = { menu = false }, containerColor = sheetColor(), shape = RoundedCornerShape(16.dp)) {
            PinItem(pinned) {
                menu = false
                onPin()
            }
        }
    }
}

/**
 * A track: its number (the playing mark when it plays) or, in a folder of several albums' tracks,
 * its picture; the title with the format as a small badge, the artist under it, the
 * length when the server says it. No heart and no playlist swipe: it isn't a library file.
 */
@Composable
private fun TrackRow(tr: NetEntry, cover: Boolean, current: Boolean, playing: Boolean, onPlay: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val live = LocalLive.current
    Row(
        Modifier.fillMaxWidth().height(TRACK_ROW_HEIGHT).clip(RoundedCornerShape(16.dp))
            .then(if (current) Modifier.background(c.raised) else Modifier)
            .clickable(role = Role.Button, onClick = onPlay)
            .padding(start = 8.dp, end = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val mark = @Composable { Ic(if (playing) R.drawable.ic_graphic_eq else R.drawable.ic_pause_fill, live.text, size = 16.dp, label = s.t(if (playing) "common.playing" else "common.paused")) }
        if (cover) {
            val shape = RoundedCornerShape(9.dp)
            Box {
                Thumb(tr.art, 42.dp, shape) { Ic(R.drawable.ic_music_note, c.mistDim, size = 20.dp) }
                // The current track's picture goes dark under a ring in the signal's colour, the mark on it.
                if (current) {
                    Box(
                        Modifier.size(42.dp).clip(shape).background(c.raised.copy(alpha = 0.55f)).border(1.5.dp, live.live, shape),
                        contentAlignment = Alignment.Center,
                    ) { mark() }
                }
            }
        } else {
            Box(Modifier.width(30.dp), contentAlignment = Alignment.CenterEnd) {
                if (current) mark()
                else Text(tr.trackNumber?.let { s.num(it) } ?: "–", style = Type.figures, color = c.mistDim, textAlign = TextAlign.End)
            }
        }
        Column(Modifier.weight(1f).padding(start = 12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                MarqueeText(tr.title, TitleStyle, color = if (current) live.text else c.on, modifier = Modifier.weight(1f, fill = false))
                tr.format?.let { FormatBadge(it) }
            }
            val sub = listOfNotNull(tr.artist ?: tr.albumArtist, tr.album.takeIf { !cover }).joinToString(" — ")
            if (sub.isNotEmpty()) Text(sub, style = Type.caption, color = c.mistDim, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        tr.duration?.takeIf { it > 0 }?.let {
            Text(clock(it), style = Type.figures, color = if (current) live.text else c.mist, textAlign = TextAlign.End, modifier = Modifier.padding(start = 8.dp).width(40.dp))
        }
    }
}

/** "FLAC 24/96", "DSF": what the file is, small and outlined, after the title. */
@Composable
private fun FormatBadge(text: String) {
    val c = LocalTokens.current.colors
    val shape = RoundedCornerShape(4.dp)
    Text(
        text,
        style = Type.caption.copy(fontWeight = FontWeight.SemiBold),
        color = c.mist,
        maxLines = 1,
        modifier = Modifier.padding(start = 8.dp).border(1.dp, c.outline, shape).padding(horizontal = 5.dp),
    )
}

/** A picture an entry names ([art]), fetched by the core when the row is drawn; [fallback] under it,
 *  seen until it is in, or when there is none. */
@Composable
private fun Thumb(art: String?, size: Dp, shape: RoundedCornerShape, fallback: @Composable () -> Unit) {
    val c = LocalTokens.current.colors
    Box(Modifier.size(size).clip(shape).background(c.raised), contentAlignment = Alignment.Center) {
        fallback()
        if (art != null) {
            val model = remember(art) { NetworkArt(art) }
            AsyncImage(model = model, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        }
    }
}

private val TitleStyle = Type.bodyLarge.copy(fontWeight = FontWeight.Medium)
