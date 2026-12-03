package dev.local.hifi

import dev.local.hifi.core.DSP_DEFAULTS
import dev.local.hifi.core.DSD_ORDERS
import dev.local.hifi.core.DSD_SNR
import dev.local.hifi.core.Device
import dev.local.hifi.core.DeviceEq
import dev.local.hifi.core.DsdNotice
import dev.local.hifi.core.DsdOutNote
import dev.local.hifi.core.DsdStepped
import dev.local.hifi.core.DspEntry
import dev.local.hifi.core.DspSettings
import dev.local.hifi.core.StoredPreset
import dev.local.hifi.core.EqState
import dev.local.hifi.core.FilterNotice
import dev.local.hifi.core.FilterStepped
import dev.local.hifi.core.LoudnessStatus
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.Signal
import dev.local.hifi.core.UPSAMPLE_FILTERS
import dev.local.hifi.core.UPSAMPLE_KHZ
import dev.local.hifi.core.activeProcessing
import dev.local.hifi.core.dsdChosen
import dev.local.hifi.core.dsdNotice
import dev.local.hifi.core.dsdOutChoices
import dev.local.hifi.core.eqNameOf
import dev.local.hifi.core.filterNotice
import dev.local.hifi.core.footerKey
import dev.local.hifi.core.hasFilterLength
import dev.local.hifi.core.loadDigits
import dev.local.hifi.core.loadPercent
import dev.local.hifi.core.loudnessPollMs
import dev.local.hifi.core.offersDop
import dev.local.hifi.core.offersExclusive
import dev.local.hifi.core.otherOutputs
import dev.local.hifi.core.showsFilter
import dev.local.hifi.core.splitOutputs
import dev.local.hifi.core.storedName
import dev.local.hifi.core.triggerStateKeys
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * What the processing sheet and the output sheet offer and say, by the rules of Enhancers.svelte
 * and DevicePicker.svelte: what an emulator can't show (a USB DAC's DoP, DSD output, rates above
 * 48 kHz) is checked here.
 */
class EnhancersRulesTest {
    private val q7 = Device(
        uid = "android:7", key = "android:Usb:FiiO Q7", name = "FiiO Q7", transport = "Usb", channels = 2,
        rates = listOf(44100.0, 48000.0, 96000.0, 192000.0, 384000.0, 768000.0), nominalRate = 48000.0,
        isDefault = true, bitPerfectCapable = true, maxDop = 256,
    )
    private val speaker = Device(
        uid = "android:2", key = "android:BuiltIn:Speaker", name = "Speaker", transport = "BuiltIn", channels = 2,
        rates = listOf(48000.0), nominalRate = 48000.0, isDefault = false, bitPerfectCapable = true,
    )
    private val sonos = speaker.copy(uid = "upnp:uuid:1", key = "upnp:uuid:1", name = "Kitchen", transport = "Network", network = true, model = "Sonos One", protocol = "UPnP")
    private val pcm = Signal(sourceRate = 44100, sourceBits = 16, deviceRate = 352800.0, dacBits = 32, transport = "Usb", exclusive = true, bitPerfect = false)

    // ---- what is offered --------------------------------------------------------------------

    @Test
    fun everyRateAndFilterIsOfferedOnEveryOutput() {
        // "Up to": the engine takes the highest rate of the source's family the DAC accepts.
        assertEquals(listOf(null, 192.0, 384.0, 768.0), UPSAMPLE_KHZ)
        assertEquals(listOf(null, "linear", "minimum", "apodizing"), UPSAMPLE_FILTERS)
    }

    @Test
    fun androidOffersEveryDsdRateAnIphoneOnlyDsd64() {
        assertEquals(listOf(null, 64, 128, 256), dsdOutChoices())
        assertEquals(listOf(null, 64), dsdOutChoices(ios = true))
        // A higher rate kept in an iPhone's settings plays as DSD64 there.
        assertEquals(64, dsdChosen(DSP_DEFAULTS.copy(dsdOut = 256), ios = true))
        assertEquals(256, dsdChosen(DSP_DEFAULTS.copy(dsdOut = 256)))
    }

    @Test
    fun phonesChooseNoFilterLength() {
        val long = DSP_DEFAULTS.copy(upsampleKhz = 384.0, upsampleFilter = "linear")
        assertFalse(hasFilterLength(long))
        assertTrue(hasFilterLength(long, phone = false))
        assertFalse(hasFilterLength(long.copy(upsampleFilter = "apodizing"), phone = false))
    }

    @Test
    fun theFilterShowsWithUpsamplingOrDsdOutput() {
        assertFalse(showsFilter(DSP_DEFAULTS))
        assertTrue(showsFilter(DSP_DEFAULTS.copy(upsampleKhz = 192.0)))
        // DSD output upsamples to its own rate through the same filter.
        assertTrue(showsFilter(DSP_DEFAULTS.copy(dsdOut = 64)))
    }

