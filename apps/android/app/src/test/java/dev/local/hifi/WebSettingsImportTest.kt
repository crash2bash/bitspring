package dev.local.hifi

import dev.local.hifi.core.DSP_DEFAULTS
import dev.local.hifi.core.DspEntry
import dev.local.hifi.core.DspSettings
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.WebImportTries
import dev.local.hifi.core.WebSettingsImport
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The old web UI's localStorage, as the WebView hands it over, into the native settings. */
class WebSettingsImportTest {
    private val speaker = """{"android:BuiltIn:Speaker":{"name":"Speaker","settings":{"upsampleKhz":null,"upsampleFilter":null,"upsampleTaps":65536,"crossfeed":"medium","convolution":null,"headroom":true,"restoreHighs":false,"level":null,"peakHeadroom":true,"dsdOut":null,"dsdOrder":7}}}"""

    /** What the released 0.26.1 kept on the emulator after the tester's session (German,
     *  crossfade 6 s, ratings on, crossfeed medium on the speaker; look never picked). */
    private val tester = mapOf(
        "device" to "\"android:2\"",
        "dopDevices" to "[]",
        "exclusive" to "true",
        "lyrics" to "false",
        "npFace" to "\"cover\"",
        "repeat" to "\"off\"",
        "screen" to "\"library\"",
        "shuffle" to "false",
        "lib.albumSort" to "\"artist\"",
        "lib.favOnly" to "false",
        "lib.hiResOnly" to "false",
        "lib.trackAsc" to "true",
        "lib.trackSort" to "\"artist\"",
        "lib.view" to "\"albums\"",
        "ratings" to "true",
        "crossfade" to "6",
        "language" to "de",
        "dspByDevice" to speaker,
    )

    @Test
    fun theTestersSettingsComeOver() {
        val out = WebSettingsImport.map(tester)
        assertEquals(JsonPrimitive("de"), out["language"])
        assertEquals(JsonPrimitive(6), out["crossfade"])
        assertEquals(JsonPrimitive(true), out["ratings"])
        assertEquals(JsonPrimitive("android:2"), out["device"])
        assertEquals(JsonPrimitive(true), out["exclusive"])
        assertEquals(JsonArray(emptyList()), out["dopDevices"])
        assertEquals(JsonPrimitive("library"), out["screen"])
        assertEquals(JsonPrimitive("albums"), out["lib.view"])
        assertEquals(JsonPrimitive(true), out["lib.trackAsc"])
        val byDevice = PlayerApi.json.decodeFromJsonElement(MapSerializer(String.serializer(), DspEntry.serializer()), out["dspByDevice"]!!)
        assertEquals("medium", byDevice["android:BuiltIn:Speaker"]?.settings?.crossfeed)
        // Never picked in the web app: this app's own default (no key), and fades likewise.
        assertNull(out["look"])
        assertNull(out["fades"])
        assertNull(out["dsp"])
        assertNull(out[WebSettingsImport.LEGACY_DSP_KEY])
    }

    @Test
    fun theLookIsRenamed() {
        assertEquals(JsonPrimitive("material"), WebSettingsImport.map(mapOf("look" to "\"classic\""))["look"])
        assertEquals(JsonPrimitive("glass"), WebSettingsImport.map(mapOf("look" to "\"glass\""))["look"])
        assertNull(WebSettingsImport.map(mapOf("look" to "\"neon\""))["look"])
    }

    @Test
    fun corruptValuesAreSkippedNotFatal() {
        val out = WebSettingsImport.map(
            mapOf(
                "crossfade" to "\"6\"", // text, not a number
                "ratings" to "yes", // not JSON
                "exclusive" to "1", // a number, not a boolean
                "shuffle" to "\"true\"",
                "device" to "42",
                "screen" to "{",
                "language" to "xx", // no such language
                "look" to "classic", // stored without quotes: not what the web page wrote
                "dopDevices" to "[\"usb:dac\", 3, null]",
                "eqHintDismissed" to "\"bt:x\"",
                "lib.trackAsc" to "null",
                "dspByDevice" to """{"good":{"name":"DAC","settings":{"crossfeed":"light"}},"bad":{"name":5},"worse":"x"}""",
                "fades" to "false",
                "lyricsOnline" to "true",
                "somethingElse" to "\"ignored\"",
            ),
        )
        for (k in listOf("crossfade", "ratings", "exclusive", "shuffle", "device", "screen", "language", "look", "eqHintDismissed", "lib.trackAsc", "somethingElse")) {
            assertFalse("$k should be skipped", k in out)
        }
        assertEquals(JsonArray(listOf(JsonPrimitive("usb:dac"))), out["dopDevices"])
        assertEquals(setOf("good"), (out["dspByDevice"] as JsonObject).keys)
        assertEquals(JsonPrimitive(false), out["fades"])
        assertEquals(JsonPrimitive(true), out["lyricsOnline"])
    }

