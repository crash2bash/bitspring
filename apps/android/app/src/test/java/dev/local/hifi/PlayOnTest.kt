package dev.local.hifi

import dev.local.hifi.core.FolderSort
import dev.local.hifi.core.FolderTree
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.SortKey
import dev.local.hifi.core.TextOrder
import dev.local.hifi.core.playOnAfter
import dev.local.hifi.core.playsOn
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private object Plain : TextOrder {
    override fun key(text: String): SortKey {
        val s = Regex("\\d+").replace(text.lowercase()) { it.value.padStart(12, '0') }
        return SortKey(s.toByteArray(Charsets.UTF_8))
    }

    override fun compare(a: String, b: String): Int = key(a).compareTo(key(b))
}

private const val M = "/storage/emulated/0/Music"
private const val CARD = "/storage/1234-5678/Music"

private fun t(path: String) = LibTrack(
    path = path, title = path.substringAfterLast('/'), album = "a", trackNumber = null, duration = 100.0,
    sampleRate = 44100, bits = 16, channels = 2, format = "FLAC", albumId = "a", hasCover = false, hiRes = false,
)

class PlayOnTest {
    // Music/
    //   Artist/
    //     1 First/      a.flac b.flac
    //     2 Second/     a.flac
    //       Bonus/      x.flac          (a folder inside an album)
    //     3 Empty/
    //       CD1/        a.flac          (a folder with only folders in it)
    //     notes.flac                    (the artist folder's own file)
    //   Other/          a.flac
    //   loose.flac
    private val tree = FolderTree.build(
        listOf(
            t("$M/Artist/1 First/b.flac"),
            t("$M/Artist/1 First/a.flac"),
            t("$M/Artist/2 Second/a.flac"),
            t("$M/Artist/2 Second/Bonus/x.flac"),
            t("$M/Artist/3 Empty/CD1/a.flac"),
            t("$M/Artist/notes.flac"),
            t("$M/Other/a.flac"),
            t("$M/loose.flac"),
            t("$CARD/Card album/a.flac"),
        ),
        listOf(M, CARD),
        Plain,
    ) { false }

    private fun next(last: String) = playOnAfter(tree, last, FolderSort.Name, Plain)

    @Test
    fun theNextAlbumBesideFollowsWithItsFilesInOrder() {
        val n = next("$M/Artist/1 First/b.flac")!!
        // The next album's folders first (as "Play all" plays them), so its Bonus before its own files.
        assertEquals("$M/Artist/2 Second/Bonus", n.folder)
        assertEquals(listOf("$M/Artist/2 Second/Bonus/x.flac"), n.paths)
        assertEquals("$M/Artist/2 Second", next("$M/Artist/2 Second/Bonus/x.flac")!!.folder)
    }

    @Test
    fun aFolderWithOnlyFoldersInItIsPassedDownTo() {
        assertEquals("$M/Artist/3 Empty/CD1", next("$M/Artist/2 Second/a.flac")!!.folder)
    }

    @Test
    fun afterTheLastFolderInsideComeTheFilesOfTheOneAbove() {
        // 3 Empty has no files of its own: it is passed for the artist folder's.
        val n = next("$M/Artist/3 Empty/CD1/a.flac")!!
        assertEquals("$M/Artist", n.folder)
        assertEquals(listOf("$M/Artist/notes.flac"), n.paths)
        assertEquals("$M/Other", next("$M/Artist/notes.flac")!!.folder)
        assertEquals("$M", next("$M/Other/a.flac")!!.folder)
    }

    @Test
    fun itGoesOnIntoTheNextLibraryFolderAndStopsAfterTheLast() {
        // Two library folders both named Music: by path, the card's first.
        val n = next("$CARD/Card album/a.flac")!!
        assertEquals("$M/Artist/1 First", n.folder)
        // Its files in the order chosen (by name), not as the scan found them.
        assertEquals(listOf("$M/Artist/1 First/a.flac", "$M/Artist/1 First/b.flac"), n.paths)
        assertNull(next("$M/loose.flac"))
        assertNull(next("/somewhere/else/a.flac"))
    }

    @Test
    fun onlyAsTheFoldersLastTrackPlaysWithNothingChangedAndNoRepeatOrShuffle() {
        val q = listOf("a", "b", "c")
        assertTrue(playsOn(true, 2, q, "c", "off", false))
        assertFalse("switched off", playsOn(false, 2, q, "c", "off", false))
        assertFalse("not the last yet", playsOn(true, 1, q, "c", "off", false))
        assertFalse("added to since", playsOn(true, 2, q, "b", "off", false))
        assertFalse("not from a folder", playsOn(true, 2, q, null, "off", false))
        assertFalse("repeat all", playsOn(true, 2, q, "c", "all", false))
        assertFalse("repeat one", playsOn(true, 2, q, "c", "one", false))
        assertFalse("shuffle", playsOn(true, 2, q, "c", "off", true))
        assertFalse("empty", playsOn(true, -1, emptyList(), "c", "off", false))
    }
}
