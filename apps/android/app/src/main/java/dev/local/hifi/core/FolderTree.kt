package dev.local.hifi.core

// The library's Folders section: the tracks by the folders their files are in, from the
// library folders down. Built from the library's own list (what the scan found), not from the
// disk: a folder shows once a scan has found music in it, a folder with no music in it (scans,
// artwork) never shows, and a CD image with a CUE sheet shows as its tracks.

/** A folder holding library tracks, itself or somewhere below. */
class FolderNode internal constructor(
    /** The folder's path (the one the files' paths start with). */
    val path: String,
    /** Its parent in the tree: null for a top folder (a library folder). */
    val parent: FolderNode?,
) {
    val name: String get() = folderName(path)

    private val folderList = ArrayList<FolderNode>()
    private val trackList = ArrayList<LibTrack>()

    /** The folders right inside, in name order. */
    val folders: List<FolderNode> get() = folderList

    /** The tracks whose files are right inside, in file name order (a CUE image's in sheet order). */
    val tracks: List<LibTrack> get() = trackList

    /** How many tracks there are here and below, and how long they play. */
    var trackCount = 0
        private set
    var duration = 0.0
        private set

    /** The best resolution here and below (bits null for lossy only), and whether any track is hi-res. */
    var maxBits: Int? = null
        private set
    var maxRate = 0
        private set
    var hiRes = false
        private set

    /** The one format of every track here and below ("FLAC"), or null when they differ. */
    var format: String? = null
        private set

    /** An album whose cover stands for the folder: the first one with a cover, its own files first. */
    var coverAlbum: String? = null
        private set

    /** Whether a track right here comes from a CD image cut by a CUE sheet. */
    var cue = false
        private set

    /** The album when every track here and below is from one (its page can open), else null. */
    var albumId: String? = null
        private set

    /**
     * Keeps the better of the resolution so far and [bits]/[rate], as a pair from one track (24/48
     * and 16/96 make 24/48, not an invented 24/96): more bits first, then the higher rate; DSD
     * (1 bit) below any PCM.
     */
    private fun best(bits: Int?, rate: Int) {
        val b = bits ?: 0
        val now = maxBits ?: 0
        if (maxRate == 0 || b > now || (b == now && rate > maxRate)) {
            maxBits = bits
            maxRate = rate
        }
    }

    /** Every track here and below, in the order shown: the folders first, then the files here. */
    fun allTracks(): List<LibTrack> = allTracks { it }

    /** Everything below, each folder's own tracks put in order by [each] (the order chosen for a folder's tracks). */
    fun allTracks(each: (List<LibTrack>) -> List<LibTrack>): List<LibTrack> = ArrayList<LibTrack>(trackCount).also { collect(it, each) }

    private fun collect(into: MutableList<LibTrack>, each: (List<LibTrack>) -> List<LibTrack>) {
        for (f in folderList) f.collect(into, each)
        into.addAll(each(trackList))
    }

    /** The folders from the top down to this one (this one last). */
    fun chain(): List<FolderNode> = generateSequence(this) { it.parent }.toList().asReversed()

    internal fun child(path: String): FolderNode = FolderNode(path, this).also { folderList.add(it) }

    internal fun add(track: LibTrack) {
        trackList.add(track)
    }

    /** Sorts everything below and works the sums out, the deepest folders first. */
    internal fun finish(order: TextOrder, hasCover: (String) -> Boolean) {
        val keys = HashMap<String, SortKey>()
        fun key(s: String) = keys.getOrPut(s) { order.key(s) }
        folderList.forEach { it.finish(order, hasCover) }
        folderList.sortWith { a, b -> key(a.name).compareTo(key(b.name)).takeIf { it != 0 } ?: a.path.compareTo(b.path) }
        // (Each track's file, its name's key and its place in the file worked out once, not at every comparison.)
        val sorted = trackList.map { TrackPlace(it, ::key) }.sortedWith(TrackPlace.ORDER).map { it.track }
        trackList.clear()
        trackList.addAll(sorted)

        val formats = HashSet<String>()
        val albums = HashSet<String>()
        var mixed = false
        var anyAlbumless = false
        for (t in trackList) {
            trackCount++
            duration += t.duration
            if (t.lossless && t.sampleRate > 0) best(t.bits, t.sampleRate)
            if (t.hiRes) hiRes = true
            formats.add(t.format)
            if (t.albumId.isEmpty()) anyAlbumless = true else albums.add(t.albumId)
            if ("#cue:" in t.path) cue = true
            // (The album's cover, wherever it comes from: embedded, or cover.jpg beside the files.)
            if (coverAlbum == null && t.albumId.isNotEmpty() && hasCover(t.albumId)) coverAlbum = t.albumId
        }
        for (f in folderList) {
            trackCount += f.trackCount
            duration += f.duration
            if (f.maxRate > 0) best(f.maxBits, f.maxRate)
            if (f.hiRes) hiRes = true
            if (f.format == null) mixed = true else formats.add(f.format!!)
            if (f.albumId == null) anyAlbumless = true else albums.add(f.albumId!!)
            if (coverAlbum == null) coverAlbum = f.coverAlbum
        }
        format = if (mixed) null else formats.singleOrNull()
        albumId = if (!anyAlbumless) albums.singleOrNull() else null
    }
}

