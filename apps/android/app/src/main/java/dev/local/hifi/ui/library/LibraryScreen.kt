package dev.local.hifi.ui.library

import androidx.activity.compose.BackHandler
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.PlayedFrom
import dev.local.hifi.core.MarksStore
import dev.local.hifi.core.AlbumGroup
import dev.local.hifi.core.GotoResult
import dev.local.hifi.core.IcuOrder
import dev.local.hifi.core.LibView
import dev.local.hifi.core.LibraryGoto
import dev.local.hifi.core.filePath
import dev.local.hifi.core.parentOf
import dev.local.hifi.core.AlbumChecks
import dev.local.hifi.core.LibraryState
import dev.local.hifi.core.NO_GENRE
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.TrackSort
import dev.local.hifi.core.artistLabel
import dev.local.hifi.core.errorText
import dev.local.hifi.core.favTracksIn
import dev.local.hifi.core.nextTrackSort
import dev.local.hifi.core.resolveGoto
import dev.local.hifi.core.searchTerm
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.ChipText
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.Toasts
import dev.local.hifi.ui.components.ToolChip
import dev.local.hifi.ui.components.closesSwipes
import dev.local.hifi.ui.shell.AppSheet
import dev.local.hifi.ui.shell.LocalTabEvents
import dev.local.hifi.ui.shell.OnTabReselected
import dev.local.hifi.ui.shell.Tab
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type

/**
 * The library tab (Library.svelte on a phone): the toolbar over the albums grid, the artists or
 * genres with their index, the track list, an album's page, and the Folders sheet; on an empty
 * library, what to do.
 */
@Composable
fun LibraryScreen(
    library: LibraryState,
    player: PlayerState,
    nav: LibraryNav,
    picker: PlaylistPickerState,
    playlists: PlaylistsState,
    toasts: Toasts,
    checks: AlbumChecks,
    modifier: Modifier = Modifier,
) {
    val s = LocalStrings.current
    val status = library.status
    KeepLibraryLists(library, player.marks, nav)
    ApplyGoto(library, nav, player.marks)
    val open = nav.album?.let { id -> library.albums.find { it.id == id } }
    // A playlist's page, in the Playlists section.
    val playlistOpen = nav.view == LibView.Playlists && open == null && playlists.open != null
    BackHandler(enabled = open != null) { nav.leaveAlbum() }
    BackHandler(enabled = playlistOpen) { playlists.leavePage() }
    // (Registered after the page's: Back ends the editing first, as Done does, then leaves.)
    BackHandler(enabled = playlistOpen && playlists.editing) { playlists.editing = false }
    OnTabReselected(Tab.Library, LocalTabEvents.current) {
        when {
            nav.album != null -> nav.leaveAlbum()
            playlistOpen -> playlists.leavePage()
            nav.view == LibView.Tracks -> nav.tracksList.animateScrollToItem(0)
            // (Back where the section starts.)
            nav.view == LibView.Folders -> nav.folder = null
            else -> nav.grid.animateScrollToItem(0)
        }
    }
    // A picker or sheet opening closes a row left open.
    LaunchedEffect(picker.request, nav.foldersOpen, playlists.editing) { nav.swipes.closeAll() }

    Column(modifier.fillMaxSize().closesSwipes(nav.swipes)) {
        // An open album or playlist has its own Back; the sections, search and filters belong to the lists.
        if (open == null && !playlistOpen) LibraryToolbar(nav, library, player)
        val empty = status != null && status.tracks == 0 && status.scanning == null
        // Switch the whole album page with the toolbar and list in the same frame.
        if (open != null && !empty) {
            AlbumPage(open, library, player, nav, picker, checks)
        } else {
            val page = when {
                nav.view == LibView.Playlists && open == null -> Page.Playlists
                empty -> Page.Empty
                nav.view == LibView.Tracks -> Page.Tracks
                nav.view == LibView.Folders -> Page.Folders
                else -> Page.Browse
            }
            Crossfade(page, animationSpec = tween(180), modifier = Modifier.weight(1f).fillMaxWidth(), label = "library") { section ->
                when (section) {
                    Page.Playlists -> PlaylistsSection(playlists, library, player, nav, toasts)
                    Page.Empty -> EmptyLibrary(library)
                    Page.Tracks -> TracksList(nav, player, picker)
                    Page.Folders -> FoldersPage(nav, library, player, picker, nothingText(s, nav))
                    Page.Browse -> Browse(nav, library, player)
                }
            }
        }
    }
    if (nav.foldersOpen && status != null) {
        AppSheet(onDismiss = { nav.foldersOpen = false }) { FoldersSheet(library) }
    }
}

