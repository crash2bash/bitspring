package dev.local.hifi.ui.eq

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.systemGestureExclusion
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.PointerInputScope
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.local.hifi.core.BandChannels
import dev.local.hifi.core.CURVE_HI
import dev.local.hifi.core.CURVE_LO
import dev.local.hifi.core.CurveScale
import dev.local.hifi.core.EQ_FS
import dev.local.hifi.core.EqDesign
import dev.local.hifi.core.EqPreset
import dev.local.hifi.core.GRID_F
import dev.local.hifi.core.LABEL_F
import dev.local.hifi.core.Sections
import dev.local.hifi.core.SignalState
import dev.local.hifi.core.bandDb
import dev.local.hifi.core.curvePoints
import dev.local.hifi.core.dbLines
import dev.local.hifi.core.dbStep
import dev.local.hifi.core.hasGain
import dev.local.hifi.core.isDecade
import dev.local.hifi.core.isSplit
import dev.local.hifi.core.logspace
import dev.local.hifi.core.maxBoostDb
import dev.local.hifi.core.newBand
import dev.local.hifi.core.pinchedQ
import dev.local.hifi.core.roundF
import dev.local.hifi.core.roundG
import dev.local.hifi.core.sectionsInto
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.theme.BarlowSemiCondensed
import dev.local.hifi.ui.theme.GlassTint
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Palette
import dev.local.hifi.ui.theme.glass
import dev.local.hifi.ui.theme.liveColors
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

/**
 * The response curve (EqCurve.svelte) on a canvas: 20 Hz to 20 kHz on a log scale against ±range
 * dB, with the web's grid and labels, the summed curve (the right channel dashed when the two
 * differ), the band selected lit on its own, the preamp line, red hatching where EQ plus preamp
 * goes past full scale, and a dot per band.
 *
 * A dot dragged moves its band's frequency and gain (the sound follows: `eq_save` without a
 * write, then one with it at the release). Two fingers pinching change the selected band's Q, as
 * the wheel does on the desktop. A double tap where there is no dot adds a band there; a tap
 * there lets go of the selection. A touch that starts away from a dot and moves is the page's
 * scroll. The curve keeps the system's back gesture off itself, so a dot near the edge can be
 * dragged.
 *
 * Drawn from [CurveCache], whose arrays and paths are reused: a drag redraws at the display's
 * rate without making garbage beyond the edited preset itself.
 */