    @Test
    fun theModulatorsSignalToNoiseIsTheEnginesMeasurement() {
        assertEquals(listOf(7, 5), DSD_ORDERS)
        assertEquals(119, DSD_SNR.getValue(64).getValue(7))
        assertEquals(109, DSD_SNR.getValue(64).getValue(5))
        assertEquals(132, DSD_SNR.getValue(128).getValue(7))
        assertEquals(160, DSD_SNR.getValue(256).getValue(7))
        assertEquals(146, DSD_SNR.getValue(256).getValue(5))
    }

    @Test
    fun dopIsOfferedForADacThatSaysHowFarItCarriesIt() {
        assertTrue(offersDop(q7))
        assertFalse(offersDop(speaker))
        assertFalse(offersDop(q7.copy(maxDop = 0)))
        assertFalse(offersDop(null))
    }

    @Test
    fun networkPlayersGetTheirNoteNotTheExclusiveSwitch() {
        assertTrue(offersExclusive(q7))
        assertFalse(offersExclusive(sonos))
        val (local, network) = splitOutputs(listOf(sonos, q7, speaker))
        assertEquals(listOf(q7, speaker), local)
        assertEquals(listOf(sonos), network)
    }

    // ---- what the trigger and the footer say ------------------------------------------------

    @Test
    fun theLossySwitchesAndHeadroomDoNotBreakBitPerfect() {
        assertEquals(emptyList<String>(), activeProcessing(DSP_DEFAULTS, null))
        assertEquals(listOf("enh.lossyOnly"), triggerStateKeys(DSP_DEFAULTS, null))
        assertEquals("enh.footerLossy", footerKey(DSP_DEFAULTS, null))
        val none = DSP_DEFAULTS.copy(headroom = false, restoreHighs = false)
        assertEquals(listOf("enh.off"), triggerStateKeys(none, null))
        assertEquals("enh.footerPure", footerKey(none.copy(peakHeadroom = false), null))
    }

    @Test
    fun whatIsOnIsNamedInTheWebsOrder() {
        val all = DSP_DEFAULTS.copy(upsampleKhz = 192.0, dsdOut = 128, convolution = "/r.wav", crossfeed = "light", level = "album")
        assertEquals(
            listOf("enh.on.upsampling", "enh.on.dsd", "enh.on.eq", "enh.on.convolution", "enh.on.crossfeed", "enh.on.level"),
            activeProcessing(all, "HD 650"),
        )
        assertEquals("enh.footerOn", footerKey(DSP_DEFAULTS.copy(level = "track"), null))
        assertEquals(listOf("enh.on.eq"), triggerStateKeys(DSP_DEFAULTS, "HD 650"))
    }

    // ---- the processor's load and the notices -----------------------------------------------

    @Test
    fun theLoadShowsForALongFilterOrDsdOutputOnly() {
        assertNull(loadPercent(pcm, 0.4))
        assertEquals(40.0, loadPercent(pcm.copy(upsampleFilter = "minimum"), 0.4)!!, 1e-9)
        assertEquals(12.5, loadPercent(pcm.copy(dsdOut = 128), 0.125)!!, 1e-9)
        assertNull(loadPercent(pcm.copy(dsdOut = 128), null))
        assertNull(loadPercent(pcm.copy(dsdOut = 128), 0.0))
        assertEquals(1, loadDigits(9.9))
        assertEquals(0, loadDigits(10.0))
    }

    @Test
    fun theFilterNoticeLastsWhileTheSteppedFilterIsTheOneChosen() {
        val s = DSP_DEFAULTS.copy(upsampleKhz = 384.0, upsampleFilter = "minimum")
        assertEquals(FilterNotice.Shorter(65536), filterNotice(FilterStepped("minimum", 65536), s))
        assertEquals(FilterNotice.Standard, filterNotice(FilterStepped(null, null), s.copy(upsampleFilter = null)))
        // The listener picked another filter since: the notice is old news.
        assertNull(filterNotice(FilterStepped("minimum", 65536), s.copy(upsampleFilter = "linear")))
        assertNull(filterNotice(null, s))
    }

    @Test
    fun theDsdNoticeSaysWhyItChangedOrDoesNotRun() {
        val s = DSP_DEFAULTS.copy(dsdOut = 128, dsdOrder = 7)
        assertEquals(DsdNotice.StepRate(128), dsdNotice(DsdStepped(128, 7, "rate"), s, null))
        assertEquals(DsdNotice.StepOrder, dsdNotice(DsdStepped(128, 5, "order"), s.copy(dsdOrder = 5), null))
        assertEquals(DsdNotice.StepOff, dsdNotice(DsdStepped(null, null, "off"), s.copy(dsdOut = null), null))
        // A step the listener has moved on from says nothing.
        assertNull(dsdNotice(DsdStepped(64, 7, "rate"), s, null))
        // No DoP for this DAC: PCM plays, and the engine's reason is given.
        val note = DsdOutNote(kind = "device")
        assertEquals(DsdNotice.Off(note), dsdNotice(null, s, pcm.copy(dsdOutNote = note)))
        // DSD output runs, lower than chosen.
        assertEquals(DsdNotice.Limited(64), dsdNotice(null, s, pcm.copy(dsdOut = 64)))
        assertNull(dsdNotice(null, s, pcm.copy(dsdOut = 128)))
        assertNull(dsdNotice(null, DSP_DEFAULTS, pcm.copy(dsdOutNote = note)))
    }

