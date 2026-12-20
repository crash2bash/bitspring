package dev.local.hifi

import dev.local.hifi.core.QueueState
import dev.local.hifi.core.ResumeStore
import dev.local.hifi.core.SavedLabel
import dev.local.hifi.core.SavedPlace
import dev.local.hifi.core.SavedPosition
import dev.local.hifi.core.Spot
import dev.local.hifi.core.Waiting
import dev.local.hifi.core.WaitingMove
import dev.local.hifi.core.archivesOf
import dev.local.hifi.core.dropGone
import dev.local.hifi.core.shuffledOrder
import dev.local.hifi.core.spotToKeep
import dev.local.hifi.core.stillThere
import dev.local.hifi.core.waitingAfterRemoval
import dev.local.hifi.core.waitingNext
import dev.local.hifi.core.waitingPlay
import dev.local.hifi.core.waitingPrev
import dev.local.hifi.core.withPosition
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import kotlin.random.Random

/** Where listening stopped: what is kept, how it is read back and checked against what is
 *  still there, and what the keys do while the player waits to resume it. */
class ResumeRulesTest {
    private val abc = QueueState().replace(listOf("/m/a.flac", "/m/b.flac", "/m/c.flac"))

    // ---- what is kept ----

    @Test
    fun anEmptyQueueKeepsNothing() {
        assertNull(spotToKeep(QueueState(), null, loaded = false, ended = false, position = 0.0, duration = 0.0))
        assertNull(spotToKeep(QueueState(), Waiting(12.0), loaded = false, ended = false, position = 0.0, duration = 0.0))
    }

    @Test
    fun aLoadedTrackIsKeptAtItsPosition() {
        assertEquals(Spot(2, 80.5, 240.0), spotToKeep(abc.copy(index = 2), null, loaded = true, ended = false, position = 80.5, duration = 240.0))
    }

    @Test
    fun aPlaceWaitedAtStaysThePlace() {
        // (Whatever the engine's idle status says.)
        assertEquals(Spot(1, 33.0, 200.0), spotToKeep(abc.copy(index = 1), Waiting(33.0, 200.0), loaded = false, ended = false, position = 0.0, duration = 0.0))
    }

    @Test
    fun aQueuePlayedToItsEndIsKeptFromItsFirstTrack() {
        assertEquals(Spot(0, 0.0, 0.0), spotToKeep(abc.copy(index = 2), null, loaded = true, ended = true, position = 239.9, duration = 240.0))
        assertEquals(Spot(0, 0.0, 0.0), spotToKeep(abc.copy(index = 2), null, loaded = false, ended = true, position = 0.0, duration = 0.0))
    }

    @Test
    fun nothingLoadedKeepsTheEntryPlayWouldStartFromItsStart() {
        // Stopped, or a track that didn't start: that entry.
        assertEquals(Spot(1, 0.0, 0.0), spotToKeep(abc.copy(index = 1), null, loaded = false, ended = false, position = 50.0, duration = 0.0))
        // The playing entry taken out (index -1): the first, as Play would.
        assertEquals(Spot(0, 0.0, 0.0), spotToKeep(abc, null, loaded = false, ended = false, position = 0.0, duration = 0.0))
    }

    @Test
    fun oddNumbersAreKeptAsTheStart() {
        assertEquals(Spot(0, 0.0, 0.0), spotToKeep(abc.copy(index = 0), null, loaded = true, ended = false, position = Double.NaN, duration = -1.0))
    }

    // ---- reading it back ----

