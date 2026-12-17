package dev.local.hifi.ui.library

import dev.local.hifi.core.volumeOf
import dev.local.hifi.core.isStorageRoot
import androidx.activity.compose.BackHandler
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.produceState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import dev.local.hifi.R
import dev.local.hifi.core.PlayedFrom
import dev.local.hifi.core.FolderNode
import dev.local.hifi.core.FolderTree
import dev.local.hifi.core.IcuOrder
import dev.local.hifi.core.sortFolderTracks
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.LibraryState
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.engineError
import dev.local.hifi.core.entry
import dev.local.hifi.core.errorText
import dev.local.hifi.core.folderLabel
import dev.local.hifi.core.isInside
import dev.local.hifi.core.longDuration
import dev.local.hifi.core.resolution
import dev.local.hifi.core.searchTerm
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.shell.AppSheet
import dev.local.hifi.ui.theme.LocalLive
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Palette
import dev.local.hifi.ui.theme.Type
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.launch

/** A search's finds: the folders and the tracks, for the term they were looked for with. */
private class FolderSearch(val term: String, val hits: Pair<List<FolderNode>, List<LibTrack>>)

/** Everything below [this] as "Play" plays it: each folder's tracks in the order chosen on the toolbar. */
fun FolderNode.inOrder(nav: LibraryNav, tag: String): List<LibTrack> {
    val sort = nav.folderSort
    val order = IcuOrder(tag)
    return allTracks { sortFolderTracks(it, sort, order) }
}

/** The folder the Folders section shows: the one kept, if it is still there, else the nearest one above it. */
fun shownFolder(tree: FolderTree, kept: String?): FolderNode? = tree.nearest(kept)

/**
 * The Folders section: where it is (Up and
 * the path, each folder of it a step back), "Play all" and "Shuffle" for everything below, then
 * the folders (a tap opens one, a long press or the dots offer its actions) and the files right
 * in it (a tap plays this folder's files from that one). A search looks through everything below.
 */
