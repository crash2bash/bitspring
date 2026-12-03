package dev.local.hifi.ui.theme

import android.os.Build
import androidx.compose.foundation.background
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.CacheDrawModifierNode
import androidx.compose.ui.draw.CacheDrawScope
import androidx.compose.ui.draw.DrawResult
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.node.DelegatingNode
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.platform.InspectorInfo
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.isSimple
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.addOutline
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.dp
import dev.chrisbanes.haze.HazeInputScale
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.HazeStyle
import dev.chrisbanes.haze.HazeTint
import dev.chrisbanes.haze.hazeEffect
import kotlin.math.cos
import kotlin.math.sin

/** The backdrop the glass panels blur (set by the shell in the glass look). */
val LocalHazeState = staticCompositionLocalOf<HazeState?> { null }

/**
 * Whether glass panels blur what is behind them. Real blur needs RenderEffect (Android 12);
 * below that the panels are translucent fills dark enough to keep text readable.
 */
val LocalGlassBlur = compositionLocalOf { Build.VERSION.SDK_INT >= Build.VERSION_CODES.S }

/**
 * How the panes blur. [inputScale]: the resolution the backdrop is blurred at (Haze's input
 * scale): the panes blur the backdrop, which is already a blurred picture of the cover (no
 * detail a smaller copy could lose), so blurring it at a fraction of the screen's resolution
 * looks the same and costs a fraction. [paneBlur] false (debug and benchmark builds only,
 * `--es paneBlur false`): no pane blurs at all, to measure what the blur costs; [shadows] false
 * (`--es glassShadows false`): no pane or key casts its shadow, to measure what those cost.
 */
data class GlassTuning(val paneBlur: Boolean = true, val inputScale: Float = PANE_BLUR_INPUT_SCALE, val shadows: Boolean = true)

/** See [GlassTuning.inputScale]: the backdrop is blurred at a quarter of the screen's size. On the
 *  emulator every scale down to 0.1 left the Player, Library and Equalizer screens within 3/255 of
 *  the full-size blur (what the eye can't tell); a quarter keeps a margin for what still screens
 *  can't show (a pane moving over the backdrop, a denser display). */
const val PANE_BLUR_INPUT_SCALE = 0.25f

val LocalGlassTuning = staticCompositionLocalOf { GlassTuning() }

/** How a piece of glass is tinted. */
enum class GlassTint {
    /** Clear glass: the panels, capsules and round keys. */
    Clear,

    /** The selected segment, the active tab: a brighter pane inside a capsule (no blur of its own). */
    Lit,

    /** The instrument screen set into the signal card: dark and recessed. */
    Well,
}

/** A CSS-style angled gradient (`linear-gradient(<deg>, …)`) across a box of the given size. */
fun angledGradient(degrees: Float, width: Float, height: Float, vararg stops: Pair<Float, Color>): Brush {
    val rad = Math.toRadians(degrees.toDouble())
    val dx = sin(rad).toFloat()
    val dy = -cos(rad).toFloat()
    val half = (kotlin.math.abs(width * dx) + kotlin.math.abs(height * dy)) / 2f
    val c = Offset(width / 2f, height / 2f)
    return Brush.linearGradient(*stops, start = c - Offset(dx * half, dy * half), end = c + Offset(dx * half, dy * half))
}

private val Highlight = Color.White.copy(alpha = 0.38f)
private val Edge = Color.White.copy(alpha = 0.17f)

/**
 * A pane of glass (player-looks.html `.glass`): the backdrop blurred behind it, a faint white
 * sheen, a hairline edge, light catching the top edge and a soft shadow under it.
 *
 * @param lift whether it floats (casts a shadow): the controls do, panes inside a panel don't.
 * @param blur whether it blurs the backdrop. Small keys don't: over the backdrop (already a
 *   blurred picture) their blur can't be seen, and each blurred pane costs a render pass.
 */
@Composable
fun Modifier.glass(shape: Shape, tint: GlassTint = GlassTint.Clear, lift: Boolean = true, blur: Boolean = true): Modifier {
    val haze = LocalHazeState.current
    val blurOn = LocalGlassBlur.current && blur
    val tuning = LocalGlassTuning.current
    val scale = if (tuning.inputScale < 1f) HazeInputScale.Fixed(tuning.inputScale) else HazeInputScale.None
    var m = this
    if (lift && tint != GlassTint.Well && tuning.shadows) {
        // A drop shadow, not the system's elevation shadow: that one is drawn under the whole
        // pane and shows through the glass as a dark blot.
        m = m.dropShadow(shape, Shadow(radius = 28.dp, color = Color.Black.copy(alpha = 0.30f), offset = DpOffset(0.dp, 10.dp)))
    }
    m = m.clip(shape)
    when (tint) {
        GlassTint.Clear -> {
            if (haze != null && blur && tuning.paneBlur) {
                m = m.hazeEffect(
                    state = haze,
                    style = HazeStyle(
                        backgroundColor = GlassTokens.colors.background,
                        // (an explicit clear tint: Haze would otherwise lay its default grey over the blur)
                        tints = listOf(HazeTint(Color.Transparent)),
                        blurRadius = 26.dp,
                        noiseFactor = 0f,
                        // Without blur, a fill dark enough for the porcelain text over any cover.
                        fallbackTint = HazeTint(Color(0xFF141C2A).copy(alpha = 0.72f)),
                    ),
                ) {
                    blurEnabled = blurOn
                    inputScale = scale
                }
            }
            m = m.drawWithCache {
                val sheen = angledGradient(
                    160f, size.width, size.height,
                    0f to Color.White.copy(alpha = 0.15f), 0.45f to Color.White.copy(alpha = 0.05f), 1f to Color.White.copy(alpha = 0.09f),
                )
                onDrawBehind { drawRect(sheen) }
            }
        }
        GlassTint.Lit -> m = m.drawWithCache {
            val fill = Brush.verticalGradient(listOf(Color.White.copy(alpha = 0.30f), Color.White.copy(alpha = 0.12f)))
            onDrawBehind { drawRect(fill) }
        }
        GlassTint.Well -> m = m.background(Color(0x94030710))
    }
    return if (tint == GlassTint.Well) m.wellEdge(shape) else m.glassEdge(shape, tint)
}

