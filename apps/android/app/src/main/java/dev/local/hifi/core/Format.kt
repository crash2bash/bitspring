package dev.local.hifi.core

import dev.local.hifi.i18n.Strings
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.roundToInt

// Wording helpers shared by the screens: the Kotlin side of api.ts's khz(), clock(), deviceLabel()…

fun Strings.khz(hz: Int): String = num(hz / 1000.0)

fun Strings.khz(hz: Double): String = num(hz / 1000.0)

/** "4:11" */
fun clock(secs: Double): String {
    val s = max(0, floor(secs).toInt())
    return "${s / 60}:${(s % 60).toString().padStart(2, '0')}"
}

/** The file a path reads: a CUE track's path names its album's image file and its part of it. */
fun filePath(p: String): String = if ('#' !in p) p else p.replace(CUE_PART, "").replace(SACD_PART, "")

private val CUE_PART = Regex("#cue:\\d+-\\d*$")
private val SACD_PART = Regex("#sacd:\\d+$")

/**
 * The archives [p] may be a track of, outermost first: a track inside a zip or rar is listed as
 * a file in a folder of the archive's name ("/Music/Album.zip/CD 1/01.flac"), which a folder
 * with such a name looks like too. Whether one is there, as a file, says which it is.
 */
fun archivesOf(p: String): List<String> = ARCHIVE_STEP.findAll(filePath(p)).map { p.substring(0, it.range.last) }.toList()

private val ARCHIVE_STEP = Regex("\\.(zip|rar)[/\\\\]", RegexOption.IGNORE_CASE)

/** "FLAC" from a path. */
fun formatOf(path: String): String? = filePath(path).substringAfterLast('.', "").uppercase().ifEmpty { null }

/** "DSD64", "DSD256" from a 1-bit rate (Hz). */
fun dsdName(rate: Int): String {
    val base = if (rate % 44100 == 0) 44100 else 48000
    return "DSD${(rate.toDouble() / base).roundToInt()}"
}

private val DEVICE_KEYS = mapOf("Speaker" to "dev.speaker", "Headphones" to "dev.headphones", "Dock" to "dev.dock", "Audio output" to "dev.output")

/** A device name as shown: the built-in outputs the phone backends name themselves are translated. */
fun Strings.deviceLabel(name: String): String = DEVICE_KEYS[name.trim()]?.let { t(it) } ?: name

private val TRANSPORT_NAMES = mapOf(
    "Usb" to "USB", "Bluetooth" to "Bluetooth", "Hdmi" to "HDMI", "DisplayPort" to "DisplayPort",
    "Thunderbolt" to "Thunderbolt", "AirPlay" to "AirPlay",
)
private val TRANSPORT_KEYS = setOf("BuiltIn", "Aggregate", "Virtual", "Network")

fun Strings.transportLabel(transport: String): String =
    TRANSPORT_NAMES[transport] ?: if (transport in TRANSPORT_KEYS) t("transport.$transport") else transport

fun Strings.layoutName(layout: String): String = when {
    layout == "Stereo" -> t("layout.stereo")
    layout == "Mono" -> t("layout.mono")
    else -> Regex("^(\\d+) ch$").find(layout)?.let { tn("layout.channels", it.groupValues[1].toInt()) } ?: layout
}

/** [native]: native DSD was asked for, so a reason shared with DoP is worded for native. */
fun Strings.dsdNoteText(n: DsdNote, native: Boolean = false): String = when {
    native && n.kind == "exclusive" -> t("dsd.nativeExclusive")
    native && n.kind == "channels" -> t("dsd.nativeChannels", "n" to num(n.channels ?: 0))
    else -> dsdNoteKindText(n)
}

private fun Strings.dsdNoteKindText(n: DsdNote): String = when (n.kind) {
    "rate" -> t("dsd.rate", "device" to deviceLabel(n.device.orEmpty()), "rate" to num(n.khz ?: 0.0), "dsd" to n.dsd)
    "channels" -> t("dsd.channels", "n" to num(n.channels ?: 0))
    "nativeRate" -> t("dsd.nativeRate", "device" to deviceLabel(n.device.orEmpty()), "dsd" to n.dsd)
    "nativeRefused" -> t(if (n.remembered == true) "dsd.nativeRefusedKept" else "dsd.nativeRefused", "device" to deviceLabel(n.device.orEmpty()), "dsd" to n.dsd)
    else -> t("dsd.${n.kind}")
}

