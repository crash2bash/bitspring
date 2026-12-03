package dev.local.hifi.ui.components

/**
 * How a name too long for its line moves ([MarqueeText]): it rests at its start, glides to its
 * end at a steady speed, rests, glides back, and so on. Every name on screen moves in the same
 * rounds: they leave their start together, and the round lasts as long as the longest of them
 * needs, so a short one waits at its end (and then at its start) for the long one. Plain
 * arithmetic, apart from Android, so it can be checked on the computer.
 */
object MarqueeMath {
    /** The rest at each end, in ms. */
    const val REST_MS = 1500L

    /** The speed of a glide, in dp a second: a long name takes longer, it doesn't go faster. */
    const val SPEED_DP_PER_S = 30f

    /** One glide of [distance] px at [pxPerMs], in ms. */
    fun glideMs(distance: Float, pxPerMs: Float): Long = if (pxPerMs <= 0f) 0L else (distance / pxPerMs).toLong()

    /** A round for names whose longest travels [longest] px: rest, out, rest, back. */
    fun roundMs(longest: Float, pxPerMs: Float): Long = 2 * REST_MS + 2 * glideMs(longest, pxPerMs)

    /** [phase] ms into a round (longest name [longest] px): how long every name stays where it
     *  is from now (a rest at the start or at the end), 0 while one moves. */
    fun restLeft(phase: Long, longest: Float, pxPerMs: Float): Long {
        val glide = glideMs(longest, pxPerMs)
        return when {
            phase < REST_MS -> REST_MS - phase
            phase >= REST_MS + glide && phase < 2 * REST_MS + glide -> 2 * REST_MS + glide - phase
            else -> 0L
        }
    }

    /**
     * How far (0 … [distance] px) a name that travels [distance] px has moved from its start,
     * [phase] ms into a round whose longest name travels [longest] px. Out together after the
     * first rest; back together once the longest has reached its end and rested there.
     */
    fun offset(phase: Long, distance: Float, longest: Float, pxPerMs: Float): Float {
        if (distance <= 0f || pxPerMs <= 0f) return 0f
        val glide = glideMs(maxOf(longest, distance), pxPerMs)
        val out = phase - REST_MS
        val back = phase - (2 * REST_MS + glide)
        return when {
            out <= 0 -> 0f
            back <= 0 -> minOf(distance, out * pxPerMs)
            else -> maxOf(0f, distance - back * pxPerMs)
        }
    }
}
