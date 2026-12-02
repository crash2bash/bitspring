package dev.local.hifi

import dev.local.hifi.i18n.matchLocale
import dev.local.hifi.i18n.pickLocale
import dev.local.hifi.i18n.resolveLocale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The same matching as i18n.svelte.ts's matchLocale. */
class LocalesTest {
    @Test
    fun matchesLikeTheDesktop() {
        assertEquals("pt-br", matchLocale("pt-PT")?.code)
        assertEquals("zh-hant", matchLocale("zh-TW")?.code)
        assertEquals("zh-hant", matchLocale("zh-Hant-HK")?.code)
        assertEquals("zh-hans", matchLocale("zh-CN")?.code)
        assertEquals("nb", matchLocale("no")?.code)
        assertEquals("nb", matchLocale("nn-NO")?.code)
        assertEquals("ru", matchLocale("ru_RU")?.code)
        assertNull(matchLocale("sr-Latn"))
    }

    @Test
    fun firstKnownSystemLanguageWins() {
        assertEquals("de", pickLocale(listOf("sr-Latn", "de-AT", "fr")).code)
        assertEquals("en", pickLocale(listOf("sr-Latn")).code)
        assertEquals("ar", resolveLocale("auto", listOf("ar-EG")).code)
        assertEquals("ja", resolveLocale("ja", listOf("ar-EG")).code)
        assertEquals("en", resolveLocale("xx", listOf("ar-EG")).code)
    }
}
