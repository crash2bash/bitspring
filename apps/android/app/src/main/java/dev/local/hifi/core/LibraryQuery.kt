package dev.local.hifi.core

// What the library lists show, worked out as Library.svelte and TrackTable.svelte do it: the
// search, the hi-res and heart filters, the album and track orders, the artist and genre
// groups. Plain functions over plain data, so they run off the main thread and in unit tests.

/** The library's sections ("lib.view" in the UI settings). */
enum class LibView(val id: String) {
    Albums("albums"), Artists("artists"), Tracks("tracks"), Genres("genres"), Folders("folders"), Playlists("playlists");

    companion object {
        fun of(id: String?): LibView = entries.find { it.id == id } ?: Albums
    }
}

/** The album grid's orders ("lib.albumSort"). */
enum class AlbumSort(val id: String) {
    Artist("artist"), Title("title"), Year("year"), Added("added");

    companion object {
        fun of(id: String?): AlbumSort = entries.find { it.id == id } ?: Artist
    }
}

/** The track list's orders ("lib.trackSort"): TrackTable's columns. A phone shows the number,
 *  title, length and heart; the others still sort (the default is the artist). */
enum class TrackSort(val id: String) {
    Number("number"), Title("title"), Artist("artist"), Album("album"), Year("year"),
    Duration("duration"), Format("format"), Rating("rating"), Fav("fav");

    companion object {
        fun of(id: String?): TrackSort = entries.find { it.id == id } ?: Artist
    }
}

/**
 * A text's place in the UI language's order: the web's `Intl.Collator(tag, { numeric: true,
 * sensitivity: "base" })` (case and accents don't count, "Track 2" before "Track 10"), as a key
 * made once and compared many times.
 */
class SortKey(private val bytes: ByteArray) : Comparable<SortKey> {
    override fun compareTo(other: SortKey): Int {
        val a = bytes
        val b = other.bytes
        val n = minOf(a.size, b.size)
        for (i in 0 until n) {
            val d = (a[i].toInt() and 0xFF) - (b[i].toInt() and 0xFF)
            if (d != 0) return d
        }
        return a.size - b.size
    }

    override fun equals(other: Any?) = other is SortKey && compareTo(other) == 0
    override fun hashCode() = bytes.contentHashCode()
}

/** The order texts are sorted in. One instance is used by one thread at a time. */
interface TextOrder {
    fun key(text: String): SortKey
    fun compare(a: String, b: String): Int
}

/** Groups without a name (no genre tag): kept apart from any real name, and always last. */
const val NO_GENRE = "\u0000no-genre"

/** An untagged artist or no genre: such groups come last. */
fun unnamed(s: String) = s == UNKNOWN_ARTIST || s == NO_GENRE

/** Sort keys made once per library and language: each search or order change only compares. */
class LibraryIndex(
    val albums: List<Album>,
    val tracks: List<LibTrack>,
    /** The language the keys are in (a new language makes a new index). */
    val tag: String,
    val albumRows: List<AlbumRow>,
    val trackRows: List<TrackRow>,
) {
    class AlbumRow(
        val album: Album,
        /** What the search looks in: title, artist (as shown), genre, year; lower case. */
        val hay: String,
        val artist: SortKey,
        val title: SortKey,
        val year: SortKey,
        /** The group under Genres (NO_GENRE for none) and its key. */
        val genre: String,
        val genreKey: SortKey,
        /** When its newest file changed (the "recently added" order). */
        val added: Long,
    )

    class TrackRow(
        val track: LibTrack,
        val hay: String,
        val title: SortKey,
        /** The album artist where there is one, else the track's: whose music it is. */
        val artistOf: String,
        val artist: SortKey,
        val album: SortKey,
        val year: SortKey,
    )

    companion object {
        /** [artistLabel]: an artist as shown (the untagged one in the UI language), for the search. */
        fun build(albums: List<Album>, tracks: List<LibTrack>, tag: String, order: TextOrder, artistLabel: (String) -> String): LibraryIndex {
            val keys = HashMap<String, SortKey>()
            fun key(s: String) = keys.getOrPut(s) { order.key(s) }
            val added = HashMap<String, Long>()
            for (t in tracks) added[t.albumId] = maxOf(added[t.albumId] ?: 0L, t.mtime)
            val albumRows = albums.map { a ->
                val genre = a.genre ?: NO_GENRE
                LibraryIndex.AlbumRow(
                    album = a,
                    hay = "${a.title} ${artistLabel(a.artist)} ${a.genre ?: ""} ${a.year ?: ""}".lowercase(),
                    artist = key(a.artist),
                    title = key(a.title),
                    year = key(a.year ?: ""),
                    genre = genre,
                    genreKey = key(genre),
                    added = added[a.id] ?: 0L,
                )
            }
            val trackRows = tracks.map { t ->
                val artistOf = t.albumArtist ?: t.artist ?: ""
                LibraryIndex.TrackRow(
                    track = t,
                    hay = "${t.title} ${t.artist ?: ""} ${t.album ?: ""}".lowercase(),
                    title = key(t.title),
                    artistOf = artistOf,
                    artist = key(artistOf),
                    album = key(t.album ?: ""),
                    year = key(t.year ?: ""),
                )
            }
            return LibraryIndex(albums, tracks, tag, albumRows, trackRows)
        }
    }
}