fun Strings.dsdOutNoteText(n: DsdOutNote): String = when (n.kind) {
    "rate", "refused" -> t("dsdOutNote.${n.kind}", "device" to deviceLabel(n.device.orEmpty()), "rate" to num(n.khz ?: 0.0), "dsd" to n.dsd)
    "nativeRate", "nativeRefused" -> t("dsdOutNote.${n.kind}", "device" to deviceLabel(n.device.orEmpty()), "dsd" to n.dsd)
    else -> t("dsdOutNote.${n.kind}")
}

/** The system mixer that shared mode goes through. */
fun Strings.osMixer(): String = t("mixer.android")

/** An engine error in the UI language (api.ts's errorText). */
fun Strings.errorText(e: EngineError): String = when (e.code) {
    "other" -> e.message.orEmpty()
    "rateRefused" -> t("error.rateRefused", "rate" to num(e.khz ?: 0.0))
    "rateStuck" -> t("error.rateStuck", "rate" to num(e.khz ?: 0.0), "current" to num(e.current ?: 0.0))
    "resample", "abxFilterRate" -> t("error.${e.code}", "from" to e.from?.toLong(), "to" to e.to?.toLong())
    "dopRefused" -> t("error.dopRefused", "device" to deviceLabel(e.device.orEmpty()), "dsd" to e.dsd, "rate" to num(e.khz ?: 0.0))
    "otherFormat" -> t("error.otherFormat", "device" to deviceLabel(e.device.orEmpty()), "rate" to num(e.khz ?: 0.0))
    "noRates" -> t("error.noRates", "device" to deviceLabel(e.device.orEmpty()))
    "openFailed" -> t("error.openFailed", "device" to deviceLabel(e.device.orEmpty()), "detail" to e.detail)
    "copyFailed" -> t("error.copyFailed", "name" to e.name, "detail" to e.detail)
    "rendererUnreachable", "rendererSilent" -> t("error.${e.code}", "device" to e.device)
    "rendererRefused" -> t("error.rendererRefused", "device" to e.device, "detail" to e.detail)
    "irChannels" -> t("error.irChannels", "channels" to num(e.channels ?: 0))
    "irTooLong" -> t("error.irTooLong", "seconds" to num(e.seconds ?: 0.0))
    "serviceUnreachable" -> t("error.serviceUnreachable", "service" to e.service, "detail" to e.detail)
    "networkLogin" -> t("error.networkLogin", "server" to e.server)
    "networkUnreachable" -> t("error.networkUnreachable", "server" to e.server, "detail" to e.detail)
    else -> t("error.${e.code}", "detail" to e.detail, "service" to e.service)
}

/** A file's name without its folder and extension. */
fun fileName(p: String): String = filePath(p).substringAfterLast('/').substringAfterLast('\\').let { n ->
    n.lastIndexOf('.').takeIf { it > 0 }?.let { n.substring(0, it) } ?: n
}

/** File name without a leading track number ("01 So What" → "So What"). */
fun trackName(p: String): String {
    val name = fileName(p)
    return name.replace(Regex("^\\d{1,3}(?:[\\s._-]+|$)"), "").ifEmpty { name }
}

/** "24/96", "16/44,1": the shorthand audiophiles read formats in. DSD (1 bit): "DSD64". */
fun Strings.resolution(bits: Int?, rate: Int): String = if (bits == 1) dsdName(rate) else "${bits ?: "?"}/${khz(rate)}"

/** "1 h 12 min", "43 min". */
fun Strings.longDuration(secs: Double): String {
    val m = Math.round(secs / 60).toInt()
    return if (m >= 60) t("dur.hm", "h" to num(m / 60), "m" to num(m % 60)) else t("dur.m", "m" to num(m))
}

/** The library's name for music without an artist tag (set by the engine). */
const val UNKNOWN_ARTIST = "Unknown artist"

/** An artist name as shown: the untagged placeholder in the UI language. */
fun Strings.artistLabel(name: String): String = if (name == UNKNOWN_ARTIST) t("lib.unknownArtist") else name

/** A player error in the UI language: "Couldn't play “Hurt”: …" (err.play, err.devices, err.dsp). */
fun Strings.errorLine(e: UiError): String = t(e.key, "name" to e.name, "error" to errorText(e.cause))
