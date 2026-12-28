package dev.local.hifi

import dev.local.hifi.core.Device
import dev.local.hifi.core.FixedVolume
import dev.local.hifi.core.canFixVolume
import dev.local.hifi.core.stillAsked
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

/** "Fixed volume", per DAC: which outputs can have it, whom a yes is for, and what the engine is told. */
class FixedVolumeTest {
    private fun device(uid: String, transport: String, name: String = "QX13") = Device(
        uid = uid, key = "android:$transport:$name", name = name, transport = transport, channels = 2,
        rates = listOf(48000.0), nominalRate = 48000.0, isDefault = true, bitPerfectCapable = true,
    )

    private val dac = device("android:usb:2972:0101:1.00", "Usb")
    private fun can(d: Device?) = canFixVolume(d, driver = true, throughAndroid = false)

    @Test
    fun onlyAUsbDacOnOurDriver() {
        assertTrue(can(dac))
        // A second one of the same model.
        assertTrue(can(device("android:usb:2972:0101:1.00#1004", "Usb")))
        // The driver off, or the DAC played through Android all the same.
        assertFalse(canFixVolume(dac, driver = false, throughAndroid = false))
        assertFalse(canFixVolume(dac, driver = true, throughAndroid = true))
        // Android's own volume is the only one these have.
        assertFalse(can(device("android:3", "BuiltIn", "Speaker")))
        assertFalse(can(device("android:7", "BuiltIn", "Headphones")))
        assertFalse(can(device("android:9", "Bluetooth", "QX13")))
        assertFalse(can(device("android:11", "Hdmi", "TV")))
        // A USB output of Android's that UsbManager doesn't list: our driver can't take it.
        assertFalse(can(device("android:17", "Usb")))
        assertFalse(can(device("upnp:uuid:5e1f", "Network").copy(network = true)))
        assertFalse(can(null))
    }

    @Test
    fun aYesIsForTheDacAskedAbout() {
        assertTrue(stillAsked(dac, dac))
        // The list read again meanwhile (its rates known now): the same DAC.
        assertTrue(stillAsked(dac, dac.copy(rates = listOf(768000.0))))
        // Unplugged, another output picked, another DAC in its place, a second one alike.
        assertFalse(stillAsked(dac, null))
        assertFalse(stillAsked(dac, device("android:3", "BuiltIn", "Speaker")))
        assertFalse(stillAsked(dac, device("android:usb:2972:0047:1.04", "Usb", "FiiO Q7")))
        assertFalse(stillAsked(dac, device("android:usb:2972:0101:1.00#1004", "Usb")))
        // The same DAC under another name: its settings, this one too, are kept under the name.
        assertFalse(stillAsked(dac, device(dac.uid, "Usb", "USB-Audio - QX13")))
    }

    @Test
    fun keptPerOutputAndTheEngineToldOnceOfEachChange() = runBlocking {
        val saved = mutableListOf<List<String>>()
        val sent = mutableListOf<List<String>>()
        val f = FixedVolume(listOf("android:Usb:Other"), { saved += it }, { sent += it })
        // At the start, whatever is in it: an empty list too (the engine may have an older one).
        f.sync()
        f.sync()
        assertEquals(listOf(listOf("android:Usb:Other")), sent)

        f.set(dac.key, true)
        f.set(dac.key, true)
        assertTrue(dac.key in f)
        f.sync()
        f.set(dac.key, false)
        f.sync()
        assertFalse(dac.key in f)
        val both = listOf("android:Usb:Other", dac.key)
        assertEquals(listOf(both, listOf("android:Usb:Other")), saved)
        assertEquals(listOf(listOf("android:Usb:Other"), both, listOf("android:Usb:Other")), sent)
    }

    @Test
    fun aTrackWaitsForTheLatestChoice() = runBlocking {
        val sent = mutableListOf<List<String>>()
        val slow = CompletableDeferred<Unit>()
        val f = FixedVolume(emptyList(), {}, {
            sent += it
            if (it.isNotEmpty()) slow.await()
        })
        f.sync()
        f.set(dac.key, true)
        val on = launch(start = CoroutineStart.UNDISPATCHED) { f.sync() }
        // Off again while the engine still takes the first: a track started now waits for both,
        // and nothing is told out of turn.
        f.set(dac.key, false)
        val track = launch(start = CoroutineStart.UNDISPATCHED) { f.sync() }
        assertTrue(on.isActive && track.isActive)
        slow.complete(Unit)
        on.join()
        track.join()
        assertEquals(listOf(emptyList(), listOf(dac.key), emptyList()), sent)
    }

    @Test
    fun aSendThatFailedIsMadeAgain() = runBlocking {
        var fails = true
        val sent = mutableListOf<List<String>>()
        val f = FixedVolume(listOf(dac.key), {}, { if (fails) throw IOException("busy") else sent += it })
        assertTrue(runCatching { f.sync() }.isFailure)
        fails = false
        f.sync()
        assertEquals(listOf(listOf(dac.key)), sent)
    }
}
