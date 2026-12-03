package dev.local.hifi.ui.components

import android.content.Context
import android.os.SystemClock
import android.provider.Settings
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.layout.Measurable
import androidx.compose.ui.layout.MeasureResult
import androidx.compose.ui.layout.MeasureScope
import androidx.compose.ui.node.DrawModifierNode
import androidx.compose.ui.node.LayoutModifierNode
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.node.invalidateDraw
import androidx.compose.ui.node.invalidateMeasurement
import androidx.compose.ui.platform.InspectorInfo
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.ResolvedTextDirection
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The clock every running name on screen moves by ([MarqueeText], [marquee]): one for the app,
 * so the names move together in rounds (see [MarqueeMath]) rather than each on its own, which
 * in a list looks like noise. It ticks only while a name that doesn't fit is on screen and
 * nothing holds it: a list being scrolled (any scroll under [scrollWatch]), a row swiped
 * ([HoldMarquee]). Then every name goes back to its start, and the next round starts once the
 * list has settled. A name new on screen (another track, a row recycled) starts from its start
 * too, in a new round for all of them unless the round is still resting at its start.
 *
 * Everything runs on the main thread: the names register as they are measured, the clock's loop
 * runs in the composition's frame clock ([run]), the scroll watch is called by Compose.
 */
@Stable
class MarqueeClock internal constructor() {
    /** The frame time (ms) of the last tick: what the running names read as they are drawn, so
     *  a tick redraws them, and only them, without composing or measuring anything. */
    internal val frame = mutableLongStateOf(0L)

    /** The system's animations are off ("Remove animations", animator duration scale 0): no
     *  name moves, the long ones end in an ellipsis as before. */
    var still by mutableStateOf(false)
        internal set

    /** Pixels a millisecond at [MarqueeMath.SPEED_DP_PER_S]. */
    internal var pxPerMs = 0f

    private class Runner(val distance: Float, val joined: Long)

    private val runners = HashMap<Any, Runner>()
    private var round = 0L
    private var roundStart = 0L
    private var longest = 0f
    private var running = false
    private var restart = false
    private var holds = 0
    private var heldUntil = 0L
    private val wake = Channel<Unit>(Channel.CONFLATED)

    /** Name [key] travels [distance] px to show its end (0 or less: it fits). A new name, or one
     *  whose distance changed (another track, a recycled row), starts from its start: in the
     *  round that is resting at its start now, else in a new round, for which every name goes
     *  back to its start (a long round would leave it standing for half a minute). */
    internal fun put(key: Any, distance: Float) {
        if (distance <= 0f) return remove(key)
        val known = runners[key]
        if (known != null && known.distance == distance) return
        val resting = running && frame.longValue - roundStart < MarqueeMath.REST_MS
        runners[key] = Runner(distance, if (resting) round - 1 else round)
        if (!resting) restart = true
        wake.trySend(Unit)
    }

    internal fun remove(key: Any) {
        runners.remove(key)
    }

    /** How far name [key] has moved from its start now, in px. Reads the frame: the caller is
     *  drawn again at the next tick. */
    internal fun offsetOf(key: Any): Float {
        val now = frame.longValue
        if (!running) return 0f
        val r = runners[key] ?: return 0f
        // (New since this round began: at its start until the next one.)
        if (r.joined >= round) return 0f
        return MarqueeMath.offset(now - roundStart, r.distance, longest, pxPerMs)
    }

    /** Hold every name at its start (a row being swiped): until [release]. */
    fun hold() {
        holds++
        wake.trySend(Unit)
    }

    fun release() {
        holds = maxOf(0, holds - 1)
        wake.trySend(Unit)
    }

    /** Sees every scroll of the screens under it (lists, the player's faces, the tabs' chips):
     *  the names rest while one goes on, and for a moment after. Takes nothing from the scroll. */
    val scrollWatch: NestedScrollConnection = object : NestedScrollConnection {
        override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
            heldUntil = SystemClock.uptimeMillis() + SETTLE_MS
            if (running) wake.trySend(Unit)
            return Offset.Zero
        }
    }

    private fun canRun() = runners.isNotEmpty() && holds == 0 && !still && SystemClock.uptimeMillis() >= heldUntil

    /** The clock's loop, for as long as the screens are up (a frame clock only ticks while the
     *  window is seen). */
    internal suspend fun run() {
        while (true) {
            while (!canRun()) {
                if (running) {
                    running = false
                    // (One more draw: every name back at its start.)
                    frame.longValue = frame.longValue + 1
                }
                val wait = heldUntil - SystemClock.uptimeMillis()
                if (wait > 0 && runners.isNotEmpty() && holds == 0 && !still) delay(wait) else wake.receive()
            }
            var fresh = true
            while (canRun()) {
                val rest = withFrameMillis { t ->
                    // A new round: at the start, when the last one is over, or when every name of
                    // it has gone (another screen: its names needn't wait out the old round).
                    if (fresh || restart || t - roundStart >= MarqueeMath.roundMs(longest, pxPerMs) || runners.values.none { it.joined < round }) {
                        round++
                        roundStart = t
                        longest = runners.values.maxOfOrNull { it.distance } ?: 0f
                        fresh = false
                        restart = false
                    }
                    running = true
                    frame.longValue = t
                    MarqueeMath.restLeft(t - roundStart, longest, pxPerMs)
                }
                // Nothing moves during a rest: no frames then (a scroll, a hold or a new name
                // cuts it short).
                if (rest > 0) withTimeoutOrNull(rest) { wake.receive() }
            }
        }
    }

    internal companion object {
        /** After a scroll's last movement, the names stay at rest this long. */
        const val SETTLE_MS = 400L

        fun stillIn(context: Context): Boolean =
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    }
}

