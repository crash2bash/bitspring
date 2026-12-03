package dev.local.hifi

import dev.local.hifi.core.QueueState
import dev.local.hifi.core.nextRepeat
import dev.local.hifi.core.shuffledOrder
import dev.local.hifi.core.straightOrder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

/** The queue's order and shuffle, as playOrder.ts and +page.svelte's queue functions have them. */
class PlayOrderTest {
    @Test
    fun repeatCycles() {
        assertEquals("all", nextRepeat("off"))
        assertEquals("one", nextRepeat("all"))
        assertEquals("off", nextRepeat("one"))
    }

    @Test
    fun shuffleKeepsTheFirstAndEveryEntry() {
        repeat(50) { seed ->
            val order = shuffledOrder(10, 3, Random(seed))
            assertEquals(3, order.first())
            assertEquals((0 until 10).toList(), order.sorted())
        }
        assertEquals((0 until 7).toList(), shuffledOrder(7, -1, Random(1)).sorted())
        assertEquals(emptyList<Int>(), shuffledOrder(0, -1))
    }

    @Test
    fun shuffleThenStraightGivesTheAddedOrderBack() {
        var q = QueueState().replace(listOf("a", "b", "c", "d", "e")).copy(index = 2)
        q = q.reorder(shuffledOrder(q.paths.size, q.index, Random(4)))
        // the track playing stays the one playing, and leads
        assertEquals(0, q.index)
        assertEquals("c", q.paths[q.index])
        // added while shuffled: plays last, and goes back to its place after the others
        q = q.append(listOf("f"))
        assertEquals("f", q.paths.last())
        q = q.removeAt(q.paths.indexOf("a")).queue
        q = q.reorder(straightOrder(q.straight))
        assertEquals(listOf("b", "c", "d", "e", "f"), q.paths)
        assertEquals("c", q.paths[q.index])
    }

    @Test
    fun removingMovesThePlayingEntry() {
        val q = QueueState().replace(listOf("a", "b", "c")).copy(index = 1)
        val before = q.removeAt(0)
        assertFalse(before.current)
        assertEquals(0, before.queue.index)
        assertEquals("b", before.queue.paths[0])
        val playing = q.removeAt(1)
        assertTrue(playing.current)
        assertEquals(-1, playing.queue.index)
        val after = q.removeAt(2)
        assertEquals(1, after.queue.index)
    }

    @Test
    fun replaceStartsTheAddedOrderAgain() {
        val q = QueueState().replace(listOf("a")).append(listOf("b")).replace(listOf("x", "y", "z"))
        assertEquals(listOf(0, 1, 2), q.straight)
        assertEquals(3, q.nextPlace)
        assertEquals(listOf(3, 4), q.append(listOf("p", "q")).straight.takeLast(2))
    }
}
