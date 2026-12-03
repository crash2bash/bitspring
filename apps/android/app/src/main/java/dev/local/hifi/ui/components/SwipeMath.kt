package dev.local.hifi.ui.components

import kotlin.math.abs
import kotlin.math.min
import kotlin.math.sign

/**
 * The numbers of a swiped track row (swipe.ts), in dp, apart from the gesture code so they can
 * be checked on their own. Right is the heart, left the other action, by the finger's own
 * direction whatever the language's (as on the web: `clientX`).
 */
object SwipeMath {
    /** A move shorter than this decides nothing yet. */
    const val SLOP = 10f
    /** A short swipe that went at least this far opens the row. */
    const val OPENS_AT = 52f
    /** The share of the row's width past which letting go acts at once. */
    const val FULL = 0.5f
    /** The row never moves further than this share of its width. */
    const val MAX = 0.85f
    /** An open button's width: as wide as its label needs, within these. */
    const val OPEN_MIN = 84f
    const val OPEN_MAX = 180f
    /** A sideways swipe is one at least this much more sideways than up or down. */
    const val SIDEWAYS = 1.4f

    /**
     * Whether a gesture that has moved ([mx], [my]) from where it started is a swipe of the row
     * (true), a scroll (false: left to the list for good), or not yet known (null).
     * [hasSide]: whether there is an action on the side it goes to.
     */
    fun decide(mx: Float, my: Float, hasSide: Boolean): Boolean? {
        if (abs(mx) < SLOP && abs(my) < SLOP) return null
        return abs(mx) > abs(my) * SIDEWAYS && hasSide
    }

    /** Where the row stands for a finger at [raw] (the row's start plus the move): nowhere on a
     *  side without an action, and never past [MAX] of [width]. */
    fun offset(raw: Float, width: Float, hasSide: Boolean): Float {
        if (!hasSide) return 0f
        return sign(raw) * min(abs(raw), width * MAX)
    }

    /** Letting go there acts at once. */
    fun isFull(dx: Float, width: Float): Boolean = width > 0 && abs(dx) >= width * FULL

    /** What letting go does. */
    sealed interface Release {
        /** Act now, and close. */
        data object Act : Release
        /** Stay open on the button, at this offset. */
        data class Open(val dx: Float) : Release
        data object Close : Release
    }

    fun release(dx: Float, width: Float, hasSide: Boolean, openWidth: Float): Release = when {
        isFull(dx, width) && hasSide -> Release.Act
        abs(dx) >= OPENS_AT && hasSide -> Release.Open(sign(dx) * openWidth)
        else -> Release.Close
    }

    /** The open button's width for a label [textWidth] wide: the tile's padding and inset
     *  around the wider of the label and the icon (a tall row: the icon over the words). */
    fun openWidth(textWidth: Float): Float = (maxOf(textWidth, 22f) + 2 * 10f + 2 * 8f).coerceIn(OPEN_MIN, OPEN_MAX)

    /** How much of the tile shows while the gap opens: a sliver of a tile looks like a glitch. */
    fun shown(width: Float): Float = ((width - 24f) / 40f).coerceIn(0f, 1f)
}
