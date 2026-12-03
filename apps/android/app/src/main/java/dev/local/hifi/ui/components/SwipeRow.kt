package dev.local.hifi.ui.components

import android.view.HapticFeedbackConstants
import androidx.annotation.DrawableRes
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.indication
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.PressInteraction
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.absoluteOffset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemGestures
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.AbsoluteAlignment
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerId
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import dev.local.hifi.ui.theme.Palette
import dev.local.hifi.ui.theme.Type
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sign

/** What swiping a row to one side does (swipe.ts's SwipeSide). */
class SwipeAction(
    /** What the button says, in the UI language ("Favourite"). */
    val label: String,
    @DrawableRes val icon: Int,
    val tone: Tone = Tone.Plain,
    val run: () -> Unit,
) {
    /** On: porcelain (the heart). Plain: a playlist. Danger: red (taking out). Brass and violet
     *  are the signal's and never an action's. */
    enum class Tone { On, Plain, Danger }
}

/** The swiped rows of a screen: only one stands open at a time. */
class SwipeGroup {
    internal var open: SwipeHandle? = null

    /** Close the open row (the list scrolled, a sheet opened). */
    fun closeAll() {
        open?.close?.invoke()
    }

    /** The touch that last closed a row from outside it: a row it lands on doesn't play. */
    internal var closedBy: PointerId? = null

    internal fun closeIfOutside(at: Offset, pointer: PointerId) {
        val o = open ?: return
        if (!o.bounds.contains(at)) {
            closedBy = pointer
            o.close()
        }
    }
}

internal class SwipeHandle {
    var close: () -> Unit = {}
    var bounds: Rect = Rect.Zero
}

/** A touch anywhere in this area outside the open row closes it (its own row decides for itself). */
@Composable
fun Modifier.closesSwipes(group: SwipeGroup): Modifier {
    val origin = remember { floatArrayOf(0f, 0f) }
    return onGloballyPositioned { val p = it.positionInRoot(); origin[0] = p.x; origin[1] = p.y }
        .pointerInput(group) {
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                group.closeIfOutside(Offset(down.position.x + origin[0], down.position.y + origin[1]), down.id)
            }
        }
}

/** The tile's words: small and bold (swipe.css `.cap span`). */
private val TileLabel = Type.caption.copy(fontWeight = FontWeight.SemiBold)

private val Settle = tween<Float>(240, easing = CubicBezierEasing(0.2f, 0.8f, 0.2f, 1f))

/**
 * A row that swipes sideways, the way iOS lists do (swipe.ts): right for [right] (the heart),
 * left for [left]. The row follows the finger and the gap it leaves holds the action; a short
 * swipe (past 52 dp) leaves it open on a button, a long one (past half the row) acts on letting
 * go, with one light tick as it gets there. A gesture that starts more up-and-down than
 * sideways is the list's scroll and is left alone; one that starts at the screen's edges is
 * the system's Back. A tap plays ([onTap]); on an open row, or while another row is open, it
 * only closes that row.
 */