typealias AlbumRow = LibraryIndex.AlbumRow
typealias TrackRow = LibraryIndex.TrackRow

/** The search as typed, ready to look for: trimmed, lower case; empty for none. */
fun searchTerm(query: String): String = query.trim().lowercase()

/** The filters both lists share. */
data class LibFilter(val hiResOnly: Boolean, val favOnly: Boolean, val term: String)

/**
 * The albums the grids show: hi-res only, favourites only (an album with its own heart or a
 * heart on any of its tracks: whoever marked a track looks for it under "favourites"), the
 * search; in [sort]'s order.
 */
fun visibleAlbums(rows: List<AlbumRow>, filter: LibFilter, sort: AlbumSort, favAlbum: (Album) -> Boolean): List<AlbumRow> {
    val list = rows.filter { r ->
        (!filter.hiResOnly || r.album.hiRes) && (!filter.favOnly || favAlbum(r.album)) && (filter.term.isEmpty() || filter.term in r.hay)
    }
    val by: Comparator<AlbumRow> = when (sort) {
        AlbumSort.Artist -> Comparator { a, b -> byArtist(a.album.artist, a.artist, b.album.artist, b.artist).takeIf { it != 0 } ?: a.year.compareTo(b.year) }
        AlbumSort.Title -> compareBy { it.title }
        AlbumSort.Year -> Comparator { a, b -> b.year.compareTo(a.year) }
        AlbumSort.Added -> Comparator { a, b -> b.added.compareTo(a.added) }
    }
    // (A stable sort, as the web's: equal albums keep the library's order.)
    return list.sortedWith(by)
}

/** Unnamed groups last, then by name. */
private fun byArtist(a: String, ak: SortKey, b: String, bk: SortKey): Int {
    val u = (if (unnamed(a)) 1 else 0) - (if (unnamed(b)) 1 else 0)
    return if (u != 0) u else ak.compareTo(bk)
}

/** A group of the Artists or Genres index: its name (as kept: shown through [groupLabel]) and albums. */
class AlbumGroup(val name: String, val albums: List<Album>)

/** The visible albums by artist (or by genre), the groups in name order, unnamed last. */
fun groupAlbums(visible: List<AlbumRow>, byGenre: Boolean): List<AlbumGroup> {
    val groups = LinkedHashMap<String, Pair<SortKey, MutableList<Album>>>()
    for (r in visible) {
        val name = if (byGenre) r.genre else r.album.artist
        val k = if (byGenre) r.genreKey else r.artist
        groups.getOrPut(name) { k to ArrayList() }.second.add(r.album)
    }
    return groups.entries
        .sortedWith { x, y -> byArtist(x.key, x.value.first, y.key, y.value.first) }
        .map { AlbumGroup(it.key, it.value.second) }
}

/** The tracks the list shows, before sorting: hi-res only, favourites only, the search. */
fun visibleTracks(rows: List<TrackRow>, filter: LibFilter, fav: (String) -> Boolean): List<TrackRow> =
    rows.filter { r ->
        (!filter.hiResOnly || r.track.hiRes) && (!filter.favOnly || fav(r.track.path)) && (filter.term.isEmpty() || filter.term in r.hay)
    }

/**
 * TrackTable's order: by [key], [asc] or not; tracks with nothing in a text column (untagged)
 * last whichever way; ties in album order (album, disc, track number, file).
 */
