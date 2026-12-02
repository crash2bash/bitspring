package dev.local.hifi.core

import kotlinx.serialization.Serializable

// Smart playlists' rules (api.ts SmartRules; the engine's smart.rs) and SmartEditor.svelte's
// model of them: which conditions each field takes, what a field starts with when picked, and
// what is kept when saved. Fields, conditions and orders are the engine's names as strings.

@Serializable
data class SmartRule(val field: String, val op: String, val value: String = "")

@Serializable
data class SmartRules(
    /** Every rule must hold (else any one). */
    val matchAll: Boolean = true,
    val rules: List<SmartRule> = emptyList(),
    val sort: String = "album",
    /** At most this many tracks. */
    val limit: Int? = null,
)

object Smart {
    /** What a field's value is, which picks its conditions and its editor. */
    enum class Kind { Text, Number, Days, Flag, Quality }

    /** The fields in the editor's order (SmartEditor.svelte's FIELDS). */
    val FIELDS: List<Pair<String, Kind>> = listOf(
        "genre" to Kind.Text,
        "artist" to Kind.Text,
        "albumArtist" to Kind.Text,
        "album" to Kind.Text,
        "title" to Kind.Text,
        "year" to Kind.Number,
        "added" to Kind.Days,
        "favorite" to Kind.Flag,
        "albumFavorite" to Kind.Flag,
        "rating" to Kind.Number,
        "hiRes" to Kind.Flag,
        "lossless" to Kind.Flag,
        "format" to Kind.Text,
        "sampleRate" to Kind.Number,
        "bits" to Kind.Number,
        "duration" to Kind.Number,
        "quality" to Kind.Quality,
        "dr" to Kind.Number,
        "lra" to Kind.Number,
    )

    val OPS: Map<Kind, List<String>> = mapOf(
        Kind.Text to listOf("contains", "notContains", "is", "isNot", "startsWith"),
        Kind.Number to listOf("is", "greater", "less", "isNot"),
        Kind.Days to listOf("withinDays"),
        Kind.Flag to listOf("isTrue", "isFalse"),
        Kind.Quality to listOf("is", "isNot"),
    )

    val QUALITY = listOf("genuine", "suspect", "unclear", "unchecked")

    val SORTS = listOf("album", "artist", "title", "year", "added", "duration", "favorited", "rating", "random")

    /** A field the editor doesn't know (a newer app's) is taken as text: its value stays editable. */
    fun kindOf(field: String): Kind = FIELDS.firstOrNull { it.first == field }?.second ?: Kind.Text

    /** A new rule, and the one a new smart playlist starts with. */
    val NEW_RULE = SmartRule("genre", "contains", "")

    /** The stars are offered where the listener has them switched on, or already uses them here. */
    fun fields(ratings: Boolean, rules: List<SmartRule>): List<String> =
        FIELDS.map { it.first }.filter { it != "rating" || ratings || rules.any { r -> r.field == "rating" } }

    fun sorts(ratings: Boolean, sort: String): List<String> = SORTS.filter { it != "rating" || ratings || sort == "rating" }

    /** [r] with its field changed to [field]: a condition that field takes, and a value that fits. */
    fun withField(r: SmartRule, field: String): SmartRule {
        val k = kindOf(field)
        val ops = OPS.getValue(k)
        var op = if (r.op in ops) r.op else ops[0]
        var value = r.value
        when {
            k == Kind.Quality -> value = "suspect"
            k == Kind.Days -> value = if (Regex("^\\d+$").matches(value)) value else "30"
            k == Kind.Flag -> value = ""
            // "Rating" starts as "more than 3 stars": the list people come here for.
            field == "rating" && !Regex("^[0-5]$").matches(value) -> {
                op = "greater"
                value = "3"
            }
        }
        return SmartRule(field, op, value)
    }

    /** The rules as saved: a rule with nothing to compare with is left out (a yes/no needs none);
     *  the limit at least one, whole. */
    fun toSave(matchAll: Boolean, rules: List<SmartRule>, sort: String, limited: Boolean, limit: Double?): SmartRules = SmartRules(
        matchAll = matchAll,
        rules = rules.filter { kindOf(it.field) == Kind.Flag || it.value.isNotBlank() },
        sort = sort,
        limit = if (limited) Math.round(limit ?: 100.0).toInt().coerceAtLeast(1) else null,
    )
}