/** The app's [MarqueeClock] (null outside the screens: names are cut with an ellipsis there). */
val LocalMarqueeClock = staticCompositionLocalOf<MarqueeClock?> { null }

/**
 * The clock for the screens under it: provide it as [LocalMarqueeClock] and put its
 * [MarqueeClock.scrollWatch] on their root. Looks at the system's animation setting again each
 * time the app comes back to the front.
 */
@Composable
fun rememberMarqueeClock(): MarqueeClock {
    val clock = remember { MarqueeClock() }
    val context = LocalContext.current
    clock.pxPerMs = with(LocalDensity.current) { MarqueeMath.SPEED_DP_PER_S.dp.toPx() } / 1000f
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, context) {
        clock.still = MarqueeClock.stillIn(context)
        val observer = LifecycleEventObserver { _, e -> if (e == Lifecycle.Event.ON_RESUME) clock.still = MarqueeClock.stillIn(context) }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    LaunchedEffect(clock) { clock.run() }
    return clock
}

/** Every name rests at its start while [active] (a row swiped open or being swiped). */
@Composable
fun HoldMarquee(active: Boolean) {
    val clock = LocalMarqueeClock.current ?: return
    DisposableEffect(clock, active) {
        if (active) clock.hold()
        onDispose { if (active) clock.release() }
    }
}

/**
 * One line of a name (a title, an artist, an album): as plain text when it fits; when it
 * doesn't, it rests at its start, glides to its end and back, by the app's [MarqueeClock], with
 * the edge that hides text faded. Right-to-left text rests at its right and travels the other
 * way, whatever the layout's direction. With the system's animations off it is cut with an
 * ellipsis, as before. A screen reader reads it once, whole; taps go to whatever is under it.
 */
@Composable
fun MarqueeText(text: String, style: TextStyle, modifier: Modifier = Modifier, color: Color = Color.Unspecified) {
    val clock = LocalMarqueeClock.current
    if (clock == null || clock.still) {
        Text(text, style = style, color = color, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = modifier)
        return
    }
    val line = remember { MarqueeLine() }
    val onLayout = remember(line) {
        { r: androidx.compose.ui.text.TextLayoutResult ->
            line.textRtl = r.layoutInput.text.isNotEmpty() && r.getParagraphDirection(0) == ResolvedTextDirection.Rtl
        }
    }
    // The text's own direction (its first strong letter), not the screen's: an English title in
    // the Arabic UI rests at its left, an Arabic one in the English UI at its right. Aligned to
    // the screen's start when it fits, as a plain Text is.
    val rtlScreen = LocalLayoutDirection.current == LayoutDirection.Rtl
    val lineStyle = remember(style, rtlScreen) {
        style.merge(
            TextStyle(
                textDirection = TextDirection.Content,
                textAlign = if (style.textAlign != TextAlign.Unspecified) style.textAlign else if (rtlScreen) TextAlign.Right else TextAlign.Left,
            ),
        )
    }
    Text(
        text, style = lineStyle, color = color, maxLines = 1, softWrap = false, overflow = TextOverflow.Clip,
        onTextLayout = onLayout,
        modifier = modifier.marqueeOf(clock, line),
    )
}

/**
 * [MarqueeText]'s movement for a row of several texts (the player's "artist · album", two
 * links): the row is laid out at its full width and moves as one, in the layout's direction.
 * Nothing with the system's animations off: then lay the row out to fit, as before. Content that
 * takes taps should be clipped to this line (`clipToBounds` before this): what is hidden past
 * its ends must not take a tap meant for what is there.
 */
@Composable
fun Modifier.marquee(): Modifier {
    val clock = LocalMarqueeClock.current ?: return this
    if (clock.still) return this
    val line = remember { MarqueeLine() }
    return marqueeOf(clock, line)
}

/** The fade and clip over the line ([MarqueeDraw], at the line's own size), then the line's
 *  layout at full width ([MarqueeLayout]). */
private fun Modifier.marqueeOf(clock: MarqueeClock, line: MarqueeLine) =
    this.then(MarqueeDrawElement(clock, line)).then(MarqueeLayoutElement(clock, line))