    @Test
    fun aSavedPlaceIsCheckedBeforeItIsShown() {
        val ok = SavedPlace(paths = abc.paths, straight = listOf(2, 0, 1), nextPlace = 3, index = 1, position = 40.0, duration = 100.0)
        assertEquals(ok, ok.checked())
        // Past the end of the queue, or no queue at all: nothing.
        assertNull(ok.copy(index = 3).checked())
        assertNull(ok.copy(index = -1).checked())
        assertNull(ok.copy(paths = emptyList(), straight = emptyList()).checked())
        // An added order that doesn't fit the queue: the play order stands for it.
        val bent = ok.copy(straight = listOf(0, 0, 1)).checked()!!
        assertEquals(listOf(0, 1, 2), bent.straight)
        assertEquals(3, bent.nextPlace)
        // A next place behind the places taken would hand one out twice.
        assertEquals(3, ok.copy(nextPlace = 1).checked()!!.nextPlace)
        // A position past the end, or no number: within the track, or its start.
        assertEquals(100.0, ok.copy(position = 400.0).checked()!!.position, 0.0)
        assertEquals(0.0, ok.copy(position = Double.NaN).checked()!!.position, 0.0)
        assertEquals(0.0, ok.copy(duration = Double.POSITIVE_INFINITY).checked()!!.duration, 0.0)
    }

    @Test
    fun theTenSecondPositionCountsOnlyForItsOwnPlace() {
        val place = SavedPlace(paths = abc.paths, index = 1, position = 10.0, duration = 100.0, savedAt = 1000)
        val later = SavedPosition(of = 1000, index = 1, position = 47.0, duration = 100.0, savedAt = 11_000)
        assertEquals(47.0, withPosition(place, later).position, 0.0)
        assertEquals(11_000L, withPosition(place, later).savedAt)
        // Another place's (written before this one), or another entry's: left out.
        assertEquals(10.0, withPosition(place, later.copy(of = 999)).position, 0.0)
        assertEquals(10.0, withPosition(place, later.copy(index = 2)).position, 0.0)
        assertEquals(10.0, withPosition(place, null).position, 0.0)
    }

    // ---- what is still there ----

    @Test
    fun filesAreThereByTheLibraryOrOnDisk() {
        val known = setOf("/m/a.flac", "/m/album.flac#cue:3-4")
        val none = { _: String -> false }
        assertTrue(stillThere("/m/a.flac", known, emptySet(), none))
        assertTrue(stillThere("/m/album.flac#cue:3-4", known, emptySet(), none))
        assertFalse(stillThere("/m/b.flac", known, emptySet(), none))
        // Not (yet) in the library but on disk: kept; a CUE track by its file.
        val disk = setOf("/m/b.flac", "/m/other.flac")
        assertTrue(stillThere("/m/b.flac", known, emptySet()) { it in disk })
        assertTrue(stillThere("/m/other.flac#cue:1-2", known, emptySet()) { it in disk })
    }

    @Test
    fun aTrackInAnArchiveIsThereWhileItsArchiveIs() {
        val files = setOf("/m/Album.zip", "/m/old.ZIP/Live.rar", "/m/plain.zip/01.flac")
        val isFile = { p: String -> p in files }
        assertTrue(stillThere("/m/Album.zip/CD 1/01.flac", emptySet(), emptySet(), isFile))
        assertTrue(stillThere("/m/Album.zip/image.flac#cue:3-4", emptySet(), emptySet(), isFile))
        // (a folder named as an archive, with an archive inside, and with a plain file inside)
        assertTrue(stillThere("/m/old.ZIP/Live.rar/01.flac", emptySet(), emptySet(), isFile))
        assertTrue(stillThere("/m/plain.zip/01.flac", emptySet(), emptySet(), isFile))
        assertFalse(stillThere("/m/Gone.zip/01.flac", emptySet(), emptySet(), isFile))
        assertFalse(stillThere("/m/plain.zip/02.flac", emptySet(), emptySet(), isFile))
        assertEquals(listOf("/m/old.ZIP", "/m/old.ZIP/Live.rar"), archivesOf("/m/old.ZIP/Live.rar/01.flac#cue:1-2"))
        assertEquals(emptyList<String>(), archivesOf("/m/Album.zip"))
    }

    @Test
    fun streamingTracksNeedTheirServiceSignedIn() {
        val asked = mutableListOf<String>()
        val disk = { p: String -> asked += p; true }
        assertTrue(stillThere("qobuz:track:123", emptySet(), setOf("qobuz"), disk))
        assertFalse(stillThere("tidal:track:9", emptySet(), setOf("qobuz"), disk))
        // (A build without streaming signs in to nothing.)
        assertFalse(stillThere("qobuz:track:123", emptySet(), emptySet(), disk))
        assertTrue(asked.isEmpty())
    }