@Composable
fun EqCurve(state: EqualizerState, dim: Boolean, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val tokens = LocalTokens.current
    val c = tokens.colors
    val violet = liveColors(tokens.look, SignalState.Processed).live
    val measurer = rememberTextMeasurer(cacheSize = 96)
    val cache = remember { CurveCache() }
    val drag = remember { CurveDrag() }
    val density = LocalDensity.current
    val shape = RoundedCornerShape(20.dp)
    val surface = if (tokens.look == Look.Glass) {
        Modifier.glass(shape, GlassTint.Well)
    } else {
        Modifier.clip(shape).background(Palette.Slate900).border(1.dp, c.outline, shape)
    }
    val ink = if (tokens.look == Look.Glass) Color(0xFF111925) else Palette.Ink
    val colors = CurveColors(
        grid = c.on.copy(alpha = 0.07f),
        decade = c.on.copy(alpha = 0.13f),
        zero = c.on.copy(alpha = 0.26f),
        tick = c.mistDim,
        mist = c.mist,
        on = c.on,
        violet = violet,
        alarm = c.alarm,
        ink = ink,
    )
    Box(
        modifier
            .then(surface)
            .semantics { contentDescription = s.t("eq.editorLabel") }
            // (The back gesture would take a dot dragged near either edge.)
            .systemGestureExclusion()
            .pointerInput(Unit) { curveGestures(state, cache, drag, with(density) { 26.dp.toPx() }) }
            .drawWithCache {
                val range = state.range
                val padT = 10.dp.toPx()
                val padB = 22.dp.toPx()
                val scale = CurveScale(size.width, size.height, range, padT, padB)
                val tick = TextStyle(fontFamily = BarlowSemiCondensed, fontWeight = FontWeight.Medium, fontSize = 10.5.sp, fontFeatureSettings = "tnum")
                val step = dbStep(range)
                val dbLabels = dbLines(range).filter { it != 0 && it % (step * 2) == 0 }.map { it to measurer.measure((if (it > 0) "+" else "−") + abs(it), tick) }
                val fLabels = LABEL_F.map { f -> f to measurer.measure(if (f >= 1000) "${s.num(f / 1000)}k" else s.num(f.toInt()), tick) }
                val fill = Brush.verticalGradient(
                    0f to violet.copy(alpha = 0.28f), 0.5f to violet.copy(alpha = 0.04f), 1f to violet.copy(alpha = 0.28f),
                    startY = padT, endY = size.height - padB,
                )
                val glow = Brush.radialGradient(listOf(violet.copy(alpha = 0.06f), Color.Transparent), center = Offset(size.width / 2, size.height / 2), radius = size.width * 0.7f)
                val dash = PathEffect.dashPathEffect(floatArrayOf(5.dp.toPx(), 4.dp.toPx()))
                val dots = PathEffect.dashPathEffect(floatArrayOf(2.dp.toPx(), 4.dp.toPx()))
                val nodeDash = PathEffect.dashPathEffect(floatArrayOf(2.dp.toPx(), 2.dp.toPx()))
                val widthDp = size.width / density.density
                val nodeLabel = TextStyle(fontFamily = BarlowSemiCondensed, fontWeight = FontWeight.SemiBold, fontSize = 11.sp)
                val readout = TextStyle(fontFamily = BarlowSemiCondensed, fontWeight = FontWeight.SemiBold, fontSize = 13.sp, fontFeatureSettings = "tnum")
                onDrawBehind {
                    drawRect(glow)
                    drawGrid(scale, colors, dbLabels, fLabels)
                    val p = state.draft ?: return@onDrawBehind
                    cache.update(p, scale, widthDp, state.selectedBand)
                    drawResponse(cache, scale, colors, fill, dash, dots, dim, measurer, tick, s)
                    drawNodes(p, cache, colors, nodeDash, dim, drag.index, state.selectedBand, measurer, nodeLabel, readout, s)
                }
            },
    ) { CurveBands(state, Modifier.matchParentSize()) }
}

/** The colours the canvas draws with, resolved once per composition. */
private class CurveColors(
    val grid: Color,
    val decade: Color,
    val zero: Color,
    val tick: Color,
    val mist: Color,
    val on: Color,
    val violet: Color,
    val alarm: Color,
    val ink: Color,
)

/** Which band's dot is being dragged (the readout shows its numbers). */
private class CurveDrag {
    var index by mutableStateOf<Int?>(null)
}

/**
 * What the canvas draws, recomputed only when the preset, the size, the range or the selection
 * changed, into arrays and paths that are kept: per point its frequency and the cosines and
 * sines the biquads need (fixed for a width), each channel's shape, the paths.
 */
internal class CurveCache {
    var scale: CurveScale? = null
        private set
    private var lastPreset: EqPreset? = null
    private var lastSelected: Int? = -1
    private var n = 0
    private var freqs = DoubleArray(0)
    private var xs = FloatArray(0)
    private var c1 = DoubleArray(0)
    private var s1 = DoubleArray(0)
    private var c2 = DoubleArray(0)
    private var s2 = DoubleArray(0)
    private val shape = arrayOf(DoubleArray(0), DoubleArray(0))
    private val design = EqDesign(EQ_FS)
    private val scratch = Sections()

    val pathL = Path()
    val pathR = Path()
    val area = Path()
    val selected = Path()
    var hasSelected = false
        private set
    var split = false
        private set
    var preamp = 0.0
        private set
    var over = BooleanArray(0)
        private set
    var anyOver = false
        private set
    val pointCount get() = n
    fun xAt(i: Int) = xs[i]

