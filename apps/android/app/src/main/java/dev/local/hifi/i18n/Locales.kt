package dev.local.hifi.i18n

/**
 * A UI language. Mirrors `Locale` in apps/desktop/src/lib/i18n.svelte.ts.
 *
 * @param code dictionary file name (assets/locales/<code>.json) and the value kept for a manual choice
 * @param tag BCP 47 tag for plural rules and collation
 * @param name the language's name in itself, for the picker
 * @param numbers locale for number formatting (Arabic keeps Western digits, as spec sheets do)
 */
data class UiLocale(
    val code: String,
    val tag: String,
    val name: String,
    val rtl: Boolean = false,
    val numbers: String = tag,
)

/** The same 24 languages as the website and the desktop app, in the same order. */
val LOCALES: List<UiLocale> = listOf(
    UiLocale("en", "en", "English"),
    UiLocale("de", "de", "Deutsch"),
    UiLocale("fr", "fr", "Français"),
    UiLocale("es", "es", "Español"),
    UiLocale("it", "it", "Italiano"),
    UiLocale("pt-br", "pt-BR", "Português"),
    UiLocale("nl", "nl", "Nederlands"),
    UiLocale("sv", "sv", "Svenska"),
    UiLocale("da", "da", "Dansk"),
    UiLocale("nb", "nb", "Norsk"),
    UiLocale("fi", "fi", "Suomi"),
    UiLocale("pl", "pl", "Polski"),
    UiLocale("cs", "cs", "Čeština"),
    UiLocale("hu", "hu", "Magyar"),
    UiLocale("ro", "ro", "Română"),
    UiLocale("el", "el", "Ελληνικά"),
    UiLocale("tr", "tr", "Türkçe"),
    UiLocale("uk", "uk", "Українська"),
    UiLocale("ru", "ru", "Русский"),
    UiLocale("ar", "ar", "العربية", rtl = true, numbers = "ar-u-nu-latn"),
    UiLocale("zh-hans", "zh-Hans", "简体中文"),
    UiLocale("zh-hant", "zh-Hant", "繁體中文"),
    UiLocale("ja", "ja", "日本語"),
    UiLocale("ko", "ko", "한국어"),
)

val ENGLISH: UiLocale = LOCALES.first()

/** Best locale for an OS language tag such as "pt-PT", "zh-TW", "no" or "sr-Latn" (as matchLocale does). */
fun matchLocale(tag: String): UiLocale? {
    val parts = tag.lowercase().replace('_', '-').split('-')
    val lang = parts.first()
    val rest = parts.drop(1)
    if (lang == "zh") {
        val traditional = rest.any { it == "hant" || it == "tw" || it == "hk" || it == "mo" }
        return LOCALES.find { it.code == if (traditional) "zh-hant" else "zh-hans" }
    }
    if (lang == "no" || lang == "nn" || lang == "nb") return LOCALES.find { it.code == "nb" }
    return LOCALES.find { it.tag.lowercase().split('-').first() == lang }
}

/** The first of the system's languages that we have, else English. */
fun pickLocale(tags: List<String>): UiLocale = tags.firstNotNullOfOrNull { matchLocale(it) } ?: ENGLISH

/** "auto" (follow the system) or a locale code. */
fun resolveLocale(pref: String, systemTags: List<String>): UiLocale =
    if (pref == "auto") pickLocale(systemTags) else LOCALES.find { it.code == pref } ?: ENGLISH
