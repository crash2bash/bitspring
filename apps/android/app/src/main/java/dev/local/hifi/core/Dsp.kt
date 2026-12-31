package dev.local.hifi.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

/**
 * An output's sound processing, as api.ts's `DspSettings` and as the web UI keeps it under
 * `dspByDevice`. The defaults are [DSP_DEFAULTS]: what an output starts with, nothing that
 * changes the signal (the two headroom switches act only on lossy files, or while other
 * processing runs). The backend has the same. A key missing from a stored entry takes its
 * default, as `{ ...DSP_DEFAULTS, ...e.settings }` does.
 */
@Serializable
data class DspSettings(
    /** Upsample to at most this rate (kHz); null: off. */
    val upsampleKhz: Double? = null,
    /** "linear" | "minimum" | "apodizing"; null: the engine's own. */
    val upsampleFilter: String? = null,
    /** 65536 | 1048576 */
    val upsampleTaps: Int = 65536,
    /** "light" | "medium" | "strong" */
    val crossfeed: String? = null,
    /** An impulse response file. */
    val convolution: String? = null,
    val headroom: Boolean = true,
    val restoreHighs: Boolean = false,
    /** "track" | "album" */
    val level: String? = null,
    val peakHeadroom: Boolean = true,
    /** 64 | 128 | 256 */
    val dsdOut: Int? = null,
    /** 5 | 7 */
    val dsdOrder: Int = 7,
)

/** What an output starts with. */
val DSP_DEFAULTS = DspSettings()

/** An output's processing, by settings key, with the output's name as last seen (to offer the
 *  settings of an output that isn't connected now). */
@Serializable
data class DspEntry(val name: String, val settings: DspSettings)

@Serializable
data class IrInfo(val name: String, val channels: Int, val rate: Int, val seconds: Double)

@Serializable
data class DspResult(val signal: Signal? = null, val convolution: IrInfo? = null)

/** The filter an automatic step left on, until the user picks one: the panel says why it changed. */
data class FilterStepped(val filter: String?, val taps: Int?)

/** The same for the DSD output: what the step left on, and whether it lowered the rate, took
 *  the lighter modulator or turned the output off ("rate" | "order" | "off"). */
data class DsdStepped(val dsdOut: Int?, val order: Int?, val kind: String)

/** An output's own volume (api.ts `OutputVolume`): 0…100; "device" | "software" | "fixed" (it
 *  can't be moved: DSD as DoP on a DAC with no volume of its own, or [PlayerState.fixedVolume]). */
@Serializable
data class OutputVolume(val level: Int, val kind: String)

/**
 * The stored `dspByDevice` (settings key → its output's processing), read entry by entry: an
 * entry this version can't read (damaged, or from a newer version) is left out, not the lot,
 * so one bad entry doesn't cost every other output its settings. Anything but an object: none.
 */
fun decodeDspByDevice(stored: JsonElement?): Map<String, DspEntry> {
    val o = stored as? JsonObject ?: return emptyMap()
    val out = LinkedHashMap<String, DspEntry>()
    for ((key, e) in o) {
        runCatching { PlayerApi.json.decodeFromJsonElement(DspEntry.serializer(), e) }.getOrNull()?.let { out[key] = it }
    }
    return out
}
