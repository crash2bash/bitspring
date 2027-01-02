package dev.local.hifi

import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.LibraryStatus
import dev.local.hifi.core.albumFolder
import dev.local.hifi.core.below
import dev.local.hifi.core.folderGroups
import dev.local.hifi.core.folderLabel
import dev.local.hifi.core.folderName
import dev.local.hifi.core.homeOf
import dev.local.hifi.core.isInside
import dev.local.hifi.core.isStorageRoot
import dev.local.hifi.core.parentOf
import dev.local.hifi.core.pickable
import dev.local.hifi.core.removableCount
import dev.local.hifi.core.sheetFolder
import dev.local.hifi.core.sheetHidden
import dev.local.hifi.core.volumeOf
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** folderPlace.ts and the folder sums of Library.svelte and LibraryFolders.svelte. */
class FolderPlaceTest {
    private val music = "/storage/emulated/0/Music"

    @Test
    fun paths() {
        assertEquals("Music", folderName("$music/"))
        assertEquals("/storage/emulated/0", parentOf(music))
        assertEquals("/", parentOf("/a"))
        assertEquals("a", parentOf("a"))
        assertTrue(isInside("$music/Kaleo/01.flac", music))
        assertTrue(isInside(music, music))
        assertFalse(isInside("/a/bc", "/a/b"))
    }

    @Test
    fun storage() {
        val internal = volumeOf("$music/Kaleo")!!
        assertTrue(internal.internal)
        assertEquals(listOf("Music", "Kaleo"), internal.inside)
        val card = volumeOf("/storage/1A2B-3C4D/Albums")!!
        assertFalse(card.internal)
        assertEquals("1A2B-3C4D", card.key)
        assertNull(volumeOf("/sdcard/Music"))
        assertEquals("Internal / Music / Kaleo", folderLabel("$music/Kaleo") { if (it.internal) "Internal" else "Card" })
        assertEquals("/data/x", folderLabel("/data/x") { "?" })
    }

    private fun tr(path: String, secs: Double = 200.0) = LibTrack(path = path, title = "t", duration = secs, sampleRate = 44100, channels = 2, format = "FLAC")

    @Test
    fun albumFolderIsTheCommonFolderInsideALibraryFolder() {
        val paths = listOf("$music/Kaleo/CD1/01.flac", "$music/Kaleo/CD2/01.flac")
        assertEquals("$music/Kaleo", albumFolder(paths, listOf(music)))
        // A library folder itself is handled in the Folders sheet, not here.
        assertNull(albumFolder(listOf("$music/01.flac"), listOf(music)))
        assertNull(albumFolder(paths, listOf("/elsewhere")))
        assertNull(albumFolder(emptyList(), listOf(music)))
    }

    @Test
    fun oneLongFileInAHiddenFolderAsksForItsSheet() {
        val hidden = listOf(music, "$music/Rips")
        assertEquals(music, sheetFolder(listOf(tr("$music/Rips/cd.flac", 45 * 60.0)), hidden))
        assertNull(sheetFolder(listOf(tr("$music/Rips/cd.flac", 5 * 60.0)), hidden))
        assertNull(sheetFolder(listOf(tr("$music/a.flac", 45 * 60.0), tr("$music/b.flac", 45 * 60.0)), hidden))
        assertNull(sheetFolder(listOf(tr("/other/cd.flac", 45 * 60.0)), hidden))
    }

    @Test
    fun allFilesAccessIsOfferedWhereverTheSheetIsHidden() {
        val root = "/storage/emulated/0"
        val hidden = listOf(root)
        // Also where the picker has no folder to give: right in the storage's root or in Download.
        for (path in listOf("$root/Music/Rips/cd.flac", "$root/cd.flac", "$root/Download/cd.flac")) {
            assertTrue(path, sheetHidden(listOf(tr(path, 45 * 60.0)), hidden))
        }
        assertFalse(sheetHidden(listOf(tr("$music/cd.flac", 5 * 60.0)), hidden))
        assertFalse(sheetHidden(listOf(tr("$music/a.flac", 45 * 60.0), tr("$music/b.flac", 45 * 60.0)), hidden))
        // Every file is read already (nothing hidden), or this folder's are.
        assertFalse(sheetHidden(listOf(tr("$music/cd.flac", 45 * 60.0)), emptyList()))
        assertFalse(sheetHidden(listOf(tr("$music/cd.flac", 45 * 60.0)), hidden, listOf(music)))
        assertFalse(sheetHidden(listOf(tr("$root/Android/data/app.bitspring.player/files/Music/cd.flac", 45 * 60.0)), hidden))
    }

    @Test
    fun foldersSheetRows() {
        val own = "/storage/emulated/0/Android/data/dev.local.hifi/files/Music"
        val status = LibraryStatus(
            folders = listOf(music, own, "/storage/1A2B-3C4D/Albums", "/storage/5E6F-7A8B/More"),
            skipped = listOf("$music/Recordings", "$music/Podcasts/Old", "/storage/5E6F-7A8B/More"),
            fixed = listOf(music, own),
            hidden = listOf(music, "/storage/5E6F-7A8B/More"),
        )
        val groups = folderGroups(status)
        assertEquals(listOf("emulated/0", "1A2B-3C4D", "5E6F-7A8B"), groups.map { it.key })
        val m = groups[0].rows[0]
        assertTrue(m.fixed && !m.own && !m.off && m.hidden)
        assertEquals(listOf("$music/Recordings", "$music/Podcasts/Old"), m.except)
        assertTrue(groups[0].rows[1].own)
        // Skipped as a whole: not "hidden" (nothing of it is scanned).
        val more = groups[2].rows[0]
        assertTrue(more.off && !more.hidden)
        assertEquals(2, removableCount(status))
        assertEquals(music, homeOf("$music/Podcasts/Old", status.folders))
        assertEquals("Podcasts / Old", below("$music/Podcasts/Old", music))
    }

    @Test
    fun thePickerIsAskedForAFolderBelowAStoragesRoot() {
        val root = "/storage/emulated/0"
        // The library scans the whole storage; the picker gives a folder in it, not the root.
        val hidden = listOf(root, "/storage/1234-ABCD")
        assertEquals("$root/Music", sheetFolder(listOf(tr("$root/Music/Rips/cd.flac", 45 * 60.0)), hidden))
        assertEquals("/storage/1234-ABCD/Rips", sheetFolder(listOf(tr("/storage/1234-ABCD/Rips/cd.flac", 45 * 60.0)), hidden))
        // Nor Download itself: the folder in it.
        assertEquals("$root/Download/CD", pickable(root, "$root/Download/CD/cd.flac"))
        assertEquals("$root/Download/CD", pickable("$root/Download", "$root/Download/CD/x/cd.flac"))
        // Right in the root or in Download: nothing the picker gives.
        assertNull(pickable(root, "$root/cd.flac"))
        assertNull(pickable(root, "$root/Download/cd.flac"))
        // A folder added below them is asked for as it is.
        assertEquals("$root/Music/Rips", pickable("$root/Music/Rips", "$root/Music/Rips/a/cd.flac"))
        // Once Music is given, or in the app's own folder, there is nothing more to ask for.
        assertNull(sheetFolder(listOf(tr("$root/Music/Rips/cd.flac", 45 * 60.0)), hidden, listOf("$root/Music")))
        assertNull(sheetFolder(listOf(tr("$root/Android/data/app.bitspring.player/files/Music/cd.flac", 45 * 60.0)), hidden))
        assertTrue(isStorageRoot(root))
        assertFalse(isStorageRoot("$root/Music"))
    }
}
