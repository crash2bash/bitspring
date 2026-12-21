package dev.local.hifi

import dev.local.hifi.core.Device
import dev.local.hifi.core.Plugged
import dev.local.hifi.core.headphonesAtStart
import dev.local.hifi.core.headphonesBeside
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
        assertEquals(jack, pluggedOutput(Plugged.Headphones(41), listOf(speaker, jack)))
        // Not listed yet (or another id): nothing, the player waits and asks again.
        assertNull(pluggedOutput(Plugged.Headphones(41), listOf(speaker)))
        assertNull(pluggedOutput(Plugged.Headphones(4), listOf(speaker, jack)))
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

    private val phone = Device("android:2", "android:BuiltIn:Speaker", "Speaker", "BuiltIn", 2, listOf(48000.0), 48000.0, false, false)
    private val wired = phone.copy(uid = "android:30", name = "Headphones")
    private val buds = phone.copy(uid = "android:41", name = "Buds Core White", transport = "Bluetooth", isDefault = true)
    private val dac = dev("android:usb:2972:0047")

    @Test
    fun bluetoothHeadphonesAreFoundByTheirAndroidId() {
        assertEquals(buds, pluggedOutput(Plugged.Headphones(41), listOf(phone, buds)))
    }

    @Test
    fun headphonesConnectedBeforeTheStartTakeOverFromTheSpeaker() {
        assertEquals(buds, headphonesAtStart(listOf(phone, buds), phone.uid, emptyList()))
        assertEquals(wired, headphonesAtStart(listOf(phone, wired), phone.uid, emptyList()))
        // Both: the one the system would play on.
        assertEquals(buds, headphonesAtStart(listOf(phone, wired, buds), phone.uid, emptyList()))
        assertNull(headphonesAtStart(listOf(phone), phone.uid, emptyList()))
    }

    @Test
    fun anOutputOtherThanTheSpeakerIsKeptAtTheStart() {
        assertNull(headphonesAtStart(listOf(phone, buds, dac), dac.uid, emptyList()))
        assertNull(headphonesAtStart(listOf(phone, wired, buds), wired.uid, emptyList()))
        // A network player not answering yet is not the speaker.
        assertNull(headphonesAtStart(listOf(phone, buds), "upnp:uuid:1", emptyList()))
    }

    @Test
    fun theSpeakerPickedOverHeadphonesStaysUntilTheyConnectAgain() {
        val over = headphonesBeside(listOf(phone, buds, dac), phone.uid)
        assertEquals(listOf(buds.uid), over)
        assertNull(headphonesAtStart(listOf(phone, buds), phone.uid, over))
        val again = buds.copy(uid = "android:57")
        assertEquals(again, headphonesAtStart(listOf(phone, again), phone.uid, over))
        // Others connected since: those.
        val late = headphonesBeside(listOf(phone, wired), phone.uid)
        assertEquals(buds, headphonesAtStart(listOf(phone, wired, buds), phone.uid, late))
        // Another output picked: nothing to keep to.
        assertEquals(emptyList<String>(), headphonesBeside(listOf(phone, buds, dac), dac.uid))
    }
}
