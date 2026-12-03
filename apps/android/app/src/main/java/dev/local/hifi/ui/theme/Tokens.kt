package dev.local.hifi.ui.theme

import androidx.compose.runtime.Immutable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/** The app's two looks, as kept under `look` in ui-settings.json. */
enum class Look(val id: String) {
    /** Material 3 Expressive: tonal opaque surfaces, shaped buttons, wavy progress. The default. */
    Material("material"),

    /** Translucent floating panels over a backdrop made from the cover's colours. */
    Glass("glass");

    companion object {
        fun of(id: String?): Look = entries.find { it.id == id } ?: Material
    }
}

/**
 * The semantic colours every screen draws with. Brass and violet are absent on purpose: they
 * reach a screen only through [LiveColors] (the signal state), never as a role of their own.
 */
@Immutable
data class Colors(
    /** Behind everything (the glass look paints its backdrop over it). */
    val background: Color,
    /** A panel: the signal card, a sheet. */
    val panel: Color,
    /** The navigation bar. */
    val bar: Color,
    /** A quiet control at rest: a segment, the heart, previous/next. */
    val control: Color,
    /** A tonal fill inside a panel (the chain box), a selected-but-quiet state. */
    val raised: Color,
    /** Text and icons. */
    val on: Color,
    /** Secondary text. */
    val mist: Color,
    /** Disabled text, the dim digits with nothing playing. */
    val mistDim: Color,
    /** Hairlines and outlined controls. */
    val outline: Color,
    /** The selected thing (a segment, a choice): porcelain, never brass. */
    val selected: Color,
    val onSelected: Color,
    /** A small control that is on (a switch's track, a radio's dot): porcelain, solid in both looks. */
    val mark: Color,
    val onMark: Color,
    /** The pill behind the active tab's icon. */
    val indicator: Color,
    /** The unplayed part of the seek bar, unlit meter segments. */
    val track: Color,
    /** The played part of the seek bar, lit meter segments. */
    val played: Color,
    val alarm: Color,
)

/** Size steps that differ by look: panels, wells, the faces' segmented row. */
@Immutable
data class Shapes(
    val card: Dp,
    val inset: Dp,
    val segmentHeight: Dp,
)

@Immutable
data class Tokens(val look: Look, val colors: Colors, val shapes: Shapes)

val MaterialTokens = Tokens(
    look = Look.Material,
    colors = Colors(
        background = Color(0xFF0F171B),
        panel = Color(0xFF182329),
        bar = Color(0xFF141E24),
        control = Color(0xFF1C2930),
        raised = Color(0xFF223038),
        on = Color(0xFFE3E9E6),
        mist = Color(0xFFA3B3B8),
        mistDim = Color(0xFF62777D),
        outline = Color(0xFF3D5059),
        selected = Color(0xFFDFE6E3),
        onSelected = Palette.Ink,
        mark = Color(0xFFDFE6E3),
        onMark = Palette.Ink,
        indicator = Color(0xFF34505C),
        track = Color(0xFF2C3D46),
        played = Color(0xFFDFE6E3),
        alarm = Palette.Alarm,
    ),
    shapes = Shapes(card = 28.dp, inset = 16.dp, segmentHeight = 40.dp),
)

val GlassTokens = Tokens(
    look = Look.Glass,
    colors = Colors(
        background = Color(0xFF0A101C),
        panel = Color(0x26FFFFFF),
        bar = Color(0x1FFFFFFF),
        control = Color(0x1AFFFFFF),
        raised = Color(0x94030710),
        on = Color(0xFFF1F4F2),
        mist = Color(0xA8E8EEF0),
        mistDim = Color(0x73E8EEF0),
        outline = Color(0x2BFFFFFF),
        selected = Color(0x4DFFFFFF),
        onSelected = Color(0xFFF1F4F2),
        mark = Color(0xFFEEF2F0),
        onMark = Palette.Ink,
        indicator = Color(0x42FFFFFF),
        track = Color(0x33FFFFFF),
        played = Color(0xFFF1F4F2),
        alarm = Palette.Alarm,
    ),
    shapes = Shapes(card = 34.dp, inset = 22.dp, segmentHeight = 46.dp),
)

/**
 * The signal's colours: [live] is what plays now (the play key, the current row) and follows
 * the signal: brass when the DAC gets the file untouched, violet when it is processed,
 * porcelain when nothing plays. [text] is the same colour tuned for words on a dark panel.
 */
@Immutable
data class LiveColors(val live: Color, val text: Color, val onLive: Color)

val LocalTokens = staticCompositionLocalOf { MaterialTokens }
val LocalLive = compositionLocalOf { LiveColors(Palette.Porcelain, Palette.Porcelain, Palette.Ink) }
