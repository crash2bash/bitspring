package dev.local.hifi

import dev.local.hifi.core.Device
import dev.local.hifi.core.OutputsGone
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OutputsGoneTest {
    private fun out(id: Int, name: String, transport: String, default: Boolean = false) =
        Device("android:$id", "android:$transport:$name", name, transport, 2, listOf(48000.0), 48000.0, default, false)

    private val speaker = out(3, "Speaker", "BuiltIn")
    private val buds = out(41, "Buds Core White", "Bluetooth", default = true)
    private val upnp = Device("upnp:uuid:1", "upnp:uuid:1", "Streamer", "Network", 2, listOf(48000.0), 48000.0, false, false, network = true)

    @Test fun budsInTheirCaseAreGone() {
        assertEquals(buds, OutputsGone.gone(listOf(speaker, buds), listOf(speaker.copy(isDefault = true)), buds.uid))
    }

    @Test fun anotherOutputGoingIsNotOurs() {
        assertNull(OutputsGone.gone(listOf(speaker, buds), listOf(speaker), speaker.uid))
    }

    @Test fun nothingListedBeforeIsNothingGone() {
        // (At start the list is empty: the saved output missing is no output gone.)
        assertNull(OutputsGone.gone(emptyList(), listOf(speaker), buds.uid))
    }

    @Test fun aNetworkPlayerOutOfTheListIsNotGone() {
        assertNull(OutputsGone.gone(listOf(speaker, upnp), listOf(speaker), upnp.uid))
    }

    @Test fun budsBackUnderANewIdArePickedAgain() {
        val again = buds.copy(uid = "android:57")
        assertEquals(again, OutputsGone.back(listOf(speaker, again), buds.key, speaker.uid, speaker.uid))
    }

    @Test fun anotherOutputPickedMeanwhileStays() {
        val dac = out(60, "FiiO Q7", "Usb")
        val again = buds.copy(uid = "android:57")
        assertNull(OutputsGone.back(listOf(speaker, dac, again), buds.key, speaker.uid, dac.uid))
    }

    @Test fun notBackYet() {
        assertNull(OutputsGone.back(listOf(speaker), buds.key, speaker.uid, speaker.uid))
        assertNull(OutputsGone.back(listOf(speaker, buds), null, null, speaker.uid))
    }

    @Test fun twinHeadphonesStillThereAreNotTheOneBack() {
        // Two of one model: the one picked went, the other stayed (another id, the same key).
        val twin = buds.copy(uid = "android:42", isDefault = false)
        val stayed = setOf(twin.uid)
        assertNull(OutputsGone.back(listOf(speaker, twin), buds.key, speaker.uid, speaker.uid, stayed))
        val again = buds.copy(uid = "android:57")
        assertEquals(again, OutputsGone.back(listOf(speaker, twin, again), buds.key, speaker.uid, speaker.uid, stayed))
    }

    @Test fun becomingNoisyPausesAndroidOutputsOnly() {
        assertTrue(OutputsGone.noisyPauses(buds, driverPlays = false))
        assertTrue(OutputsGone.noisyPauses(speaker, driverPlays = false))
        val dac = out(60, "FiiO Q7", "Usb")
        // Our own driver plays the DAC: Android's routing isn't its.
        assertFalse(OutputsGone.noisyPauses(dac, driverPlays = true))
        // Through Android's mixer (the driver off, or refused), it is.
        assertTrue(OutputsGone.noisyPauses(dac, driverPlays = false))
        assertFalse(OutputsGone.noisyPauses(upnp, driverPlays = false))
        assertFalse(OutputsGone.noisyPauses(null, driverPlays = false))
    }
}