    /** Each band's dot, as drawn (the gestures hit-test against these). */
    var nodeX = FloatArray(16)
        private set
    var nodeY = FloatArray(16)
        private set
    var nodes = 0
        private set

    fun update(p: EqPreset, sc: CurveScale, widthDp: Float, sel: Int?) {
        val old = scale
        val resized = old == null || old.width != sc.width || old.height != sc.height || old.range != sc.range
        if (!resized && p === lastPreset && sel == lastSelected) return
        scale = sc
        lastPreset = p
        lastSelected = sel
        val count = curvePoints(widthDp)
        if (count != n) {
            n = count
            freqs = logspace(CURVE_LO, CURVE_HI, n)
            xs = FloatArray(n)
            c1 = DoubleArray(n)
            s1 = DoubleArray(n)
            c2 = DoubleArray(n)
            s2 = DoubleArray(n)
            shape[0] = DoubleArray(n)
            shape[1] = DoubleArray(n)
            over = BooleanArray(n)
            for (i in 0 until n) {
                val w = (2 * PI * freqs[i]) / EQ_FS
                c1[i] = cos(w)
                s1[i] = sin(w)
                c2[i] = cos(2 * w)
                s2[i] = sin(2 * w)
            }
        }
        for (i in 0 until n) xs[i] = sc.x(freqs[i])
        design.design(p, EQ_FS)
        for (ch in 0..1) {
            val out = shape[ch]
            for (i in 0 until n) out[i] = design.shapeAt(freqs[i], ch, c1[i], s1[i], c2[i], s2[i])
        }
        split = isSplit(p)
        preamp = if (p.autoPreamp) -maxBoostDb(p, design) else p.preamp
        // channelGainDb's balance, on the preamp worked out once.
        val g0 = preamp - max(0.0, p.balance)
        val g1 = preamp - max(0.0, -p.balance)
        anyOver = false
        for (i in 0 until n) {
            over[i] = shape[0][i] + g0 > 0.05 || shape[1][i] + g1 > 0.05
            if (over[i]) anyOver = true
        }
        line(pathL, shape[0], sc)
        if (split) line(pathR, shape[1], sc) else pathR.reset()
        val y0 = sc.y(0.0)
        line(area, shape[0], sc)
        area.lineTo(sc.width, y0)
        area.lineTo(0f, y0)
        area.close()

        selected.reset()
        val b = sel?.let { p.bands.getOrNull(it) }
        hasSelected = b != null
        if (b != null) {
            scratch.clear()
            sectionsInto(b, EQ_FS, scratch, asIfOn = true)
            for (i in 0 until n) {
                val y = sc.y(scratch.magnitudeDb(c1[i], s1[i], c2[i], s2[i]))
                if (i == 0) selected.moveTo(xs[i], y) else selected.lineTo(xs[i], y)
            }
            selected.lineTo(sc.width, y0)
            selected.lineTo(0f, y0)
            selected.close()
        }

        nodes = p.bands.size
        if (nodeX.size < nodes) {
            nodeX = FloatArray(nodes * 2)
            nodeY = FloatArray(nodes * 2)
        }
        p.bands.forEachIndexed { i, band ->
            nodeX[i] = sc.x(min(CURVE_HI, max(CURVE_LO, band.freq)))
            nodeY[i] = sc.y(if (hasGain(band.kind)) band.gain else bandDb(band, band.freq, EQ_FS, scratch))
        }
    }

    private fun line(path: Path, dbs: DoubleArray, sc: CurveScale) {
        path.reset()
        for (i in 0 until n) {
            val y = sc.y(dbs[i])
            if (i == 0) path.moveTo(xs[i], y) else path.lineTo(xs[i], y)
        }
    }