    @Test
    fun goneEntriesAreDroppedAndTheWaitedOneKeepsItsPlace() {
        val q = QueueState().replace(listOf("a", "b", "c", "d")).copy(index = 2)
        val w = Waiting(80.0, 200.0)
        // All there: as it was.
        assertEquals(q, dropGone(q, w) { true }!!.queue)
        // Others gone: the waited one stays, at its place, its index moved.
        val k = dropGone(q, w) { it != "a" }!!
        assertEquals(listOf("b", "c", "d"), k.queue.paths)
        assertEquals(1, k.queue.index)
        assertEquals(w, k.waiting)
        assertEquals(listOf(1, 2, 3), k.queue.straight)
    }

    @Test
    fun theWaitedEntryGoneHandsOverToTheNextFromItsStart() {
        val q = QueueState().replace(listOf("a", "b", "c", "d")).copy(index = 1)
        val k = dropGone(q, Waiting(80.0, 200.0)) { it != "b" && it != "c" }!!
        assertEquals(listOf("a", "d"), k.queue.paths)
        assertEquals("d", k.queue.paths[k.queue.index])
        assertEquals(Waiting.START, k.waiting)
        // Nothing after it left: the queue's first.
        val last = dropGone(q.copy(index = 3), Waiting(5.0)) { it != "d" }!!
        assertEquals(0, last.queue.index)
        assertEquals(Waiting.START, last.waiting)
        // Nothing left at all: nothing to resume.
        assertNull(dropGone(q, Waiting(5.0)) { false })
    }

    @Test
    fun aShuffledQueueKeepsItsWayBackAfterDropping() {
        val q0 = QueueState().replace(listOf("a", "b", "c", "d", "e"))
        val q = q0.copy(index = 0).reorder(shuffledOrder(5, 0, Random(7)))
        val k = dropGone(q, Waiting(1.0)) { it != "c" }!!
        // Shuffle off: the order they were added in, without the one gone.
        val back = k.queue.reorder(dev.local.hifi.core.straightOrder(k.queue.straight))
        assertEquals(listOf("a", "b", "d", "e"), back.paths)
    }

    // ---- the keys while waiting ----

    @Test
    fun playStartsTheWaitedEntryAtThePlace() {
        assertEquals(WaitingMove(1, 80.0), waitingPlay(abc.copy(index = 1), Waiting(80.0)))
        assertNull(waitingPlay(abc, Waiting(80.0)))
    }

    @Test
    fun nextAndPreviousStartTheNeighbourFromItsStart() {
        assertEquals(WaitingMove(2, 0.0), waitingNext(abc.copy(index = 1), "off"))
        assertNull(waitingNext(abc.copy(index = 2), "off"))
        assertEquals(WaitingMove(0, 0.0), waitingNext(abc.copy(index = 2), "all"))
        assertEquals(WaitingMove(0, 0.0), waitingPrev(abc.copy(index = 1), "off"))
        assertEquals(WaitingMove(2, 0.0), waitingPrev(abc.copy(index = 0), "all"))
        // At the first, with nothing before it: back to its start, no sound.
        assertEquals(WaitingMove(null, 0.0), waitingPrev(abc.copy(index = 0), "off"))
    }

    @Test
    fun seekingWhileWaitingMovesThePlaceWithinTheTrack() {
        assertEquals(30.0, Waiting(80.0, 200.0).seek(30.0).position, 0.0)
        assertEquals(200.0, Waiting(80.0, 200.0).seek(500.0).position, 0.0)
        assertEquals(0.0, Waiting(80.0, 200.0).seek(-3.0).position, 0.0)
        // The length the screens know when the place didn't say.
        assertEquals(150.0, Waiting(80.0).seek(500.0, 150.0).position, 0.0)
        assertEquals(500.0, Waiting(80.0).seek(500.0, 0.0).position, 0.0)
    }

