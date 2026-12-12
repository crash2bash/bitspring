package dev.local.hifi.core

import kotlinx.serialization.Serializable

// What the processing sheet offers and says, worked out the way Enhancers.svelte does it. Pure:
// the sheet words it, the tests check it without a screen.

/** "Upsample to": off, or at most this rate (kHz). The engine takes the highest rate of the
 *  source's family that the DAC accepts up to it, so every choice is offered on every output. */
val UPSAMPLE_KHZ: List<Double?> = listOf(null, 192.0, 384.0, 768.0)

/** The upsampling filters; null is the standard one (the engine's own short filter). */
val UPSAMPLE_FILTERS: List<String?> = listOf(null, "linear", "minimum", "apodizing")

val CROSSFEEDS: List<String?> = listOf(null, "light", "medium", "strong")
val LEVEL_MODES: List<String?> = listOf(null, "track", "album")

/**
 * DSD output rates (multiples of 44.1 kHz). An iPhone takes DSD64 only; Android offers them all:
 * its USB driver carries up to DSD256, and the output steps down by itself when the processor
 * can't keep up. Not per DAC either: a DAC that takes less, or no DoP, is said after the fact
 * ([dsdNotice], from the engine's `dsdOutNote`), as on the web page.
 */
fun dsdOutChoices(ios: Boolean = false): List<Int?> = if (ios) listOf(null, 64) else listOf(null, 64, 128, 256)

/** The modulator orders, the better one first. */
val DSD_ORDERS = listOf(7, 5)

/** Each modulator's signal-to-noise at each rate, dB: measured by the engine's tests (a 1 kHz
 *  tone at full scale against the noise from 20 Hz to 20 kHz), rounded down. */
val DSD_SNR: Map<Int, Map<Int, Int>> = mapOf(
    64 to mapOf(5 to 109, 7 to 119),
    128 to mapOf(5 to 127, 7 to 132),
    256 to mapOf(5 to 146, 7 to 160),
)

/** Phones play the shorter filter only (the backend holds them to it): no length to choose. */
fun hasFilterLength(settings: DspSettings, phone: Boolean = true): Boolean =
    !phone && (settings.upsampleFilter == "linear" || settings.upsampleFilter == "minimum")

/** The filter block shows while it has something to filter: upsampling, or DSD output (which
 *  upsamples to its own rate through the same filter). */
fun showsFilter(settings: DspSettings): Boolean = settings.upsampleKhz != null || settings.dsdOut != null

/**
 * What breaks bit-perfect, as `enh.on.*` keys, in the trigger's and the footer's order. The two
 * lossy switches and the peak headroom aren't here: they don't change a lossless file.
 */
fun activeProcessing(settings: DspSettings, eqName: String?): List<String> = buildList {
    if (settings.upsampleKhz != null) add("enh.on.upsampling")
    if (settings.dsdOut != null) add("enh.on.dsd")
    if (eqName != null) add("enh.on.eq")
    if (settings.convolution != null) add("enh.on.convolution")
    if (settings.crossfeed != null) add("enh.on.crossfeed")
    if (settings.level != null) add("enh.on.level")
}

/** Something acts on lossy files only. */
fun lossyOn(settings: DspSettings): Boolean = settings.headroom || settings.restoreHighs

/** The DSD rate chosen, as it plays: a higher one in an iPhone's settings plays as DSD64. */
fun dsdChosen(settings: DspSettings, ios: Boolean = false): Int? = if (ios && settings.dsdOut != null) 64 else settings.dsdOut

/**
 * The processing's cost in percent of one core, where it is worth showing: a long filter or DSD
 * output playing, and the engine has measured it. Null otherwise.
 */
fun loadPercent(signal: Signal?, load: Double?): Double? =
    if ((signal?.upsampleFilter != null || signal?.dsdOut != null) && load != null && load != 0.0) load * 100 else null

/** Fraction digits the load is shown with: one below 10 %, none above. */
fun loadDigits(pct: Double): Int = if (pct < 10) 1 else 0

/** Why the filter changed by itself, while the filter it left on is still the one chosen. */
sealed interface FilterNotice {
    /** Reduced to this length (`enh.stepShorter`). */
    data class Shorter(val taps: Int) : FilterNotice
    /** Back to the standard filter (`enh.stepStandard`). */
    data object Standard : FilterNotice
}