@Composable
fun SwipeRow(
    group: SwipeGroup,
    right: SwipeAction?,
    left: SwipeAction?,
    onTap: (() -> Unit)?,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit,
) {
    val density = LocalDensity.current
    val view = LocalView.current
    val scope = rememberCoroutineScope()
    val offset = remember { Animatable(0f) }
    var full by remember { mutableStateOf(false) }
    val handle = remember { SwipeHandle() }
    val rightNow by rememberUpdatedState(right)
    val leftNow by rememberUpdatedState(left)
    val tapNow by rememberUpdatedState(onTap)
    val interaction = remember { MutableInteractionSource() }
    val measurer = rememberTextMeasurer()
    val gestures = WindowInsets.systemGestures
    val layoutDirection = LocalLayoutDirection.current
    val edgeLeft = gestures.getLeft(density, layoutDirection)
    val edgeRight = gestures.getRight(density, layoutDirection)
    val screenWidth = LocalWindowInfo.current.containerSize.width
    val rowLeft = remember { floatArrayOf(0f) }

    fun sideOf(dx: Float): SwipeAction? = if (dx > 0) rightNow else if (dx < 0) leftNow else null

    fun settle(to: Float) {
        full = false
        if (to != 0f) {
            if (group.open !== handle) group.open?.close?.invoke()
            group.open = handle
        } else if (group.open === handle) group.open = null
        scope.launch { offset.animateTo(to, Settle) }
    }
    handle.close = { settle(0f) }
    DisposableEffect(group) { onDispose { if (group.open === handle) group.open = null } }

    // Which side the gap is on: changes only as the row passes its rest, so the row's content
    // isn't composed again for every pixel it moves.
    val gap by remember { derivedStateOf { sign(offset.value) } }
    // The running names rest while a row is off its rest (swiped, or standing open): the row's
    // movement is the finger's alone.
    HoldMarquee(gap != 0f)

    Box(
        modifier.fillMaxWidth().clipToBounds()
            .onGloballyPositioned { handle.bounds = it.boundsInRoot(); rowLeft[0] = it.positionInRoot().x }
            .semantics {
                // Swipes can't be done by a screen reader: the same actions, listed.
                customActions = listOfNotNull(right, left).map { a -> CustomAccessibilityAction(a.label) { a.run(); true } }
            }
            .pointerInput(group, edgeLeft, edgeRight, screenWidth) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    // The screen's edges belong to the system's Back gesture: no swipe starts there.
                    val x = down.position.x + rowLeft[0]
                    val edge = x < edgeLeft || x > screenWidth - edgeRight
                    // Another row stands open: this touch closes it, and a tap here does nothing
                    // more (it was meant for the open row, not to play this one).
                    val opened = group.open
                    val closing = (opened != null && opened !== handle) || group.closedBy == down.id
                    if (closing) opened?.close?.invoke()
                    val base = offset.value
                    val width = size.width.toFloat()
                    var sideways: Boolean? = null
                    while (true) {
                        val event = awaitPointerEvent()
                        val change = event.changes.firstOrNull { it.id == down.id } ?: return@awaitEachGesture
                        if (!change.pressed) {
                            when (sideways) {
                                true -> {
                                    change.consume()
                                    val dx = offset.value
                                    val act = sideOf(dx)
                                    val label = act?.let { measurer.measure(it.label, TileLabel, softWrap = false, maxLines = 1).size.width / density.density + 1f } ?: 0f
                                    val d = density.density
                                    when (val r = SwipeMath.release(dx / d, width / d, act != null, SwipeMath.openWidth(label))) {
                                        SwipeMath.Release.Act -> { settle(0f); act?.run?.invoke() }
                                        is SwipeMath.Release.Open -> settle(r.dx * d)
                                        SwipeMath.Release.Close -> settle(0f)
                                    }
                                }
                                // A plain tap: on an open row it closes it instead of playing; a
                                // tap a button inside the row took (the heart) is the button's.
                                null -> if (!change.isConsumed && !closing) {
                                    if (base != 0f) settle(0f)
                                    else tapNow?.let { tap ->
                                        scope.launch {
                                            val press = PressInteraction.Press(change.position)
                                            interaction.emit(press)
                                            interaction.emit(PressInteraction.Release(press))
                                        }
                                        tap()
                                    }
                                }
                                false -> Unit
                            }
                            return@awaitEachGesture
                        }
                        val mx = change.position.x - down.position.x
                        val my = change.position.y - down.position.y
                        if (sideways == null) {
                            sideways = SwipeMath.decide(mx / density.density, my / density.density, !edge && sideOf(base + mx) != null)
                            if (sideways == null) {
                                // The list may have taken the gesture for a scroll meanwhile.
                                if (awaitPointerEvent(PointerEventPass.Final).changes.any { it.id == down.id && it.isConsumed }) return@awaitEachGesture
                                continue
                            }
                            if (sideways == false) return@awaitEachGesture
                        }
                        change.consume()
                        val raw = base + mx
                        val dx = SwipeMath.offset(raw, width, sideOf(raw) != null)
                        val nowFull = SwipeMath.isFull(dx, width)
                        if (nowFull && !full) view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                        full = nowFull
                        if (group.open !== handle) {
                            group.open?.close?.invoke()
                            group.open = handle
                        }
                        scope.launch { offset.snapTo(dx) }
                    }
                }
            }
            .indication(interaction, LocalIndication.current),
    ) {
        if (gap != 0f) {
            val action = if (gap > 0) right else left
            // (Sized to the row once the row's content has set its height.)
            if (action != null) Box(Modifier.matchParentSize()) {
                SwipeTile(
                    action,
                    full,
                    width = { abs(offset.value) },
                    atRight = gap < 0,
                    onClick = {
                        settle(0f)
                        action.run()
                    },
                )
            }
        }
        // (Moved by its own finger direction, not mirrored in right-to-left languages.)
        Box(Modifier.absoluteOffset { IntOffset(offset.value.roundToInt(), 0) }) { content() }
    }
}

/** The action in the gap: a rounded tile inset in it, tinted while it is only offered and filled
 *  once letting go would act (swipe.css). */
@Composable
private fun androidx.compose.foundation.layout.BoxScope.SwipeTile(action: SwipeAction, full: Boolean, width: () -> Float, atRight: Boolean, onClick: () -> Unit) {
    val density = LocalDensity.current.density
    val danger = action.tone == SwipeAction.Tone.Danger
    val base = if (danger) Palette.Alarm else Palette.Porcelain
    val fill by animateColorAsState(if (full) base else base.copy(alpha = if (danger) 0.14f else 0.10f), tween(160), label = "tileFill")
    val ink by animateColorAsState(if (full) Palette.Ink else base, tween(160), label = "tileInk")
    val iconScale by animateFloatAsState(if (full) 1.12f else 1f, tween(160), label = "tileIcon")
    Box(
        Modifier.align(if (atRight) AbsoluteAlignment.CenterRight else AbsoluteAlignment.CenterLeft)
            .fillMaxHeight()
            .layout { m, c ->
                val w = width().roundToInt().coerceAtLeast(0)
                // (A pass measured without a height bound, as an intrinsic one: no height to fill.
                // Constraints.fixed with an unbounded height threw, and brought the app down.)
                val h = if (c.hasBoundedHeight) c.maxHeight else c.minHeight
                val p = m.measure(Constraints.fixed(w, h))
                layout(w, h) { p.place(0, 0) }
            }
            .clickable(onClick = onClick),
    ) {
        Box(
            Modifier.fillMaxSize().padding(vertical = 6.dp, horizontal = 8.dp)
                .graphicsLayer { alpha = SwipeMath.shown(width() / density) }
                .clip(RoundedCornerShape(14.dp))
                .background(fill)
                .then(if (full) Modifier else Modifier.border(1.dp, base.copy(alpha = if (danger) 0.3f else 0.12f), RoundedCornerShape(14.dp))),
            contentAlignment = Alignment.Center,
        ) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.padding(horizontal = 10.dp)) {
                Ic(action.icon, ink, Modifier.scale(iconScale), size = 22.dp)
                Text(
                    action.label,
                    style = TileLabel,
                    color = ink,
                    maxLines = 1,
                    softWrap = false,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}
