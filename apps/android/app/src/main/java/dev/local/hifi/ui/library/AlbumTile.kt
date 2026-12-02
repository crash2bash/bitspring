package dev.local.hifi.ui.library

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil3.compose.AsyncImage
import dev.local.hifi.R
import dev.local.hifi.core.Album
import dev.local.hifi.core.artistLabel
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

/** An album in the grid (AlbumTile.svelte): cover, "Playing", title, artist, year and format, hearts. */
@Composable
fun AlbumTile(album: Album, playing: Boolean, favorite: Boolean, favTracks: Int, onOpen: (Album) -> Unit) {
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
            if (favorite || favTracks > 0) {
                val tip = s.sentences(
                    if (favorite) s.t("fav.album") + "." else null,
                    if (favTracks > 0) s.t("fav.tracksIn", "n" to s.num(favTracks)) else null,
                )
                if (favTracks > 0) Text(s.num(favTracks), style = Type.figures, color = if (favorite) c.on else c.mist, modifier = Modifier.padding(end = 3.dp))
                Ic(if (favorite) R.drawable.ic_favorite_fill else R.drawable.ic_favorite, if (favorite) c.on else c.mist, size = 13.dp, label = tip)
            }
        }
    }
}

private val LOSSY = setOf("MP3", "AAC", "Vorbis", "Opus")

/** "24/96" for hi-res (or any album whose bits are known), else the format's name. */
private fun formatBadge(s: Strings, a: Album): String =
    if ((a.hiRes || a.maxBits != null) && a.maxRate > 0) s.resolution(a.maxBits, a.maxRate) else a.format