fun filterNotice(stepped: FilterStepped?, settings: DspSettings): FilterNotice? {
    if (stepped == null || stepped.filter != settings.upsampleFilter) return null
    return if (stepped.filter != null && stepped.taps != null) FilterNotice.Shorter(stepped.taps) else FilterNotice.Standard
}

/** The one notice under DSD output: why it changed by itself, why it doesn't run, or that it
 *  runs at a lower rate than chosen. */
sealed interface DsdNotice {
    data object StepOff : DsdNotice
    data object StepOrder : DsdNotice
    data class StepRate(val dsd: Int) : DsdNotice
    /** PCM plays: `enh.dsdOff` with the engine's reason. */
    data class Off(val note: DsdOutNote) : DsdNotice
    /** `enh.dsdLimited`: the device takes no more than this. */
    data class Limited(val dsd: Int) : DsdNotice
}

fun dsdNotice(stepped: DsdStepped?, settings: DspSettings, signal: Signal?, ios: Boolean = false): DsdNotice? {
    val s = stepped
    if (s != null && s.dsdOut == settings.dsdOut && (s.order == null || s.order == settings.dsdOrder)) {
        return when (s.kind) {
            "off" -> DsdNotice.StepOff
            "order" -> DsdNotice.StepOrder
            else -> DsdNotice.StepRate(s.dsdOut ?: 0)
        }
    }
    if (signal != null && settings.dsdOut != null && signal.dsdOut == null && signal.dsdOutNote != null) return DsdNotice.Off(signal.dsdOutNote)
    val chosen = dsdChosen(settings, ios)
    if (signal?.dsdOut != null && chosen != null && signal.dsdOut < chosen) return DsdNotice.Limited(signal.dsdOut)
    return null
}

/** The footer: `enh.footerOn` naming [activeProcessing], else bit-perfect with or without the
 *  lossy corrections. */
fun footerKey(settings: DspSettings, eqName: String?): String = when {
    activeProcessing(settings, eqName).isNotEmpty() -> "enh.footerOn"
    lossyOn(settings) -> "enh.footerLossy"
    else -> "enh.footerPure"
}

/** The trigger's state: what is on, else whether the lossy corrections are (`enh.lossyOnly`) or nothing (`enh.off`). */
fun triggerStateKeys(settings: DspSettings, eqName: String?): List<String> =
    activeProcessing(settings, eqName).ifEmpty { listOf(if (lossyOn(settings)) "enh.lossyOnly" else "enh.off") }

/**
 * The name to show for an output that has settings: as last seen. One that hasn't been connected
 * since an earlier version's settings became its own has no name yet (those versions kept none,
 * so its key stands in): a Mac's USB uid carries the product's name, anything else is "the output
 * used before" (null here: the caller words it, `enh.earlierOutput`).
 */
fun storedName(key: String, name: String?): String? {
    if (!name.isNullOrEmpty() && name != key) return name
    val usb = if (key.startsWith("AppleUSBAudioEngine:")) key.split(":") else emptyList()
    return usb.takeIf { it.size == 5 }?.get(2)?.trim()?.takeIf { it.isNotEmpty() }
}

/** The other outputs with settings of their own, to copy from (settings key, name; [earlier] for
 *  one with no name), by name. */
fun otherOutputs(byDevice: Map<String, DspEntry>, selectedKey: String, earlier: String): List<Pair<String, String>> =
    byDevice.filterKeys { it != selectedKey }
        .map { (key, e) -> key to (storedName(key, e.name) ?: earlier) }
        .sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.second })

// ---- the output sheet's rules (DevicePicker.svelte) --------------------------------------------

/** The DoP switch is offered for an output that says how far it carries DSD over DoP. */
fun offersDop(device: Device?): Boolean = (device?.maxDop ?: 0) > 0

/** The exclusive switch ("Bit-perfect for USB DACs") is for local outputs; a network player gets
 *  its note instead. */
fun offersExclusive(device: Device?): Boolean = device?.network != true

/** The native-rate setting's choices, as `set_native_rate` takes them; "auto" is the default. */
val NATIVE_RATE_MODES = listOf("off", "auto", "always")

