package dev.local.hifi.ui.library

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil3.compose.AsyncImage
import dev.local.hifi.R
import dev.local.hifi.core.Album
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.LibraryState
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.artistLabel
import dev.local.hifi.core.clock
import dev.local.hifi.core.khz
import dev.local.hifi.core.longDuration
import dev.local.hifi.core.resolution
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.theme.BarlowSemiCondensed
import dev.local.hifi.ui.theme.LocalLive
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Palette
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass

/**
 * An album's page (Library.svelte's `openAlbum`): Back, the cover, the title with the album's
 * heart, the artist, the facts and the format, Play / Shuffle / Add to queue, and the tracks.
 * A track tapped plays the album from it.
 */
@Composable
fun AlbumPage(album: Album, library: LibraryState, player: PlayerState, onBack: () -> Unit) {
    val s = LocalStrings.current
    val t = LocalTokens.current
    val c = t.colors
    val tracks = remember(album, library.tracks) { library.tracksOf(album) }
    val paths = remember(tracks) { tracks.map { it.path } }
    val current = player.now?.path
    val marks = player.marks
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 24.dp)) {
        item(key = "back") {
            Row(
                Modifier.padding(top = 4.dp).height(40.dp).clip(RoundedCornerShape(20.dp))
                    .clickable(role = Role.Button, onClick = onBack).padding(start = 4.dp, end = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Ic(R.drawable.ic_arrow_back, c.on, size = 20.dp)
                Text(s.t("lib.back"), style = Type.label, color = c.on, modifier = Modifier.padding(start = 6.dp))
            }
        }
        item(key = "head") {
            Column(Modifier.fillMaxWidth().padding(top = 8.dp)) {
                val corner = RoundedCornerShape(if (t.look == Look.Glass) 28.dp else 24.dp)
                Box(Modifier.fillMaxWidth(0.72f).aspectRatio(1f).align(Alignment.CenterHorizontally).clip(corner).background(c.raised), contentAlignment = Alignment.Center) {
                    Text(album.title.take(1), fontFamily = BarlowSemiCondensed, fontSize = 64.sp, color = c.mistDim)
                    if (album.hasCover) {
                        AsyncImage(
                            model = AlbumCover(album.id, small = false),
                            contentDescription = s.t("common.cover", "album" to album.title),
                            contentScale = ContentScale.Crop,
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
                Row(Modifier.fillMaxWidth().padding(top = 18.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(album.title, style = Type.title, color = c.on, modifier = Modifier.weight(1f))
                    val fav = marks.album(album.id)
                    Box(
                        Modifier.padding(start = 8.dp).size(44.dp).clip(CircleShape)
                            .clickable(role = Role.Button, onClick = { marks.setAlbumFavorite(album.id, !fav) }),
                        contentAlignment = Alignment.Center,
                    ) {
                        Ic(if (fav) R.drawable.ic_favorite_fill else R.drawable.ic_favorite, c.on, label = s.t(if (fav) "fav.removeAlbum" else "fav.addAlbum"))
                    }
                }
                Text(s.artistLabel(album.artist), style = Type.bodyLarge, color = c.mist, modifier = Modifier.padding(top = 2.dp))
                Text(
                    s.list(album.year, album.genre, s.tn("lib.nTracks", album.trackCount), s.longDuration(album.duration)),
                    style = Type.body,
                    color = c.mist,
                    modifier = Modifier.padding(top = 8.dp),
                )
                val res = album.maxBits?.let { b -> s.resolution(b, album.maxRate) + if (b == 1) "" else " ${s.t("unit.khz")}" }
                Text(
                    s.list(album.format, res, if (album.hiRes) "hi-res" else null),
                    style = Type.body,
                    color = if (album.hiRes) Palette.Porcelain else c.mist,
                    modifier = Modifier.padding(top = 2.dp),
                )
                Row(Modifier.padding(top = 18.dp, bottom = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    PillButton(s.t("common.play"), primary = true) { player.playPaths(paths, 0) }
                    PillButton(s.t("common.shuffle"), primary = false) { player.playShuffled(paths) }
                    PillButton(s.t("lib.enqueue"), primary = false) { player.enqueue(paths) }
                }
            }
        }
        itemsIndexed(tracks, key = { _, tr -> tr.path }) { i, tr ->
            TrackRow(tr, current = tr.path == current, playing = player.playing) { player.playPaths(paths, i) }
        }
    }
}

/** A row of the album's tracks: number (or the playing mark), title, length, format. */
@Composable
private fun TrackRow(tr: LibTrack, current: Boolean, playing: Boolean, onPlay: () -> Unit) {
    val s = LocalStrings.current
    val t = LocalTokens.current
    val c = t.colors
    val live = LocalLive.current
    Row(
        Modifier.fillMaxWidth().heightIn(min = 56.dp).clip(RoundedCornerShape(16.dp))
            .then(if (current) Modifier.background(c.raised) else Modifier)
            .clickable(role = Role.Button, onClick = onPlay)
            .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.width(30.dp)) {
            if (current) Ic(if (playing) R.drawable.ic_graphic_eq else R.drawable.ic_pause_fill, live.text, size = 18.dp)
            else Text(tr.trackNumber?.let { s.num(it) } ?: "–", style = Type.figures, color = c.mist)
        }
        Column(Modifier.weight(1f)) {
            Text(tr.title, style = Type.bodyLarge, color = if (current) live.text else c.on, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(trackFormat(s, tr), style = Type.caption, color = c.mistDim, maxLines = 1)
        }
        Text(clock(tr.duration), style = Type.figures, color = c.mist, modifier = Modifier.padding(start = 12.dp))
    }
}

/** "FLAC 24/96", "MP3": TrackTable.svelte's format column. */
private fun trackFormat(s: Strings, tr: LibTrack): String = tr.format + when {
    !tr.lossless || tr.sampleRate == 0 -> ""
    tr.bits != null -> " ${s.resolution(tr.bits, tr.sampleRate)}"
    else -> " ${s.khz(tr.sampleRate)} ${s.t("unit.khz")}"
}

/** The library's buttons: the main action filled in porcelain, the others outlined (glass in that look). */
@Composable
fun PillButton(label: String, primary: Boolean, onClick: () -> Unit) {
    val t = LocalTokens.current
    val c = t.colors
    val shape = RoundedCornerShape(22.dp)
    val surface = when {
        primary -> Modifier.clip(shape).background(c.selected)
        t.look == Look.Glass -> Modifier.glass(shape, blur = false)
        else -> Modifier.clip(shape).border(1.dp, c.outline, shape)
    }
    Box(
        Modifier.heightIn(min = 44.dp).widthIn(min = 64.dp).then(surface).clip(shape)
            .clickable(role = Role.Button, onClick = onClick).padding(horizontal = 18.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(label, style = Type.label, color = if (primary) c.onSelected else c.on, maxLines = 1)
    }
}
