package dev.local.hifi.ui.library

import dev.local.hifi.ui.components.MarqueeText
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import coil3.compose.LocalPlatformContext
import coil3.request.ImageRequest
import dev.local.hifi.R
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.MarksStore
import dev.local.hifi.core.PlaylistEntry
import dev.local.hifi.core.clock
import dev.local.hifi.core.entry
import dev.local.hifi.core.markable
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.SwipeAction
import dev.local.hifi.ui.components.SwipeGroup
import dev.local.hifi.ui.components.SwipeRow
import dev.local.hifi.ui.theme.LocalLive
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type

/** A track row's height: one a finger can take hold of to swipe (TrackTable on a phone: 64 px). */
val TRACK_ROW_HEIGHT = 64.dp

/** The heart's swipe (right): favourite, or not any more. */
fun heartSwipe(s: Strings, marks: MarksStore, path: String, on: Boolean): SwipeAction? =
    if (!markable(path)) null
    else SwipeAction(s.t(if (on) "swipe.unfav" else "swipe.fav"), if (on) R.drawable.ic_swipe_heart_off else R.drawable.ic_swipe_heart, SwipeAction.Tone.On) {
        marks.setFavorite(path, !on)
    }

/** The playlist's swipe (left): the picker, for this track. */
fun playlistSwipe(s: Strings, picker: PlaylistPickerState, tr: LibTrack, entry: PlaylistEntry = tr.entry()): SwipeAction =
    SwipeAction(s.t("swipe.playlist"), R.drawable.ic_swipe_playlist) { picker.open(listOf(entry), tr.title, tr.artist ?: tr.albumArtist) }

/**
 * A library track in a list (TrackTable's phone columns): its number (the playing mark when it
 * plays) or its album's cover ([cover]), the title (under it [sub], when given), the length and the heart. Swiped right it
 * takes or leaves the heart, swiped left it goes to a playlist; a tap plays it.
 */
@Composable
fun TrackLine(
    tr: LibTrack,
    current: Boolean,
    playing: Boolean,
    marks: MarksStore,
    picker: PlaylistPickerState,
    swipes: SwipeGroup,
    onPlay: () -> Unit,
    modifier: Modifier = Modifier,
    sub: String? = null,
    /** After the title: the album page's quality and rip badges. */
    marker: (@Composable () -> Unit)? = null,
    /** What goes into a playlist (a streamed track's carries its recording code). */
    entry: PlaylistEntry? = null,
    /** The album's cover instead of the number (the Tracks tab, where rows of every album meet). */
    cover: Boolean = false,
) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val live = LocalLive.current
    val fav = marks.fav(tr.path)
    val right = remember(tr.path, fav, s) { heartSwipe(s, marks, tr.path, fav) }
    val left = remember(tr, s, entry) { playlistSwipe(s, picker, tr, entry ?: tr.entry()) }
    SwipeRow(swipes, right = right, left = left, onTap = onPlay, modifier = modifier) {
        Row(
            Modifier.fillMaxWidth().height(TRACK_ROW_HEIGHT).clip(RoundedCornerShape(16.dp))
                .then(if (current) Modifier.background(c.raised) else Modifier)
                .padding(start = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (cover) {
                RowCover(tr, current, playing)
            } else {
                Box(Modifier.width(30.dp), contentAlignment = Alignment.CenterEnd) {
                    if (current) Ic(if (playing) R.drawable.ic_graphic_eq else R.drawable.ic_pause_fill, live.text, size = 16.dp, label = s.t(if (playing) "common.playing" else "common.paused"))
                    else Text(tr.trackNumber?.let { s.num(it) } ?: "–", style = Type.figures, color = c.mistDim, textAlign = TextAlign.End)
                }
            }
            Column(Modifier.weight(1f).padding(start = 12.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    MarqueeText(
                        tr.title,
                        TitleStyle,
                        color = if (current) live.text else c.on,
                        // The badges are measured first (a long verdict is cut at its own width): the title takes the rest.
                        modifier = Modifier.weight(1f, fill = false),
                    )
                    marker?.invoke()
                }
                if (sub != null) Text(sub, style = Type.caption, color = c.mistDim, maxLines = 1)
            }
            Text(clock(tr.duration), style = Type.figures, color = if (current) live.text else c.mist, textAlign = TextAlign.End, modifier = Modifier.padding(start = 8.dp).width(40.dp))
            if (markable(tr.path)) {
                Box(
                    Modifier.size(44.dp).clip(CircleShape)
                        .clickable(role = Role.Button, onClickLabel = s.t(if (fav) "fav.removeNamed" else "fav.addNamed", "title" to tr.title)) { marks.setFavorite(tr.path, !fav) },
                    contentAlignment = Alignment.Center,
                ) {
                    // Not a favourite: the outline is there, faint (a button nobody sees isn't pressed).
                    Ic(if (fav) R.drawable.ic_favorite_fill else R.drawable.ic_favorite, if (fav) c.on else c.outline, size = 18.dp)
                }
            } else {
                Box(Modifier.width(12.dp))
            }
        }
    }
}

/** The cover's side in a row (the Tracks tab's first column, and its empty head). */
val ROW_COVER_SIZE = 42.dp

private val RowCoverShape = RoundedCornerShape(9.dp)

/**
 * A row's album cover: the grid's small copy, asked for at the row's own size (decoded before
 * the row is laid out, and little of it). A note on a quiet tile stands under it, so a track
 * without artwork, or one whose artwork fails to load, shows the note (and a row needs no state
 * of its own for it). The current track's cover goes dark under a ring in the signal's colour,
 * with the playing or paused mark on it.
 */
@Composable
private fun RowCover(tr: LibTrack, current: Boolean, playing: Boolean) {
    val c = LocalTokens.current.colors
    val context = LocalPlatformContext.current
    val px = with(LocalDensity.current) { ROW_COVER_SIZE.roundToPx() }
    val request = remember(tr.albumId, tr.hasCover, px) {
        if (tr.hasCover && tr.albumId.isNotEmpty()) ImageRequest.Builder(context).data(AlbumCover(tr.albumId, small = true)).size(px).build() else null
    }
    Box(Modifier.size(ROW_COVER_SIZE).clip(RowCoverShape).background(c.control), contentAlignment = Alignment.Center) {
        Ic(R.drawable.ic_music_note, c.mistDim, size = 20.dp)
        if (request != null) AsyncImage(request, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        if (current) PlayingVeil(playing)
    }
}

/** Over the current track's cover: a dark veil, the live ring, the playing or paused mark. */
@Composable
private fun PlayingVeil(playing: Boolean) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val live = LocalLive.current
    Box(
        Modifier.fillMaxSize().background(c.raised.copy(alpha = 0.55f)).border(1.5.dp, live.live, RowCoverShape),
        contentAlignment = Alignment.Center,
    ) {
        Ic(if (playing) R.drawable.ic_graphic_eq else R.drawable.ic_pause_fill, live.text, size = 20.dp, label = s.t(if (playing) "common.playing" else "common.paused"))
    }
}

/** A track's title in a row (one style object for every row, not a copy each). */
private val TitleStyle = Type.bodyLarge.copy(fontWeight = FontWeight.Medium)
