package dev.local.hifi

import dev.local.hifi.core.BitPerfectOffer
import dev.local.hifi.core.Device
import dev.local.hifi.core.NowPlaying
import dev.local.hifi.core.Signal
import dev.local.hifi.core.SignalState
import dev.local.hifi.core.Status
import dev.local.hifi.core.asksBeforeBitPerfect
import dev.local.hifi.core.bitPerfectOffer
import dev.local.hifi.core.nativeUntouched
import dev.local.hifi.core.signalState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Bit-perfect mode, per output: which outputs can have it and why the others can't, when it asks
 * first, and how the file's own rate through Android is shown (plain, no halo, never brass).
 */
class BitPerfectModeTest {
    private fun device(transport: String, name: String = "Out", network: Boolean = false) = Device(
        uid = "android:1", key = "android:$transport:$name", name = name, transport = transport, channels = 2,
        rates = listOf(48000.0), nominalRate = 48000.0, isDefault = true, bitPerfectCapable = false, network = network,
    )

    @Test
    fun wiredOutputsUsbAndNetworkPlayersCanHaveIt() {
        assertEquals(BitPerfectOffer.Wired, bitPerfectOffer(device("BuiltIn", "Headphones")))
        // A line out (5), a dock (13): Transport::Other by number.
        assertEquals(BitPerfectOffer.Wired, bitPerfectOffer(device("Other(5)")))
        assertEquals(BitPerfectOffer.Wired, bitPerfectOffer(device("Other(13)", "Dock")))
        assertEquals(BitPerfectOffer.Usb, bitPerfectOffer(device("Usb", "FiiO Q7")))
        assertEquals(BitPerfectOffer.Network, bitPerfectOffer(device("Network", "Living room", network = true)))
        for (o in listOf(BitPerfectOffer.Wired, BitPerfectOffer.Usb, BitPerfectOffer.Network)) assertTrue(o.name, o.possible)
    }

    @Test
    fun theSpeakerBluetoothAndHdmiSayWhyNot() {
        // The engine names the built-in speaker "Speaker" (android_out.rs classify), with spaces kept off.
        assertEquals(BitPerfectOffer.Speaker, bitPerfectOffer(device("BuiltIn", "Speaker")))
        assertEquals(BitPerfectOffer.Speaker, bitPerfectOffer(device("BuiltIn", " Speaker ")))
        assertEquals(BitPerfectOffer.Bluetooth, bitPerfectOffer(device("Bluetooth", "AirPods")))
        assertEquals(BitPerfectOffer.Hdmi, bitPerfectOffer(device("Hdmi", "TV")))
        assertEquals(BitPerfectOffer.None, bitPerfectOffer(null))
        assertEquals(BitPerfectOffer.None, bitPerfectOffer(device("Telephony")))
        for (o in listOf(BitPerfectOffer.Speaker, BitPerfectOffer.Bluetooth, BitPerfectOffer.Hdmi, BitPerfectOffer.None)) assertFalse(o.name, o.possible)
    }

    @Test
    fun onlyAWiredOutputOnAndroidBefore14AsksFirst() {
        assertTrue(asksBeforeBitPerfect(BitPerfectOffer.Wired, 33))
        assertTrue(asksBeforeBitPerfect(BitPerfectOffer.Wired, 29))
        // Android 14 reports the output's rate: the engine checks instead of asking.
        assertFalse(asksBeforeBitPerfect(BitPerfectOffer.Wired, 34))
        assertFalse(asksBeforeBitPerfect(BitPerfectOffer.Usb, 30))
        assertFalse(asksBeforeBitPerfect(BitPerfectOffer.Network, 30))
    }

    /** A 96/24 file at its own rate through Android's own audio (Android 13: unconfirmed). */
    private fun native(signal: Signal.() -> Signal = { this }) = NowPlaying(
        path = "/a.flac", title = "a", channels = 2, duration = 60.0, deviceName = "Headphones", rev = 3,
        signal = Signal(
            sourceRate = 96000, sourceBits = 24, deviceRate = 96000.0, dacBits = 24, transport = "BuiltIn",
            nativeRate = "unconfirmed", bitPerfect = false,
        ).signal(),
    )

    private val playing = Status(active = true, nowRev = 3)

    @Test
    fun theFilesOwnRateUntouchedHasNoHalo() {
        assertTrue(nativeUntouched(native(), playing))
        // Neither brass (the app can't see past Android) nor violet (nothing of ours changes it).
        assertEquals(SignalState.None, signalState(native(), playing))
        assertEquals(SignalState.None, signalState(native { copy(nativeRate = "confirmed") }, playing))
    }

    @Test
    fun anythingThatChangesTheSamplesIsProcessedAsUsual() {
        val changed = listOf(
            native { copy(eq = "Harman") },
            native { copy(resampled = true) },
            native { copy(crossfeed = "light") },
            native { copy(headroomDb = -3.0) },
            native { copy(sourceLossy = true) },
            native { copy(sourceTruncated = true, sourceBits = 32) },
        )
        for (n in changed) {
            assertFalse(n.signal.toString(), nativeUntouched(n, playing))
            assertEquals(n.signal.toString(), SignalState.Processed, signalState(n, playing))
        }
        // A volume on our side too.
        assertFalse(nativeUntouched(native(), playing.copy(volumeDb = -6.0)))
        // Two tracks mixed in a crossfade: the halo, as the lamp says crossfade.
        assertFalse(nativeUntouched(native(), playing.copy(crossfading = true)))
        assertEquals(SignalState.Processed, signalState(native(), playing.copy(crossfading = true)))
        // Not the native path at all: Android's mixer, as before.
        assertFalse(nativeUntouched(native { copy(nativeRate = null) }, playing))
        assertEquals(SignalState.Processed, signalState(native { copy(nativeRate = null) }, playing))
    }
}
