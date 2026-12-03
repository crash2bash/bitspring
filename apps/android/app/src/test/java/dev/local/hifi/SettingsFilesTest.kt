package dev.local.hifi

import dev.local.hifi.core.DSP_DEFAULTS
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.UiSettings
import dev.local.hifi.core.decodeDspByDevice
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** `ui-settings.json` read back: a damaged file is kept aside, a bad entry costs only itself. */
class SettingsFilesTest {
    private fun dir(): File = Files.createTempDirectory("settings").toFile()

    @Test
    fun noFileIsAFreshStart() {
        val d = dir()
        assertNull(UiSettings.load(File(d, UiSettings.FILE_NAME), 1700000000))
        assertEquals(0, d.listFiles()!!.size)
        d.deleteRecursively()
    }

    @Test
    fun aGoodFileIsRead() {
        val d = dir()
        val f = File(d, UiSettings.FILE_NAME).apply { writeText("""{"language":"de","exclusive":true}""") }
        val o = UiSettings.load(f, 1700000000)!!
        assertEquals(JsonPrimitive("de"), o["language"])
        assertTrue(f.exists())
        d.deleteRecursively()
    }

    @Test
    fun aDamagedFileIsMovedAsideNotOverwritten() {
        for (text in listOf("""{"language":"de","excl""", "[1,2]", "")) {
            val d = dir()
            val f = File(d, UiSettings.FILE_NAME).apply { writeText(text) }
            val warned = mutableListOf<String>()
            assertNull(UiSettings.load(f, 1700000000) { warned += it })
            assertFalse(f.exists())
            val kept = File(d, "ui-settings.json.bad-1700000000")
            assertTrue(kept.exists())
            assertEquals(text, kept.readText())
            assertEquals(1, warned.size)
            d.deleteRecursively()
        }
    }

    @Test
    fun oneBadProcessingEntryCostsOnlyItself() {
        val good = """{"name":"Speaker","settings":{"upsampleKhz":192,"crossfeed":"medium"}}"""
        val stored = PlayerApi.json.parseToJsonElement(
            """{"android:BuiltIn:Speaker":$good,"usb:Q7":{"name":"Q7","settings":{"upsampleKhz":"lots"}},"odd":42,"usb:E1":{"name":"E1","settings":{}}}""",
        )
        val m = decodeDspByDevice(stored)
        assertEquals(listOf("android:BuiltIn:Speaker", "usb:E1"), m.keys.toList())
        assertEquals(192.0, m["android:BuiltIn:Speaker"]!!.settings.upsampleKhz!!, 0.0)
        assertEquals("medium", m["android:BuiltIn:Speaker"]!!.settings.crossfeed)
        assertEquals(DSP_DEFAULTS, m["usb:E1"]!!.settings)
        assertTrue(decodeDspByDevice(null).isEmpty())
        assertTrue(decodeDspByDevice(JsonPrimitive("x")).isEmpty())
        assertTrue(decodeDspByDevice(JsonObject(emptyMap())).isEmpty())
    }
}