@Composable
fun FoldersPage(nav: LibraryNav, library: LibraryState, player: PlayerState, picker: PlaylistPickerState, nothing: String) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    // (Worked out off the main thread in KeepLibraryLists: nothing is said until it is there.)
    val tree = nav.folderTree ?: return
    val node = shownFolder(tree, nav.folder)
    val term = searchTerm(nav.query)
    val current = player.shown?.path
    // The folders the playing track is in, by the tree (not by path: a library folder inside another has its own tracks).
    val playingChain = remember(tree, current) { current?.let { tree.folderOf(it) }?.chain()?.toSet().orEmpty() }

    // Back climbs a level, until where the section starts.
    BackHandler(enabled = node != null && node != tree.start) { nav.folder = node?.let { tree.up(it) }?.path }

    // Each folder keeps its own place in the list: "Up" lands where the folder below was.
    val key = node?.path ?: ""
    val list = remember(key) {
        val (i, o) = nav.folderScroll[key] ?: (0 to 0)
        LazyListState(i, o)
    }
    DisposableEffect(list) { onDispose { nav.folderScroll[key] = list.firstVisibleItemIndex to list.firstVisibleItemScrollOffset } }
    LaunchedEffect(list) { snapshotFlow { list.isScrollInProgress }.collect { if (it) nav.swipes.closeAll() } }

    // The search runs off the main thread (a whole library's folders and tracks); the last
    // answer stays in sight until the next one is there.
    val found by produceState<FolderSearch?>(null, tree, node, term) {
        value = if (term.isEmpty()) null else withContext(Dispatchers.Default) { FolderSearch(term, tree.search(node, term)) }
    }
    val results = found?.takeIf { term.isNotEmpty() }
    val folders: List<FolderNode> = if (term.isNotEmpty()) results?.hits?.first.orEmpty() else node?.folders ?: tree.roots
    val inFolder: List<LibTrack> = if (term.isNotEmpty()) results?.hits?.second.orEmpty() else node?.tracks.orEmpty()
    // In the order chosen on the toolbar (the files by name, unless another is), the same that "Play" plays them in.
    val sort = nav.folderSort
    val tag = s.locale.tag
    val tracks = remember(inFolder, sort, tag) { sortFolderTracks(inFolder, sort, IcuOrder(tag)) }
    // The toolbar's count says what the list shows (a search's finds, while there is one).
    SideEffect { nav.folderFound = results?.hits?.let { (f, t) -> f.size to t.size } }

    // The path and the buttons scroll with the list: on a short screen (a phone on its side, a
    // track in the mini player) the folders stay reachable.
    LazyColumn(Modifier.fillMaxSize(), state = list, contentPadding = PaddingValues(start = 8.dp, end = 8.dp, bottom = 16.dp)) {
        if (node != null) item(key = "path", contentType = "path") { PathBar(tree, node, nav) }
        if (node != null && term.isEmpty()) {
            item(key = "actions", contentType = "actions") {
                Row(Modifier.fillMaxWidth().padding(start = 8.dp, top = 2.dp, bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    PillButton(s.t("lib.playAll"), primary = true) { player.playPaths(node.inOrder(nav, tag).map { it.path }, 0, PlayedFrom(PlayedFrom.Kind.Folder, node.path), playOn = true) }
                    PillButton(s.t("common.shuffle"), primary = false) { player.playShuffled(node.inOrder(nav, s.locale.tag).map { it.path }, PlayedFrom(PlayedFrom.Kind.Folder, node.path)) }
                    Text(
                        s.list(s.tn("lib.nTracks", node.trackCount), s.longDuration(node.duration)),
                        style = Type.small,
                        color = c.mist,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    // The open folder's own actions (with one library folder, the top one is never a row).
                    Box(Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button) { nav.folderMenu = node.path }, contentAlignment = Alignment.Center) {
                        Ic(R.drawable.ic_more_vert, c.mist, size = 20.dp, label = s.t("lib.folderActions"))
                    }
                }
            }
        }
        if (folders.isEmpty() && tracks.isEmpty()) {
            // (Nothing said while a search is still looking.)
            if (term.isEmpty() || results != null) item(key = "none", contentType = "none") {
                Text(nothing, style = Type.body, color = c.mist, modifier = Modifier.padding(horizontal = 8.dp, vertical = 16.dp))
            }
        }
        items(folders, key = { "f:" + it.path }, contentType = { "folder" }) { f ->
            // The top list names each library folder in full ("Internal storage / Music").
            val label = if (f.parent == null && node == null) folderLabel(f.path) { s.volumeLabel(it.internal) } else f.name
            FolderRow(
                f,
                label,
                // (Only while it plays: a paused or waiting track marks nothing.)
                playing = player.playing && f in playingChain,
                onOpen = {
                    nav.query = ""
                    nav.folder = f.path
                },
                onMenu = { nav.folderMenu = f.path },
            )
        }
        itemsIndexed(tracks, key = { _, tr -> "t:" + tr.path }, contentType = { _, _ -> "track" }) { i, tr ->
            TrackLine(
                tr,
                tr.path == current,
                player.playing,
                player.marks,
                picker,
                nav.swipes,
                // (A search's finds are no folder's files in order: they stop at their end.)
                onPlay = { player.playPaths(tracks.map { it.path }, i, (node ?: tree.folderOf(tr.path))?.let { PlayedFrom(PlayedFrom.Kind.Folder, it.path) }, playOn = term.isEmpty()) },
                // Found by a search: the folder it is in, under the title.
                sub = if (term.isNotEmpty()) tree.folderOf(tr.path)?.name else null,
                cover = true,
            )
        }
    }
    // (A folder gone meanwhile, by a scan or a filter: no sheet.)
    nav.folderMenu?.let { tree.find(it) }?.let { f ->
        AppSheet(onDismiss = { nav.folderMenu = null }) { FolderActions(f, nav, library, player, picker) }
    }
}

