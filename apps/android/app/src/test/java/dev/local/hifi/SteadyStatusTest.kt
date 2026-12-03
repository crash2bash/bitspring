package dev.local.hifi

import dev.local.hifi.core.Status
import dev.local.hifi.core.steady
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the player screen is composed from stays the same from poll to poll of a steady track. */
class SteadyStatusTest {
    private val playing = Status(active = true, position = 12.5, duration = 191.0, buffered = 30.0, underruns = 0, load = 0.21, systemVolume = 0.6, peakDb = -6.0, nowRev = 4)

    @Test
    fun whatMovesAtEveryPollIsLeftOut() {
        val later = playing.copy(position = 12.75, buffered = 30.25, load = 0.35, systemVolume = 0.7, peakDb = -3.2, underruns = 1)
        assertEquals(playing.steady(), later.steady())
        assertEquals(191.0, later.steady().duration, 0.0)
    }

    @Test
    fun whatTheReadoutSaysStillChangesIt() {
        assertNotEquals(playing.steady(), playing.copy(paused = true).steady())
        assertNotEquals(playing.steady(), playing.copy(crossfading = true).steady())
        assertNotEquals(playing.steady(), playing.copy(volumeDb = -10.0).steady())
        assertNotEquals(playing.steady(), playing.copy(nowRev = 5).steady())
        // Clipping (a peak over −0.1 dB) is what the readout shows of the peak.
        assertNotEquals(playing.steady(), playing.copy(peakDb = 0.0).steady())
        assertEquals(playing.copy(peakDb = 0.0).steady(), playing.copy(peakDb = 0.4).steady())
    }

    @Test
    fun aFinishedTrackStopsPlayingBeforeItsOutputIsReleased() {
        val finished = playing.copy(position = playing.duration, finished = true)
        assertTrue(playing.steady().playing)
        assertFalse(playing.copy(paused = true).steady().playing)
        assertFalse(finished.steady().playing)
        assertFalse(Status().steady().playing)
        assertTrue(finished.copy(position = 0.0, nowRev = 5, finished = false).steady().playing)
    }
}