    /** The dot nearest [at] within [radius] px, else null. */
    fun nodeAt(at: Offset, radius: Float): Int? {
        var best: Int? = null
        var bestD = radius
        for (i in 0 until nodes) {
            val d = hypot(nodeX[i] - at.x, nodeY[i] - at.y)
            if (d <= bestD) {
                best = i
                bestD = d
            }
        }
        return best
    }
}

private fun DrawScope.drawGrid(sc: CurveScale, k: CurveColors, dbLabels: List<Pair<Int, TextLayoutResult>>, fLabels: List<Pair<Double, TextLayoutResult>>) {
    val hair = 1.dp.toPx()
    val bottom = size.height - sc.padB
    for (f in GRID_F) {
        val x = sc.x(f)
        drawLine(if (isDecade(f)) k.decade else k.grid, Offset(x, sc.padT), Offset(x, bottom), hair)
    }
    for (db in dbLines(sc.range)) {
        val y = sc.y(db.toDouble())
        drawLine(if (db == 0) k.zero else k.grid, Offset(0f, y), Offset(size.width, y), hair)
    }
    // (Placed by their baselines, as SVG text is; clear of the rounded corners.)
    for ((db, t) in dbLabels) drawText(t, k.tick, Offset(8.dp.toPx(), maxOf(2.dp.toPx(), sc.y(db.toDouble()) - 3.dp.toPx() - t.firstBaseline)))
    for ((f, t) in fLabels) {
        val x = sc.x(f)
        val left = when (f) {
            20.0 -> x + 12.dp.toPx()
            20000.0 -> x - t.size.width - 12.dp.toPx()
            else -> x - t.size.width / 2f
        }
        drawText(t, k.tick, Offset(left, size.height - 6.dp.toPx() - t.firstBaseline))
    }
}

private fun DrawScope.drawResponse(
    cache: CurveCache,
    sc: CurveScale,
    k: CurveColors,
    fill: Brush,
    dash: PathEffect,
    dots: PathEffect,
    dim: Boolean,
    measurer: TextMeasurer,
    tick: TextStyle,
    s: Strings,
) {
    val alpha = if (dim) 0.35f else 1f
    // Where the EQ plus its preamp would go past full scale.
    if (cache.anyOver) {
        val w = 2.dp.toPx()
        for (i in 0 until cache.pointCount) {
            if (!cache.over[i]) continue
            val x = cache.xAt(i)
            drawLine(k.alarm.copy(alpha = 0.18f), Offset(x, sc.padT), Offset(x, size.height - sc.padB), w)
        }
    }
    val pre = cache.preamp
    if (abs(pre) > 0.05) {
        val y = sc.y(pre)
        drawLine(k.mist, Offset(0f, y), Offset(size.width, y), 1.dp.toPx(), pathEffect = dots)
        val t = measurer.measure(s.t("eq.preampTick", "db" to s.num(pre)), tick)
        drawText(t, k.mist, Offset(size.width - 6.dp.toPx() - t.size.width, y + 12.dp.toPx() - t.firstBaseline))
    }
    if (cache.hasSelected) {
        drawPath(cache.selected, k.on.copy(alpha = 0.07f))
        drawPath(cache.selected, k.on.copy(alpha = 0.35f), style = Stroke(1.dp.toPx()))
    }
    drawPath(cache.area, fill, alpha = alpha)
    if (cache.split) drawPath(cache.pathR, k.violet, alpha = 0.85f * alpha, style = Stroke(1.75.dp.toPx(), pathEffect = dash))
    drawPath(cache.pathL, k.violet, alpha = alpha, style = Stroke(2.25.dp.toPx(), join = StrokeJoin.Round))
}