private enum class Page { Playlists, Empty, Tracks, Folders, Browse }

/** What to say when a list is empty: the search found nothing, nothing carries a heart yet, or nothing at all. */
private fun nothingText(s: Strings, nav: LibraryNav): String = when {
    searchTerm(nav.query).isNotEmpty() -> s.t("lib.nothingFor", "q" to nav.query.trim())
    nav.favOnly -> s.t(if (nav.view == LibView.Tracks || nav.view == LibView.Folders) "fav.noTracks" else "fav.noAlbums")
    else -> s.t("lib.nothing")
}

/**
 * "Go to the album / artist" from the player: applied once the library has loaded (it may have
 * only just been opened). Filters that would hide the album are switched off.
 */
@Composable
private fun ApplyGoto(library: LibraryState, nav: LibraryNav, marks: MarksStore) {
    val s = LocalStrings.current
    LaunchedEffect(nav, library) {
        snapshotFlow { Triple(nav.goto, library.status, library.tracks) }.collect { (g, status, tracks) ->
            if (g == null || g.n == nav.gotoApplied || status == null || (status.folders.isNotEmpty() && tracks.isEmpty())) return@collect
            nav.gotoApplied = g.n
            val order = IcuOrder(s.locale.tag)
            val same = { a: String?, b: String? -> a != null && b != null && order.compare(a, b) == 0 }
            nav.query = ""
            // The folder its file is in, in the Folders section (not in the library: its album, if any).
            if (g.kind == LibraryGoto.Kind.Folder) {
                val track = library.trackOf(g.path)
                if (track != null) {
                    if (!track.hiRes) nav.hiResOnly = false
                    if (!marks.fav(track.path)) nav.favOnly = false
                    nav.leaveAlbum()
                    nav.view = LibView.Folders
                    nav.folder = parentOf(filePath(track.path))
                    return@collect
                }
            }
            val (album, result) = resolveGoto(g, library.albums, tracks, same)
            if (album != null) {
                if (!album.hiRes) nav.hiResOnly = false
                val favAlbum = marks.album(album.id) || library.tracksOf(album).any { marks.fav(it.path) }
                if (!favAlbum) nav.favOnly = false
            }
            when (result) {
                is GotoResult.OpenAlbum -> nav.openAlbum(result.album)
                is GotoResult.ShowArtist -> {
                    nav.leaveAlbum()
                    nav.view = LibView.Artists
                    nav.artist = result.name
                }
                is GotoResult.Search -> {
                    nav.leaveAlbum()
                    nav.view = LibView.Albums
                    nav.query = result.query
                }
                GotoResult.Nothing -> Unit
            }
            nav.grid.scrollToItem(0)
        }
    }
}

