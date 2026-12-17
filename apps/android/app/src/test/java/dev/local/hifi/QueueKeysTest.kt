package dev.local.hifi

import dev.local.hifi.ui.screens.queueKeys
import org.junit.Assert.assertEquals
import org.junit.Test

class QueueKeysTest {
    @Test
    fun aFileTwiceInTheQueueHasTwoKeys() {
        val keys = queueKeys(listOf("/m/a.flac", "/m/b.flac", "/m/a.flac", "/m/a.flac"))
        assertEquals(listOf("/m/a.flac", "/m/b.flac", "/m/a.flac\u00002", "/m/a.flac\u00003"), keys)
        assertEquals(keys.size, keys.toSet().size)
    }

    @Test
    fun anEntryRemovedMovesNoOtherFilesKey() {
        val queue = listOf("/m/1.flac", "/m/2.flac", "/m/3.flac", "/m/4.flac")
        val before = queueKeys(queue)
        val after = queueKeys(queue - "/m/2.flac")
        assertEquals(before - "/m/2.flac", after)
    }

    @Test
    fun sixtyThousandEntriesKeyedQuickly() {
        val queue = List(60_000) { "/storage/1234-ABCD/Music/Artist ${it / 500}/Album ${it / 12}/${it % 12 + 1}.flac" }
        val t = System.nanoTime()
        val keys = queueKeys(queue)
        val ms = (System.nanoTime() - t) / 1_000_000
        assertEquals(60_000, keys.toSet().size)
        println("queueKeys(60k): $ms ms")
    }
}