private fun DrawScope.drawNodes(
    p: EqPreset,
    cache: CurveCache,
    k: CurveColors,
    nodeDash: PathEffect,
    dim: Boolean,
    dragging: Int?,
    selected: Int?,
    measurer: TextMeasurer,
    label: TextStyle,
    readout: TextStyle,
    s: Strings,
) {
    val alpha = if (dim) 0.35f else 1f
    val r = 11.dp.toPx()
    // The dragged band's numbers above it, where the finger doesn't cover them (the desktop's
    // hover readout has no finger to dodge).
    val d = dragging?.let { p.bands.getOrNull(it) }
    if (d != null) {
        val x = cache.nodeX[dragging]
        val sc = cache.scale!!
        drawLine(k.on.copy(alpha = 0.3f), Offset(x, sc.padT), Offset(x, size.height - sc.padB), 1.dp.toPx())
        val f = if (d.freq >= 1000) "${s.num(d.freq / 1000, 2)} ${s.t("unit.khz")}" else "${s.num(d.freq, 0)} ${s.t("unit.hz")}"
        val v = if (hasGain(d.kind)) "${s.signed(d.gain)} ${s.t("unit.db")}" else "Q ${s.num(d.q, 2)}"
        val t = measurer.measure("$f   $v", readout)
        val left = (x - t.size.width / 2f).coerceIn(4.dp.toPx(), size.width - t.size.width - 4.dp.toPx())
        // At the top, or at the bottom while the dot is up there.
        val y = cache.nodeY[dragging]
        val top = if (y < sc.padT + sc.plotH / 2) size.height - sc.padB - t.size.height - 8.dp.toPx() else sc.padT + 2.dp.toPx()
        drawRoundRect(k.ink.copy(alpha = 0.85f), Offset(left - 6.dp.toPx(), top), androidx.compose.ui.geometry.Size(t.size.width + 12.dp.toPx(), t.size.height + 4.dp.toPx()), androidx.compose.ui.geometry.CornerRadius(6.dp.toPx()))
        drawText(t, k.on, Offset(left, top + 2.dp.toPx()))
    }
    for (i in 0 until cache.nodes) {
        val b = p.bands.getOrNull(i) ?: continue
        val center = Offset(cache.nodeX[i], cache.nodeY[i])
        val sel = i == selected
        val big = if (i == dragging) r * 1.18f else r
        drawCircle(if (sel) k.violet else k.ink, big, center, alpha = alpha)
        drawCircle(
            if (b.enabled) k.on else k.tick, big, center, alpha = alpha,
            style = Stroke(1.5.dp.toPx(), pathEffect = if (b.enabled) null else nodeDash),
        )
        val text = when (b.channels) {
            BandChannels.Left -> "L"
            BandChannels.Right -> "R"
            BandChannels.Both -> (i + 1).toString()
        }
        val t = measurer.measure(text, label)
        val color = if (sel) k.ink else if (b.enabled) k.on else k.tick
        drawText(t, color, Offset(center.x - t.size.width / 2f, center.y - t.size.height / 2f), alpha = alpha)
    }
}

/** "+3.5", "−2", "0": a gain as the editor writes it (Equalizer.svelte's `signed`). */
fun Strings.signed(v: Double, digits: Int = 1): String {
    // The sign of what is shown: −0.00001 (an auto preamp with nothing boosted) reads "0", not "−0".
    val shown = Math.round(v * 10.0.pow(digits)) / 10.0.pow(digits)
    return (if (shown > 0) "+" else if (shown < 0) "−" else "") + num(abs(v), digits)
}

/**
 * The curve's touch: a dot dragged (frequency and gain), two fingers pinched (the selected
 * band's Q), a double tap on empty ground (a new band), a tap there (no band selected). A touch
 * away from the dots that moves is left to the page's scroll.
 */
