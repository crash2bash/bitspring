package dev.local.hifi.ui.library

import androidx.activity.compose.BackHandler
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil3.compose.AsyncImage
import dev.local.hifi.R
import dev.local.hifi.core.Album
import dev.local.hifi.core.LibraryState
import dev.local.hifi.core.MarksStore
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.artistLabel
import dev.local.hifi.core.errorText
import dev.local.hifi.core.resolution
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.shell.LocalTabEvents
import dev.local.hifi.ui.shell.OnTabReselected
import dev.local.hifi.ui.shell.Tab
import dev.local.hifi.ui.theme.BarlowSemiCondensed
import dev.local.hifi.ui.theme.LocalLive
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Palette
import dev.local.hifi.ui.theme.Type

/** Where the library tab is: the album open (its id), if any. Kept by the shell so a second tap
 *  on the tab, Back and the debug extras can reach it. */
class LibraryNav {
    var album by mutableStateOf<String?>(null)
}

/**
 * The library tab, first version: the albums in a grid of two, an album's page, the scan's
 * progress, and on an empty library what to do (Library.svelte on a phone). The other views
 * (artists, tracks, genres, playlists), search and filters come next, in the header row.
 */
@Composable
fun LibraryScreen(library: LibraryState, player: PlayerState, nav: LibraryNav, modifier: Modifier = Modifier) {
    val status = library.status
    val open = nav.album?.let { id -> library.albums.find { it.id == id } }
    BackHandler(enabled = open != null) { nav.album = null }
    val grid = rememberLazyGridState()
    OnTabReselected(Tab.Library, LocalTabEvents.current) {
        if (nav.album != null) nav.album = null else grid.animateScrollToItem(0)
    }
    // Which album plays, for its tile's "Playing".
    val playingAlbum = player.now?.let { library.albumOfPath[it.path] }
    Crossfade(open, animationSpec = tween(180), modifier = modifier, label = "album") { album ->
        when {
            status != null && status.tracks == 0 && status.scanning == null -> EmptyLibrary(library)
            album != null -> AlbumPage(album, library, player, onBack = { nav.album = null })
            else -> AlbumGrid(library, player.marks, playingAlbum, grid) { nav.album = it.id }
        }
    }
}

@Composable
private fun AlbumGrid(library: LibraryState, marks: MarksStore, playingAlbum: String?, state: LazyGridState, onOpen: (Album) -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val status = library.status
    LazyVerticalGrid(
        columns = GridCells.Fixed(2),
        state = state,
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(14.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        item(span = { GridItemSpan(maxLineSpan) }, key = "head", contentType = "head") {
            Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.Bottom) {
                Text(s.t("lib.albums"), style = Type.heading, color = c.on, modifier = Modifier.weight(1f))
                val scanning = status?.scanning
                val line = when {
                    scanning != null && scanning.size == 2 -> s.t("lib.scanning", "done" to s.num(scanning[0]), "total" to s.num(scanning[1]))
                    status != null -> s.tn("lib.nAlbums", library.albums.size)
                    else -> null
                }
                if (line != null) Text(line, style = Type.small, color = c.mist, modifier = Modifier.padding(bottom = 4.dp))
            }
        }
        items(library.albums, key = { it.id }, contentType = { "album" }) { a ->
            AlbumTile(a, playing = a.id == playingAlbum, favorite = marks.album(a.id), favTracks = library.tracksOf(a).count { marks.fav(it.path) }, onOpen = onOpen)
        }
    }
}

/** An album in the grid (AlbumTile.svelte): cover, "Playing", title, artist, year and format, hearts. */
@Composable
private fun AlbumTile(album: Album, playing: Boolean, favorite: Boolean, favTracks: Int, onOpen: (Album) -> Unit) {
    val s = LocalStrings.current
    val t = LocalTokens.current
    val c = t.colors
    val shape = RoundedCornerShape(if (t.look == Look.Glass) 20.dp else 16.dp)
    Column(
        // (Not clipped to the cover's rounded shape: its corner would cut the last line's first letter.)
        Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = { onOpen(album) }),
    ) {
        Box(Modifier.fillMaxWidth().aspectRatio(1f).clip(shape).background(c.raised), contentAlignment = Alignment.Center) {
            Text(album.title.take(1), fontFamily = BarlowSemiCondensed, fontSize = 48.sp, color = c.mistDim)
            if (album.hasCover) {
                // The grid's small copy: a phone's tile is ~500 px; a full cover can be 4000.
                AsyncImage(model = AlbumCover(album.id, small = true), contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
            }
            if (playing) {
                Text(
                    s.t("common.playing"),
                    style = Type.caption,
                    color = LocalLive.current.text,
                    modifier = Modifier.align(Alignment.BottomStart).padding(8.dp)
                        .clip(RoundedCornerShape(8.dp)).background(Color(0xD90E181C)).padding(horizontal = 8.dp, vertical = 2.dp),
                )
            }
        }
        Text(album.title, style = Type.label, color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 8.dp))
        Text(s.artistLabel(album.artist), style = Type.small, color = c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Row(Modifier.padding(top = 2.dp), verticalAlignment = Alignment.CenterVertically) {
            album.year?.let { Text(it, style = Type.figures, color = c.mistDim, modifier = Modifier.padding(end = 8.dp)) }
            Text(
                formatBadge(s, album),
                style = Type.figures,
                color = when {
                    album.hiRes -> Palette.Porcelain
                    album.format in LOSSY -> c.mistDim
                    else -> c.mist
                },
                modifier = Modifier.weight(1f),
            )
            // A filled heart: the album itself is a favourite. A number: that many of its tracks are.
            val fav = favorite
            if (fav || favTracks > 0) {
                if (favTracks > 0) Text(s.num(favTracks), style = Type.figures, color = if (fav) c.on else c.mist, modifier = Modifier.padding(end = 3.dp))
                Ic(if (fav) R.drawable.ic_favorite_fill else R.drawable.ic_favorite, if (fav) c.on else c.mist, size = 13.dp)
            }
        }
    }
}

private val LOSSY = setOf("MP3", "AAC", "Vorbis", "Opus")

/** "24/96" for hi-res (or any album whose bits are known), else the format's name. */
private fun formatBadge(s: dev.local.hifi.i18n.Strings, a: Album): String =
    if ((a.hiRes || a.maxBits != null) && a.maxRate > 0) s.resolution(a.maxBits, a.maxRate) else a.format

/** Nothing found: where the music has to be, "Rescan" and "Add folder" (Android's own words). */
@Composable
private fun EmptyLibrary(library: LibraryState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
        Text(s.t("lib.albums"), style = Type.heading, color = c.on, modifier = Modifier.padding(top = 8.dp, bottom = 24.dp))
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