/**
 * One running line, between its layout (which measures it and registers it with the clock) and
 * its drawing (which shows the part the line's width allows): what both know of it. Also the
 * line's key in the clock.
 */
private class MarqueeLine {
    /** The direction of a [MarqueeText]'s text, as its layout found it (not the screen's); null
     *  for a row of several ([marquee]): the layout's then. */
    var textRtl: Boolean? = null
    /** How far it travels to show its end, px (0: it fits). */
    var distance = 0
    /** Its full width, px. */
    var full = 0
    var rtl = false

    /** Where the content's left edge is: at the start (the right, for right-to-left text) plus
     *  how far it has moved. Reads the clock's frame. */
    fun x(clock: MarqueeClock): Float {
        val moved = clock.offsetOf(this)
        return if (rtl) -distance + moved else -moved
    }
}

private class MarqueeLayoutElement(val clock: MarqueeClock, val line: MarqueeLine) : ModifierNodeElement<MarqueeLayout>() {
    override fun create() = MarqueeLayout(clock, line)

    override fun update(node: MarqueeLayout) {
        if (node.clock !== clock || node.line !== line) {
            node.clock.remove(node.line)
            node.clock = clock
            node.line = line
            node.invalidateMeasurement()
        }
    }

    override fun InspectorInfo.inspectableProperties() {
        name = "marquee"
    }

    override fun hashCode() = 31 * clock.hashCode() + line.hashCode()

    override fun equals(other: Any?) = other is MarqueeLayoutElement && other.clock === clock && other.line === line
}

/**
 * Lays its content out at its full width on one line, as wide itself as its constraints allow:
 * measured once, moved by a layer's translation each tick (nothing is composed or measured per
 * frame).
 */
private class MarqueeLayout(var clock: MarqueeClock, var line: MarqueeLine) : Modifier.Node(), LayoutModifierNode {
    override fun MeasureScope.measure(measurable: Measurable, constraints: Constraints): MeasureResult {
        val p = measurable.measure(constraints.copy(maxWidth = Constraints.Infinity))
        val width = p.width.coerceIn(constraints.minWidth, constraints.maxWidth)
        val layoutRtl = layoutDirection == LayoutDirection.Rtl
        val l = line
        l.distance = p.width - width
        l.full = p.width
        clock.put(l, l.distance.toFloat())
        return layout(width, p.height) {
            if (l.distance > 0) {
                l.rtl = l.textRtl ?: layoutRtl
                p.placeWithLayer(0, 0) { translationX = l.x(clock) }
            } else {
                p.place(0, 0)
            }
        }
    }

    override fun onReset() {
        // A list row reused for another item: it starts from its start, by the next round.
        clock.remove(line)
        invalidateMeasurement()
    }

    override fun onDetach() {
        clock.remove(line)
    }
}

private class MarqueeDrawElement(val clock: MarqueeClock, val line: MarqueeLine) : ModifierNodeElement<MarqueeDraw>() {
    override fun create() = MarqueeDraw(clock, line)

    override fun update(node: MarqueeDraw) {
        node.clock = clock
        node.line = line
        node.invalidateDraw()
    }

    override fun hashCode() = 31 * clock.hashCode() + line.hashCode()

    override fun equals(other: Any?) = other is MarqueeDrawElement && other.clock === clock && other.line === line
}

/** Shows the part of a running line its width allows, faded at the edge that hides text; plain
 *  drawing (no layer of its own) for a line that fits. */
private class MarqueeDraw(var clock: MarqueeClock, var line: MarqueeLine) : Modifier.Node(), DrawModifierNode {
    override fun ContentDrawScope.draw() {
        val l = line
        if (l.distance <= 0) return drawContent()
        val fade = FADE.toPx()
        val x = l.x(clock)
        val w = size.width
        val hiddenLeft = (-x).coerceAtLeast(0f)
        val hiddenRight = (x + l.full - w).coerceAtLeast(0f)
        val f = (fade / w).coerceAtMost(0.5f)
        drawIntoCanvas { canvas ->
            // (Taller than the line: an accent above it or a tail below it isn't cut.)
            canvas.saveLayer(Rect(0f, -size.height, w, 2 * size.height), Paint())
            drawContent()
            drawRect(
                Brush.horizontalGradient(
                    0f to Color.Black.copy(alpha = 1f - (hiddenLeft / fade).coerceIn(0f, 1f)),
                    f to Color.Black,
                    1f - f to Color.Black,
                    1f to Color.Black.copy(alpha = 1f - (hiddenRight / fade).coerceIn(0f, 1f)),
                ),
                topLeft = Offset(0f, -size.height),
                size = size.copy(height = 3 * size.height),
                blendMode = BlendMode.DstIn,
            )
            canvas.restore()
        }
    }

    private companion object {
        val FADE = 16.dp
    }
}