/** The tree: the top folders and every folder by its path. */
class FolderTree private constructor(
    /** The library folders that hold tracks, in name order. */
    val roots: List<FolderNode>,
    private val byPath: Map<String, FolderNode>,
) {
    /** The folder at [path], if it holds tracks (itself or below). */
    fun find(path: String?): FolderNode? = path?.let { byPath[it] }

    /**
     * Where the section starts: with one library folder, inside it (no list of one to tap
     * through); with several, the list of them (null).
     */
    val start: FolderNode? get() = roots.singleOrNull()

    /**
     * The folder at [path], or else the nearest folder above it still in the tree (a filter can
     * leave a folder empty for a while; a scan can take it away), or else where the section starts.
     */
    fun nearest(path: String?): FolderNode? {
        var p = path ?: return start
        while (true) {
            byPath[p]?.let { return it }
            val up = parentOf(p)
            if (up == p) return start
            p = up
        }
    }

    /** The folder above [node] as the section shows it: null for the start. */
    fun up(node: FolderNode): FolderNode? = if (node == start) null else node.parent

    /** The folder holding the file of the track at [path] (a CUE track's: its image's), if in the tree. */
    fun folderOf(path: String): FolderNode? = byPath[parentOf(filePath(path))]

    /**
     * The folder whose own files play after [node]'s, in the order the section plays (each
     * folder's folders first, then its own files), on across the whole tree: the next folder
     * beside it (down to its first files), else the one above it (its own files come after its
     * folders'). Folders with no files of their own are passed. Null after the last one.
     */
    fun after(node: FolderNode): FolderNode? {
        var n = nextInOrder(node)
        while (n != null && n.tracks.isEmpty()) n = nextInOrder(n)
        return n
    }

    private fun nextInOrder(n: FolderNode): FolderNode? {
        val beside = n.parent?.folders ?: roots
        val i = beside.indexOfFirst { it === n }
        if (i < 0) return null
        if (i + 1 >= beside.size) return n.parent
        var first = beside[i + 1]
        while (first.folders.isNotEmpty()) first = first.folders[0]
        return first
    }

    /**
     * The search inside [from] (everywhere for null): the folders whose names hold [term], and
     * the tracks whose title, artist, album or file name do, each in the order shown.
     */
    fun search(from: FolderNode?, term: String): Pair<List<FolderNode>, List<LibTrack>> {
        val folders = ArrayList<FolderNode>()
        val tracks = ArrayList<LibTrack>()
        fun walk(f: FolderNode) {
            for (c in f.folders) {
                if (term in c.name.lowercase()) folders.add(c)
                walk(c)
            }
            for (t in f.tracks) if (trackMatches(t, term)) tracks.add(t)
        }
        if (from != null) walk(from) else roots.forEach { r ->
            if (term in r.name.lowercase()) folders.add(r)
            walk(r)
        }
        return folders to tracks
    }

    companion object {
        /**
         * The tree of [tracks] under [libraryFolders]. A track outside all of them (BitSpring's
         * own folder for DSD files, say) makes its own folder a top one. [hasCover]: whether the
         * album with this id has a cover to show.
         */
        fun build(tracks: List<LibTrack>, libraryFolders: List<String>, order: TextOrder, hasCover: (String) -> Boolean): FolderTree {
            // The deepest library folder that holds a path is its top (one folder can sit inside another).
            val tops = libraryFolders.map { it.trimEnd('/', '\\').ifEmpty { it } }.distinct().sortedByDescending { it.length }
            val byPath = HashMap<String, FolderNode>()
            val roots = ArrayList<FolderNode>()

            fun node(dir: String, top: String): FolderNode {
                byPath[dir]?.let { return it }
                if (dir == top) return FolderNode(dir, null).also { byPath[dir] = it; roots.add(it) }
                val up = parentOf(dir)
                // (A path that never reaches its top: a root of its own rather than a loop.)
                if (up == dir) return FolderNode(dir, null).also { byPath[dir] = it; roots.add(it) }
                return node(up, top).child(dir).also { byPath[dir] = it }
            }

            for (t in tracks) {
                val dir = parentOf(filePath(t.path))
                val top = tops.firstOrNull { isInside(dir, it) } ?: dir
                node(dir, top).add(t)
            }
            roots.forEach { it.finish(order, hasCover) }
            val keys = HashMap<String, SortKey>()
            roots.sortWith { a, b ->
                keys.getOrPut(a.name) { order.key(a.name) }.compareTo(keys.getOrPut(b.name) { order.key(b.name) }).takeIf { it != 0 } ?: a.path.compareTo(b.path)
            }
            return FolderTree(roots, byPath)
        }
    }
}

