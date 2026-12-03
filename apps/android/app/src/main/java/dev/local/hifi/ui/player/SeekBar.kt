package dev.local.hifi.ui.player

import androidx.compose.ui.graphics.graphicsLayer
import dev.local.hifi.ui.components.CountCompositions
import android.os.SystemClock
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.focusable
import androidx.compose.foundation.indication
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.horizontalDrag
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import dev.local.hifi.core.clock
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import kotlinx.coroutines.delay
import kotlin.math.PI
import kotlin.math.sin

/**
 * Where the track is, and the way to move in it: tap a place or drag. Material: the played
 * part is a wave (flat while paused) with a bar for a thumb. Glass: a thin bar with a pill of
 * glass for a thumb.
 *
 * @param position the position at an uptime (ms): read every frame, so it runs smoothly between polls
 */
@Composable
fun SeekBar(
    position: (Long) -> Double,
    duration: Double,
    playing: Boolean,
    enabled: Boolean,
    onSeek: (Double) -> Unit,
    modifier: Modifier = Modifier,
) {
    CountCompositions("SeekBar")
    val tokens = LocalTokens.current
    val c = tokens.colors
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    var now by remember { mutableLongStateOf(SystemClock.uptimeMillis()) }
    var phase by remember { mutableFloatStateOf(0f) }
    val wave = tokens.look != Look.Glass
    LaunchedEffect(playing, wave) {
        now = SystemClock.uptimeMillis()
        while (playing) {
            withFrameMillis {
                now = SystemClock.uptimeMillis()
                // one wavelength travels by every 1.8 s, whatever the display's refresh rate
                phase = (now % 1800L) / 1800f
            }
            // The wave moves every frame; a plain bar's thumb moves about 2 dp a second, so ten
            // updates a second are smooth and leave the screen still between them.
            if (!wave) delay(100)
        }
    }
    var drag by remember { mutableStateOf<Float?>(null) }
    val amplitude by animateFloatAsState(if (playing && enabled) 1f else 0f, tween(400), label = "wave")
    val fraction by remember(duration) {
        derivedStateOf { drag ?: if (duration > 0) (position(now) / duration).toFloat().coerceIn(0f, 1f) else 0f }
    }
    val s = LocalStrings.current
    val label = s.t("display.scrub")
    val glass = tokens.look == Look.Glass

    val interaction = remember { MutableInteractionSource() }
    val canSeek = enabled && duration > 0
    Column(modifier.fillMaxWidth().alpha(if (enabled) 1f else 0.5f)) {
        Canvas(
            // A layer of its own: the bar is drawn again up to every frame, and only it need be.
            Modifier.graphicsLayer().fillMaxWidth().height(if (glass) 22.dp else 28.dp)
                // The D-pad (a TV remote): left and right move by [KEY_STEP_S] as the bar is
                // drawn (mirrored right to left), up and down leave it.
                .onKeyEvent { e ->
                    if (!canSeek || e.type != KeyEventType.KeyDown) return@onKeyEvent false
                    val dir = when (e.key) {
                        Key.DirectionRight -> 1
                        Key.DirectionLeft -> -1
                        else -> return@onKeyEvent false
                    } * (if (rtl) -1 else 1)
                    onSeek((position(SystemClock.uptimeMillis()) + dir * KEY_STEP_S).coerceIn(0.0, duration))
                    true
                }
                .indication(interaction, LocalIndication.current)
                .focusable(canSeek, interaction)
                .semantics {
                    contentDescription = label
                    progressBarRangeInfo = ProgressBarRangeInfo(fraction, 0f..1f)
                    if (enabled && duration > 0) setProgress { v -> onSeek(v.coerceIn(0f, 1f) * duration); true } else disabled()
                }
                .pointerInput(enabled, duration, rtl) {
                    if (!enabled || duration <= 0) return@pointerInput
                    fun at(x: Float) = (x / size.width).coerceIn(0f, 1f).let { if (rtl) 1f - it else it }
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        drag = at(down.position.x)
                        horizontalDrag(down.id) { change ->
                            drag = at(change.position.x)
                            change.consume()
                        }
                        drag?.let { onSeek(it * duration) }
                        drag = null
                    }
                },
        ) {
            val f = fraction
            if (rtl) {
                scale(-1f, 1f) { if (glass) drawGlassTrack(f, c.track, c.played) else drawWavyTrack(f, phase, amplitude, c.played, c.track, c.mist) }
            } else {
                if (glass) drawGlassTrack(f, c.track, c.played) else drawWavyTrack(f, phase, amplitude, c.played, c.track, c.mist)
            }
        }
        val times by remember(duration) { derivedStateOf { clock(position(now)) } }
        Row(Modifier.fillMaxWidth().padding(top = if (glass) 6.dp else 4.dp)) {
            Text(if (duration > 0) times else "–:––", style = Type.figures, color = c.mist)
            Spacer(Modifier.weight(1f))
            Text(if (duration > 0) clock(duration) else "–:––", style = Type.figures, color = c.mist)
        }
    }
}