/**
 * The lit rim in one stroke: light catching the top edge, a hairline down the sides, a fainter
 * light along the bottom (CSS: a border plus two inset shadows). One gradient stroke per pane,
 * drawn as a rounded rectangle where the shape is one: path strokes on every pane cost the GPU
 * a few milliseconds a frame.
 *
 * A modifier node of its own (not `drawWithCache` with a lambda made at each call): an element
 * that compares equal as long as its shape and colours do, so a pane composed again with the
 * same rim keeps its drawing, and its layer (with the blur under it) isn't drawn again for it.
 */
fun Modifier.glassEdge(shape: Shape, tint: GlassTint = GlassTint.Clear, edge: Color = Edge, highlight: Color = Highlight): Modifier =
    this then GlassEdgeElement(shape, tint, edge, highlight)

/** The well's edge: shade along its top inside (recessed), light along its bottom outside. */
private fun Modifier.wellEdge(shape: Shape): Modifier = this then GlassEdgeElement(shape, GlassTint.Well, Color.Unspecified, Color.Unspecified)

private data class GlassEdgeElement(val shape: Shape, val tint: GlassTint, val edge: Color, val highlight: Color) : ModifierNodeElement<GlassEdgeNode>() {
    override fun create() = GlassEdgeNode(this)

    override fun update(node: GlassEdgeNode) = node.update(this)

    override fun InspectorInfo.inspectableProperties() {
        name = "glassEdge"
        properties["tint"] = tint
    }
}

private class GlassEdgeNode(private var rim: GlassEdgeElement) : DelegatingNode() {
    private val cache = delegate(CacheDrawModifierNode { if (rim.tint == GlassTint.Well) wellRim(rim.shape) else glassRim(rim) })

    fun update(next: GlassEdgeElement) {
        if (next == rim) return
        rim = next
        cache.invalidateDrawCache()
    }
}

private fun CacheDrawScope.glassRim(e: GlassEdgeElement): DrawResult {
    val h = size.height
    val side = if (e.tint == GlassTint.Lit) Color.Transparent else e.edge
    val top = if (e.tint == GlassTint.Lit) Color.White.copy(alpha = 0.55f) else e.highlight
    val rim = Brush.verticalGradient(
        0f to top,
        minOf(0.5f, 10.dp.toPx() / h) to side,
        maxOf(0.5f, 1f - 6.dp.toPx() / h) to side,
        1f to lerp(side, Color.White, 0.10f).copy(alpha = side.alpha + 0.07f),
    )
    val width = 1.dp.toPx()
    val outline = e.shape.createOutline(size, layoutDirection, this)
    val path = if (outline is Outline.Rounded && !outline.roundRect.isSimple) Path().apply { addOutline(outline) } else null
    val r = (outline as? Outline.Rounded)?.roundRect?.topLeftCornerRadius ?: CornerRadius.Zero
    return onDrawWithContent {
        drawContent()
        when {
            path != null -> drawPath(path, rim, style = Stroke(width))
            else -> drawRoundRect(
                rim, Offset(width / 2, width / 2), Size(size.width - width, size.height - width),
                CornerRadius(maxOf(0f, r.x - width / 2), maxOf(0f, r.y - width / 2)), style = Stroke(width),
            )
        }
    }
}

private fun CacheDrawScope.wellRim(shape: Shape): DrawResult {
    val h = size.height
    val rim = Brush.verticalGradient(
        0f to Color.Black.copy(alpha = 0.6f),
        minOf(0.5f, 4.dp.toPx() / h) to Color.Transparent,
        maxOf(0.5f, 1f - 3.dp.toPx() / h) to Color.Transparent,
        1f to Color.White.copy(alpha = 0.10f),
    )
    val width = 1.5.dp.toPx()
    val r = ((shape.createOutline(size, layoutDirection, this) as? Outline.Rounded)?.roundRect?.topLeftCornerRadius) ?: CornerRadius.Zero
    return onDrawWithContent {
        drawContent()
        drawRoundRect(rim, Offset(width / 2, width / 2), Size(size.width - width, size.height - width), CornerRadius(r.x - width / 2, r.y - width / 2), style = Stroke(width))
    }
}
