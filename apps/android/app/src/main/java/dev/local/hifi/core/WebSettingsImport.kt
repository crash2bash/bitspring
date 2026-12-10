package dev.local.hifi.core

import dev.local.hifi.i18n.LOCALES
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull

/**
 * The settings the web UI of the versions before this one (0.26.1 and older, the same package)
 * kept in the WebView's localStorage, turned into [UiSettings] values, once, at the first start
 * of this app (see `WebStorageReader` for how they are read).
 *
 * The keys are the same on both sides. The web page stored each value as JSON text (its
 * `save()`), except `language`, which it stored as it is. A value of the wrong type is skipped,
 * as the web page's own loaders fell back to the default for it; it never stops the rest.
 */
object WebSettingsImport {
    /**
     * The look of someone who never picked one in the web app: its default was glass, this app's
     * is Material (the owner's decision for new users). Null: this app's own default applies to
     * them too. One place to change if upgraders are to keep the glass they had.
     */
    val LOOK_FOR_UPGRADERS_WHO_NEVER_CHOSE: String? = null

    /**
     * "Smooth pause and seek" for someone who never switched it in the web app, where it was on
     * by default; this app has it off by default. Null: this app's default applies to them too.
     */
    val FADES_FOR_UPGRADERS_WHO_NEVER_CHOSE: Boolean? = null

    /** Processing settings of a version before per-output processing, kept until the device
     *  list says which output they are for (PlayerState.refreshDevices adopts them). */
    const val LEGACY_DSP_KEY = "legacyDsp"

    private enum class Kind { Bool, Text, Number, TextList }

    /** Every key taken over, with the type its value must have. */
    private val KEYS: Map<String, Kind> = mapOf(
        "device" to Kind.Text,
        "exclusive" to Kind.Bool,
        "dopDevices" to Kind.TextList,
        "fades" to Kind.Bool,
        "crossfade" to Kind.Number,
        "shuffle" to Kind.Bool,
        "repeat" to Kind.Text,
        "screen" to Kind.Text,
        "lyrics" to Kind.Bool,
        "npFace" to Kind.Text,
        "eqHintDismissed" to Kind.TextList,
        "lib.view" to Kind.Text,
        "lib.albumSort" to Kind.Text,
        "lib.trackSort" to Kind.Text,
        "lib.trackAsc" to Kind.Bool,
        "lib.folderSort" to Kind.Text,
        "net.sort" to Kind.Text,
        "lib.hiResOnly" to Kind.Bool,
        "lib.favOnly" to Kind.Bool,
        "ratings" to Kind.Bool,
        "lyricsOnline" to Kind.Bool,
        "stream.service" to Kind.Text,
        "stream.tab" to Kind.Text,
    )

    /** [local]: localStorage as it was (key → the stored text). The answer: the settings to start with. */
    fun map(local: Map<String, String>): Map<String, JsonElement> {
        val out = LinkedHashMap<String, JsonElement>()
        for ((key, kind) in KEYS) {
            val v = local[key]?.let(::parse) ?: continue
            checked(v, kind)?.let { out[key] = it }
        }
        // Stored as typed, not as JSON (i18n.svelte.ts); "auto" is the same as none.
        local["language"]?.let(::language)?.let { out["language"] = JsonPrimitive(it) }
        val look = local["look"]?.let(::parse)?.let { checked(it, Kind.Text) } as? JsonPrimitive
        when (look?.content) {
            "glass" -> out["look"] = JsonPrimitive("glass")
            "classic" -> out["look"] = JsonPrimitive("material")
            // Never picked (or unreadable, which the web page took as never picked).
            else -> LOOK_FOR_UPGRADERS_WHO_NEVER_CHOSE?.let { out["look"] = JsonPrimitive(it) }
        }
        if ("fades" !in out) FADES_FOR_UPGRADERS_WHO_NEVER_CHOSE?.let { out["fades"] = JsonPrimitive(it) }
        dspByDevice(local["dspByDevice"])?.let { out["dspByDevice"] = it }
        legacy(local, out)
        return out
    }

    private fun parse(text: String): JsonElement? = runCatching { PlayerApi.json.parseToJsonElement(text) }.getOrNull()

