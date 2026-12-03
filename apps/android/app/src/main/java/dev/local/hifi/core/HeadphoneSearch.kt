package dev.local.hifi.core

import java.text.Collator
import java.text.Normalizer

// The headphone picker's search (HeadphonePicker.svelte): models with their measurements, the
// best measurement first, and the matches for what is typed, best first. Pure.

/** One measurement of a model: from the downloaded catalog ([index]), or built in. */
data class Measure(val source: String, val rig: String? = null, val index: Int? = null)

data class HeadphoneModel(
    val name: String,
    /** Lower case, accents dropped, punctuation as spaces: "sennheiser hd 600". */
    val key: String,
    /** The same without spaces, so "hd600" finds "HD 600". */
    val compact: String,
    val popular: Boolean,
    val measures: List<Measure>,
)

/** Whose measurements to suggest first: the most careful rigs, then the biggest databases. */
val PREFER = listOf("oratory1990", "crinacle", "Rtings", "Innerfidelity", "Headphone.com Legacy", "HypetheSonics", "Super Review", "Kuulokenurkka")

/** How many matches are listed at most. */
const val HP_LIMIT = 60

private fun rank(m: Measure): Int = PREFER.indexOf(m.source).let { if (it < 0) PREFER.size else it }

private val MARKS = Regex("[̀-ͯ]")
private val NOT_WORD = Regex("[^\\p{L}\\p{N}]+")
private val WORDISH = Regex("^[\\p{L}\\p{N}]+$")

fun fold(s: String): String = Normalizer.normalize(s.lowercase(), Normalizer.Form.NFKD).replace(MARKS, "")
fun words(s: String): List<String> = fold(s).split(NOT_WORD).filter { it.isNotEmpty() }

fun headphoneModel(name: String, popular: Boolean, measures: List<Measure>): HeadphoneModel {
    val key = words(name).joinToString(" ")
    return HeadphoneModel(name, key, key.replace(" ", ""), popular, measures.sortedBy(::rank))
}

/** The built-in profiles as models (what the picker lists before the catalog is in). */
fun builtInModels(built: List<HeadphoneProfile>): List<HeadphoneModel> = built.map { headphoneModel(it.name, true, listOf(Measure(it.source))) }

/** The whole catalog as models, a model's measurements together; built-in models stay even if
 *  the catalog has dropped one. */
fun catalogModels(all: List<CatalogEntry>, previous: List<HeadphoneModel>, popularNames: Set<String>): List<HeadphoneModel> {
    val byName = LinkedHashMap<String, MutableList<Measure>>()
    all.forEachIndexed { index, e -> byName.getOrPut(e.name) { mutableListOf() }.add(Measure(e.source, e.rig, index)) }
    for (m in previous) if (m.popular && m.name !in byName) byName[m.name] = m.measures.toMutableList()
    return byName.map { (name, measures) -> headphoneModel(name, name in popularNames, measures) }
}

/** Models matching [query], best first: every word typed must be in the name. Nothing typed:
 *  the popular ones by name. */
fun matchModels(models: List<HeadphoneModel>, query: String, collator: Collator = Collator.getInstance()): List<HeadphoneModel> {
    val q = words(query)
    if (q.isEmpty()) return models.filter { it.popular }.sortedWith { a, b -> collator.compare(a.name, b.name) }
    val joined = q.joinToString("")
    val scored = ArrayList<Pair<Int, HeadphoneModel>>()
    for (m in models) {
        if (!q.all { m.compact.contains(it) }) continue
        // Starts with what was typed; a word starts with it; anywhere.
        val score = if (m.compact.startsWith(joined)) 0 else if ((" " + m.key).contains(" " + q[0])) 1 else 2
        scored.add((score * 2 + if (m.popular) 0 else 1) to m)
    }
    return scored.sortedWith { a, b ->
        (a.first - b.first).takeIf { it != 0 } ?: (a.second.name.length - b.second.name.length).takeIf { it != 0 } ?: collator.compare(a.second.name, b.second.name)
    }.map { it.second }
}

/** The name in pieces, each marked when it matches a typed word ("hd600" marks "HD 600"). */
fun matchPieces(name: String, query: String): List<Pair<String, Boolean>> {
    val q = words(query)
    if (q.isEmpty()) return listOf(name to false)
    // Letters and digits only, each remembering where it is in the name.
    val compact = StringBuilder()
    val at = ArrayList<Int>()
    for (i in name.indices) {
        val c = fold(name[i].toString())
        if (WORDISH.matches(c)) {
            compact.append(c)
            repeat(c.length) { at.add(i) }
        }
    }
    val hit = BooleanArray(name.length)
    for (w in q) {
        var i = compact.indexOf(w)
        while (i >= 0) {
            for (k in i until i + w.length) hit[at[k]] = true
            i = compact.indexOf(w, i + w.length)
        }
    }
    // The spaces inside a marked run belong to it.
    for (i in 1 until name.length - 1) if (!hit[i] && hit[i - 1] && hit[i + 1]) hit[i] = true
    val out = ArrayList<Pair<String, Boolean>>()
    for (i in name.indices) {
        val last = out.lastOrNull()
        if (last != null && last.second == hit[i]) out[out.size - 1] = (last.first + name[i]) to hit[i]
        else out.add(name[i].toString() to hit[i])
    }
    return out
}
