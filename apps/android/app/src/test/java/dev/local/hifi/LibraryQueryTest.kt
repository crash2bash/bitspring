package dev.local.hifi

import dev.local.hifi.core.Album
import dev.local.hifi.core.AlbumSort
import dev.local.hifi.core.GotoResult
import dev.local.hifi.core.LibFilter
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.LibraryGoto
import dev.local.hifi.core.LibraryIndex
import dev.local.hifi.core.NO_GENRE
import dev.local.hifi.core.SortKey
import dev.local.hifi.core.TextOrder
import dev.local.hifi.core.TrackSort
import dev.local.hifi.core.UNKNOWN_ARTIST
import dev.local.hifi.core.favTracksIn
import dev.local.hifi.core.groupAlbums
import dev.local.hifi.core.nextTrackSort
import dev.local.hifi.core.resolveGoto
import dev.local.hifi.core.searchTerm
import dev.local.hifi.core.sortTracks
import dev.local.hifi.core.visibleAlbums
import dev.local.hifi.core.visibleTracks
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A stand-in for ICU's order (the app's is Android's, not on the JVM): case doesn't count and
 * runs of digits compare as numbers, which is what the library's orders lean on.
 */
private object NaturalOrder : TextOrder {
    override fun key(text: String): SortKey {
        // Digits padded to a fixed width, so "2" < "10" byte by byte.
        val s = Regex("\\d+").replace(text.lowercase()) { it.value.padStart(12, '0') }
        return SortKey(s.toByteArray(Charsets.UTF_8))
    }

    override fun compare(a: String, b: String): Int = key(a).compareTo(key(b))
}

private fun album(id: String, title: String, artist: String, year: String? = null, genre: String? = null, hiRes: Boolean = false) =
    Album(id = id, title = title, artist = artist, year = year, genre = genre, tracks = emptyList(), duration = 0.0, maxRate = 44100, format = "FLAC", hiRes = hiRes)

private fun track(path: String, title: String, artist: String? = null, album: String? = null, n: Int? = null, disc: Int? = null, year: String? = null, secs: Double = 200.0, albumId: String = "", mtime: Long = 0, hiRes: Boolean = false) =
    LibTrack(path = path, title = title, artist = artist, album = album, trackNumber = n, discNumber = disc, year = year, duration = secs, sampleRate = 44100, channels = 2, format = "FLAC", albumId = albumId, mtime = mtime, hiRes = hiRes)

private fun index(albums: List<Album>, tracks: List<LibTrack> = emptyList()) =
    LibraryIndex.build(albums, tracks, "en", NaturalOrder) { if (it == UNKNOWN_ARTIST) "Unknown artist" else it }

private val NONE = LibFilter(hiResOnly = false, favOnly = false, term = "")

class LibraryQueryTest {
    @Test
    fun sortKeysOrderNumbersAsNumbersAndIgnoreCase() {
        assertTrue(NaturalOrder.key("Track 2") < NaturalOrder.key("Track 10"))
        assertEquals(NaturalOrder.key("abba"), NaturalOrder.key("ABBA"))
        // A key that is the start of another comes first.
        assertTrue(SortKey(byteArrayOf(1, 2)) < SortKey(byteArrayOf(1, 2, 0)))
        // Bytes compare unsigned (ICU's keys use the whole range).
        assertTrue(SortKey(byteArrayOf(0x10)) < SortKey(byteArrayOf(0xF0.toByte())))
    }

    @Test
    fun searchLooksInTitleArtistGenreAndYearIgnoringCase() {
        val ix = index(
            listOf(
                album("a", "Kid A", "Radiohead", "2000", "Electronic"),
                album("b", "Blue", "Joni Mitchell", "1971", "Folk"),
                album("c", "Untitled", UNKNOWN_ARTIST),
            ),
        )
        fun find(q: String) = visibleAlbums(ix.albumRows, NONE.copy(term = searchTerm(q)), AlbumSort.Title) { false }.map { it.album.id }
        assertEquals(listOf("a"), find("  RADIO "))
        assertEquals(listOf("b"), find("folk"))
        assertEquals(listOf("b"), find("1971"))
        // The untagged artist is found by its name as shown.
        assertEquals(listOf("c"), find("unknown"))
        assertEquals(emptyList<String>(), find("zzz"))
    }

