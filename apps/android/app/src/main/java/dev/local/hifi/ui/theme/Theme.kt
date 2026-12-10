package dev.local.hifi.ui.theme

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.LocalIndication
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialExpressiveTheme
import androidx.compose.material3.MotionScheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.ui.graphics.Color
import dev.local.hifi.core.SignalState
import dev.local.hifi.core.Tone

/**
 * Material's colour roles for this app. Selection, focus and pressed states go by the neutral
 * roles (primary is porcelain, the containers are slate), so no Material component turns brass
 * or violet on its own: those come only from [LocalLive]. No dynamic colour: the palette is the
 * brand's on every phone.
 */
private val scheme: ColorScheme = with(MaterialTokens.colors) {
    darkColorScheme(
        primary = selected,
        onPrimary = onSelected,
        primaryContainer = indicator,
        onPrimaryContainer = on,
        inversePrimary = Palette.Slate600,
        secondary = Color(0xFFB9C7C9),
        onSecondary = Palette.Ink,
        secondaryContainer = indicator,
        onSecondaryContainer = on,
        tertiary = Color(0xFFC5CFCB),
        onTertiary = Palette.Ink,
        tertiaryContainer = raised,
        onTertiaryContainer = on,
        background = background,
        onBackground = on,
        surface = background,
        onSurface = on,
        surfaceVariant = raised,
        onSurfaceVariant = mist,
        surfaceTint = Color.Transparent,
        inverseSurface = selected,
        inverseOnSurface = onSelected,
        error = alarm,
        onError = Palette.Ink,
        errorContainer = Color(0xFF5A2120),
        onErrorContainer = Color(0xFFFFDAD6),
        outline = outline,
        outlineVariant = track,
        scrim = Color.Black,
        surfaceBright = Color(0xFF2A3A42),
        surfaceDim = background,
        surfaceContainerLowest = Color(0xFF0B1215),
        surfaceContainerLow = bar,
        surfaceContainer = panel,
        surfaceContainerHigh = control,
        surfaceContainerHighest = raised,
    )
}

/** The signal's colours in [look]. */
fun liveColors(look: Look, signal: SignalState): LiveColors = when (signal) {
    SignalState.BitPerfect -> LiveColors(
        live = Palette.Brass,
        text = if (look == Look.Glass) Color(0xFFE3C486) else Color(0xFFDCBB76),
        onLive = Color(0xFF231900),
    )
    SignalState.Processed -> LiveColors(
        live = Palette.Violet,
        text = if (look == Look.Glass) Color(0xFFB4A8F2) else Color(0xFFA699EE),
        onLive = Color(0xFF130C33),
    )
    SignalState.None -> LiveColors(live = Palette.Porcelain, text = Palette.Porcelain, onLive = Palette.Ink)
}

/** The lamp's colour for a [Tone] (the dot and the word beside it). */
@Composable
fun toneColor(tone: Tone): Color {
    val tokens = LocalTokens.current
    return when (tone) {
        Tone.Ok -> liveColors(tokens.look, SignalState.BitPerfect).text
        Tone.Dsp -> liveColors(tokens.look, SignalState.Processed).text
        Tone.Alarm -> tokens.colors.alarm
        Tone.Off -> tokens.colors.mistDim
        Tone.Plain -> tokens.colors.on
    }
}

@Composable
fun toneDot(tone: Tone): Color {
    val tokens = LocalTokens.current
    return when (tone) {
        Tone.Ok -> Palette.Brass
        Tone.Dsp -> Palette.Violet
        Tone.Alarm -> tokens.colors.alarm
        Tone.Off -> tokens.colors.outline
        Tone.Plain -> tokens.colors.on
    }
}

@Composable
fun BitSpringTheme(look: Look, signal: SignalState, content: @Composable () -> Unit) {
    val tokens = if (look == Look.Glass) GlassTokens else MaterialTokens
    val target = liveColors(look, signal)
    // A new signal path changes the colour slowly, as the desktop's halo does.
    val live by animateColorAsState(target.live, tween(600), label = "live")
    val text by animateColorAsState(target.text, tween(600), label = "liveText")
    val onLive by animateColorAsState(target.onLive, tween(600), label = "onLive")
    MaterialExpressiveTheme(
        colorScheme = scheme,
        motionScheme = MotionScheme.expressive(),
        typography = Type.material,
    ) {
        CompositionLocalProvider(
            LocalTokens provides tokens,
            LocalLive provides LiveColors(live, text, onLive),
            // A ring around what the D-pad or a keyboard has (see FocusRing).
            LocalIndication provides focusRing(tokens.colors.on),
            content = content,
        )
    }
}