/** The albums (all, or an artist's or a genre's with the index of them above). */
@Composable
private fun Browse(nav: LibraryNav, library: LibraryState, player: PlayerState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val marks = player.marks
    val view = nav.view
    val shelf = nav.shelf
    // Which album plays, for its tile's "Playing".
    val playingAlbum = if (player.playing) player.now?.let { library.albumOfPath[it.path] } else null
    val favTracks by remember(marks, library) { derivedStateOf { favTracksIn(marks.tracks.filterValues { it.fav }.keys, library.albumOfPath) } }
    // Another section, artist, search, filter or order: the grid starts at its top (coming back
    // to the tab, or from an album, it stays where it was). Asked once the new list is there, and
    // as a request for the next layout: the grid would otherwise keep the album at its top in
    // sight wherever the new order puts it.
    val shelfKey = listOf(view, nav.artist, nav.genre, nav.albumInputs)
    LaunchedEffect(shelfKey) {
        if (nav.lastShelfKey != null && nav.lastShelfKey != shelfKey) nav.grid.requestScrollToItem(0)
        nav.lastShelfKey = shelfKey
    }
    LazyVerticalGrid(
        columns = GridCells.Fixed(2),
        state = nav.grid,
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(14.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        if (view == LibView.Artists || view == LibView.Genres) {
            item(span = { GridItemSpan(maxLineSpan) }, key = "index", contentType = "index") {
                GroupIndex(nav, if (view == LibView.Artists) nav.artistGroups else nav.genreGroups, view)
            }
        }
        if (shelf.isEmpty()) {
            // (Nothing said before the first lists are worked out.)
            if (nav.albumsReady) item(span = { GridItemSpan(maxLineSpan) }, key = "none", contentType = "none") {
                Text(nothingText(s, nav), style = Type.body, color = c.mist, modifier = Modifier.padding(vertical = 16.dp))
            }
        } else {
            items(shelf, key = { it.id }, contentType = { "album" }) { a ->
                AlbumTile(a, playing = a.id == playingAlbum, favorite = marks.album(a.id), favTracks = favTracks[a.id] ?: 0, onOpen = nav::openAlbum)
            }
        }
    }
}

/** Artists or genres as a row of chips that scrolls sideways: "All" first, unnamed last. */
@Composable
private fun GroupIndex(nav: LibraryNav, groups: List<AlbumGroup>, view: LibView) {
    val s = LocalStrings.current
    val artists = view == LibView.Artists
    val picked = if (artists) nav.artist else nav.genre
    fun pick(name: String?) {
        if (artists) nav.artist = name else nav.genre = name
    }
    // The chosen one in sight (chosen from elsewhere: the player's "go to artist").
    LaunchedEffect(picked, groups) {
        val at = groups.indexOfFirst { it.name == picked }.takeIf { it >= 0 }?.plus(1) ?: return@LaunchedEffect
        val info = nav.chips.layoutInfo
        if (info.visibleItemsInfo.none { it.index == at && it.offset >= 0 && it.offset + it.size <= info.viewportEndOffset }) nav.chips.animateScrollToItem(at)
    }
    LazyRow(state = nav.chips, horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
        item(key = "\u0000all") {
            GroupChip(s.t(if (artists) "lib.allArtists" else "lib.allGenres"), nav.albumsShown.size, picked == null) { pick(null) }
        }
        items(groups.size, key = { groups[it].name }) { i ->
            val g = groups[i]
            GroupChip(groupLabel(s, g.name), g.albums.size, picked == g.name) { pick(g.name) }
        }
    }
}

/** A group name as shown: the untagged artist and "no genre" in the UI language. */
private fun groupLabel(s: Strings, name: String) = if (name == NO_GENRE) s.t("lib.noGenre") else s.artistLabel(name)

@Composable
private fun GroupChip(label: String, count: Int, on: Boolean, onClick: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    ToolChip(onClick = onClick, on = on, role = Role.Tab) {
        ChipText(label, on)
        Text(s.num(count), style = Type.figures, color = c.mistDim)
    }
}

/** Every track (or what the search and filters leave), sortable by number, title, time and heart. */
@Composable
private fun TracksList(nav: LibraryNav, player: PlayerState, picker: PlaylistPickerState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val tracks = nav.tracksShown
    val current = player.shown?.path
    val playing = player.playing
    val marks = player.marks
    LaunchedEffect(nav) { snapshotFlow { nav.tracksList.isScrollInProgress }.collect { if (it) nav.swipes.closeAll() } }
    // Another search, filter or order: the list starts at its top (as the grid does).
    val listKey = nav.trackInputs
    LaunchedEffect(listKey) {
        if (nav.lastTracksKey != null && nav.lastTracksKey != listKey) nav.tracksList.requestScrollToItem(0)
        nav.lastTracksKey = listKey
    }
    if (tracks.isEmpty()) {
        if (nav.tracksReady) Text(nothingText(s, nav), style = Type.body, color = c.mist, modifier = Modifier.padding(horizontal = 16.dp, vertical = 16.dp))
        return
    }
    // The column heads stay over the list (the web's sticky ones), outside it: the rows scroll
    // under nothing, so no ground is painted behind the heads (it showed as a band over the glass).
    Column(Modifier.fillMaxSize()) {
        SortHeader(nav, Modifier.padding(horizontal = 8.dp))
        TrackRows(nav, tracks, current, playing, marks, player, picker)
    }
}

@Composable
private fun TrackRows(nav: LibraryNav, tracks: List<dev.local.hifi.core.LibTrack>, current: String?, playing: Boolean, marks: MarksStore, player: PlayerState, picker: PlaylistPickerState) {
    LazyColumn(Modifier.fillMaxSize(), state = nav.tracksList, contentPadding = PaddingValues(start = 8.dp, end = 8.dp, bottom = 16.dp)) {
        itemsIndexed(tracks, key = { _, tr -> tr.path }, contentType = { _, _ -> "track" }) { i, tr ->
            TrackLine(tr, tr.path == current, playing, marks, picker, nav.swipes, onPlay = { player.playPaths(nav.tracksShown.map { it.path }, i, PlayedFrom(PlayedFrom.Kind.Tracks)) }, cover = true)
        }
    }
}

/** The list's column heads, as TrackTable's on a phone: a tap sorts by that column, again turns it round. */
@Composable
private fun SortHeader(nav: LibraryNav, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val t = LocalTokens.current
    val c = t.colors
    val key = nav.trackSort
    val asc = nav.trackAsc
    fun sortBy(k: TrackSort) {
        val (next, up) = nextTrackSort(key, asc, k)
        nav.trackSort = next
        nav.trackAsc = up
    }

    @Composable
    fun Head(k: TrackSort, label: String, modifier: Modifier, align: TextAlign = TextAlign.Start) {
        val on = key == k
        Text(
            label + if (on) (if (asc) " ▲" else " ▼") else "",
            style = if (on) Type.small.copy(fontWeight = FontWeight.SemiBold) else Type.small,
            color = if (on) c.on else c.mist,
            textAlign = align,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            // 48 dp tall: the row of headers is a row of targets, each a finger's height.
            modifier = modifier.clip(RoundedCornerShape(8.dp)).clickable(role = Role.Button) { sortBy(k) }.heightIn(min = 48.dp).wrapContentHeight(),
        )
    }
    Row(modifier.fillMaxWidth().padding(start = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        // Over the covers: no head (the rows of every album show no numbers to sort by).
        Spacer(Modifier.width(ROW_COVER_SIZE))
        Head(TrackSort.Title, s.t("col.title"), Modifier.weight(1f).padding(start = 12.dp))
        // (At least the rows' time column; wider when the word is, as "Время" in Material's type.)
        Head(TrackSort.Duration, s.t("col.duration"), Modifier.padding(start = 8.dp).widthIn(min = 40.dp), TextAlign.End)
        val favOn = key == TrackSort.Fav
        Box(
            Modifier.size(48.dp).clip(RoundedCornerShape(8.dp)).clickable(role = Role.Button, onClickLabel = s.t("col.fav")) { sortBy(TrackSort.Fav) },
            contentAlignment = Alignment.Center,
        ) {
            Ic(if (favOn) R.drawable.ic_favorite_fill else R.drawable.ic_favorite, if (favOn) c.on else c.mist, size = 14.dp, label = s.t("col.fav"))
        }
    }
}

/** Nothing found: where the music has to be, "Rescan" and "Add folder" (Android's own words). */
@Composable
private fun EmptyLibrary(library: LibraryState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
        Column(Modifier.fillMaxWidth().padding(top = 32.dp, start = 24.dp, end = 24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Ic(R.drawable.ic_grid_view, c.mistDim, size = 40.dp)
            Text(s.t("lib.empty"), style = Type.section, color = c.on, textAlign = TextAlign.Center, modifier = Modifier.padding(top = 16.dp))
            Text(s.t("lib.emptyAndroid"), style = Type.body, color = c.mist, textAlign = TextAlign.Center, modifier = Modifier.padding(top = 6.dp))
            Row(Modifier.padding(top = 20.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                PillButton(s.t("common.rescan"), primary = true, onClick = library::rescan)
                PillButton(s.t("lib.addFolder"), primary = false, onClick = library::pickFolder)
            }
            library.pickError?.let {
                Text(s.errorText(it), style = Type.body, color = c.alarm, textAlign = TextAlign.Center, modifier = Modifier.padding(top = 12.dp))
            }
        }
    }
}
