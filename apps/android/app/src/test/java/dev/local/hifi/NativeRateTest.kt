package dev.local.hifi

import dev.local.hifi.core.Device
import dev.local.hifi.core.NATIVE_RATE_MODES
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.Signal
import dev.local.hifi.core.nativeBitsLost
import dev.local.hifi.core.nativeRateMode
import dev.local.hifi.core.nativeRateVerdict
import dev.local.hifi.core.offersNativeRate
import dev.local.hifi.core.throughMixer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The track's own rate on a built-in DAC (Android's own audio at the file's rate): what the
 * engine says of it, how the readout words it, and which outputs the setting is offered for.
 */
class NativeRateTest {
    private val json = PlayerApi.json

    /** A 96/24 file at its own rate through Android's own audio: never bit-perfect. */
    private fun native(confirmed: Boolean?) = Signal(
        sourceRate = 96000, sourceBits = 24, deviceRate = 96000.0, dacBits = 24, transport = "BuiltIn",
        nativeRate = confirmed?.let { if (it) "confirmed" else "unconfirmed" }, bitPerfect = false,
    )

    @Test
    fun theEngineSaysWhetherAndroidConfirmedTheRate() {
        val base = """"sourceRate":96000,"deviceRate":96000.0,"transport":"BuiltIn","bitPerfect":false"""
        assertEquals("confirmed", json.decodeFromString(Signal.serializer(), """{$base,"nativeRate":"confirmed"}""").nativeRate)
        assertEquals("unconfirmed", json.decodeFromString(Signal.serializer(), """{$base,"nativeRate":"unconfirmed"}""").nativeRate)
        assertNull(json.decodeFromString(Signal.serializer(), """{$base,"nativeRate":null}""").nativeRate)
        // An engine from before the setting: the usual path.
        assertNull(json.decodeFromString(Signal.serializer(), "{$base}").nativeRate)
    }

    @Test
    fun untouchedSamplesAtTheFilesRateGetTheirOwnVerdict() {
        assertEquals("verdict.nativeRateConfirmed", nativeRateVerdict(native(true), processed = false, exact = false, cut = false))
        assertEquals("verdict.nativeRateUnconfirmed", nativeRateVerdict(native(false), processed = false, exact = false, cut = false))
    }

    @Test
    fun processingOrCutBitsKeepTheUsualWords() {
        // EQ, a level, a volume…: "Processing", as on any path.
        assertNull(nativeRateVerdict(native(true), processed = true, exact = false, cut = false))
        // A 32-bit file cut to 24 on the way in: its samples aren't the file's.
        assertNull(nativeRateVerdict(native(false), processed = false, exact = false, cut = true))
        // Not native at all, or no signal.
        assertNull(nativeRateVerdict(native(null), processed = false, exact = false, cut = false))
        assertNull(nativeRateVerdict(null, processed = false, exact = false, cut = false))
        // Bit-perfect wins where it is (the engine never says so for a native stream).
        assertNull(nativeRateVerdict(native(true), processed = false, exact = true, cut = false))
    }

    @Test
    fun aLossySourceKeepsTheUsualWords() {
        // Its decoded samples are rounded to our grid: not "the file's samples unchanged".
        assertNull(nativeRateVerdict(native(true).copy(sourceLossy = true), processed = false, exact = false, cut = false))
        assertNull(nativeRateVerdict(native(false).copy(sourceLossy = true), processed = false, exact = false, cut = false))
    }

    @Test
    fun fewerBitsOutThanTheFileHasAreSaid() {
        val v = "verdict.nativeRateConfirmed"
        // A 24-bit file on a 16-bit stream: its lowest bits are lost.
        assertEquals(16, nativeBitsLost(native(true).copy(dacBits = 16), v))
        // As many bits out as the file has: nothing to add.
        assertNull(nativeBitsLost(native(true), v))
        assertNull(nativeBitsLost(native(true).copy(sourceBits = 16, dacBits = 16), v))
        // A float output keeps them; an output whose bits aren't known says nothing.
        assertNull(nativeBitsLost(native(true).copy(dacBits = 32, dacFloat = true), v))
        assertNull(nativeBitsLost(native(true).copy(dacBits = 16, dacFloat = true), v))
        assertNull(nativeBitsLost(native(true).copy(dacBits = null), v))
        // A 32-bit file counts as 24: a 24-bit output loses nothing, a 16-bit one does.
        assertNull(nativeBitsLost(native(true).copy(sourceBits = 32), v))
        assertEquals(16, nativeBitsLost(native(true).copy(sourceBits = 32, dacBits = 16), v))
        // No native verdict: the usual words, nothing added.
        assertNull(nativeBitsLost(native(true).copy(dacBits = 16), null))
        assertNull(nativeBitsLost(null, v))
    }

    @Test
    fun aNativeStreamStillGoesThroughAndroidsMixer() {
        // A shared Android stream, at the file's rate or not.
        assertTrue(throughMixer(native(true)))
        assertTrue(throughMixer(native(false)))
        assertTrue(throughMixer(native(null)))
        assertFalse(throughMixer(native(null).copy(exclusive = true, transport = "Usb")))
    }

    private fun device(transport: String, network: Boolean = false) = Device(
        uid = "android:1", key = "android:$transport", name = "Out", transport = transport, channels = 2,
        rates = listOf(48000.0), nominalRate = 48000.0, isDefault = true, bitPerfectCapable = false, network = network,
    )

    @Test
    fun theSettingIsForWhatAndroidPlaysOnTheDeviceItself() {
        assertTrue(offersNativeRate(device("BuiltIn")))
        // A line out (5), a dock (13): Transport::Other by number.
        assertTrue(offersNativeRate(device("Other(5)")))
        assertTrue(offersNativeRate(device("Other(13)")))
        for (t in listOf("Usb", "Bluetooth", "Hdmi")) assertFalse(t, offersNativeRate(device(t)))
        assertFalse(offersNativeRate(device("Network", network = true)))
        assertFalse(offersNativeRate(null))
    }

    @Test
    fun aSavedChoiceIsOneTheEngineKnows() {
        assertEquals(listOf("off", "auto", "always"), NATIVE_RATE_MODES)
        for (m in NATIVE_RATE_MODES) assertEquals(m, nativeRateMode(m))
        assertEquals("auto", nativeRateMode("sometimes"))
        assertEquals("auto", nativeRateMode(""))
    }
}
