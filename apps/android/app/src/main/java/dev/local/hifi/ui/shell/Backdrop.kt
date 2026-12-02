package dev.local.hifi.ui.shell

import android.graphics.Bitmap
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import coil3.SingletonImageLoader
import coil3.request.ImageRequest
import coil3.request.allowHardware
import coil3.toBitmap
import dev.local.hifi.core.SignalState
import dev.local.hifi.ui.theme.Palette
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** The backdrop's own colour, under everything (glass.css `.ambient`). */
private val Base = Color(0xFF091015)

/**
 * The glass look's backdrop: the playing album's cover blurred down to its colours and muted so
 * it never competes with the signal colours, a darkening towards the edges, and a soft glow low
 * on the screen in the signal's colour (brass untouched, violet processed, none when nothing
 * plays). As in the desktop app it is a small finished picture scaled up, worked out once per
 * cover: nothing is filtered per frame, so the panels over it blur a still image.
 */
@Composable
fun Backdrop(cover: String?, signal: SignalState, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    var picture by remember { mutableStateOf<ImageBitmap?>(null) }
    LaunchedEffect(cover) {
        picture = if (cover == null) null else withContext(Dispatchers.Default) {
            val request = ImageRequest.Builder(context).data(cover).size(96).allowHardware(false).build()
            val image = SingletonImageLoader.get(context).execute(request).image ?: return@withContext null
            ambientOf(image.toBitmap()).asImageBitmap()
        }
    }
    val brass by animateFloatAsState(if (signal == SignalState.BitPerfect) 1f else 0f, tween(1600), label = "brassHalo")
    val violet by animateFloatAsState(if (signal == SignalState.Processed) 1f else 0f, tween(1600), label = "violetHalo")

    // Its own cached layer: the picture and the glows are drawn once, and each frame after that
    // (the meters, the seek bar) only copies the layer, instead of scaling the picture again.
    Box(modifier.fillMaxSize().graphicsLayer(compositingStrategy = CompositingStrategy.Offscreen)) {
        Crossfade(picture, animationSpec = tween(640), label = "cover") { p ->
            Canvas(Modifier.fillMaxSize()) {
                drawRect(Base)
                if (p == null) drawNeutralLights() else drawCover(p)
            }
        }
        Canvas(Modifier.fillMaxSize()) {
            // darker towards the edges, and towards the bottom where the keys sit
            drawEllipseGlow(Offset(0.5f, 0.35f), 1.1f, 0.85f, listOf(Color.Transparent, Color.Transparent, Color(0x80050A10)), listOf(0f, 0.45f, 1f))
            drawRect(Brush.verticalGradient(0.45f to Color.Transparent, 1f to Color(0x99050910)))
            if (brass > 0f) drawHalo(Palette.Brass.copy(alpha = 0.30f * brass))
            if (violet > 0f) drawHalo(Palette.Violet.copy(alpha = 0.32f * violet))
        }
    }
}

/** Cool neutral light with no cover: depth without brass or violet in it. */
private fun DrawScope.drawNeutralLights() {
    drawEllipseGlow(Offset(0.2f, 0.12f), 0.5f, 0.45f, listOf(Color(0x61346E7C), Color.Transparent), listOf(0f, 0.72f))
    drawEllipseGlow(Offset(0.85f, 0.9f), 0.55f, 0.5f, listOf(Color(0x52304678), Color.Transparent), listOf(0f, 0.72f))
}

/** The picture, overhanging the screen by 12 % a side (its blurred edges stay out of sight). */
private fun DrawScope.drawCover(p: ImageBitmap) {
    val over = 0.12f
    val w = size.width * (1 + 2 * over)
    val h = size.height * (1 + 2 * over)
    val s = max(w / p.width, h / p.height)
    val dw = p.width * s
    val dh = p.height * s
    drawImage(
        p,
        dstOffset = IntOffset(((size.width - dw) / 2).roundToInt(), ((size.height - dh) / 2).roundToInt()),
        dstSize = IntSize(dw.roundToInt(), dh.roundToInt()),
        filterQuality = FilterQuality.Medium,
    )
}

