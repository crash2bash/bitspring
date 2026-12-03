package dev.local.hifi

import dev.local.hifi.ui.components.MarqueeMath
import dev.local.hifi.ui.components.MarqueeMath.REST_MS
import org.junit.Assert.assertEquals
import org.junit.Test

/** The running names' timing (MarqueeText): rests, a steady speed, rounds shared by all. */
class MarqueeMathTest {
    /** 30 dp/s at 2.625 px a dp (a 420 dpi phone). */
    private val v = 30f * 2.625f / 1000f

    @Test
    fun aNameRestsAtItsStartThenGlidesAtASteadySpeed() {
        assertEquals(0f, MarqueeMath.offset(0, 200f, 200f, v), 0f)
        assertEquals(0f, MarqueeMath.offset(REST_MS, 200f, 200f, v), 0f)
        // A second into the glide: 30 dp.
        assertEquals(78.75f, MarqueeMath.offset(REST_MS + 1000, 200f, 200f, v), 0.01f)
    }

    @Test
    fun aLongerNameTakesLongerNotFaster() {
        val short = MarqueeMath.glideMs(100f, v)
        val long = MarqueeMath.glideMs(400f, v)
        assertEquals(4.0, long.toDouble() / short, 0.02)
        assertEquals(MarqueeMath.offset(REST_MS + 500, 100f, 100f, v), MarqueeMath.offset(REST_MS + 500, 400f, 400f, v), 0.01f)
    }

    @Test
    fun itRestsAtItsEndThenComesBackAndRestsAgain() {
        val d = 200f
        val glide = MarqueeMath.glideMs(d, v)
        assertEquals(d, MarqueeMath.offset(REST_MS + glide, d, d, v), 0.5f)
        assertEquals(d, MarqueeMath.offset(2 * REST_MS + glide, d, d, v), 0.5f)
        assertEquals(d / 2, MarqueeMath.offset(2 * REST_MS + glide + glide / 2, d, d, v), 0.5f)
        assertEquals(0f, MarqueeMath.offset(MarqueeMath.roundMs(d, v) - 1, d, d, v), 0.5f)
    }

    @Test
    fun aShortNameWaitsForTheLongestOfItsRound() {
        val short = 50f
        val long = 300f
        val longGlide = MarqueeMath.glideMs(long, v)
        // At its end long before the long one…
        assertEquals(short, MarqueeMath.offset(REST_MS + longGlide, short, long, v), 0f)
        // …and both go back together.
        assertEquals(short, MarqueeMath.offset(2 * REST_MS + longGlide, short, long, v), 0f)
        assertEquals(0f, MarqueeMath.offset(2 * REST_MS + longGlide + MarqueeMath.glideMs(short, v) + 1, short, long, v), 0.5f)
    }

    @Test
    fun aNameThatFitsNeverMoves() {
        assertEquals(0f, MarqueeMath.offset(REST_MS + 5000, 0f, 300f, v), 0f)
    }

    @Test
    fun nothingIsDrawnDuringTheRests() {
        val d = 200f
        val glide = MarqueeMath.glideMs(d, v)
        assertEquals(REST_MS, MarqueeMath.restLeft(0, d, v))
        assertEquals(0L, MarqueeMath.restLeft(REST_MS + 10, d, v))
        assertEquals(REST_MS, MarqueeMath.restLeft(REST_MS + glide, d, v))
        assertEquals(0L, MarqueeMath.restLeft(2 * REST_MS + glide + 10, d, v))
    }
}