/**
 * The Folders section's tree of the library: [tracks] under the library [folders], less what the
 * hi-res filter ([hiResOnly]) and the heart filter ([favs]: the hearted tracks' paths, null for
 * off) leave out (a folder with nothing left goes).
 */
fun libraryFolderTree(tracks: List<LibTrack>, folders: List<String>, hiResOnly: Boolean, favs: Set<String>?, order: TextOrder, hasCover: (String) -> Boolean): FolderTree =
    FolderTree.build(tracks.filter { (!hiResOnly || it.hiRes) && (favs == null || it.path in favs) }, folders, order, hasCover)

/** Whether the search [term] (lower case) is in the track's title, artist, album or file name. */
private fun trackMatches(t: LibTrack, term: String): Boolean =
    term in t.title.lowercase() || t.artist?.lowercase()?.contains(term) == true ||
        t.albumArtist?.lowercase()?.contains(term) == true || t.album?.lowercase()?.contains(term) == true ||
        term in folderName(filePath(t.path)).lowercase()

private val CUE_START = Regex("#cue:(\\d+)-")
private val SACD_TRACK = Regex("#sacd:(\\d+)$")

/** Where a track starts in its file: a CUE track's frame, a SACD image's track number; 0 for a whole file. */
private fun startInFile(path: String): Long =
    CUE_START.find(path)?.groupValues?.get(1)?.toLongOrNull()
        ?: SACD_TRACK.find(path)?.groupValues?.get(1)?.toLongOrNull()
        ?: 0L

/** A track's place in its folder: its file, that file's name as a sort key, where it starts in the file. */
private class TrackPlace(val track: LibTrack, key: (String) -> SortKey) {
    val file = filePath(track.path)
    val name = key(folderName(file))
    val start = startInFile(track.path)

    companion object {
        /** The files of a folder in name order ("2" before "10"), a CUE or SACD image's tracks in its own order. */
        val ORDER = Comparator<TrackPlace> { a, b ->
            if (a.file == b.file) {
                a.start.compareTo(b.start).takeIf { it != 0 } ?: a.track.path.compareTo(b.track.path)
            } else {
                a.name.compareTo(b.name).takeIf { it != 0 } ?: a.file.compareTo(b.file)
            }
        }
    }
}

/** The deepest folder all of [paths]' files are in (a CUE track's: its image's); null for none. */
fun commonFolder(paths: List<String>): String? {
    if (paths.isEmpty()) return null
    var common = parentOf(filePath(paths[0]))
    for (p in paths) {
        val file = filePath(p)
        while (!isInside(file, common) && parentOf(common) != common) common = parentOf(common)
    }
    return common
}
