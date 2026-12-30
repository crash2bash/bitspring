package dev.local.hifi

import dev.local.hifi.core.RatingAsk
import dev.local.hifi.core.UiSettings
import dev.local.hifi.core.playedOut
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** When the Google Play build asks for a rating: once, to someone who came back and has listened. */
class RatingAskTest {
    private val dir: File = Files.createTempDirectory("rating").toFile()
    private val settings = UiSettings(File(dir, UiSettings.FILE_NAME))
    private var time = 0L

    /** A new process over the same settings. */
    private fun process() = RatingAsk(settings) { time }
    private fun RatingAsk.listen(tracks: Int) = repeat(tracks) { trackPlayed() }

    /** (The settings are written in the background: the folder goes once the last write is in.) */
    @After
    fun clean() {
        settings.putBool("last", true)
        val file = File(dir, UiSettings.FILE_NAME)
        val until = System.currentTimeMillis() + 5_000
        while (!(file.exists() && "last" in file.readText()) && System.currentTimeMillis() < until) Thread.sleep(5)
        dir.deleteRecursively()
    }

    @Test
    fun tenTracksAndASecondOpening() {
        process().run {
            opened()
            listen(9)
            hidden()
        }
        process().run {
            opened()
            assertFalse("nine tracks", due)
            trackPlayed()
            assertTrue("the tenth, in the second opening", due)
        }
    }

    @Test
    fun neverInTheFirstOpening() {
        val r = process()
        r.opened()
        r.listen(50)
        assertFalse(r.due)
        // (Turned, or another app looked at for a moment: still the first.)
        r.hidden()
        time += RatingAsk.AWAY_MS - 1
        r.opened()
        assertFalse(r.due)
    }

    @Test
    fun theSameProcessOpenedAgainLaterIsAnotherOpening() {
        val r = process()
        r.opened()
        r.hidden()
        r.listen(10)
        assertFalse("nobody is looking yet", r.due)
        time += RatingAsk.AWAY_MS
        r.opened()
        assertTrue(r.due)
    }

    @Test
    fun askedOnceAndNeverAgain() {
        process().run {
            opened()
            listen(10)
        }
        process().run {
            opened()
            assertTrue(due)
            asked()
            assertFalse(due)
            listen(10)
            hidden()
            time += 400L * 24 * 3600 * 1000
            opened()
            assertFalse(due)
        }
        process().run {
            opened()
            assertFalse(due)
        }
    }

    @Test
    fun troubleOrNoStorePutsItOffToAnotherOpening() {
        process().run {
            opened()
            listen(10)
        }
        for (put in listOf(RatingAsk::trouble, RatingAsk::refused)) {
            val r = process()
            r.opened()
            put(r)
            assertFalse(r.due)
            // (A glance at another app doesn't clear it.)
            r.hidden()
            time += 1_000
            r.opened()
            assertFalse(r.due)
            r.hidden()
            time += RatingAsk.AWAY_MS
            r.opened()
            assertTrue(r.due)
        }
    }

    @Test
    fun aTrackLeftAtItsEndHasPlayedOutASkippedOneHasNot() {
        assertTrue(playedOut(240.0, 240.0, 0.0))
        assertTrue("a moment short of it, as last reckoned", playedOut(237.0, 240.0, 0.0))
        assertFalse("skipped", playedOut(60.0, 240.0, 0.0))
        assertFalse("skipped near the end", playedOut(230.0, 240.0, 0.0))
        assertTrue("a crossfade begins before the end", playedOut(229.0, 240.0, 8.0))
        assertFalse("a short one skipped at its start", playedOut(1.0, 6.0, 12.0))
        assertFalse("of unknown length", playedOut(0.0, 0.0, 0.0))
    }
}
