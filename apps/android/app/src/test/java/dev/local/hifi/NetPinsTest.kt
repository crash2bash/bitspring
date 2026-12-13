package dev.local.hifi

import dev.local.hifi.core.NetPin
import dev.local.hifi.core.PinStep
import dev.local.hifi.core.netPins
import dev.local.hifi.core.withPin
import dev.local.hifi.core.withoutPin
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.encodeToJsonElement
import org.junit.Assert.assertEquals
import org.junit.Test

/** Folders on the network pinned to the top of the Network tab. */
class NetPinsTest {
    private val hires = NetPin("smb://nas.local", "smb", "QNAP TS-220", listOf(PinStep("Music", "Music"), PinStep("Music/hires", "hires")))
    private val jazz = NetPin("uuid:4d696e69", "dlna", "MiniDLNA", listOf(PinStep("1", "Music"), PinStep("1$7", "Jazz")))

    @Test
    fun pinsComeBackAsStored() {
        val stored = Json.encodeToJsonElement(listOf(hires, jazz))
        assertEquals(listOf(hires, jazz), netPins(stored))
        assertEquals("Music/hires", hires.folder)
        assertEquals("hires", hires.title)
    }

    @Test
    fun aPinThatCantBeReadIsLeftOut() {
        val stored = Json.parseToJsonElement(
            """[{"server":"smb://nas.local","kind":"smb","serverName":"QNAP","path":[]}, 42, {"server":"x"}, ${Json.encodeToString(NetPin.serializer(), jazz)}]""",
        )
        assertEquals(listOf(jazz), netPins(stored))
        // The same folder twice: once, where it first was.
        val twice = Json.encodeToJsonElement(listOf(hires, jazz, hires.copy(serverName = "NAS")))
        assertEquals(listOf(hires, jazz), netPins(twice))
        assertEquals(emptyList<NetPin>(), netPins(null))
        assertEquals(emptyList<NetPin>(), netPins(JsonPrimitive("hires")))
    }

    @Test
    fun aFolderIsPinnedOnceAndUnpinnedByItsServerAndPlace() {
        var pins = withPin(emptyList(), hires)
        pins = withPin(pins, jazz)
        // Pinned again (reached another way): it keeps its place.
        pins = withPin(pins, hires.copy(serverName = "NAS"))
        assertEquals(listOf(hires, jazz), pins)
        // The same folder name on another server is another pin.
        assertEquals(listOf(hires, jazz), withoutPin(pins, "smb://other", "Music/hires"))
        assertEquals(listOf(jazz), withoutPin(pins, "smb://nas.local", "Music/hires"))
    }
}