/** The signal's glow, rising from below the screen. */
private fun DrawScope.drawHalo(color: Color) =
    drawEllipseGlow(Offset(0.5f, 0.9f), 0.8f, 0.4f, listOf(color, color.copy(alpha = color.alpha * 0.45f), Color.Transparent), listOf(0f, 0.4f, 1f))

/** A radial glow stretched to an ellipse ([rx], [ry] as shares of the width and height), centred at [at] (shares). */
private fun DrawScope.drawEllipseGlow(at: Offset, rx: Float, ry: Float, colors: List<Color>, stops: List<Float>) {
    val c = Offset(size.width * at.x, size.height * at.y)
    val r = size.width * rx
    val sy = size.height * ry / r
    scale(1f, sy, pivot = c) {
        drawCircle(Brush.radialGradient(*stops.zip(colors).toTypedArray(), center = c, radius = r), radius = r * 1.6f, center = c)
    }
}

/**
 * The cover as a finished backdrop picture (as backdrop.ts makes it): shrunk, blurred, muted,
 * laid at 85 % over the backdrop's colour, then veiled darker over a bright cover so the text
 * keeps its contrast. Unlike the desktop it keeps the cover's colour at full strength (saturation
 * 1.15, brightness 0.66): the approved phone design is deep and coloured rather than grey.
 */
private fun ambientOf(source: Bitmap): Bitmap {
    val side = 40
    val w = if (source.width >= source.height) side else max(1, side * source.width / source.height)
    val h = if (source.height >= source.width) side else max(1, side * source.height / source.width)
    val small = Bitmap.createScaledBitmap(source, w, h, true)
    val px = IntArray(w * h)
    small.getPixels(px, 0, w, 0, 0, w, h)
    if (small !== source) small.recycle()

    val r = FloatArray(px.size) { (px[it] shr 16 and 0xFF) / 255f }
    val g = FloatArray(px.size) { (px[it] shr 8 and 0xFF) / 255f }
    val b = FloatArray(px.size) { (px[it] and 0xFF) / 255f }
    for (ch in arrayOf(r, g, b)) repeat(3) { boxBlur(ch, w, h, 3) }

    var luminance = 0f
    for (i in px.indices) luminance += 0.2126f * r[i] + 0.7152f * g[i] + 0.0722f * b[i]
    luminance /= px.size
    val veil = min(0.62f, 0.22f + luminance * 0.6f)
    val base = floatArrayOf(9 / 255f, 16 / 255f, 21 / 255f)
    val veilColor = floatArrayOf(6 / 255f, 10 / 255f, 14 / 255f)
    for (i in px.indices) {
        val grey = 0.2126f * r[i] + 0.7152f * g[i] + 0.0722f * b[i]
        val out = floatArrayOf(r[i], g[i], b[i]).mapIndexed { c, v ->
            val muted = (grey + (v - grey) * 1.15f).coerceAtLeast(0f) * 0.66f
            val over = muted * 0.85f + base[c] * 0.15f
            (over * (1 - veil) + veilColor[c] * veil).coerceIn(0f, 1f)
        }
        px[i] = (0xFF shl 24) or ((out[0] * 255).roundToInt() shl 16) or ((out[1] * 255).roundToInt() shl 8) or (out[2] * 255).roundToInt()
    }
    return Bitmap.createBitmap(px, w, h, Bitmap.Config.ARGB_8888)
}

/** One box blur pass of radius [r], rows then columns, clamped at the edges. */
private fun boxBlur(v: FloatArray, w: Int, h: Int, r: Int) {
    val tmp = FloatArray(v.size)
    for (y in 0 until h) for (x in 0 until w) {
        var s = 0f
        for (k in -r..r) s += v[y * w + (x + k).coerceIn(0, w - 1)]
        tmp[y * w + x] = s / (2 * r + 1)
    }
    for (y in 0 until h) for (x in 0 until w) {
        var s = 0f
        for (k in -r..r) s += tmp[(y + k).coerceIn(0, h - 1) * w + x]
        v[y * w + x] = s / (2 * r + 1)
    }
}