    // ---- copying and naming -----------------------------------------------------------------

    @Test
    fun otherOutputsAreOfferedByNameWithoutThePickedOne() {
        val byDevice = mapOf(
            q7.key to DspEntry("FiiO Q7", DSP_DEFAULTS.copy(upsampleKhz = 384.0)),
            speaker.key to DspEntry("Speaker", DSP_DEFAULTS),
            "AppleUSBAudioEngine:FiiO:K9 Pro:123:1" to DspEntry("AppleUSBAudioEngine:FiiO:K9 Pro:123:1", DSP_DEFAULTS),
            "android:old" to DspEntry("android:old", DSP_DEFAULTS),
        )
        assertEquals(
            listOf(q7.key to "FiiO Q7", "AppleUSBAudioEngine:FiiO:K9 Pro:123:1" to "K9 Pro", "android:old" to "Output used before"),
            otherOutputs(byDevice, speaker.key, "Output used before"),
        )
        assertNull(storedName("android:old", "android:old"))
        assertEquals("Speaker", storedName("k", "Speaker"))
    }

    @Test
    fun theEqNameIsThePresetBoundToTheOutput() {
        val presets = listOf(StoredPreset("a", name = "HD 650"), StoredPreset("b", name = "Room"))
        val state = EqState(presets, activeId = "b", enabled = true, perDevice = true, devices = mapOf(q7.key to DeviceEq("preset", "a"), speaker.key to DeviceEq("off")))
        assertEquals("HD 650", eqNameOf(state, q7.key))
        assertNull(eqNameOf(state, speaker.key))
        assertNull(eqNameOf(state, "other"))
        // An earlier version's one EQ for every output, before the adoption.
        assertEquals("Room", eqNameOf(state.copy(perDevice = false, devices = emptyMap()), "other"))
        assertNull(eqNameOf(null, q7.key))
    }

    @Test
    fun theEqStateAndLoudnessReadAsTheEngineWritesThem() {
        val json = PlayerApi.json
        val eq = json.decodeFromString(EqState.serializer(), """{"presets":[{"id":"a","name":"HD 650","bands":[]}],"activeId":"a","enabled":false,"perDevice":true,"bypass":false,"devices":{"k":{"mode":"preset","id":"a"},"s":{"mode":"off"}},"last":{},"playingOn":null,"effectiveId":null}""")
        assertEquals("HD 650", eqNameOf(eq, "k"))
        val l = json.decodeFromString(LoudnessStatus.serializer(), """{"analysed":3,"tracks":82,"running":[3,82],"untagged":0,"tagging":null,"tagged":null}""")
        assertEquals(listOf(3, 82), l.running)
        assertEquals(700L, loudnessPollMs(l))
        assertEquals(4000L, loudnessPollMs(l.copy(running = null)))
        assertEquals(4000L, loudnessPollMs(null))
    }

    // ---- what goes to set_dsp -----------------------------------------------------------------

    @Test
    fun setDspGetsKilohertzAndTheEnginesNames() {
        // set_dsp (lib.rs) reads upsampleKhz in kHz (× 1000 to Hz), dsdOut as the DSD multiple,
        // dsdOrder 5 | 7, crossfeed and level by name; a missing key is None. The page sends the same.
        val s = DspSettings(upsampleKhz = 384.0, upsampleFilter = "apodizing", crossfeed = "medium", level = "album", dsdOut = 128, dsdOrder = 5, restoreHighs = true)
        val o = PlayerApi.json.encodeToJsonElement(DspSettings.serializer(), s).jsonObject
        assertEquals("384.0", o.getValue("upsampleKhz").jsonPrimitive.content)
        assertEquals("apodizing", o.getValue("upsampleFilter").jsonPrimitive.content)
        assertEquals("65536", o.getValue("upsampleTaps").jsonPrimitive.content)
        assertEquals("medium", o.getValue("crossfeed").jsonPrimitive.content)
        assertEquals("album", o.getValue("level").jsonPrimitive.content)
        assertEquals("128", o.getValue("dsdOut").jsonPrimitive.content)
        assertEquals("5", o.getValue("dsdOrder").jsonPrimitive.content)
        assertEquals("true", o.getValue("headroom").jsonPrimitive.content)
        assertEquals("true", o.getValue("restoreHighs").jsonPrimitive.content)
        assertEquals("true", o.getValue("peakHeadroom").jsonPrimitive.content)
        assertFalse(o.containsKey("convolution"))
    }
}
