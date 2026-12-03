package dev.local.hifi

import dev.local.hifi.core.BackendError
import dev.local.hifi.core.DSP_DEFAULTS
import dev.local.hifi.core.Device
import dev.local.hifi.core.DspEntry
import dev.local.hifi.core.DspSettings
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.RemoteCommand
import dev.local.hifi.core.engineError
import dev.local.hifi.core.markable
import dev.local.hifi.core.serviceOf
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The JSON the app shares with the engine and with the web UI's stored settings. */
class WireFormatTest {
    private val json = PlayerApi.json

    @Test
    fun storedProcessingTakesTheDefaultsForWhatIsMissing() {
        // As the web UI stores it: an older entry may lack the newer keys.
        val stored = """{"android:Usb:FiiO Q7":{"name":"FiiO Q7","settings":{"upsampleKhz":192,"crossfeed":null,"headroom":false}}}"""
        val map = json.decodeFromString(MapSerializer(String.serializer(), DspEntry.serializer()), stored)
        val s = map.getValue("android:Usb:FiiO Q7").settings
        assertEquals(192.0, s.upsampleKhz!!, 0.0)
        assertFalse(s.headroom)
        assertEquals(DSP_DEFAULTS.copy(upsampleKhz = 192.0, headroom = false), s)
    }

    @Test
    fun processingGoesToTheEngineUnderItsNames() {
        val o = json.encodeToJsonElement(DspSettings.serializer(), DSP_DEFAULTS.copy(dsdOut = 128)).jsonObject
        assertEquals(setOf("upsampleTaps", "headroom", "restoreHighs", "peakHeadroom", "dsdOut", "dsdOrder"), o.keys)
    }

    @Test
    fun devicesCarryRatesAsTheEngineWritesThem() {
        val d = json.decodeFromString(
            Device.serializer(),
            """{"bitPerfectCapable":true,"channels":2,"isDefault":true,"key":"android:Usb:USB-Audio - FiiO Q7","maxDop":null,"model":null,"name":"USB-Audio - FiiO Q7","network":false,"nominalRate":48000.0,"protocol":null,"rates":[48000.0],"transport":"Usb","uid":"android:usb:2972:0047:1.04"}""",
        )
        assertEquals(48000.0, d.nominalRate, 0.0)
        assertNull(d.maxDop)
    }

    @Test
    fun remoteCommands() {
        val play = json.decodeFromString(RemoteCommand.serializer(), """{"kind":"play","paths":["/a.flac","/b.flac"],"index":1}""")
        assertEquals(listOf("/a.flac", "/b.flac"), play.paths)
        assertEquals(1, play.index)
        assertEquals("toggle", json.decodeFromString(RemoteCommand.serializer(), """{"kind":"toggle"}""").kind)
        assertEquals(12.5, json.decodeFromString(RemoteCommand.serializer(), """{"kind":"seek","secs":12.5}""").secs!!, 0.0)
    }

    @Test
    fun errorsKeepTheEngineCode() {
        val e = engineError(BackendError("""{"code":"openFailed","device":"FiiO Q7","detail":"busy"}"""))
        assertEquals("openFailed", e.code)
        assertEquals("busy", e.detail)
        val other = engineError(BackendError("not json"))
        assertEquals("other", other.code)
        assertEquals("not json", other.message)
    }

    @Test
    fun whatCanCarryAMark() {
        assertEquals("qobuz", serviceOf("qobuz:track:123"))
        assertNull(serviceOf("/Music/qobuz:track:1.flac"))
        assertTrue(markable("/storage/emulated/0/Music/a.flac"))
        assertFalse(markable("tidal:track:9"))
        assertFalse(markable("missing:/a.flac"))
        assertFalse(markable(null))
    }
}