/** A saved native-rate choice as the engine takes it: anything unknown (a damaged file) is "auto". */
fun nativeRateMode(saved: String): String = saved.takeIf { it in NATIVE_RATE_MODES } ?: "auto"

/**
 * The native-rate setting ("Track's own rate on the built-in DAC") is for what Android plays
 * itself to a DAC in the phone or player, or wired to it (the headphone jack, a dock): the hi-fi
 * players' firmwares pass such a stream through: the speaker and headphones ("BuiltIn"), a line
 * out or a dock ("Other(5)", …), the outputs the engine tries it on. Not a network player, not
 * USB (our driver does better there), not Bluetooth or HDMI (they resample anyway). No output
 * known: nothing to say. Device.transport is the engine's Transport by name.
 */
fun offersNativeRate(device: Device?): Boolean =
    device != null && !device.network && (device.transport == "BuiltIn" || device.transport.startsWith("Other"))

/**
 * What Bit-perfect mode does on an output, or why it can't be had there. [Usb]: our own driver
 * ("Bit-perfect for USB DACs") with no processing. [Wired]: the headphone jack, a line out or a
 * dock, which Android plays itself: no processing and the file's own rate, for a hi-fi player's
 * firmware to pass to its DAC. [Network]: no processing (the player at the other end does the
 * rest). The others can't: the [Speaker] (a phone's runs at its mixer's rate whatever plays),
 * [Bluetooth] (re-encoded on the way), [Hdmi] (the sink's own rate), [None] (no output, or one
 * the app doesn't know).
 */
enum class BitPerfectOffer { Usb, Wired, Network, Speaker, Bluetooth, Hdmi, None;
    val possible: Boolean get() = this == Usb || this == Wired || this == Network
}

/** [BitPerfectOffer] for [device]. Android's built-in outputs are named "Speaker" and
 *  "Headphones" by the engine (android_out.rs `classify`); a line out or a dock is "Other(n)". */
fun bitPerfectOffer(device: Device?): BitPerfectOffer = when {
    device == null -> BitPerfectOffer.None
    device.network -> BitPerfectOffer.Network
    device.transport == "Usb" -> BitPerfectOffer.Usb
    device.transport == "Bluetooth" -> BitPerfectOffer.Bluetooth
    device.transport == "Hdmi" -> BitPerfectOffer.Hdmi
    device.transport == "BuiltIn" && device.name.trim() == "Speaker" -> BitPerfectOffer.Speaker
    device.transport == "BuiltIn" || device.transport.startsWith("Other") -> BitPerfectOffer.Wired
    else -> BitPerfectOffer.None
}

/** Android before 14 can't say at what rate an output runs: turning Bit-perfect mode on for a
 *  wired output there asks first whether this is a hi-fi player (an ordinary phone resamples). */
const val HARDWARE_RATE_SDK = 34

fun asksBeforeBitPerfect(offer: BitPerfectOffer, sdk: Int): Boolean = offer == BitPerfectOffer.Wired && sdk < HARDWARE_RATE_SDK

/** The outputs on this phone, and the network players, in the list's order. */
fun splitOutputs(devices: List<Device>): Pair<List<Device>, List<Device>> = devices.partition { !it.network }

// ---- what the engine answers for the sheet -----------------------------------------------------

/** How much of the library has its loudness measured (api.ts `LoudnessStatus`). */
@Serializable
data class LoudnessStatus(
    val analysed: Int = 0,
    val tracks: Int = 0,
    /** [done, total] while the background analysis runs. */
    val running: List<Int>? = null,
    /** Measured files whose tags could take the result and don't hold it yet. */
    val untagged: Int = 0,
    /** [done, total] while the tags are being written. */
    val tagging: List<Int>? = null,
    /** [written, failed] of the last run of this session, once it has finished. */
    val tagged: List<Int>? = null,
)

/** How often the measurement is asked about while the sheet is open: often while something runs. */
fun loudnessPollMs(s: LoudnessStatus?): Long = if (s?.running != null || s?.tagging != null) 700L else 4000L

/** What `update_check` answers. */
@Serializable
data class UpdateInfo(val version: String, val notes: String? = null, val date: String? = null)

@Serializable
data class UpdateCheck(val enabled: Boolean, val current: String, val update: UpdateInfo? = null)
