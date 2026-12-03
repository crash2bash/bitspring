package dev.local.hifi.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import dev.local.hifi.ui.theme.GlassTint
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass

/**
 * The library's sections as one row of tabs that scrolls sideways when the names don't fit
 * (Russian, Greek, Hungarian…), fading at the edge where there is more of it (Library.svelte's
 * `.seg` on a phone). Material: a tonal track with the chosen tab filled in porcelain. Glass: a
 * capsule with the chosen tab as a lit pane. The chosen tab is scrolled into sight.
 */
@Composable
fun <T> ScrollTabs(tabs: List<Segment<T>>, selected: T, onSelect: (T) -> Unit, modifier: Modifier = Modifier) {
    val t = LocalTokens.current
    val c = t.colors
    val glass = t.look == Look.Glass
    val height = t.shapes.segmentHeight
    val outer = RoundedCornerShape(height / 2)
    val inner = RoundedCornerShape((height - 8.dp) / 2)
    val state = rememberLazyListState()
    val at = tabs.indexOfFirst { it.value == selected }
    LaunchedEffect(at) {
        if (at >= 0 && state.layoutInfo.visibleItemsInfo.none { it.index == at && it.offset >= 0 && it.offset + it.size <= state.layoutInfo.viewportEndOffset }) {
            state.animateScrollToItem(at)
        }
    }
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    // The tabs' own side padding gives way first (down to [TIGHTEST_PAD]) when the names are too
    // long for the row (large text, long words), so the row scrolls only when even that is not
    // enough: a row cut at the edge ("Pl…") is the last resort, not the first.
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val labelsWidth = remember(tabs, measurer, density) {
        with(density) { tabs.sumOf { measurer.measure(it.label, Type.label.copy(fontWeight = FontWeight.SemiBold), maxLines = 1).size.width }.toDp() }
    }
    BoxWithConstraints(modifier.fillMaxWidth().height(height).then(if (glass) Modifier.glass(outer, lift = false) else Modifier.clip(outer).background(c.control))) {
        val pad = ((maxWidth - 8.dp - labelsWidth) / (2 * tabs.size.coerceAtLeast(1))).coerceIn(TIGHTEST_PAD, 14.dp)
        LazyRow(
            state = state,
            contentPadding = PaddingValues(4.dp),
            modifier = Modifier.fillMaxWidth().fillMaxHeight().selectableGroup()
                .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
                .drawWithContent {
                    drawContent()
                    // Where more of the row is hidden, its edge fades out.
                    val fade = 32.dp.toPx()
                    val startMore = state.canScrollBackward
                    val endMore = state.canScrollForward
                    val leftMore = if (rtl) endMore else startMore
                    val rightMore = if (rtl) startMore else endMore
                    if (leftMore) drawRect(Brush.horizontalGradient(listOf(Color.Transparent, Color.Black), startX = 0f, endX = fade), blendMode = BlendMode.DstIn)
                    if (rightMore) drawRect(Brush.horizontalGradient(listOf(Color.Black, Color.Transparent), startX = size.width - fade, endX = size.width), blendMode = BlendMode.DstIn)
                },
        ) {
            itemsIndexed(tabs, key = { _, s -> s.value.toString() }) { _, s ->
                val on = s.value == selected
                Box(
                    Modifier.fillMaxHeight().clip(inner)
                        .then(
                            when {
                                !on -> Modifier
                                glass -> Modifier.glass(inner, GlassTint.Lit, lift = false)
                                else -> Modifier.background(c.selected)
                            },
                        )
                        .selectable(on, role = Role.Tab) { onSelect(s.value) }
                        .padding(horizontal = pad),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        s.label,
                        style = if (on) Type.label.copy(fontWeight = FontWeight.SemiBold) else Type.label,
                        color = when {
                            on && !glass -> c.onSelected
                            on -> c.on
                            else -> c.mist
                        },
                        maxLines = 1,
                    )
                }
            }
        }
    }
}

/** The least side padding a tab keeps before the row scrolls instead. */
private val TIGHTEST_PAD = 7.dp