    @Test
    fun hiResAndFavouriteFilters() {
        val ix = index(listOf(album("a", "A", "X", hiRes = true), album("b", "B", "X"), album("c", "C", "X")))
        assertEquals(listOf("a"), visibleAlbums(ix.albumRows, NONE.copy(hiResOnly = true), AlbumSort.Title) { false }.map { it.album.id })
        assertEquals(listOf("b", "c"), visibleAlbums(ix.albumRows, NONE.copy(favOnly = true), AlbumSort.Title) { it.id != "a" }.map { it.album.id })
    }

    @Test
    fun albumOrders() {
        val albums = listOf(
            album("1", "Zebra", "Beta", "1999"),
            album("2", "Apple", UNKNOWN_ARTIST, "2005"),
            album("3", "Mango", "alpha", "2001"),
            album("4", "Kiwi", "Beta", "1990"),
            album("5", "Plum", "Gamma"),
        )
        val tracks = listOf(track("/a", "t", albumId = "1", mtime = 50), track("/b", "t", albumId = "3", mtime = 90), track("/c", "t", albumId = "3", mtime = 10))
        val ix = index(albums, tracks)
        fun order(sort: AlbumSort) = visibleAlbums(ix.albumRows, NONE, sort) { false }.map { it.album.id }
        // By artist (the untagged one last), then year.
        assertEquals(listOf("3", "4", "1", "5", "2"), order(AlbumSort.Artist))
        assertEquals(listOf("2", "4", "3", "5", "1"), order(AlbumSort.Title))
        // Newest first; no year last.
        assertEquals(listOf("2", "3", "1", "4", "5"), order(AlbumSort.Year))
        // By the newest file; albums with none keep the library's order.
        assertEquals(listOf("3", "1", "2", "4", "5"), order(AlbumSort.Added))
    }

    @Test
    fun groupsAreSortedWithUnnamedLast() {
        val ix = index(
            listOf(
                album("1", "A", UNKNOWN_ARTIST, genre = "Rock"),
                album("2", "B", "Zappa"),
                album("3", "C", "abba", genre = "pop"),
                album("4", "D", "Zappa", genre = "Rock"),
            ),
        )
        val visible = visibleAlbums(ix.albumRows, NONE, AlbumSort.Title) { false }
        val artists = groupAlbums(visible, byGenre = false)
        assertEquals(listOf("abba", "Zappa", UNKNOWN_ARTIST), artists.map { it.name })
        assertEquals(listOf("B", "D"), artists[1].albums.map { it.title })
        assertEquals(listOf("pop", "Rock", NO_GENRE), groupAlbums(visible, byGenre = true).map { it.name })
    }

    @Test
    fun trackSearchAndFilters() {
        val ix = index(
            emptyList(),
            listOf(
                track("/1", "Airbag", "Radiohead", "OK Computer", hiRes = true),
                track("/2", "Blue", "Joni Mitchell", "Blue"),
                track("/3", "Lucky", "Radiohead", "OK Computer"),
            ),
        )
        fun find(f: LibFilter, fav: Set<String> = emptySet()) = visibleTracks(ix.trackRows, f) { it in fav }.map { it.track.path }
        assertEquals(listOf("/1", "/3"), find(NONE.copy(term = "computer")))
        assertEquals(listOf("/2"), find(NONE.copy(term = "joni")))
        assertEquals(listOf("/1"), find(NONE.copy(hiResOnly = true)))
        assertEquals(listOf("/3"), find(NONE.copy(favOnly = true), setOf("/3")))
    }

