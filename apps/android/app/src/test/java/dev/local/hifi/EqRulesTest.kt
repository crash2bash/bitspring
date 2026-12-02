package dev.local.hifi

import dev.local.hifi.core.CatalogEntry
import dev.local.hifi.core.Device
import dev.local.hifi.core.DeviceEq
import dev.local.hifi.core.EqChanged
import dev.local.hifi.core.EqImported
import dev.local.hifi.core.EqPreset
import dev.local.hifi.core.EqState
import dev.local.hifi.core.FilterKind
import dev.local.hifi.core.HeadphoneProfile
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.StoredPreset
import dev.local.hifi.core.builtInModels
import dev.local.hifi.core.catalogModels
import dev.local.hifi.core.editIdOf
import dev.local.hifi.core.eqHintFor
import dev.local.hifi.core.heardOn
import dev.local.hifi.core.matchModels
import dev.local.hifi.core.matchPieces
import dev.local.hifi.core.newBand
import dev.local.hifi.core.newBandFreq
import dev.local.hifi.core.parseTyped
import dev.local.hifi.core.pinchedQ
import dev.local.hifi.core.uniqueName
import dev.local.hifi.ui.shell.FloatingNotice
import dev.local.hifi.ui.shell.pickNotice
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.text.Collator
import java.util.Locale

/** The equalizer screen's rules, as Equalizer.svelte, HeadphonePicker.svelte and +page.svelte have them. */
class EqRulesTest {
    private val json = PlayerApi.json
    private val a = StoredPreset("a", name = "HD 650")
    private val b = StoredPreset("b", name = "Room")

    @Test
    fun theEditorShowsTheOutputsOwnPresetElseItsLastElseTheLastChosen() {
        val s = EqState(listOf(a, b), activeId = "b", perDevice = true, devices = mapOf("q7" to DeviceEq.preset("a"), "spk" to DeviceEq.Off), last = mapOf("spk" to "a"))
        assertEquals("a", editIdOf(s, "q7"))
        assertTrue(heardOn(s, "q7"))
        // Off, but it comes back to the one it played.
        assertEquals("a", editIdOf(s, "spk"))
        assertFalse(heardOn(s, "spk"))
        // Never set up: the one chosen last, not heard.
        assertEquals("b", editIdOf(s, "new"))
        assertFalse(heardOn(s, "new"))
        // A last preset since deleted doesn't count.
        assertEquals("b", editIdOf(s.copy(last = mapOf("spk" to "gone"), devices = emptyMap()), "spk"))
        // Before the adoption: the earlier versions' one switch plays the shared preset everywhere.
        val old = EqState(listOf(a, b), activeId = "b", enabled = true, perDevice = false)
        assertTrue(heardOn(old, "anything"))
        assertFalse(heardOn(old.copy(enabled = false), "anything"))
        assertNull(editIdOf(EqState(), "q7"))
        assertFalse(heardOn(EqState(), "q7"))
    }

    @Test
    fun theStateAndItsAnswersReadAsTheEngineWritesThem() {
        val text = """{"state":{"presets":[{"id":"x","name":"HD 600","preamp":-6.3,"autoPreamp":false,"balance":0.0,
            "bands":[{"enabled":true,"kind":"lowShelf","freq":105.0,"gain":6.6,"q":0.7,"slope":12,"channels":"both"},
            {"enabled":false,"kind":"highPass","freq":20.0,"gain":0.0,"q":0.71,"slope":24,"channels":"left"}],
            "curve":[[20.0,1.5],[1000.0,0.0]],"phase":"linear","updated":1764720000}],
            "activeId":"x","enabled":false,"perDevice":true,"bypass":true,"devices":{"k":{"mode":"preset","id":"x"},"s":{"mode":"off"}},
            "last":{"k":"x"},"playingOn":"k","effectiveId":"x"},"signal":null,"ids":["x"]}"""
        val r = json.decodeFromString(EqImported.serializer(), text)
        val p = r.state.presets.single()
        assertEquals(listOf("x"), r.ids)
        assertEquals(FilterKind.HighPass, p.bands[1].kind)
        assertEquals(24, p.bands[1].slope)
        assertEquals("linear", p.phase)
        assertEquals(listOf(listOf(20.0, 1.5), listOf(1000.0, 0.0)), p.curve)
        assertEquals(DeviceEq.Off, r.state.devices["s"])
        assertTrue(r.state.bypass)
        assertEquals(r.state, json.decodeFromString(EqChanged.serializer(), text).state)
        // What goes back: the engine's names, ids and enums as api.ts writes them.
        val sent = json.encodeToJsonElement(EqPreset.serializer(), p.preset()).jsonObject
        assertEquals(setOf("name", "preamp", "autoPreamp", "balance", "bands", "curve", "phase"), sent.keys)
        assertEquals("""{"enabled":false,"kind":"highPass","freq":20.0,"gain":0.0,"q":0.71,"slope":24,"channels":"left"}""", sent["bands"]!!.let { json.encodeToString(kotlinx.serialization.json.JsonElement.serializer(), (it as kotlinx.serialization.json.JsonArray)[1]) })
        assertEquals("""{"mode":"off"}""", json.encodeToString(DeviceEq.serializer(), DeviceEq.Off))
        assertEquals("""{"mode":"preset","id":"x"}""", json.encodeToString(DeviceEq.serializer(), DeviceEq.preset("x")))
    }

