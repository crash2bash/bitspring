package dev.local.hifi.ui.components

import androidx.compose.ui.unit.IntOffset
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ButtonGroupDefaults
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.Text
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.sp
import androidx.compose.material3.ToggleButton
import androidx.compose.material3.ToggleButtonDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.local.hifi.ui.theme.GlassTint
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass
import androidx.compose.foundation.indication
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.runtime.remember
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import dev.local.hifi.ui.theme.focusRingOnly

/** One choice of a segmented row. */
/** [description]: what a screen reader says for it, when that is more than its [label]. */
data class Segment<T>(val value: T, val label: String, val enabled: Boolean = true, val description: String? = null)

/**
 * A row of mutually exclusive choices (the player's Cover / Signal / Lyrics, the look).
 * Material: a connected button group whose chosen segment grows into a full pill. Glass: a
 * capsule with a lit pane that slides to the chosen segment.
 */
@Composable
fun <T> SegmentedRow(
    segments: List<Segment<T>>,
    selected: T,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier,
    height: Dp = LocalTokens.current.shapes.segmentHeight,
    /** Labels shrink (down to 11 sp) rather than lose their ends: four long choices in a
     *  language with long words ("до 384 кГц"). */
    shrink: Boolean = false,
) {
    if (LocalTokens.current.look == Look.Glass) GlassSegments(segments, selected, onSelect, modifier, height, shrink)
    else MaterialSegments(segments, selected, onSelect, modifier, height, shrink)
}

/** A segment's words, on one line: cut with an ellipsis, or with [shrink] made smaller to fit. */
@Composable
private fun SegmentLabel(text: String, color: Color, shrink: Boolean, modifier: Modifier = Modifier) {
    if (shrink) {
        BasicText(
            text,
            modifier = modifier,
            style = Type.label.copy(color = color, textAlign = TextAlign.Center),
            maxLines = 1,
            autoSize = TextAutoSize.StepBased(minFontSize = 11.sp, maxFontSize = Type.label.fontSize, stepSize = 0.5.sp),
        )
    } else {
        Text(text, style = Type.label, color = color, textAlign = TextAlign.Center, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = modifier)
    }
}

@Composable
private fun <T> MaterialSegments(segments: List<Segment<T>>, selected: T, onSelect: (T) -> Unit, modifier: Modifier, height: Dp, shrink: Boolean) {
    val c = LocalTokens.current.colors
    Row(modifier.selectableGroup(), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        segments.forEachIndexed { i, s ->
            val on = s.value == selected
            val weight by animateFloatAsState(if (on) 1.25f else 1f, spring(dampingRatio = 0.7f, stiffness = 600f), label = "segWeight")
            val shapes = when (i) {
                0 -> ButtonGroupDefaults.connectedLeadingButtonShapes(shape = RoundedCornerShape(topStart = 20.dp, bottomStart = 20.dp, topEnd = 8.dp, bottomEnd = 8.dp))
                segments.lastIndex -> ButtonGroupDefaults.connectedTrailingButtonShapes(shape = RoundedCornerShape(topStart = 8.dp, bottomStart = 8.dp, topEnd = 20.dp, bottomEnd = 20.dp))
                else -> ButtonGroupDefaults.connectedMiddleButtonShapes(shape = RoundedCornerShape(8.dp))
            }
            // (Material's toggle draws its own ripple: the D-pad's ring comes on top of it.)
            val press = remember { MutableInteractionSource() }
            ToggleButton(
                checked = on,
                onCheckedChange = { if (it) onSelect(s.value) },
                enabled = s.enabled,
                shapes = shapes,
                interactionSource = press,
                colors = ToggleButtonDefaults.colors(
                    containerColor = c.control,
                    contentColor = c.mist,
                    checkedContainerColor = c.selected,
                    checkedContentColor = c.onSelected,
                    disabledContainerColor = c.control,
                    disabledContentColor = c.mistDim,
                ),
                contentPadding = PaddingValues(horizontal = if (shrink) 4.dp else 8.dp),
                modifier = Modifier.weight(weight).height(height).indication(press, focusRingOnly())
                    .then(s.description?.let { d -> Modifier.semantics { contentDescription = d } } ?: Modifier),
            ) {
                SegmentLabel(s.label, LocalContentColor.current, shrink)
            }
        }
    }
}

@Composable
private fun <T> GlassSegments(segments: List<Segment<T>>, selected: T, onSelect: (T) -> Unit, modifier: Modifier, height: Dp, shrink: Boolean) {
    val c = LocalTokens.current.colors
    BoxWithConstraints(modifier.height(height).glass(RoundedCornerShape(height / 2)).padding(4.dp)) {
        val segW = maxWidth / segments.size
        val at = segments.indexOfFirst { it.value == selected }.coerceAtLeast(0)
        // (offset is laid out from the start edge, so it mirrors by itself in right-to-left; read
        // in its lambda, at placement, so the slide moves the pane without composing the row)
        val x = animateDpAsState(segW * at, spring(dampingRatio = 0.62f, stiffness = 500f), label = "pill")
        Box(
            Modifier.offset { IntOffset(x.value.roundToPx(), 0) }.width(segW).fillMaxHeight()
                .glass(RoundedCornerShape((height - 8.dp) / 2), GlassTint.Lit, lift = false),
        )
        Row(Modifier.fillMaxSize().selectableGroup()) {
            segments.forEach { s ->
                val on = s.value == selected
                Box(
                    Modifier.weight(1f).fillMaxHeight()
                        .selectable(selected = on, enabled = s.enabled, role = Role.Tab) { onSelect(s.value) }
                        .then(s.description?.let { d -> Modifier.semantics { contentDescription = d } } ?: Modifier),
                    contentAlignment = Alignment.Center,
                ) {
                    SegmentLabel(
                        s.label,
                        if (on) c.on else if (s.enabled) c.mist else c.mistDim,
                        shrink,
                        Modifier.padding(horizontal = if (shrink) 3.dp else 6.dp),
                    )
                }
            }
        }
    }
}
