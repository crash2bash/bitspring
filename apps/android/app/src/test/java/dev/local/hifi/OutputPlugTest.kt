package dev.local.hifi

import dev.local.hifi.core.Device
import dev.local.hifi.core.Plugged
import dev.local.hifi.core.pluggedOutput
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Which output in the list a plug of headphones or a USB DAC is. */
class OutputPlugTest {
    private fun dev(uid: String, transport: String = "Usb") =
        Device(uid, uid, uid, transport, 2, listOf(48000.0), 48000.0, false, false)

    private val speaker = dev("android:2", "BuiltIn")
    private val jack = dev("android:41", "BuiltIn")

    @Test
    fun headphonesInTheJackAreFoundByTheirAndroidId() {
        assertEquals(jack, pluggedOutput(Plugged.Wired(41), listOf(speaker, jack)))
        // Not listed yet (or another id): nothing, the player waits and asks again.
        assertNull(pluggedOutput(Plugged.Wired(41), listOf(speaker)))
        assertNull(pluggedOutput(Plugged.Wired(4), listOf(speaker, jack)))
    }

    @Test
    fun aUsbDacIsFoundByTheUidTheEngineGivesIt() {
        val q7 = dev("android:usb:2972:0047:1.04")
        assertEquals(q7, pluggedOutput(Plugged.Usb("android:usb:2972:0047:1.04"), listOf(speaker, q7)))
        // Another firmware of the same model, or Android's own output for it: not it.
        assertNull(pluggedOutput(Plugged.Usb("android:usb:2972:0047:1.05"), listOf(speaker, q7)))
        assertNull(pluggedOutput(Plugged.Usb("android:usb:2972:0047:1.04"), listOf(speaker, dev("android:17"))))
    }

    @Test
    fun aSecondDacOfTheSameModelIsWaitedForNotTakenForTheFirst() {
        val first = dev("android:usb:2972:0047")
        val second = dev("android:usb:2972:0047#1010")
        // Only the first is listed yet: the plug of the second waits.
        assertNull(pluggedOutput(Plugged.Usb("android:usb:2972:0047#1010"), listOf(first)))
        assertEquals(second, pluggedOutput(Plugged.Usb("android:usb:2972:0047#1010"), listOf(first, second)))
    }
}
