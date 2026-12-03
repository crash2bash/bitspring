package dev.local.hifi.ui.components

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Fill
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.theme.LocalTokens

/** The web's star (Stars.svelte), in a 14-unit box. */
private const val STAR = "M7 1.3l1.7 3.6 3.9.5-2.9 2.7.8 3.9L7 10.1 3.5 12l.8-3.9L1.4 5.4l3.9-.5z"

/**
 * A track's rating: five stars (Stars.svelte). A tap on star N gives N; a tap on the star that is
 * the rating already takes the stars away. Each star is a finger's width (48 dp); the stars not given are
 * plainly there, in the hairline colour, the given ones porcelain. Left to right in every
 * language, as a scale is.
 */
@Composable
fun Stars(value: Int, label: String, onChange: (Int) -> Unit, modifier: Modifier = Modifier, star: Dp = 18.dp) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val path = remember { PathParser().parsePathString(STAR).toPath() }
    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
        // Each star a 48 dp square, a finger's width (a 36 dp pitch left each a target too small
        // to hit reliably), the row moved back by the extra margin so the first star stays
        // lined up with the words above it.
        Row(modifier.offset(x = (-6).dp).semantics { contentDescription = label }, verticalAlignment = Alignment.CenterVertically) {
            for (n in 1..5) {
                val lit = n <= value
                val words = if (n == value) s.t("rate.clear") else s.t("rate.give", "n" to s.num(n))
                Box(
                    Modifier.size(48.dp).clip(RoundedCornerShape(12.dp))
                        .toggleable(n == value, role = Role.Button) { onChange(if (n == value) 0 else n) }
                        .semantics { contentDescription = words },
                    contentAlignment = Alignment.Center,
                ) {
                    val color = if (lit) c.on else c.outline
                    Canvas(Modifier.size(star)) {
                        scale(size.width / 14f, size.height / 14f, pivot = androidx.compose.ui.geometry.Offset.Zero) {
                            drawPath(path, color, style = Fill)
                            drawPath(path, color, style = Stroke(width = 1f, join = StrokeJoin.Round))
                        }
                    }
                }
            }
        }
    }
}