    @Test
    fun trackOrdersAsTheTableHasThem() {
        val tracks = listOf(
            track("/x/10", "Ten", "B", "Second", n = 10, secs = 300.0),
            track("/x/2", "two", "B", "Second", n = 2, secs = 100.0),
            track("/y/1", "One", "A", "First", n = 1, disc = 2, secs = 250.0),
            track("/y/0", "Zero", "A", "First", n = 1, disc = 1, secs = 150.0),
            track("/z", "Untagged", null, null, secs = 50.0),
        )
        val ix = index(emptyList(), tracks)
        fun order(k: TrackSort, asc: Boolean = true, fav: Set<String> = emptySet(), rating: Map<String, Int> = emptyMap()) =
            sortTracks(ix.trackRows, k, asc, NaturalOrder, { it in fav }, { rating[it] ?: 0 }).map { it.track.path }
        // By artist, ties in album order (disc, then number); untagged last whichever way.
        assertEquals(listOf("/y/0", "/y/1", "/x/2", "/x/10", "/z"), order(TrackSort.Artist))
        assertEquals(listOf("/x/2", "/x/10", "/y/0", "/y/1", "/z"), order(TrackSort.Artist, asc = false))
        assertEquals(listOf("/y/1", "/x/10", "/x/2", "/z", "/y/0"), order(TrackSort.Title))
        assertEquals(listOf("/x/10", "/y/1", "/y/0", "/x/2", "/z"), order(TrackSort.Duration, asc = false))
        // Numbers: no number counts as 999; equal numbers in album order.
        assertEquals(listOf("/y/0", "/y/1", "/x/2", "/x/10", "/z"), order(TrackSort.Number))
        // The heart: favourites first, each part in album order (no album first).
        assertEquals(listOf("/y/1", "/x/10", "/z", "/y/0", "/x/2"), order(TrackSort.Fav, fav = setOf("/x/10", "/y/1")))
        // Stars: most first, unrated last.
        assertEquals(listOf("/x/2", "/z", "/y/0", "/y/1", "/x/10"), order(TrackSort.Rating, asc = false, rating = mapOf("/x/2" to 5, "/z" to 3)))
    }

    @Test
    fun headerTaps() {
        assertEquals(TrackSort.Title to false, nextTrackSort(TrackSort.Title, true, TrackSort.Title))
        assertEquals(TrackSort.Title to true, nextTrackSort(TrackSort.Artist, true, TrackSort.Title))
        // Numbers start from the largest.
        assertEquals(TrackSort.Duration to false, nextTrackSort(TrackSort.Title, true, TrackSort.Duration))
        assertEquals(TrackSort.Fav to true, nextTrackSort(TrackSort.Fav, true, TrackSort.Fav))
    }

    @Test
    fun favouriteTracksCountPerAlbum() {
        assertEquals(mapOf("a" to 2, "b" to 1), favTracksIn(listOf("/1", "/2", "/3", "/gone"), mapOf("/1" to "a", "/2" to "a", "/3" to "b")))
    }

    @Test
    fun gotoFindsTheAlbumByFileThenByName() {
        val albums = listOf(album("a1", "OK Computer", "Radiohead"), album("a2", "Blue", "Joni Mitchell"))
        val tracks = listOf(track("/r/1.flac", "Airbag", "Radiohead", "OK Computer", albumId = "a1"))
        val same = { a: String?, b: String? -> a != null && b != null && a.equals(b, ignoreCase = true) }
        fun go(kind: LibraryGoto.Kind, path: String, artist: String?, album: String?) = resolveGoto(LibraryGoto(kind, path, artist, album, 1), albums, tracks, same).second
        assertEquals(GotoResult.OpenAlbum(albums[0]), go(LibraryGoto.Kind.Album, "/r/1.flac", null, null))
        // A file from outside the library: by name.
        assertEquals(GotoResult.OpenAlbum(albums[1]), go(LibraryGoto.Kind.Album, "/elsewhere.flac", "joni mitchell", "BLUE"))
        assertEquals(GotoResult.Search("Kid A"), go(LibraryGoto.Kind.Album, "/elsewhere.flac", "Radiohead", "Kid A"))
        assertEquals(GotoResult.ShowArtist("Radiohead"), go(LibraryGoto.Kind.Artist, "/elsewhere.flac", "RADIOHEAD", null))
        assertEquals(GotoResult.Search("Björk"), go(LibraryGoto.Kind.Artist, "/elsewhere.flac", "Björk", null))
        assertEquals(GotoResult.Nothing, go(LibraryGoto.Kind.Artist, "/elsewhere.flac", null, null))
    }
}