fun sortTracks(
    rows: List<TrackRow>,
    key: TrackSort,
    asc: Boolean,
    order: TextOrder,
    fav: (String) -> Boolean,
    rating: (String) -> Int,
): List<TrackRow> {
    val dir = if (asc) 1 else -1
    val by: (TrackRow, TrackRow) -> Int = when (key) {
        TrackSort.Number -> { a, b -> (a.track.trackNumber ?: 999) - (b.track.trackNumber ?: 999) }
        TrackSort.Title -> { a, b -> a.title.compareTo(b.title) }
        TrackSort.Artist -> { a, b -> a.artist.compareTo(b.artist).takeIf { it != 0 } ?: a.year.compareTo(b.year) }
        TrackSort.Album -> { a, b -> a.album.compareTo(b.album) }
        TrackSort.Year -> { a, b -> a.year.compareTo(b.year) }
        TrackSort.Duration -> { a, b -> a.track.duration.compareTo(b.track.duration) }
        TrackSort.Format -> { a, b -> ((a.track.bits ?: 0) - (b.track.bits ?: 0)).takeIf { it != 0 } ?: (a.track.sampleRate - b.track.sampleRate) }
        TrackSort.Rating -> { a, b -> rating(a.track.path) - rating(b.track.path) }
        // (Favourites together, then in album order.)
        TrackSort.Fav -> { _, _ -> 0 }
    }
    // Whether a row has a value in the sorted column: those without come last.
    val filled: ((TrackRow) -> Boolean)? = when (key) {
        TrackSort.Artist -> { r -> r.artistOf.isNotEmpty() }
        TrackSort.Album -> { r -> !r.track.album.isNullOrEmpty() }
        TrackSort.Year -> { r -> !r.track.year.isNullOrEmpty() }
        TrackSort.Rating -> { r -> rating(r.track.path) != 0 }
        TrackSort.Fav -> { r -> fav(r.track.path) }
        else -> null
    }
    val albumOrder = Comparator<TrackRow> { a, b ->
        a.album.compareTo(b.album).takeIf { it != 0 }
            ?: ((a.track.discNumber ?: 1) - (b.track.discNumber ?: 1)).takeIf { it != 0 }
            ?: ((a.track.trackNumber ?: 999) - (b.track.trackNumber ?: 999)).takeIf { it != 0 }
            ?: order.compare(a.track.path, b.track.path)
    }
    return rows.sortedWith { a, b ->
        val f = filled?.let { (if (it(a)) 0 else 1) - (if (it(b)) 0 else 1) } ?: 0
        if (f != 0) f
        else (dir * by(a, b)).takeIf { it != 0 } ?: albumOrder.compare(a, b)
    }
}

/** A header tapped: the same column again turns the order round; another starts from the top
 *  (numbers from the largest: longest, best, most stars). The heart always puts favourites first. */
fun nextTrackSort(current: TrackSort, asc: Boolean, tapped: TrackSort): Pair<TrackSort, Boolean> = when {
    tapped == TrackSort.Fav -> TrackSort.Fav to true
    tapped == current -> current to !asc
    else -> tapped to (tapped !in setOf(TrackSort.Duration, TrackSort.Format, TrackSort.Rating))
}

/** How many favourite tracks each album has (only albums that have any). */
fun favTracksIn(favPaths: Collection<String>, albumOfPath: Map<String, String>): Map<String, Int> {
    val m = HashMap<String, Int>()
    for (p in favPaths) albumOfPath[p]?.let { m[it] = (m[it] ?: 0) + 1 }
    return m
}

/** "Go to the album / artist" of what plays (Library.svelte's LibraryGoto). */
data class LibraryGoto(val kind: Kind, val path: String, val artist: String?, val album: String?, val n: Int) {
    /** [Here]: where the queue was started (the cover's tap), worked out by the shell before asking. */
    enum class Kind { Album, Artist, Folder, Here }
}

/** Where a "go to" leads. */
sealed interface GotoResult {
    /** Open this album's page. */
    data class OpenAlbum(val album: Album) : GotoResult
    /** The Artists section with this artist chosen. */
    data class ShowArtist(val name: String) : GotoResult
    /** Not in the library: the albums, searched for this. */
    data class Search(val query: String) : GotoResult
    data object Nothing : GotoResult
}

/**
 * Library.svelte's `show`: the playing file's own library entry knows its album; a file played
 * from outside the library falls back to matching by name ([same]: equal in the UI language's
 * order, ignoring case and accents).
 */
fun resolveGoto(g: LibraryGoto, albums: List<Album>, tracks: List<LibTrack>, same: (String?, String?) -> Boolean): Pair<Album?, GotoResult> {
    val track = tracks.find { it.path == g.path }
    val album = track?.let { t -> albums.find { it.id == t.albumId } }
        ?: albums.find { same(it.title, g.album) && (g.artist == null || same(it.artist, g.artist)) }
    val result = when (g.kind) {
        LibraryGoto.Kind.Album, LibraryGoto.Kind.Folder, LibraryGoto.Kind.Here -> when {
            album != null -> GotoResult.OpenAlbum(album)
            g.album != null -> GotoResult.Search(g.album)
            else -> GotoResult.Nothing
        }
        LibraryGoto.Kind.Artist -> {
            val name = album?.artist ?: albums.find { same(it.artist, g.artist) }?.artist
            when {
                name != null -> GotoResult.ShowArtist(name)
                g.artist != null -> GotoResult.Search(g.artist)
                else -> GotoResult.Nothing
            }
        }
    }
    return album to result
}
