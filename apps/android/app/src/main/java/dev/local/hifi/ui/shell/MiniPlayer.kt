package dev.local.hifi.ui.shell

import androidx.compose.ui.graphics.graphicsLayer
import dev.local.hifi.ui.components.CountCompositions
import android.os.SystemClock
import androidx.annotation.DrawableRes
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.LibraryGoto
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.artistLabel
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.player.CoverArt
import dev.local.hifi.ui.theme.LocalLive
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass
import kotlinx.coroutines.delay

/**
 * What plays, on every tab but the player: the cover, title and artist (a tap opens the
 * player), the three keys, and a thin line of how far the track has got, in the signal's colour.
 */
@Composable
fun MiniPlayer(player: PlayerState, onOpen: () -> Unit, onGoto: (LibraryGoto.Kind) -> Unit, modifier: Modifier = Modifier) {
    CountCompositions("MiniPlayer")
    val now = player.now ?: return
    val t = LocalTokens.current
    val c = t.colors
    val s = LocalStrings.current
    val live = LocalLive.current
    val glass = t.look == Look.Glass
    val shape = RoundedCornerShape(if (glass) 28.dp else 20.dp)
    var clock by remember { mutableLongStateOf(SystemClock.uptimeMillis()) }
    val playing = player.playing
    LaunchedEffect(playing) {
        clock = SystemClock.uptimeMillis()
        // a 2 dp line moves a pixel every second or so: a few frames a second are plenty
        while (playing) {
            withFrameMillis { clock = SystemClock.uptimeMillis() }
            delay(250)
        }
    }
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    Box(modifier.fillMaxWidth().then(if (glass) Modifier.glass(shape) else Modifier.clip(shape).background(c.control))) {
        Row(
            Modifier.fillMaxWidth().height(64.dp)
                .clickable(role = Role.Button, onClickLabel = s.t("mini.openPlayer"), onClick = onOpen)
                .padding(start = 10.dp, end = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            // The cover opens the album in the library, the artist the artist; the rest the player.
            CoverArt(
                now,
                Modifier.size(44.dp).clip(RoundedCornerShape(10.dp)).clickable(
                    enabled = !player.testing,
                    role = Role.Button,
                    onClickLabel = now.album?.let { s.t("mini.openAlbumNamed", "album" to it) } ?: s.t("mini.openAlbum"),
                ) { onGoto(LibraryGoto.Kind.Album) },
                corner = 10.dp,
            )
            Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                Text(now.title, style = Type.label, color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis)
                now.artist?.let {
                    Text(
                        s.artistLabel(it),
                        style = Type.caption,
                        color = c.mist,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.clickable(enabled = !player.testing, role = Role.Button, onClickLabel = s.t("mini.openArtist")) { onGoto(LibraryGoto.Kind.Artist) },
                    )
                }
            }
            // The keys keep their tape direction in right-to-left languages.
            CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    MiniKey(R.drawable.ic_skip_previous_fill, s.t("common.prev"), !player.testing, player::prev)
                    Box(
                        Modifier.padding(horizontal = 4.dp).size(44.dp).clip(CircleShape).background(live.live)
                            .clickable(role = Role.Button, onClick = player::togglePause),
                        contentAlignment = Alignment.Center,
                    ) {
                        Ic(if (playing) R.drawable.ic_pause_fill else R.drawable.ic_play_arrow_fill, live.onLive, label = s.t(if (playing) "common.pause" else "common.play"))
                    }
                    MiniKey(R.drawable.ic_skip_next_fill, s.t("common.next"), player.canNext && !player.testing, player::next)
                }
            }
        }
        // A layer of its own: its few redraws a second leave the glass pane (and its blur) as drawn.
        Canvas(Modifier.graphicsLayer().fillMaxWidth().height(2.dp).align(Alignment.BottomCenter).padding(horizontal = 18.dp)) {
            val d = player.status.duration
            val f = if (d > 0) (player.positionAt(clock) / d).toFloat().coerceIn(0f, 1f) else 0f
            drawLine(c.track, Offset(0f, size.height / 2), Offset(size.width, size.height / 2), size.height, StrokeCap.Round)
            val from = if (rtl) size.width else 0f
            val to = if (rtl) size.width * (1 - f) else size.width * f
            drawLine(live.live, Offset(from, size.height / 2), Offset(to, size.height / 2), size.height, StrokeCap.Round)
        }
    }
}

@Composable
private fun MiniKey(@DrawableRes icon: Int, label: String, enabled: Boolean, onClick: () -> Unit) {
    val c = LocalTokens.current.colors
    Box(
        Modifier.size(44.dp).clip(CircleShape).alpha(if (enabled) 1f else 0.38f)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) { Ic(icon, c.on, label = label) }
}
