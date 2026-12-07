package dev.local.hifi

import dev.local.hifi.core.NowPlaying
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.Signal
import dev.local.hifi.core.SignalNow
import dev.local.hifi.core.SignalState
import dev.local.hifi.core.Status
import dev.local.hifi.core.filePath
import dev.local.hifi.core.formatOf
import dev.local.hifi.core.roundingFloorDb
import dev.local.hifi.core.signalNow
import dev.local.hifi.core.signalState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

/** "Cut to 24" and bit-perfect go by what a file's samples carry, and can settle after the start. */
class SignalNowTest {
    private val json = PlayerApi.json

    /** A 32-bit file at its start: cut, as far as anything was decoded. */
    private val now = NowPlaying(
        path = "/a.wav", title = "a", channels = 2, duration = 60.0, deviceName = "DAC", rev = 7,
        signal = Signal(sourceRate = 44100, sourceBits = 32, sourceTruncated = true, deviceRate = 44100.0, dacBits = 32, transport = "Usb", exclusive = true, bitPerfect = false),
    )

    @Test
    fun anOlderEngineCutsNothing() {
        val s = json.decodeFromString(Signal.serializer(), """{"sourceRate":44100,"sourceBits":32,"deviceRate":44100.0,"transport":"Usb","bitPerfect":true}""")
        assertFalse(s.sourceTruncated)
        val st = json.decodeFromString(Status.serializer(), """{"active":true,"nowRev":7}""")
        assertNull(st.bitPerfect)
        assertNull(st.sourceTruncated)
    }

    @Test
    fun theStatusSaysWhereItStandsNow() {
        val settled = Status(active = true, nowRev = 7, bitPerfect = true, sourceTruncated = false)
        assertEquals(SignalNow(bitPerfect = true, sourceTruncated = false), signalNow(now, settled))
        assertEquals(SignalState.BitPerfect, signalState(now, settled))
        // A status of another track, or none of it: the signal's own.
        assertEquals(SignalNow(bitPerfect = false, sourceTruncated = true), signalNow(now, settled.copy(nowRev = 8)))
        assertEquals(SignalNow(bitPerfect = false, sourceTruncated = true), signalNow(now, Status(active = true, nowRev = 7)))
        assertEquals(SignalState.Processed, signalState(now, settled.copy(active = false)))
    }

    /** A track of a DSD image with a CUE sheet reads as its image file (the readout's format). */
    @Test
    fun aDsdImagesTrackIsItsImagesFormat() {
        assertEquals("/m/Image.dff", filePath("/m/Image.dff#cue:4537-9801"))
        assertEquals("DFF", formatOf("/m/Image.dff#cue:4537-9801"))
        assertEquals("DSF", formatOf("/m/Image.dsf#cue:9801-"))
    }

    /** A float file's rounding note: half the last bit, floored; a 64-bit float is rounded twice
     *  (to the engine's f32 samples, then to 24 bits), so −140 dB, not −144. */
    @Test
    fun aFloatFilesRoundingBoundHolds() {
        assertEquals(192, roundingFloorDb(32, 32))
        assertEquals(144, roundingFloorDb(32, 24))
        assertEquals(140, roundingFloorDb(64, 24))
        assertEquals(96, roundingFloorDb(64, 16))
    }
}
