package dev.local.hifi.core

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

// The equalizer as api.ts types it (EqBand, EqPreset, StoredPreset, EqState, EqChanged) and as
// the engine writes it (crates/engine/src/dsp/eq.rs, apps/desktop/src-tauri/src/eq.rs).

@Serializable
enum class FilterKind {
    @SerialName("peak") Peak,
    @SerialName("lowShelf") LowShelf,
    @SerialName("highShelf") HighShelf,
    @SerialName("lowPass") LowPass,
    @SerialName("highPass") HighPass,
    @SerialName("bandPass") BandPass,
    @SerialName("notch") Notch,
    @SerialName("allPass") AllPass;

    /** Its name in the translations: `eq.kind.<id>`. */
    val id: String get() = name.replaceFirstChar { it.lowercase() }
}

@Serializable
enum class BandChannels {
    @SerialName("both") Both,
    @SerialName("left") Left,
    @SerialName("right") Right;

    /** `eq.ch.<id>` */
    val id: String get() = name.lowercase()
}

/** One band. The defaults are eqmath.ts's `newBand`. */
@Serializable
data class EqBand(
    val enabled: Boolean = true,
    val kind: FilterKind = FilterKind.Peak,
    val freq: Double = 1000.0,
    /** dB (peak and shelves). */
    val gain: Double = 0.0,
    val q: Double = 1.0,
    /** dB per octave for low/high-pass: 6 … 48. */
    val slope: Int = 12,
    val channels: BandChannels = BandChannels.Both,
)

/** A preset as the editor holds it. The defaults are eqmath.ts's `emptyPreset`. */
@Serializable
data class EqPreset(
    val name: String = "",
    val preamp: Double = 0.0,
    val autoPreamp: Boolean = true,
    /** dB; positive turns the left channel down. */
    val balance: Double = 0.0,
    val bands: List<EqBand> = emptyList(),
    /** [Hz, dB] points (GraphicEQ). */
    val curve: List<List<Double>> = emptyList(),
    /** "minimum" | "linear" */
    val phase: String = "minimum",
)

/** A preset as kept: the engine flattens the preset's fields beside its id. */
@Serializable
data class StoredPreset(
    val id: String,
    val updated: Long = 0,
    val name: String = "",
    val preamp: Double = 0.0,
    val autoPreamp: Boolean = true,
    val balance: Double = 0.0,
    val bands: List<EqBand> = emptyList(),
    val curve: List<List<Double>> = emptyList(),
    val phase: String = "minimum",
) {
    /** The preset without its id (Equalizer.svelte's `strip`). */
    fun preset(): EqPreset = EqPreset(name, preamp, autoPreamp, balance, bands, curve, phase)
}

/** An output's EQ binding (`{"mode":"off"}` or `{"mode":"preset","id":…}`). */
@Serializable
data class DeviceEq(val mode: String, val id: String? = null) {
    companion object {
        val Off = DeviceEq("off")
        fun preset(id: String) = DeviceEq("preset", id)
    }
}

/** api.ts `EqState`. */
@Serializable
data class EqState(
    val presets: List<StoredPreset> = emptyList(),
    /** The preset chosen last, on any output: what the editor shows on an output with none of its own. */
    val activeId: String? = null,
    /** Earlier versions' one switch for every output (read while [perDevice] is false). */
    val enabled: Boolean = false,
    /** The EQ belongs to each output: set by the adoption at start-up (`eq_adopt`). */
    val perDevice: Boolean = false,
    val bypass: Boolean = false,
    /** Each output's binding, by settings key. */
    val devices: Map<String, DeviceEq> = emptyMap(),
    /** The preset each output last played, by settings key. */
    val last: Map<String, String> = emptyMap(),
    val playingOn: String? = null,
    val effectiveId: String? = null,
)

/** What a change answers: the new state, and the new signal path when playback had to restart. */
@Serializable
data class EqChanged(val state: EqState, val signal: Signal? = null)

/** What an import answers: the new presets' ids besides the change (`EqChanged & { ids }`). */
@Serializable
data class EqImported(val state: EqState, val signal: Signal? = null, val ids: List<String> = emptyList()) {
    val changed: EqChanged get() = EqChanged(state, signal)
}

/** A built-in headphone profile: the model and whose measurement. */
@Serializable
data class HeadphoneProfile(val name: String, val source: String)

/** One entry of AutoEQ's catalog: the model, whose measurement, on what rig. */
@Serializable
data class CatalogEntry(val name: String, val source: String, val rig: String? = null)

/** The export formats (api.ts `EqFormat`) with the file extension and MIME type each is written with. */
enum class EqFormat(val id: String, val ext: String, val mime: String) {
    Apo("apo", "txt", "text/plain"),
    GraphicEq("graphicEq", "txt", "text/plain"),
    EasyEffects("easyEffects", "json", "application/json"),
    Csv("csv", "csv", "text/csv"),
    Hifi("hifi", "json", "application/json"),
}

/** The EQ preset that plays on the output with settings key [key] (null: EQ off there). An
 *  output without a binding plays without, except in an earlier version's state (one EQ for all). */
fun eqNameOf(state: EqState?, key: String): String? {
    if (state == null) return null
    val b = state.devices[key]
    val id = if (b != null) (if (b.mode == "preset") b.id else null) else if (!state.perDevice && state.enabled) state.activeId else null
    return state.presets.find { it.id == id }?.name
}
