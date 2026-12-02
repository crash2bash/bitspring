package dev.local.hifi

import dev.local.hifi.ui.player.MeterBallistics
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Display.svelte's ballistics: instant attack, 0.8 dB per 40 ms release, a 1.5 s peak hold. */
class MeterBallisticsTest {
    @Test
    fun attackIsInstantAndReleaseIsSlow() {
        val b = MeterBallistics()
        b.step(listOf(-10.0, -20.0), 0)
        assertEquals(-10.0, b.level[0], 1e-9)
        assertEquals(-20.0, b.level[1], 1e-9)
        b.step(listOf(-60.0, -60.0), 40)
        assertEquals(-10.8, b.level[0], 1e-9)
    }

    @Test
    fun peakHoldsThenSinks() {
        val b = MeterBallistics()
        b.step(listOf(-6.0, -6.0), 0)
        var t = 0L
        while (t + 40 <= 1500) {
            t += 40
            b.step(listOf(-60.0, -60.0), t)
        }
        assertEquals(-6.0, b.hold[0], 1e-9)
        b.step(listOf(-60.0, -60.0), 1540)
        assertEquals(-6.4, b.hold[0], 1e-9)
        assertTrue(b.holdSegment(0) in 0 until 30)
    }

    @Test
    fun comesToRest() {
        val b = MeterBallistics()
        b.step(listOf(-3.0, -3.0), 0)
        var t = 0L
        while (!b.atRest && t < 60_000) {
            t += 40
            b.step(emptyList(), t)
        }
        assertTrue(b.atRest)
        assertEquals(-1, b.holdSegment(0))
    }
}