/** Up, then the path from where the section starts, each folder of it a step back; the open one last, in full. */
@Composable
private fun PathBar(tree: FolderTree, node: FolderNode, nav: LibraryNav) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val chain = node.chain()
    val scroll = rememberScrollState()
    // The open folder in sight: a deep path runs off the left edge, not the right.
    LaunchedEffect(node.path, scroll.maxValue) { scroll.scrollTo(scroll.maxValue) }
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(start = if (node == tree.start) 8.dp else 0.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        if (node != tree.start) {
            Box(
                Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button) { nav.folder = tree.up(node)?.path },
                contentAlignment = Alignment.Center,
            ) { Ic(R.drawable.ic_arrow_back, c.on, size = 22.dp, label = s.t("lib.up")) }
        }
        Row(Modifier.weight(1f).horizontalScroll(scroll), verticalAlignment = Alignment.CenterVertically) {
            // Where the section starts: which storage it is on, then its name.
            if (node == tree.start) {
                folderLabel(node.path) { s.volumeLabel(it.internal) }.substringBeforeLast(" / ", "").takeIf { it.isNotEmpty() }?.let {
                    Text(it, style = Type.label, color = c.mist, maxLines = 1)
                    Ic(R.drawable.ic_chevron_right, c.mistDim, Modifier.padding(horizontal = 2.dp), size = 16.dp)
                }
            }
            chain.forEachIndexed { i, f ->
                val last = i == chain.lastIndex
                if (i > 0) Ic(R.drawable.ic_chevron_right, c.mistDim, Modifier.padding(horizontal = 2.dp), size = 16.dp)
                Text(
                    s.folderTitle(f),
                    style = if (last) Type.label.copy(fontWeight = FontWeight.SemiBold) else Type.label,
                    color = if (last) c.on else c.mist,
                    maxLines = 1,
                    modifier = if (last) Modifier.padding(vertical = 12.dp) else Modifier.clip(RoundedCornerShape(8.dp)).clickable(role = Role.Button) { nav.folder = f.path }.padding(horizontal = 4.dp, vertical = 12.dp),
                )
            }
        }
    }
}

/** "3 folders · 72 tracks", or for a folder of files "12 tracks · 24/96" ("MP3" when lossy). */
fun folderFacts(s: Strings, f: FolderNode): String =
    if (f.folders.isNotEmpty()) s.list(s.tn("lib.nFolders", f.folders.size), s.tn("lib.nTracks", f.trackCount))
    else s.list(s.tn("lib.nTracks", f.trackCount), f.maxBits?.let { s.resolution(it, f.maxRate) } ?: f.format)