    @Test
    fun typedNumbers() {
        assertEquals(2500.0, parseTyped("2.5k", k = true)!!, 0.0)
        assertEquals(2500.0, parseTyped(" 2,5 K ", k = true)!!, 0.0)
        assertEquals(-3.5, parseTyped("−3,5")!!, 0.0)
        assertEquals(6.0, parseTyped("+6 dB")!!, 0.0)
        assertEquals(12.0, parseTyped("12abc")!!, 0.0)
        assertNull(parseTyped("k", k = true))
        assertNull(parseTyped("abc"))
        assertNull(parseTyped(""))
        // Without the k rule, "2k" is 2 (as parseFloat reads it).
        assertEquals(2.0, parseTyped("2k")!!, 0.0)
    }

    @Test
    fun namesBandsAndQ() {
        assertEquals("My EQ", uniqueName("My EQ", listOf("Other")))
        assertEquals("My EQ 3", uniqueName("My EQ", listOf("My EQ", "My EQ 2")))
        // In the widest gap, rounded: none yet → between 20 Hz and 20 kHz (632 Hz).
        assertEquals(630.0, newBandFreq(emptyList()), 0.0)
        assertEquals(63.0, newBandFreq(listOf(newBand(freq = 200.0), newBand(freq = 1000.0), newBand(freq = 4000.0), newBand(freq = 15000.0))), 0.0)
        // Spreading the fingers to twice the span halves Q; held within 0.05 … 50.
        assertEquals(0.705, pinchedQ(1.41, 2.0), 0.0)
        assertEquals(50.0, pinchedQ(30.0, 0.1), 0.0)
        assertEquals(0.05, pinchedQ(0.06, 4.0), 0.0)
    }

    @Test
    fun theHeadphoneHintAsksOnlyAboutABluetoothOutputNeverSetUp() {
        val bt = Device("android:9", "android:Bluetooth:WH-1000XM4", "WH-1000XM4", "Bluetooth", 2, listOf(48000.0), 48000.0, false, false)
        val usb = bt.copy(key = "android:Usb:Q7", transport = "Usb")
        val s = EqState(perDevice = true)
        assertEquals(bt, eqHintFor(true, s, bt, emptyList()))
        assertNull(eqHintFor(false, s, bt, emptyList()))
        assertNull(eqHintFor(true, null, bt, emptyList()))
        assertNull(eqHintFor(true, s, usb, emptyList()))
        assertNull(eqHintFor(true, s, bt, listOf(bt.key)))
        assertNull(eqHintFor(true, s.copy(devices = mapOf(bt.key to DeviceEq.Off)), bt, emptyList()))
        assertNull(eqHintFor(true, s.copy(last = mapOf(bt.key to "a")), bt, emptyList()))
    }

    @Test
    fun oneFloatingNoticeAtATime() {
        assertEquals(FloatingNotice.Crash, pickNotice(crash = true, update = true, eqHint = true))
        assertEquals(FloatingNotice.Update, pickNotice(crash = false, update = true, eqHint = true))
        assertEquals(FloatingNotice.EqHint, pickNotice(crash = false, update = false, eqHint = true))
        assertNull(pickNotice(crash = false, update = false, eqHint = false))
    }

    @Test
    fun theHeadphoneSearchRanksAsTheWebDoes() {
        val collator = Collator.getInstance(Locale.ENGLISH)
        val built = builtInModels(listOf(HeadphoneProfile("Sennheiser HD 600", "oratory1990"), HeadphoneProfile("Sony WH-1000XM4", "oratory1990")))
        val catalog = listOf(
            CatalogEntry("Sennheiser HD 600", "crinacle", "GRAS 43AG-7"),
            CatalogEntry("Sennheiser HD 600", "oratory1990", null),
            CatalogEntry("Sennheiser HD600 (2020)", "crinacle", "GRAS 43AG-7"),
            CatalogEntry("Denon AH-D600", "Rtings", null),
            CatalogEntry("Beyerdynamic DT 770 Pro (80 Ω)", "Rtings", null),
        )
        val models = catalogModels(catalog, built, built.map { it.name }.toSet())
        // A built-in model the catalog dropped stays.
        assertTrue(models.any { it.name == "Sony WH-1000XM4" })
        // The careful rig first, whatever the catalog's order.
        assertEquals(listOf("oratory1990", "crinacle"), models.first { it.name == "Sennheiser HD 600" }.measures.map { it.source })
        assertEquals(1, models.first { it.name == "Sennheiser HD 600" }.measures[0].index)
        assertEquals(listOf("Sennheiser HD600 (2020)", "Sennheiser HD 600", "Denon AH-D600"), matchModels(models, "hd600", collator).map { it.name })
        // Nothing typed: the popular ones by name.
        assertEquals(listOf("Sennheiser HD 600", "Sony WH-1000XM4"), matchModels(models, " ", collator).map { it.name })
        // Accents and symbols don't matter.
        assertEquals(listOf("Beyerdynamic DT 770 Pro (80 Ω)"), matchModels(models, "dt770 80", collator).map { it.name })
        assertEquals(listOf("Sennheiser " to false, "HD 600" to true), matchPieces("Sennheiser HD 600", "hd600"))
        assertEquals(listOf("Sennheiser HD 600" to false), matchPieces("Sennheiser HD 600", ""))
    }
}