/** How far a D-pad press moves the place, in seconds. */
private const val KEY_STEP_S = 10.0

/** Material: the played part waves, a bar marks the place, then the rest of the track and its end. */
private fun DrawScope.drawWavyTrack(f: Float, phase: Float, amplitude: Float, played: Color, track: Color, stop: Color) {
    val stroke = 4.dp.toPx()
    val mid = size.height / 2
    val thumbW = 5.dp.toPx()
    val inset = stroke / 2
    val x = inset + (size.width - 2 * inset) * f
    val waveEnd = x - thumbW / 2 - 6.dp.toPx()
    val wavelength = 24.dp.toPx()
    val amp = 5.dp.toPx() * amplitude
    if (waveEnd > inset) {
        val path = Path()
        var px = inset
        path.moveTo(px, mid + amp * sin(2 * PI * (px / wavelength - phase)).toFloat())
        while (px < waveEnd) {
            px = minOf(waveEnd, px + 2f)
            path.lineTo(px, mid + amp * sin(2 * PI * (px / wavelength - phase)).toFloat())
        }
        drawPath(path, played, style = Stroke(stroke, cap = StrokeCap.Round))
    }
    val trackStart = x + thumbW / 2 + 8.dp.toPx()
    val end = size.width - inset
    if (trackStart < end) drawLine(track, Offset(trackStart, mid), Offset(end, mid), stroke, StrokeCap.Round)
    drawCircle(stop, 2.dp.toPx(), Offset(end - 2.dp.toPx() + inset, mid))
    val h = 26.dp.toPx()
    drawRoundRect(played, Offset(x - thumbW / 2, mid - h / 2), Size(thumbW, h), CornerRadius(thumbW / 2))
}

/** Glass: a thin bar and a pill of glass riding on it. */
private fun DrawScope.drawGlassTrack(f: Float, track: Color, played: Color) {
    val barH = 5.dp.toPx()
    val mid = size.height / 2
    val knobW = 34.dp.toPx()
    val knobH = size.height
    val r = CornerRadius(barH / 2)
    drawRoundRect(track, Offset(0f, mid - barH / 2), Size(size.width, barH), r)
    val x = (size.width * f).coerceIn(knobW / 2, size.width - knobW / 2)
    drawRoundRect(played, Offset(0f, mid - barH / 2), Size(size.width * f, barH), r)
    val left = x - knobW / 2
    val kr = CornerRadius(knobH / 2)
    // its shadow, then the pill: bright at the top, clearer below, with a white rim
    for (i in 1..4) {
        drawRoundRect(Color.Black.copy(alpha = 0.07f), Offset(left - i, i * 0.8f + 1f), Size(knobW + 2 * i, knobH), CornerRadius(knobH / 2 + i))
    }
    drawRoundRect(
        Brush.verticalGradient(listOf(Color.White.copy(alpha = 0.95f), Color.White.copy(alpha = 0.62f)), startY = 0f, endY = knobH),
        Offset(left, 0f), Size(knobW, knobH), kr,
    )
    drawRoundRect(Color.White.copy(alpha = 0.8f), Offset(left, 0f), Size(knobW, knobH), kr, style = Stroke(1.dp.toPx()))
}
