package dev.local.hifi

import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.Smart
import dev.local.hifi.core.SmartRule
import dev.local.hifi.core.SmartRules
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** SmartEditor.svelte's model, and the rules' JSON as the engine (smart.rs) reads it. */
class SmartRulesTest {
    private val json = PlayerApi.json

    @Test
    fun nineteenFieldsEachWithItsConditions() {
        assertEquals(19, Smart.FIELDS.size)
        assertEquals(listOf("contains", "notContains", "is", "isNot", "startsWith"), Smart.OPS[Smart.kindOf("genre")])
        assertEquals(listOf("withinDays"), Smart.OPS[Smart.kindOf("added")])
        assertEquals(listOf("isTrue", "isFalse"), Smart.OPS[Smart.kindOf("hiRes")])
        assertEquals(Smart.Kind.Quality, Smart.kindOf("quality"))
        assertEquals(9, Smart.SORTS.size)
    }

    @Test
    fun pickingAFieldGivesAConditionAndValueThatFit() {
        val r = SmartRule("genre", "contains", "jazz")
        assertEquals(SmartRule("year", "is", "jazz"), Smart.withField(r, "year"))
        assertEquals(SmartRule("added", "withinDays", "30"), Smart.withField(r, "added"))
        assertEquals(SmartRule("added", "withinDays", "7"), Smart.withField(SmartRule("year", "is", "7"), "added"))
        assertEquals(SmartRule("hiRes", "isTrue", ""), Smart.withField(r, "hiRes"))
        assertEquals(SmartRule("quality", "is", "suspect"), Smart.withField(r, "quality"))
        // "Rating" starts as "more than 3 stars", unless it already holds a number of stars.
        assertEquals(SmartRule("rating", "greater", "3"), Smart.withField(r, "rating"))
        assertEquals(SmartRule("rating", "less", "2"), Smart.withField(SmartRule("year", "less", "2"), "rating"))
        // A text condition the new text field takes stays.
        assertEquals(SmartRule("artist", "startsWith", "jazz"), Smart.withField(SmartRule("genre", "startsWith", "jazz"), "artist"))
    }

    @Test
    fun starsOnlyWhereRatingsAreOnOrUsed() {
        assertFalse("rating" in Smart.fields(false, listOf(Smart.NEW_RULE)))
        assertTrue("rating" in Smart.fields(true, emptyList()))
        assertTrue("rating" in Smart.fields(false, listOf(SmartRule("rating", "greater", "3"))))
        assertFalse("rating" in Smart.sorts(false, "album"))
        assertTrue("rating" in Smart.sorts(false, "rating"))
    }

    @Test
    fun savingLeavesOutEmptyRulesAndKeepsTheLimitWhole() {
        val rules = listOf(SmartRule("genre", "contains", " "), SmartRule("hiRes", "isTrue", ""), SmartRule("year", "greater", "1990"))
        val saved = Smart.toSave(false, rules, "year", limited = true, limit = 24.6)
        assertEquals(listOf(rules[1], rules[2]), saved.rules)
        assertEquals(25, saved.limit)
        assertFalse(saved.matchAll)
        assertEquals(1, Smart.toSave(true, rules, "album", limited = true, limit = 0.0).limit)
        assertNull(Smart.toSave(true, rules, "album", limited = false, limit = 50.0).limit)
    }

    @Test
    fun rulesGoToTheEngineInItsWords() {
        val r = SmartRules(true, listOf(SmartRule("albumArtist", "notContains", "Various")), "favorited", null)
        val o = json.encodeToJsonElement(SmartRules.serializer(), r).jsonObject
        // (No limit: left out, the engine's default.)
        assertEquals(setOf("matchAll", "rules", "sort"), o.keys)
        assertEquals("""{"matchAll":true,"rules":[{"field":"albumArtist","op":"notContains","value":"Various"}],"sort":"favorited"}""", o.toString())
        val back = json.decodeFromString(SmartRules.serializer(), """{"matchAll":false,"rules":[{"field":"dr","op":"greater"}],"limit":50}""")
        assertEquals(SmartRules(false, listOf(SmartRule("dr", "greater", "")), "album", 50), back)
    }
}
