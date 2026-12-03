package dev.local.hifi

import dev.local.hifi.core.Lyrics
import dev.local.hifi.core.LyricsCache
import dev.local.hifi.core.LyricsLine
import dev.local.hifi.core.LyricsTiming
import dev.local.hifi.core.PlayerApi
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Lyrics.svelte's timing: the line sung at a position, and the position between two polls. */
class LyricsTimingTest {
    private val synced = Lyrics(listOf(LyricsLine(8.0, "One"), LyricsLine(12.5, ""), LyricsLine(17.0, "Two")), synced = true, source = "sidecar")

    @Test
    fun aLongIntroGetsABreakFirst() {
        val rows = LyricsTiming.rows(synced)
        assertEquals(LyricsLine(0.0, ""), rows[0])
        assertEquals(4, rows.size)
        val early = Lyrics(listOf(LyricsLine(2.0, "Now")), synced = true)
        assertEquals(1, LyricsTiming.rows(early).size)
        val plain = Lyrics(listOf(LyricsLine(null, "Words")), synced = false)
        assertEquals(plain.lines, LyricsTiming.rows(plain))
    }

    @Test
    fun theLineShowsALittleBeforeItsTime() {
        val rows = synced.lines
        assertEquals(-1, LyricsTiming.lineAt(rows, 0.0))
        assertEquals(-1, LyricsTiming.lineAt(rows, 7.84))
        assertEquals(0, LyricsTiming.lineAt(rows, 7.86))
        assertEquals(0, LyricsTiming.lineAt(rows, 12.3))
        assertEquals(1, LyricsTiming.lineAt(rows, 12.4))
        assertEquals(2, LyricsTiming.lineAt(rows, 300.0))
        // Untimed lines are never "sung".
        assertEquals(-1, LyricsTiming.lineAt(listOf(LyricsLine(null, "a")), 10.0))
    }

    @Test
    fun thePositionRunsOnButNotFar() {
        assertEquals(10.2, LyricsTiming.position(10.0, 1000, 1200, running = true), 1e-9)
        // A stall: never more than 0.6 s past the last report.
        assertEquals(10.6, LyricsTiming.position(10.0, 1000, 9000, running = true), 1e-9)
        assertEquals(10.0, LyricsTiming.position(10.0, 1000, 9000, running = false), 1e-9)
        assertEquals(10.0, LyricsTiming.position(10.0, 1000, 900, running = true), 1e-9)
    }

    @Test
    fun readsTheEnginesAnswer() {
        val l = PlayerApi.json.decodeFromString(
            Lyrics.serializer(),
            """{"lines":[{"time":1.5,"text":"Hi"},{"time":null,"text":""}],"synced":false,"source":"online"}""",
        )
        assertEquals("online", l.source)
        assertNull(l.lines[1].time)
        assertFalse(l.synced)
    }

    @Test
    fun noneIsRememberedPerTrackAndSetting() {
        val off = LyricsCache.key("/m/a.flac", false)
        val on = LyricsCache.key("/m/a.flac", true)
        LyricsCache[off] = null
        assertTrue(LyricsCache.has(off))
        assertFalse(LyricsCache.has(on))
    }
}
