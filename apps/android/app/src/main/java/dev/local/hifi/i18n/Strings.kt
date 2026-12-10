package dev.local.hifi.i18n

import android.content.res.AssetManager
import android.icu.text.NumberFormat
import android.icu.text.PluralRules
import android.icu.util.ULocale
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import java.util.concurrent.ConcurrentHashMap

/**
 * The translations shared by every platform: apps/desktop/src/lib/locales/<code>.json, copied
 * into the assets as they are (the copyLocales task), with this app's own on top of them
 * (assets/locales-android/<code>.json: the Network tab's words, until the shared files have
 * them). A value is a string with {named} placeholders, or an object of CLDR plural forms
 * ({ one, few, many, other, … }).
 */
class Dictionaries(private val assets: AssetManager) {
    private val loaded = ConcurrentHashMap<String, Map<String, JsonElement>>()

    fun of(code: String): Map<String, JsonElement> = loaded.getOrPut(code) {
        val shared = read("locales/$code.json")
        val own = read("$OWN/$code.json")
        if (own.isEmpty()) shared else shared + own
    }

    private fun read(asset: String): Map<String, JsonElement> = runCatching {
        assets.open(asset).bufferedReader().use { Json.parseToJsonElement(it.readText()).jsonObject }
    }.getOrDefault(emptyMap())

    companion object {
        /** The assets folder of this app's own words. */
        const val OWN = "locales-android"
    }
}

/** A UI language with its dictionary: what screens translate with (`LocalStrings.current`). */
@Immutable
class Strings(val locale: UiLocale, dictionaries: Dictionaries) {
    private val dict = dictionaries.of(locale.code)
    private val english = dictionaries.of(ENGLISH.code)
    private val plurals = PluralRules.forLocale(ULocale.forLanguageTag(locale.tag))
    private val numberLocale = ULocale.forLanguageTag(locale.numbers)
    private val listSep = (lookup("list.sep") as? JsonPrimitive)?.contentOrNull ?: ", "

    private fun lookup(key: String): JsonElement? = dict[key] ?: english[key]

    /** Translate [key], filling {placeholders}. Numbers in [params] go in as given: format them with [num]. */
    fun t(key: String, vararg params: Pair<String, Any?>): String = when (val v = lookup(key)) {
        is JsonPrimitive -> fill(v.content, params)
        is JsonObject -> fill(v.form("other") ?: v.values.firstNotNullOfOrNull { (it as? JsonPrimitive)?.contentOrNull } ?: key, params)
        else -> key
    }

    /** Translate a counted phrase: the plural form for [n], which fills {n} (formatted). */
    fun tn(key: String, n: Number, vararg params: Pair<String, Any?>): String {
        val all = arrayOf("n" to num(n), *params)
        return when (val v = lookup(key)) {
            is JsonObject -> fill(v.form(plurals.select(n.toDouble())) ?: v.form("other") ?: key, all)
            else -> t(key, *all)
        }
    }

    private fun JsonObject.form(which: String): String? = (this[which] as? JsonPrimitive)?.contentOrNull

    /** A number in the UI language's style ("44.1", "44,1"). */
    fun num(n: Number, maxFraction: Int = 1): String =
        NumberFormat.getInstance(numberLocale).apply { maximumFractionDigits = maxFraction }.format(n)

    /** List items joined the way the UI language does (", " / "、" / "، "). */
    fun list(vararg items: String?): String = items.filterNot { it.isNullOrEmpty() }.joinToString(listSep)

    /** Sentences run together: with a space, except in Chinese and Japanese, which use none. */
    fun sentences(vararg items: String?): String =
        items.filterNot { it.isNullOrEmpty() }.joinToString(if (locale.code.startsWith("zh") || locale.code == "ja") "" else " ")

    private fun fill(s: String, params: Array<out Pair<String, Any?>>): String {
        if (params.isEmpty()) return s
        val map = params.toMap()
        return PLACEHOLDER.replace(s) { m -> if (m.groupValues[1] in map) map[m.groupValues[1]].toString() else m.value }
    }

    private companion object {
        val PLACEHOLDER = Regex("""\{(\w+)\}""")
    }
}

val LocalStrings = staticCompositionLocalOf<Strings> { error("No Strings provided") }
