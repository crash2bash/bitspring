package dev.local.hifi.core

import kotlin.random.Random

// The order a shuffled queue plays in, and the way back to the order it was added in
// (apps/desktop/src/lib/playOrder.ts).
//
// Shuffling reorders the queue itself, once: what the queue shows is what plays, and the
// track after the current one is known ahead (the backend opens it early to join it on
// without a gap). Each entry remembers its place in the straight order, so switching
// shuffle off puts the queue back — also after tracks were added or removed meanwhile.

/** What happens at the end of a track: the queue stops after its last one ("off"), starts over ("all"), or the track plays again ("one"). */
val REPEATS = listOf("off", "all", "one")

/** The repeat mode the key switches to next. */
fun nextRepeat(r: String): String = when (r) {
    "off" -> "all"
    "all" -> "one"
    else -> "off"
}

/**
 * A random order for [length] entries, as indices into the present order. Entry [first]
 * (the one playing, or the one asked for) leads it; pass -1 to shuffle them all.
 */
fun shuffledOrder(length: Int, first: Int, random: Random = Random.Default): List<Int> {
    val order = (0 until length).filter { it != first }.toMutableList()
    // Fisher–Yates: every order is equally likely.
    for (i in order.size - 1 downTo 1) {
        val j = random.nextInt(i + 1)
        order[i] = order[j].also { order[j] = order[i] }
    }
    if (first in 0 until length) order.add(0, first)
    return order
}

/** The order that puts entries back by their [places] in the straight order (indices into the present order). */
fun straightOrder(places: List<Int>): List<Int> = places.indices.sortedBy { places[it] }
