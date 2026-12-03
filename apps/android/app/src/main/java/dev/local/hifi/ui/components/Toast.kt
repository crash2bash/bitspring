package dev.local.hifi.ui.components

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import dev.local.hifi.ui.theme.Palette
import dev.local.hifi.ui.theme.Type
import kotlinx.coroutines.delay

/** The app's short lines of what was just done ("Added to “Road trip”"), one at a time (picker.svelte.ts's `say`). */
class Toasts {
    /** What shows now; [n] tells a line said twice apart, so its time starts again. [lines]:
     *  how many lines it may take (a file's path, where it was saved, wraps). */
    data class Said(val text: String, val n: Int, val lines: Int = 1)

    var said by mutableStateOf<Said?>(null)
        private set
    private var count = 0

    /** Shows [text] for a few seconds; a longer one ([lines] > 1) for longer, to be read. */
    fun say(text: String, lines: Int = 1) {
        said = Said(text, ++count, lines)
    }

    internal fun done(s: Said) {
        if (said == s) said = null
    }

    companion object {
        const val SHOWN_MS = 2600L
        const val SHOWN_LONG_MS = 5000L
    }
}

/** Where the line shows: a porcelain pill above the player bar, as on the web. */
@Composable
fun ToastHost(toasts: Toasts, modifier: Modifier = Modifier) {
    val said = toasts.said
    // The last line stays drawn while it fades out.
    val last = remember { arrayOfNulls<Toasts.Said>(1) }
    if (said != null) last[0] = said
    LaunchedEffect(said) {
        if (said != null) {
            delay(if (said.lines > 1) Toasts.SHOWN_LONG_MS else Toasts.SHOWN_MS)
            toasts.done(said)
        }
    }
    AnimatedVisibility(
        said != null,
        modifier = modifier,
        enter = fadeIn(tween(180)) + slideInVertically(tween(180, easing = CubicBezierEasing(0.2f, 0.8f, 0.2f, 1f))) { it / 4 },
        exit = fadeOut(tween(160)),
    ) {
        val shape = RoundedCornerShape(16.dp)
        Text(
            last[0]?.text.orEmpty(),
            style = Type.small.copy(fontWeight = FontWeight.SemiBold),
            color = Palette.Ink,
            maxLines = last[0]?.lines ?: 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(horizontal = 16.dp).widthIn(max = 560.dp)
                .dropShadow(shape, Shadow(radius = 30.dp, color = Color(0x80050C0F), offset = DpOffset(0.dp, 10.dp)))
                .clip(shape).background(Palette.Porcelain)
                .semantics { liveRegion = LiveRegionMode.Polite }
                .padding(horizontal = 16.dp, vertical = 10.dp),
        )
    }
}
