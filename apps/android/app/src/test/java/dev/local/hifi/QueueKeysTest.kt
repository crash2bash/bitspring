package dev.local.hifi

import dev.local.hifi.core.QueueState
import dev.local.hifi.ui.screens.queueKeys
import org.junit.Assert.assertEquals
import org.junit.Test

class QueueKeysTest {
    private fun keys(q: QueueState) = queueKeys(q.paths, q.straight)

    @Test
    fun aFileTwiceInTheQueueHasTwoKeys() {
        val q = QueueState().append(listOf("/m/a.flac", "/m/b.flac", "/m/a.flac", "/m/a.flac"))
        val k = keys(q)
        assertEquals(k.size, k.toSet().size)
    }

    @Test
    fun anEntryRemovedMovesNoOtherKey() {
        val q = QueueState().append(listOf("/m/1.flac", "/m/2.flac", "/m/3.flac", "/m/4.flac"))
        val before = keys(q)
        assertEquals(before.filterIndexed { i, _ -> i != 1 }, keys(q.removeAt(1).queue))
    }

    /** The first of two copies of a file taken out: the second keeps its own key, not the first's. */
    @Test
    fun theFirstOfTwoCopiesRemovedLeavesTheSecondItsKey() {
        val q = QueueState().append(listOf("/m/a.flac", "/m/b.flac", "/m/a.flac"))
        val before = keys(q)
        assertEquals(listOf(before[1], before[2]), keys(q.removeAt(0).queue))
    }

    @Test
    fun shuffledEntriesKeepTheirKeys() {
        val q = QueueState().append(listOf("/m/a.flac", "/m/b.flac", "/m/c.flac"))
        val before = keys(q)
        assertEquals(listOf(before[2], before[0], before[1]), keys(q.reorder(listOf(2, 0, 1))))
    }

    /** No places known (an older saved queue): by file and which time it is there. */
    @Test
    fun withoutPlacesByFileAndTime() {
        assertEquals(listOf("/m/a.flac", "/m/b.flac", "/m/a.flac\u00002"), queueKeys(listOf("/m/a.flac", "/m/b.flac", "/m/a.flac")))
    }

    @Test
    fun sixtyThousandEntriesKeyedQuickly() {
        val q = QueueState().append(List(60_000) { "/storage/1234-ABCD/Music/Artist ${it / 500}/Album ${it / 12}/${it % 12 + 1}.flac" })
        val t = System.nanoTime()
        val k = keys(q)
        println("queueKeys(60k): ${(System.nanoTime() - t) / 1_000_000} ms")
        assertEquals(60_000, k.toSet().size)
    }
}