/** A folder in the list: its cover (a folder of files) or the folder sign, its name and facts, its actions. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FolderRow(f: FolderNode, label: String, playing: Boolean, onOpen: () -> Unit, onMenu: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val live = LocalLive.current
    Row(
        Modifier.fillMaxWidth().height(TRACK_ROW_HEIGHT).clip(RoundedCornerShape(16.dp))
            .combinedClickable(
                role = Role.Button,
                onClickLabel = s.t("lib.openFolder", "name" to f.name),
                onLongClickLabel = s.t("lib.folderActions"),
                onLongClick = onMenu,
                onClick = onOpen,
            )
            .padding(start = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        FolderThumb(f, 48)
        Column(Modifier.weight(1f).padding(start = 12.dp)) {
            Text(
                label,
                style = Type.bodyLarge.copy(fontWeight = FontWeight.Medium),
                color = if (playing) live.text else c.on,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (playing) Ic(R.drawable.ic_graphic_eq, live.text, size = 14.dp, label = s.t("common.playing"))
                if (f.cue) CueBadge()
                Text(folderFacts(s, f), style = Type.small, color = c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        Box(Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button, onClick = onMenu), contentAlignment = Alignment.Center) {
            Ic(R.drawable.ic_more_vert, c.mist, size = 20.dp, label = s.t("lib.folderActions"))
        }
    }
}

/** A folder of files shows its album's cover; a folder of folders (or one without a cover) the folder sign. */
@Composable
private fun FolderThumb(f: FolderNode, sizeDp: Int) {
    val c = LocalTokens.current.colors
    val shape = RoundedCornerShape(8.dp)
    val cover = f.coverAlbum.takeIf { f.tracks.isNotEmpty() }
    Box(Modifier.size(sizeDp.dp).clip(shape).background(c.raised), contentAlignment = Alignment.Center) {
        if (cover != null) {
            AsyncImage(model = AlbumCover(cover, small = true), contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        } else {
            Ic(R.drawable.ic_folder, Palette.Brass, size = (sizeDp / 2).dp)
        }
    }
}

/** "CUE": the folder's album is a CD image its sheet cuts into tracks. */
@Composable
private fun CueBadge() {
    val c = LocalTokens.current.colors
    val shape = RoundedCornerShape(4.dp)
    Text("CUE", style = Type.caption.copy(fontWeight = FontWeight.SemiBold), color = c.mist, modifier = Modifier.border(1.dp, c.outline, shape).padding(horizontal = 5.dp))
}

/**
 * A folder's actions (its long press or dots): play, shuffle, add to the queue or a playlist,
 * everything below in the order shown; its album's page when it is one album; "Don't show this
 * folder" (not for a library folder itself: those are removed in the Folders sheet).
 */
@Composable
private fun FolderActions(f: FolderNode, nav: LibraryNav, library: LibraryState, player: PlayerState, picker: PlaylistPickerState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val scope = rememberCoroutineScope()
    var asking by remember(f.path) { mutableStateOf(false) }
    var error by remember(f.path) { mutableStateOf<String?>(null) }
    val close = { nav.folderMenu = null }
    val tag = s.locale.tag
    fun paths() = f.inOrder(nav, tag).map { it.path }

    Row(Modifier.fillMaxWidth().padding(bottom = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        FolderThumb(f, 56)
        Column(Modifier.weight(1f).padding(start = 14.dp)) {
            Text(s.folderTitle(f), style = Type.section, color = c.on, maxLines = 3, overflow = TextOverflow.Ellipsis)
            Text(s.list(folderFacts(s, f), s.longDuration(f.duration)), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 2.dp))
        }
    }
    ActionRow(R.drawable.ic_play_arrow_fill, s.t("common.play")) { player.playPaths(paths(), 0, PlayedFrom(PlayedFrom.Kind.Folder, f.path), playOn = true); close() }
    ActionRow(R.drawable.ic_shuffle, s.t("common.shuffle")) { player.playShuffled(paths(), PlayedFrom(PlayedFrom.Kind.Folder, f.path)); close() }
    ActionRow(R.drawable.ic_queue_music, s.t("lib.enqueue")) { player.enqueue(paths()); close() }
    ActionRow(R.drawable.ic_swipe_playlist, s.t("pl.add")) {
        val tracks = f.inOrder(nav, tag)
        close()
        picker.open(tracks.map(LibTrack::entry), s.folderTitle(f), null)
    }
    val album = f.albumId?.let { id -> library.albums.find { it.id == id } }
    if (album != null) ActionRow(R.drawable.ic_album, s.t("lib.openAlbum")) { close(); nav.openAlbum(album) }
    if (f.parent != null) {
        if (!asking) {
            ActionRow(R.drawable.ic_remove_circle, s.t("lib.hideFolder"), tint = c.alarm) { asking = true }
        } else {
            FlowRow(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(s.t("lib.hideFolderAsk", "name" to f.name), style = Type.body, color = c.on, modifier = Modifier.padding(top = 10.dp))
                QuietLink(s.t("lib.skip"), onClick = {
                    scope.launch {
                        try {
                            library.change { librarySkipFolder(f.path) }
                            // Out of a folder now gone from the list.
                            if (nav.folder?.let { isInside(it, f.path) } == true) nav.folder = f.parent.path
                            close()
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            error = s.errorText(engineError(e))
                        }
                    }
                })
                QuietLink(s.t("pl.cancel"), onClick = { asking = false })
            }
            error?.let { Text(it, style = Type.body, color = c.alarm) }
        }
    }
}

@Composable
private fun ActionRow(icon: Int, label: String, tint: androidx.compose.ui.graphics.Color? = null, onClick: () -> Unit) {
    val c = LocalTokens.current.colors
    Row(
        Modifier.fillMaxWidth().heightIn(min = 52.dp).clip(RoundedCornerShape(14.dp)).clickable(role = Role.Button, onClick = onClick).padding(horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Ic(icon, tint ?: c.on, size = 22.dp)
        Text(label, style = Type.bodyLarge, color = tint ?: c.on, modifier = Modifier.padding(start = 16.dp))
    }
}

/** A folder's name; a whole storage (the library scans each whole) by the storage's: "Internal storage", not "0". */
private fun Strings.folderTitle(f: FolderNode): String =
    if (isStorageRoot(f.path)) volumeOf(f.path)?.let { volumeLabel(it.internal) } ?: f.name else f.name