private suspend fun PointerInputScope.curveGestures(state: EqualizerState, cache: CurveCache, drag: CurveDrag, hitRadius: Float) {
    var lastTap = 0L
    var lastTapAt = Offset.Zero
    val slop = viewConfiguration.touchSlop
    val doubleTap = viewConfiguration.doubleTapTimeoutMillis
    awaitEachGesture {
        val down = awaitFirstDown(requireUnconsumed = false)
        val start = state.draft ?: return@awaitEachGesture
        val sc = cache.scale ?: return@awaitEachGesture
        val hit = cache.nodeAt(down.position, hitRadius)
        val band = hit ?: state.selectedBand?.takeIf { it < start.bands.size }
        var moved = false
        var pinchFrom = 0f
        var qFrom = 0.0
        var dx = 0f
        var dy = 0f
        if (hit != null) {
            down.consume()
            state.selectedBand = hit
            drag.index = hit
            val b = start.bands[hit]
            dx = down.position.x - sc.x(b.freq)
            dy = down.position.y - cache.nodeY[hit]
        }
        var travelled = false
        while (true) {
            val ev = awaitPointerEvent()
            var pressed = 0
            var a: Offset? = null
            var bPos: Offset? = null
            for (ch in ev.changes) {
                if (!ch.pressed) continue
                pressed++
                if (a == null) a = ch.position else if (bPos == null) bPos = ch.position
            }
            if (pressed == 0) break
            val p = state.draft ?: break
            if (pressed >= 2 && band != null && a != null && bPos != null) {
                // Two fingers: the selected band's Q (the desktop's wheel), the page held still.
                val span = (a - bPos).getDistance()
                if (pinchFrom == 0f) {
                    pinchFrom = max(span, 1f)
                    qFrom = p.bands.getOrNull(band)?.q ?: break
                    drag.index = null
                } else {
                    val q = pinchedQ(qFrom, (span / pinchFrom).toDouble())
                    val cur = p.bands.getOrNull(band) ?: break
                    if (q != cur.q) {
                        state.edit(p.copy(bands = p.bands.mapIndexed { j, x -> if (j == band) x.copy(q = q) else x }), false)
                        moved = true
                    }
                }
                ev.changes.forEach { it.consume() }
                continue
            }
            if (hit == null || pinchFrom != 0f) {
                // Away from the dots: a move is the page's (unless two fingers come).
                val ch = ev.changes.firstOrNull { it.id == down.id }
                if (ch != null && (ch.position - down.position).getDistance() > slop) travelled = true
                if (travelled && pinchFrom == 0f) return@awaitEachGesture
                if (pinchFrom != 0f) ev.changes.forEach { it.consume() }
                continue
            }
            val ch = ev.changes.firstOrNull { it.id == down.id && it.pressed } ?: continue
            if (ch.positionChanged()) {
                val b = p.bands.getOrNull(hit) ?: break
                val freq = roundF(min(22000.0, max(10.0, sc.fx(ch.position.x - dx))))
                val gain = if (hasGain(b.kind)) roundG(min(30.0, max(-30.0, sc.dby(ch.position.y - dy)))) else b.gain
                if (freq != b.freq || gain != b.gain) {
                    state.edit(p.copy(bands = p.bands.mapIndexed { j, x -> if (j == hit) x.copy(freq = freq, gain = gain) else x }), false)
                    moved = true
                }
            }
            ch.consume()
        }
        drag.index = null
        if (moved) {
            state.draft?.let { state.edit(it, true) }
            return@awaitEachGesture
        }
        if (hit != null || travelled || pinchFrom != 0f) return@awaitEachGesture
        // A tap on empty ground: a second one soon after, near the first, adds a band there.
        val now = down.uptimeMillis
        if (now - lastTap < doubleTap && (down.position - lastTapAt).getDistance() < hitRadius * 2) {
            lastTap = 0L
            val p = state.draft ?: return@awaitEachGesture
            val nb = newBand(freq = roundF(sc.fx(down.position.x)), gain = roundG(min(sc.range.toDouble(), max(-sc.range.toDouble(), sc.dby(down.position.y)))), q = 1.41)
            state.edit(p.copy(bands = p.bands + nb), true)
            state.selectedBand = p.bands.size
        } else {
            lastTap = now
            lastTapAt = down.position
            state.selectedBand = null
        }
    }
}
