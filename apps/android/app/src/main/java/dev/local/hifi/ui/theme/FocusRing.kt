package dev.local.hifi.ui.theme

import androidx.compose.foundation.IndicationNodeFactory
import androidx.compose.foundation.interaction.FocusInteraction
import androidx.compose.foundation.interaction.InteractionSource
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.node.DelegatableNode
import androidx.compose.ui.node.DelegatingNode
import androidx.compose.ui.node.DrawModifierNode
import androidx.compose.ui.node.invalidateDraw
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

/**
 * What a control shows when the D-pad or a keyboard has it (an Android TV remote, a keyboard on a
 * tablet): a 2 dp ring in the look's text colour, with a faint wash of it inside, over the
 * press ripple every control has anyway. A touch never focuses a button, so on a phone nothing
 * changes. Provided as the app's [androidx.compose.foundation.LocalIndication], so every
 * `clickable`, `selectable` and `toggleable` gets it without a word in its own code.
 *
 * The ring follows the usual shapes without being told them: a control no taller than 56 dp is
 * a pill or a circle (the radius is half its height), anything bigger a card's corner.
 */
class FocusRing(private val color: Color, private val press: IndicationNodeFactory?) : IndicationNodeFactory {
    override fun create(interactionSource: InteractionSource): DelegatableNode = FocusRingNode(interactionSource, color, press?.create(interactionSource))

    override fun equals(other: Any?) = other is FocusRing && other.color == color && other.press == press
    override fun hashCode() = 31 * color.hashCode() + press.hashCode()
}

/** The app's indication with [color] for the ring (see [FocusRing]). */
@Composable
fun focusRing(color: Color = LocalTokens.current.colors.on): FocusRing = FocusRing(color, ripple())

/** The ring alone, for a Material component that draws its own press ripple. */
@Composable
fun focusRingOnly(): FocusRing = FocusRing(LocalTokens.current.colors.on, null)

private class FocusRingNode(source: InteractionSource, color: Color, press: DelegatableNode?) : DelegatingNode() {
    init {
        press?.let { delegate(it) }
        delegate(RingDraw(source, color))
    }
}

private class RingDraw(private val source: InteractionSource, private val color: Color) : DrawModifierNode, androidx.compose.ui.Modifier.Node() {
    private var focused = false

    override fun onAttach() {
        coroutineScope.launch {
            var count = 0
            source.interactions.collect { i ->
                when (i) {
                    is FocusInteraction.Focus -> count++
                    is FocusInteraction.Unfocus -> count--
                    else -> return@collect
                }
                val now = count > 0
                if (now != focused) {
                    focused = now
                    invalidateDraw()
                }
            }
        }
    }

    override fun ContentDrawScope.draw() {
        drawContent()
        if (!focused) return
        val stroke = 2.dp.toPx()
        val radius = if (size.height <= 56.dp.toPx()) size.minDimension / 2 else 24.dp.toPx()
        val r = CornerRadius(radius)
        drawRoundRect(color.copy(alpha = 0.12f), cornerRadius = r)
        drawRoundRect(
            color,
            topLeft = Offset(stroke / 2, stroke / 2),
            size = Size(size.width - stroke, size.height - stroke),
            cornerRadius = CornerRadius((radius - stroke / 2).coerceAtLeast(0f)),
            style = Stroke(stroke),
        )
    }
}
