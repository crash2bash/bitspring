package dev.local.hifi

import dev.local.hifi.core.FolderSort
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.NetEntry
import dev.local.hifi.core.SortKey
import dev.local.hifi.core.TextOrder
import dev.local.hifi.core.sortFolderTracks
import dev.local.hifi.core.sortNetTracks
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Test

/** ICU's order as the JVM can have it: case doesn't count, digits compare as numbers. */
private object FolderNatural : TextOrder {
    override fun key(text: String): SortKey =
        SortKey(Regex("\\d+").replace(text.lowercase()) { it.value.padStart(12, '0') }.toByteArray(Charsets.UTF_8))

    override fun compare(a: String, b: String): Int = key(a).compareTo(key(b))
}

private fun t(file: String, title: String, n: Int? = null, disc: Int? = null, artist: String? = null, album: String? = null, year: String? = null, secs: Double = 200.0, bits: Int? = 16, rate: Int = 44100) =
    LibTrack(path = "/m/$file", title = title, artist = artist, album = album, year = year, trackNumber = n, discNumber = disc, duration = secs, sampleRate = rate, bits = bits, channels = 2, format = "FLAC")

/** The Folders section's and the network's track orders (4PDA: "sort the tracks of a folder"). */
class FolderSortTest {
    // A folder as its files are named: the names don't follow the tags.
    private val folder = listOf(
        t("a.flac", "Zebra", n = 3, artist = "Beta", album = "Two", year = "2001", secs = 100.0),
        t("b.flac", "apple", n = 1, artist = "alpha", album = "One", year = "1999", secs = 300.0, bits = 24, rate = 96000),
        t("c.flac", "Mango", n = 2, artist = "Gamma", album = "One", year = "2010", secs = 200.0),
    )

    private fun titles(sort: FolderSort, tracks: List<LibTrack> = folder) = sortFolderTracks(tracks, sort, FolderNatural).map { it.title }

    @Test
    fun nameKeepsTheFoldersOwnOrder() {
        // (The Folders section's files by name, a media server's own order: as they came.)
        assertSame(folder, sortFolderTracks(folder, FolderSort.Name, FolderNatural))
        assertEquals(FolderSort.Name, FolderSort.of(null))
        assertEquals(FolderSort.Name, FolderSort.of("gone"))
        assertEquals(FolderSort.Year, FolderSort.of("year"))
    }

    @Test
    fun textAndNumbersFromTheFirst() {
        assertEquals(listOf("apple", "Mango", "Zebra"), titles(FolderSort.Number))
        assertEquals(listOf("apple", "Mango", "Zebra"), titles(FolderSort.Title))
        assertEquals(listOf("apple", "Zebra", "Mango"), titles(FolderSort.Artist))
        assertEquals(listOf("apple", "Zebra", "Mango"), titles(FolderSort.Year))
        // Album ties in album order: disc, then track number.
        assertEquals(listOf("apple", "Mango", "Zebra"), titles(FolderSort.Album))
    }

    @Test
    fun lengthAndFormatFromTheLargest() {
        assertEquals(listOf("apple", "Mango", "Zebra"), titles(FolderSort.Duration))
        assertEquals("apple", titles(FolderSort.Format).first())
    }

    @Test
    fun discsBeforeTrackNumbersAndUntaggedLast() {
        val discs = listOf(
            t("1.flac", "d2t1", n = 1, disc = 2, album = "X"),
            t("2.flac", "d1t2", n = 2, disc = 1, album = "X"),
            t("3.flac", "d1t1", n = 1, disc = 1, album = "X"),
        )
        assertEquals(listOf("d1t1", "d1t2", "d2t1"), titles(FolderSort.Number, discs))
        assertEquals(listOf("d1t1", "d1t2", "d2t1"), titles(FolderSort.Album, discs))
        // A track without a number stays where the folder had it, after the numbered ones.
        val loose = listOf(t("0.flac", "intro", disc = 2), t("1.flac", "two", n = 2), t("2.flac", "one", n = 1), t("3.flac", "outro"))
        assertEquals(listOf("one", "two", "intro", "outro"), titles(FolderSort.Number, loose))

        val someUntagged = listOf(t("1.flac", "no year"), t("2.flac", "old", year = "1970"), t("3.flac", "new", year = "2020"))
        assertEquals(listOf("old", "new", "no year"), titles(FolderSort.Year, someUntagged))
    }

    @Test
    fun aMediaServersTracksByTheirTags() {
        fun e(id: String, title: String, n: Int? = null, year: Int? = null) = NetEntry(kind = "track", id = "http://nas/$id", title = title, trackNumber = n, year = year)
        // A server's "Recently added": its own order until another is chosen.
        val listed = listOf(e("3", "c", n = 3, year = 2020), e("1", "a", n = 1), e("2", "b", n = 2, year = 1990))
        assertSame(listed, sortNetTracks(listed, FolderSort.Name, FolderNatural))
        assertEquals(listOf("a", "b", "c"), sortNetTracks(listed, FolderSort.Number, FolderNatural).map { it.title })
        // The entries themselves come back (what Play and the queue take), untagged last.
        assertEquals(listOf("http://nas/2", "http://nas/3", "http://nas/1"), sortNetTracks(listed, FolderSort.Year, FolderNatural).map { it.id })
        // Two entries with the same tags stay apart.
        val twins = listOf(e("x", "same"), e("y", "same"))
        assertEquals(setOf("http://nas/x", "http://nas/y"), sortNetTracks(twins, FolderSort.Title, FolderNatural).map { it.id }.toSet())
    }

    @Test
    fun theNetworkHasNoFormatOrAddedOrder() {
        // (A media server's entries carry "FLAC" or "MP3", no bits or rate to order by, and no file time.)
        assertFalse(FolderSort.Format in FolderSort.network)
        assertFalse(FolderSort.Added in FolderSort.network)
        assertEquals(FolderSort.entries.size - 2, FolderSort.network.size)
    }

    @Test
    fun addedPutsTheNewestFilesFirst() {
        // 4PDA (KoltsOFF_KF): "by date added, the latest first". Same time: the folder's own order.
        val files = listOf(
            t("a.flac", "old").copy(mtime = 100),
            t("b.flac", "newest").copy(mtime = 300),
            t("c.flac", "same 1").copy(mtime = 200),
            t("d.flac", "same 2").copy(mtime = 200),
        )
        assertEquals(listOf("newest", "same 1", "same 2", "old"), titles(FolderSort.Added, files))
        assertEquals(FolderSort.Added, FolderSort.of("added"))
    }
}