    private fun checked(v: JsonElement, kind: Kind): JsonElement? = when (kind) {
        Kind.Bool -> (v as? JsonPrimitive)?.takeIf { !it.isString && it.booleanOrNull != null }
        Kind.Text -> (v as? JsonPrimitive)?.takeIf { it.isString }
        Kind.Number -> (v as? JsonPrimitive)?.takeIf { p -> !p.isString && p.doubleOrNull?.let { it.isFinite() && it >= 0 } == true }
        // Anything but text in the list is left out, as the web's loaders do.
        Kind.TextList -> (v as? JsonArray)?.let { a -> JsonArray(a.filter { it is JsonPrimitive && it.isString }) }
    }

    private fun language(raw: String): String? {
        // (An older save may have gone through JSON.stringify: take "\"de\"" as de.)
        val code = (parse(raw) as? JsonPrimitive)?.takeIf { it.isString }?.content ?: raw
        return code.takeIf { c -> LOCALES.any { it.code == c } }
    }

    /** Each output's processing; an entry this app can't read is left out, not the lot. */
    private fun dspByDevice(text: String?): JsonObject? {
        val o = text?.let(::parse) as? JsonObject ?: return null
        return JsonObject(o.filterValues { e -> runCatching { PlayerApi.json.decodeFromJsonElement(DspEntry.serializer(), e) }.isSuccess })
    }

    /**
     * `dsp`: the one set of processing settings of the versions before per-output processing, as
     * +page.svelte takes it over: only when there is no `dspByDevice` at all, only when it isn't
     * the defaults, given to the output picked then unless that is an Android uid (which says
     * nothing after a replug: then it waits for the device list, under [LEGACY_DSP_KEY]). Its
     * `eqPath`, the single AutoEQ file of the versions before those, stays under `dsp` for the
     * player's EQ start-up (PlayerState.loadEq), which imports it once; nothing else of it stays.
     */
    private fun legacy(local: Map<String, String>, out: MutableMap<String, JsonElement>) {
        val dsp = local["dsp"]?.let(::parse) as? JsonObject ?: return
        (dsp["eqPath"] as? JsonPrimitive)?.takeIf { it.isString }?.let { out["dsp"] = JsonObject(mapOf("eqPath" to it)) }
        if (local["dspByDevice"] != null) return
        val settings = runCatching {
            PlayerApi.json.decodeFromJsonElement(DspSettings.serializer(), JsonObject(dsp - "eqPath"))
        }.getOrNull() ?: return
        if (settings == DSP_DEFAULTS) return
        val asJson = PlayerApi.json.encodeToJsonElement(DspSettings.serializer(), settings)
        val device = (out["device"] as? JsonPrimitive)?.content.orEmpty()
        if (device.isNotEmpty() && !device.startsWith("android:")) {
            out["dspByDevice"] = JsonObject(mapOf(device to JsonObject(mapOf("name" to JsonPrimitive(device), "settings" to asJson))))
        } else {
            out[LEGACY_DSP_KEY] = asJson
        }
    }
}

/**
 * When the first start takes the web UI's settings over, and what a failed read leaves behind.
 * "Failed" is a read that didn't answer (a WebView that hung past the time-box, crashed or isn't
 * there at the moment); a profile that answers with nothing stored is a read, not a failure.
 *
 * A failed read writes no `ui-settings.json` of its own and counts the try in a small file beside
 * it ([COUNTER_FILE]); while that file is there the import is still owed, even if the app has
 * written settings meanwhile (it runs on its defaults then, and saves what changes). The next
 * start tries again; after [TRIES] failed starts the app gives up and goes on with what it has.
 */
object WebImportTries {
    /** Beside `ui-settings.json`: how many starts have failed to read the old settings. */
    const val COUNTER_FILE = "ui-settings.import-tries"

    /** Starts that try before the app stops asking. */
    const val TRIES = 3

    /** Whether this start reads the web profile: no settings yet, or an import still owed. */
    fun needed(settingsExist: Boolean, owed: Boolean): Boolean = !settingsExist || owed

    /** A read failed after [failedBefore] earlier failures: the count to keep, or null when
     *  that was the last try (the settings are written as they are and the counter goes). */
    fun afterFailure(failedBefore: Int): Int? = (failedBefore.coerceAtLeast(0) + 1).takeIf { it < TRIES }

    /** The settings after a read that worked: what the app saved while the import was owed,
     *  with the old settings over it (they are the user's own choices; the app ran on defaults). */
    fun merge(saved: Map<String, JsonElement>, imported: Map<String, JsonElement>): Map<String, JsonElement> = saved + imported

    /** The counter file's text as a count (unreadable counts as one failure: it was written
     *  after one). */
    fun count(text: String?): Int = text?.trim()?.toIntOrNull() ?: 1
}
