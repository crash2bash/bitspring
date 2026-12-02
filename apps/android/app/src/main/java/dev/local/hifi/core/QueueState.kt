package dev.local.hifi.core

/**
 * The play queue as the web UI keeps it (+page.svelte's `queue`, `index`, `straight`,
 * `nextPlace`): the paths in the order they play, the entry playing (-1: none), and each
 * entry's place in the order the tracks were added in, which shuffle comes back to.
 * Immutable: each change is a new state, which the player shows and mirrors to the engine.
 */
data class QueueState(
    val paths: List<String> = emptyList(),
    val index: Int = -1,
    val straight: List<Int> = emptyList(),
    val nextPlace: Int = 0,
) {
    /** Add to the end of the queue — of a shuffled one too: what was just added plays last. */
    fun append(more: List<String>): QueueState =
        copy(paths = paths + more, straight = straight + (nextPlace until nextPlace + more.size), nextPlace = nextPlace + more.size)

    /** The queue is [list] now, in this order (the entry playing is left as it was). */
    fun replace(list: List<String>): QueueState = copy(paths = list.toList(), straight = list.indices.toList(), nextPlace = list.size)

    /** Put the queue in [order] (indices into the present one); the playing track stays the playing track. */
    fun reorder(order: List<Int>): QueueState = copy(
        paths = order.map { paths[it] },
        straight = order.map { straight[it] },
        index = if (index >= 0) order.indexOf(index) else index,
    )

    /**
     * Entry [i] taken out. [Removed.current]: it was the one playing, which then stops (the
     * queue plays nothing: index -1).
     */
    fun removeAt(i: Int): Removed {
        val rest = copy(paths = paths.filterIndexed { k, _ -> k != i }, straight = straight.filterIndexed { k, _ -> k != i })
        return when {
            i < index -> Removed(rest.copy(index = index - 1), current = false)
            i == index -> Removed(rest.copy(index = -1), current = true)
            else -> Removed(rest, current = false)
        }
    }

    data class Removed(val queue: QueueState, val current: Boolean)
}