    @Test
    fun negativeOrEndlessNumbersAreSkipped() {
        assertNull(WebSettingsImport.map(mapOf("crossfade" to "-2"))["crossfade"])
        assertNull(WebSettingsImport.map(mapOf("crossfade" to "1e999"))["crossfade"])
    }

    @Test
    fun aQuotedLanguageIsTakenToo() {
        assertEquals(JsonPrimitive("ru"), WebSettingsImport.map(mapOf("language" to "\"ru\""))["language"])
        assertNull(WebSettingsImport.map(mapOf("language" to "auto"))["language"])
    }

    @Test
    fun nothingStoredGivesNothing() {
        assertTrue(WebSettingsImport.map(emptyMap()).isEmpty())
    }

    // ---- the legacy `dsp` (versions before per-output processing) -----------------------------

    private val legacy = """{"upsampleKhz":192,"crossfeed":"strong","eqPath":"/sdcard/Download/HD650.txt"}"""

    @Test
    fun legacyDspGoesToTheOutputPickedThen() {
        val out = WebSettingsImport.map(mapOf("device" to "\"usb:1234\"", "dsp" to legacy))
        val byDevice = PlayerApi.json.decodeFromJsonElement(MapSerializer(String.serializer(), DspEntry.serializer()), out["dspByDevice"]!!)
        assertEquals(DspEntry("usb:1234", DspSettings(upsampleKhz = 192.0, crossfeed = "strong")), byDevice["usb:1234"])
        // Only the AutoEQ file stays under `dsp`, for the EQ's start-up to take in once.
        assertEquals(JsonObject(mapOf("eqPath" to JsonPrimitive("/sdcard/Download/HD650.txt"))), out["dsp"])
        assertNull(out[WebSettingsImport.LEGACY_DSP_KEY])
    }

    @Test
    fun legacyDspOfAnAndroidUidWaitsForTheDeviceList() {
        val out = WebSettingsImport.map(mapOf("device" to "\"android:7\"", "dsp" to legacy))
        assertNull(out["dspByDevice"])
        val pending = PlayerApi.json.decodeFromJsonElement(DspSettings.serializer(), out[WebSettingsImport.LEGACY_DSP_KEY]!!)
        assertEquals(DspSettings(upsampleKhz = 192.0, crossfeed = "strong"), pending)
    }

    @Test
    fun legacyDspIsIgnoredBesidePerOutputSettingsOrAtTheDefaults() {
        val beside = WebSettingsImport.map(mapOf("device" to "\"usb:1\"", "dsp" to legacy, "dspByDevice" to "{}"))
        assertEquals(JsonObject(emptyMap()), beside["dspByDevice"])
        assertNull(beside[WebSettingsImport.LEGACY_DSP_KEY])
        val defaults = WebSettingsImport.map(mapOf("device" to "\"usb:1\"", "dsp" to PlayerApi.json.encodeToString(DspSettings.serializer(), DSP_DEFAULTS)))
        assertNull(defaults["dspByDevice"])
        assertNull(defaults[WebSettingsImport.LEGACY_DSP_KEY])
        assertNull(defaults["dsp"])
    }

    @Test
    fun aFailedReadIsTriedAgainAtTheNextStartsThenGivenUp() {
        // A true first start reads; a start with settings and nothing owed doesn't; an import
        // still owed reads even though the app has saved settings meanwhile.
        assertTrue(WebImportTries.needed(settingsExist = false, owed = false))
        assertFalse(WebImportTries.needed(settingsExist = true, owed = false))
        assertTrue(WebImportTries.needed(settingsExist = true, owed = true))
        // Three starts try: the first two failures are counted, the third gives up.
        assertEquals(1, WebImportTries.afterFailure(0))
        assertEquals(2, WebImportTries.afterFailure(1))
        assertNull(WebImportTries.afterFailure(2))
        assertNull(WebImportTries.afterFailure(7))
        // A counter that can't be read was still written after a failure.
        assertEquals(2, WebImportTries.count("2\n"))
        assertEquals(1, WebImportTries.count("garbage"))
        assertEquals(1, WebImportTries.count(null))
    }

    @Test
    fun aLateImportGoesOverWhatTheAppSavedOnItsDefaults() {
        val saved = mapOf("device" to JsonPrimitive("android:3"), "exclusive" to JsonPrimitive(true), "fades" to JsonPrimitive(false))
        val imported = WebSettingsImport.map(tester)
        val merged = WebImportTries.merge(saved, imported)
        assertEquals(JsonPrimitive("de"), merged["language"])
        assertEquals(JsonPrimitive("android:2"), merged["device"])
        // What the old settings don't have stays as the app saved it.
        assertEquals(JsonPrimitive(false), merged["fades"])
    }
}
