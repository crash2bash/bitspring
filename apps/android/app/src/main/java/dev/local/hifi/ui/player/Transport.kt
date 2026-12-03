package dev.local.hifi.ui.player

import dev.local.hifi.ui.theme.LocalGlassTuning
import dev.local.hifi.ui.components.CountCompositions
import androidx.annotation.DrawableRes
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.theme.LiveColors
import dev.local.hifi.ui.theme.LocalLive
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.angledGradient
import dev.local.hifi.ui.theme.glass
import dev.local.hifi.ui.theme.glassEdge

/** The five keys under the seek bar: shuffle, previous, play/pause, next, repeat. */
@Composable
fun Transport(
    playing: Boolean,
    canPlay: Boolean,
    canPrev: Boolean,
    canNext: Boolean,
    shuffle: Boolean,
    repeat: String,
    /** Shuffle and repeat can be used (not during the channel test). */
    modes: Boolean = true,
    onShuffle: () -> Unit,
    onPrev: () -> Unit,
    onPlayPause: () -> Unit,
    onNext: () -> Unit,
    onRepeat: () -> Unit,
    modifier: Modifier = Modifier,
) {
    CountCompositions("Transport")
    val s = LocalStrings.current
    // The keys keep their tape direction in right-to-left languages.
    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
        Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
            ModeKey(R.drawable.ic_shuffle, s.t("common.shuffle"), shuffle, modes, onShuffle)
            SkipKey(R.drawable.ic_skip_previous_fill, s.t("common.prev"), canPrev, onPrev)
            PlayKey(playing, canPlay, if (playing) s.t("common.pause") else s.t("common.play"), onPlayPause)
            SkipKey(R.drawable.ic_skip_next_fill, s.t("common.next"), canNext, onNext)
            ModeKey(
                if (repeat == "one") R.drawable.ic_repeat_one else R.drawable.ic_repeat,
                s.t("repeat.$repeat"), repeat != "off", modes, onRepeat,
            )
        }
    }
}

/** Shuffle and repeat: round, outlined at rest, filled while on. */
@Composable
private fun ModeKey(@DrawableRes icon: Int, label: String, on: Boolean, enabled: Boolean, onClick: () -> Unit) {
    val t = LocalTokens.current
    val c = t.colors
    val shape = CircleShape
    val surface = when {
        t.look == Look.Glass && on -> Modifier.glass(shape, blur = false).background(Color.White.copy(alpha = 0.16f))
        t.look == Look.Glass -> Modifier.glass(shape, blur = false)
        on -> Modifier.clip(shape).background(c.indicator)
        else -> Modifier.clip(shape).border(1.dp, c.outline, shape)
    }
    Key(48.dp, surface, shape, label, enabled, onClick, Modifier.semantics { selected = on }) {
        Ic(icon, if (on) c.on else c.mist)
    }
}

/** Previous and next: tonal rounded squares (Material), round glass (Glass). */
@Composable
private fun SkipKey(@DrawableRes icon: Int, label: String, enabled: Boolean, onClick: () -> Unit) {
    val t = LocalTokens.current
    val glass = t.look == Look.Glass
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val corner by animateDpAsState(if (pressed) 14.dp else 22.dp, spring(0.6f, 800f), label = "skipCorner")
    val shape = if (glass) CircleShape else RoundedCornerShape(corner)
    val surface = if (glass) Modifier.glass(shape, blur = false) else Modifier.clip(shape).background(t.colors.raised)
    Key(if (glass) 60.dp else 62.dp, surface, shape, label, enabled, onClick, interaction = interaction, height = if (glass) 60.dp else 64.dp) {
        Ic(icon, t.colors.on, size = 28.dp)
    }
}

/**
 * Play and pause, in the signal's colour. Material: a wide brass (or violet) key whose corners
 * round off while paused and tighten under the finger. Glass: a large disc of tinted glass
 * with a glow of the same colour.
 */
@Composable
private fun PlayKey(playing: Boolean, enabled: Boolean, label: String, onClick: () -> Unit) {
    val t = LocalTokens.current
    val live = LocalLive.current
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val icon = if (playing) R.drawable.ic_pause_fill else R.drawable.ic_play_arrow_fill
    if (t.look == Look.Glass) {
        val shape = CircleShape
        Key(86.dp, Modifier.glassPlay(live), shape, label, enabled, onClick, interaction = interaction) {
            Ic(icon, lerp(live.live, Color.White, 0.45f), size = 40.dp)
        }
    } else {
        val corner by animateDpAsState(
            when {
                pressed -> 18.dp
                playing -> 26.dp
                else -> 36.dp
            },
            spring(dampingRatio = 0.55f, stiffness = 700f),
            label = "playCorner",
        )
        val shape = RoundedCornerShape(corner)
        Key(100.dp, Modifier.clip(shape).background(live.live), shape, label, enabled, onClick, interaction = interaction, height = 72.dp) {
            Ic(icon, live.onLive, size = 38.dp)
        }
    }
}

/** The play key's glass: tinted with the signal's colour, lit along its rim, glowing a little. */
@Composable
private fun Modifier.glassPlay(live: LiveColors): Modifier {
    val l = live.live
    return this
        // the glow: a soft ring of the signal's colour around the key, drawn as a gradient
        .drawBehind {
            val r = size.minDimension / 2
            val spread = 34.dp.toPx()
            drawCircle(
                Brush.radialGradient(
                    0f to l.copy(alpha = 0.30f), r / (r + spread) to l.copy(alpha = 0.22f), 1f to Color.Transparent,
                    center = center, radius = r + spread,
                ),
                radius = r + spread,
            )
        }
        .then(if (LocalGlassTuning.current.shadows) Modifier.dropShadow(CircleShape, Shadow(radius = 28.dp, color = Color.Black.copy(alpha = 0.30f), offset = DpOffset(0.dp, 10.dp))) else Modifier)
        .glass(CircleShape, lift = false, blur = false)
        .drawWithCache {
            val tint = angledGradient(160f, size.width, size.height, 0f to lerp(l, Color.White, 0.25f).copy(alpha = 0.42f), 0.55f to l.copy(alpha = 0.14f), 1f to lerp(l, Color.White, 0.25f).copy(alpha = 0.26f))
            onDrawBehind { drawRect(tint) }
        }
        .glassEdge(CircleShape, edge = lerp(l, Color.White, 0.5f).copy(alpha = 0.62f), highlight = lerp(l, Color.White, 0.7f).copy(alpha = 0.65f))
}

@Composable
private fun Key(
    width: Dp,
    surface: Modifier,
    shape: androidx.compose.ui.graphics.Shape,
    label: String,
    enabled: Boolean,
    onClick: () -> Unit,
    extra: Modifier = Modifier,
    interaction: MutableInteractionSource = remember { MutableInteractionSource() },
    height: Dp = width,
    content: @Composable () -> Unit,
) {
    Box(
        // Dimmed per drawing, not through a layer of the key's own size: a layer cut the glass
        // keys' glow and shadow (drawn past the key) off at its square edge, a dark square
        // around the disabled play key with nothing to play.
        Modifier.graphicsLayer {
            alpha = if (enabled) 1f else 0.38f
            compositingStrategy = CompositingStrategy.ModulateAlpha
        }
            .size(width, height)
            .then(surface)
            .clip(shape)
            .clickable(interaction, LocalIndication.current, enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics { contentDescription = label }
            .then(extra),
        contentAlignment = Alignment.Center,
    ) { content() }
}
