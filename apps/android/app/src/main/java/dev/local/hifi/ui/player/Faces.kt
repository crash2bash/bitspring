package dev.local.hifi.ui.player

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.min
import androidx.compose.ui.unit.sp
import coil3.compose.AsyncImage
import dev.local.hifi.R
import dev.local.hifi.core.NowPlaying
import dev.local.hifi.core.Readout
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Dot
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.library.LocalNowCover
import dev.local.hifi.ui.theme.BarlowSemiCondensed
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass
import dev.local.hifi.ui.theme.toneColor
import dev.local.hifi.ui.theme.toneDot

/** The playing album's artwork ([LocalNowCover]), or its initial on a slate square when it has none. */
@Composable
fun CoverArt(now: NowPlaying?, modifier: Modifier = Modifier, corner: Dp = 12.dp) {
    val c = LocalTokens.current.colors
    val s = LocalStrings.current
    val model = LocalNowCover.current
    Box(modifier.clip(RoundedCornerShape(corner)).background(c.raised), contentAlignment = Alignment.Center) {
        if (now != null) {
            // The initial under the picture: it shows while the picture loads, and for none.
            Text((now.album ?: now.title).take(1), fontFamily = BarlowSemiCondensed, fontSize = 40.sp, color = c.mist)
            if (model != null) AsyncImage(
                model = model,
                contentDescription = s.t("common.cover", "album" to (now.album ?: now.title)),
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            Ic(R.drawable.ic_music_note, c.mistDim, size = 32.dp)
        }
    }
}

/**
 * The Cover face: the artwork as large as the space allows, and under it the signal in one
 * line (the lamp and the rates) that opens the Signal face.
 */
@Composable
fun CoverFace(now: NowPlaying?, readout: Readout, onOpenSignal: () -> Unit, modifier: Modifier = Modifier, onOpenAlbum: () -> Unit = {}) {
    val s = LocalStrings.current
    val glass = LocalTokens.current.look == Look.Glass
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
            val side = min(maxWidth, maxHeight)
            val corner = if (glass) 28.dp else 24.dp
            CoverArt(
                now,
                Modifier.size(side)
                    .shadow(16.dp, RoundedCornerShape(corner), clip = false, ambientColor = Color.Black.copy(alpha = 0.4f), spotColor = Color.Black.copy(alpha = 0.6f))
                    // The cover opens its album in the library.
                    .clip(RoundedCornerShape(corner))
                    .clickable(enabled = now != null, role = Role.Button, onClickLabel = s.t("np.openAlbum"), onClick = onOpenAlbum),
                corner = corner,
            )
        }
        SignalStrip(readout, onOpenSignal, Modifier.padding(top = 14.dp))
    }
}

/** The signal in one line: lamp, "FLAC 192/24", and a way up to the full readout. */
@Composable
fun SignalStrip(readout: Readout, onOpen: () -> Unit, modifier: Modifier = Modifier) {
    val t = LocalTokens.current
    val s = LocalStrings.current
    val shape = RoundedCornerShape(if (t.look == Look.Glass) 22.dp else 16.dp)
    val surface = if (t.look == Look.Glass) Modifier.glass(shape, lift = false) else Modifier.clip(shape).background(t.colors.panel)
    Row(
        modifier.fillMaxWidth().heightIn(min = 44.dp).then(surface)
            .clickable(role = Role.Button, onClickLabel = s.t("np.openSignal"), onClick = onOpen)
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Dot(toneDot(readout.tone))
        Text(readout.lamp, style = Type.label, color = toneColor(readout.tone), maxLines = 1, modifier = Modifier.padding(start = 8.dp))
        Spacer(Modifier.weight(1f).width(12.dp))
        if (readout.rates != null) {
            Text(
                readout.rates,
                style = Type.bodyLarge.copy(fontFamily = BarlowSemiCondensed, textDirection = TextDirection.Ltr),
                color = t.colors.on,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                textAlign = TextAlign.End,
                modifier = Modifier.padding(start = 12.dp),
            )
        }
        // pointing up: the full readout opens above
        Ic(R.drawable.ic_keyboard_arrow_down, t.colors.mist, Modifier.padding(start = 8.dp).rotate(180f), size = 20.dp)
    }
}

/**
 * The Lyrics face. The words come with the engine's `lyrics` command once it is connected;
 * until a track has some, it says so and how to add them.
 */
@Composable
fun LyricsFace(modifier: Modifier = Modifier) {
    val c = LocalTokens.current.colors
    val s = LocalStrings.current
    Column(modifier.fillMaxSize().padding(horizontal = 24.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        Ic(R.drawable.ic_lyrics, c.mistDim, size = 36.dp)
        Text(s.t("lyrics.none"), style = Type.section, color = c.on, textAlign = TextAlign.Center, modifier = Modifier.padding(top = 12.dp))
        Text(s.t("lyrics.noneHelp"), style = Type.body, color = c.mist, textAlign = TextAlign.Center, modifier = Modifier.padding(top = 6.dp))
    }
}