    @Test
    fun removingTheWaitedEntryHandsOverToTheNext() {
        val q = QueueState().replace(listOf("a", "b", "c")).copy(index = 1)
        val next = waitingAfterRemoval(q.removeAt(1).queue, 1)!!
        assertEquals("c", next.paths[next.index])
        val last = waitingAfterRemoval(q.copy(index = 2).removeAt(2).queue, 2)!!
        assertEquals("b", last.paths[last.index])
        assertNull(waitingAfterRemoval(QueueState().replace(listOf("a")).copy(index = 0).removeAt(0).queue, 0))
    }

    // ---- the files ----

    private fun dir(): File = Files.createTempDirectory("resume").toFile()

    private val place = SavedPlace(
        paths = listOf("/m/a.flac", "qobuz:track:1"), straight = listOf(0, 1), nextPlace = 2, index = 0, position = 12.0, duration = 300.0,
        savedAt = 1_000, labels = mapOf("qobuz:track:1" to SavedLabel("So What", "Miles Davis")),
    )

    @Test
    fun noFilesNothingToResume() {
        val d = dir()
        assertNull(ResumeStore(d) {}.load())
        d.deleteRecursively()
    }

    @Test
    fun aPlaceIsWrittenWholeThenOnlyItsPositionMoves(): Unit = runBlocking {
        val d = dir()
        val store = ResumeStore(d) {}
        store.saveNow(place)
        val whole = File(d, ResumeStore.FILE_NAME)
        assertTrue(whole.exists())
        val written = whole.readText()
        // The same queue and entry, further on: only the small file.
        store.saveNow(place.copy(position = 22.0, savedAt = 11_000))
        assertEquals(written, whole.readText())
        val pos = File(d, ResumeStore.POSITION_FILE_NAME)
        assertTrue(pos.exists())
        assertTrue(pos.length() < 200)
        val back = ResumeStore(d) {}.load()!!
        assertEquals(22.0, back.position, 0.0)
        assertEquals(place.labels, back.labels)
        // Another entry: written whole again, and the old position no longer counts.
        store.saveNow(place.copy(index = 1, position = 3.0, savedAt = 21_000))
        assertFalse(pos.exists())
        assertEquals(1, ResumeStore(d) {}.load()!!.index)
        // Nothing to resume (the queue cleared): the files go.
        store.saveNow(null)
        assertFalse(whole.exists())
        assertNull(ResumeStore(d) {}.load())
        assertEquals(0, d.listFiles()!!.size)
        d.deleteRecursively()
    }

    @Test
    fun aDamagedFileIsMovedAside() {
        for (text in listOf("""{"paths":["/m/a.fl""", """{"paths":"not a list"}""", "[]")) {
            val d = dir()
            File(d, ResumeStore.FILE_NAME).writeText(text)
            val warned = mutableListOf<String>()
            assertNull(ResumeStore(d) { warned += it }.load())
            assertFalse(File(d, ResumeStore.FILE_NAME).exists())
            val aside = d.listFiles()!!.single { it.name.startsWith(ResumeStore.FILE_NAME + ".bad-") }
            assertEquals(text, aside.readText())
            assertEquals(1, warned.size)
            d.deleteRecursively()
        }
    }

    @Test
    fun aPlaceFromAnotherVersionIsCheckedOnTheWayIn() {
        val d = dir()
        // (An index past the queue: nothing to show, nothing set aside either.)
        File(d, ResumeStore.FILE_NAME).writeText("""{"paths":["/m/a.flac"],"index":4,"future":true}""")
        assertNull(ResumeStore(d) {}.load())
        File(d, ResumeStore.FILE_NAME).writeText("""{"paths":["/m/a.flac"],"index":0,"position":5.5,"future":true}""")
        val back = ResumeStore(d) {}.load()
        assertNotNull(back)
        assertEquals(5.5, back!!.position, 0.0)
        assertEquals(listOf(0), back.straight)
        d.deleteRecursively()
    }
}
