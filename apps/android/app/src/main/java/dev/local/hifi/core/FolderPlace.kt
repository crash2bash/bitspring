package dev.local.hifi.core

// Folder paths in the user's words (folderPlace.ts): on a phone "Internal storage / Music", not
// /storage/emulated/0/Music. And what the album page and the Folders sheet work out from them.

fun folderParts(path: String): List<String> = path.split('/', '\\').filter { it.isNotEmpty() }

fun folderName(path: String): String = folderParts(path).lastOrNull() ?: path

/** The folder a path is in; a root stays itself. */
fun parentOf(path: String): String {
    val cut = maxOf(path.lastIndexOf('/'), path.lastIndexOf('\\'))
    if (cut < 0) return path
    return if (cut == 0) path.substring(0, 1) else path.substring(0, cut)
}

/** Whether [path] is [folder] or something inside it ("/a/bc" is not inside "/a/b"). */
fun isInside(path: String, folder: String): Boolean {
    if (path == folder) return true
    val f = if (folder.endsWith('/') || folder.endsWith('\\')) folder else folder + if ('\\' in folder) "\\" else "/"
    return path.startsWith(f)
}

/** The storage a path is on: internal, or a card or USB drive by its id ([key]), and the folders
 *  below that storage's root. */
data class Volume(val key: String, val internal: Boolean, val inside: List<String>)

private val STORAGE = Regex("^/storage/(emulated/\\d+|[^/]+)(/.*)?$")

/** Android's storage of [path]; null for any other path. */
fun volumeOf(path: String): Volume? {
    val m = STORAGE.find(path) ?: return null
    val key = m.groupValues[1]
    return Volume(key, key.startsWith("emulated/"), folderParts(m.groupValues[2]))
}

/** A whole path as one line: "Internal storage / Music / Kaleo". [label]: the storage's name. */
fun folderLabel(path: String, label: (Volume) -> String): String {
    val v = volumeOf(path) ?: return path
    return (listOf(label(v)) + v.inside).joinToString(" / ")
}

/**
 * The folder all of an album's files are in, when it is one that can be skipped: inside a
 * library folder, not one itself (those are handled in the Folders sheet). Null otherwise.
 */
fun albumFolder(paths: List<String>, libraryFolders: List<String>): String? {
    if (paths.isEmpty()) return null
    var common = parentOf(paths[0])
    for (p in paths) {
        while (!isInside(p, common) && parentOf(common) != common) common = parentOf(common)
    }
    val inLibrary = libraryFolders.any { it != common && isInside(common, it) }
    return if (inLibrary && common !in libraryFolders) common else null
}

/**
 * Android: the album is one long file (20 minutes or more) in a folder whose CUE sheets Android
 * hides: most likely a CD ripped to one file whose sheet the app can't see. The outermost library
 * folder that holds it, or null, also when it is in a folder already [granted].
 */
private fun hidingFolder(tracks: List<LibTrack>, hidden: List<String>, granted: List<String>): String? {
    if (tracks.size != 1 || tracks[0].duration < 20 * 60) return null
    val path = tracks[0].path
    // Already given (a folder inside a whole storage), or the app's own folder: its sheets are read.
    if ("/Android/data/" in path || granted.any { isInside(path, it) }) return null
    return hidden.filter { isInside(path, it) }.minByOrNull { it.length }
}

/** Android most likely hides the album's CUE sheet ([hidingFolder]): what "All files access"
 *  would show, wherever the file lies. */
fun sheetHidden(tracks: List<LibTrack>, hidden: List<String>, granted: List<String> = emptyList()): Boolean =
    hidingFolder(tracks, hidden, granted) != null

/** The folder to ask the picker for to see that sheet: the library folder that holds the album,
 *  or the one below a storage's root ([pickable]). Null when there is none to ask for. */
fun sheetFolder(tracks: List<LibTrack>, hidden: List<String>, granted: List<String> = emptyList()): String? =
    hidingFolder(tracks, hidden, granted)?.let { pickable(it, tracks[0].path) }

/**
 * The folder to ask the system's picker for, for [path] in library folder [folder]: the folder
 * itself, unless it is one the picker won't give (Android 11 and later): a storage's root (the
 * library scans each whole) or its Download folder. Then the folder below them that [path] is
 * in ("Internal storage / Music"); null if [path] lies right in one of them.
 */
fun pickable(folder: String, path: String): String? {
    val v = volumeOf(folder) ?: return folder
    val inside = volumeOf(path)?.inside ?: return folder
    // (The levels below the storage's root that the folder to ask for has.)
    var depth = maxOf(v.inside.size, 1)
    if ((v.inside.firstOrNull() ?: inside.firstOrNull()) == "Download") depth = maxOf(depth, 2)
    if (depth == v.inside.size) return folder
    // The path's last part is the file.
    if (inside.size - 1 < depth) return null
    return "/storage/${v.key}/" + inside.take(depth).joinToString("/")
}

/** A storage's root ("Internal storage", a card): the picker won't give it (see [pickable]). */
fun isStorageRoot(path: String): Boolean = volumeOf(path)?.inside?.isEmpty() == true

/** A library folder skipped inside another: the nearest library folder that holds it. */
fun homeOf(skipped: String, folders: List<String>): String? =
    folders.filter { it != skipped && isInside(skipped, it) }.maxByOrNull { it.length }

/** A skipped folder as its row's chip names it: the way down from the row's folder ("Podcasts / Old"). */
fun below(skipped: String, folder: String): String = folderParts(skipped.substring(minOf(folder.length, skipped.length))).joinToString(" / ")

/** A row of the Folders sheet. */
data class FolderRow(
    val path: String,
    /** The app's own folder (Android/data/…): named for what it is. */
    val own: Boolean,
    /** A phone's own folder: it can be skipped, not removed. */
    val fixed: Boolean,
    /** Skipped as a whole. */
    val off: Boolean,
    /** The folders inside it that are skipped. */
    val except: List<String>,
    /** Android hides the CUE sheets in it: the app needs the folder from the system's picker. */
    val hidden: Boolean,
    val volume: Volume?,
)

/** The Folders sheet's groups: the folders under their storage, in the library's order. */
data class FolderGroup(val key: String, val volume: Volume?, val rows: List<FolderRow>)

fun folderGroups(status: LibraryStatus): List<FolderGroup> {
    val out = LinkedHashMap<String, MutableList<FolderRow>>()
    val vols = HashMap<String, Volume?>()
    for (path in status.folders) {
        val vol = volumeOf(path)
        val key = vol?.key ?: ""
        vols.putIfAbsent(key, vol)
        val fixed = path in status.fixed
        val off = path in status.skipped
        out.getOrPut(key) { ArrayList() }.add(
            FolderRow(
                path = path,
                own = fixed && "/Android/data/" in path,
                fixed = fixed,
                off = off,
                except = status.skipped.filter { homeOf(it, status.folders) == path },
                hidden = !off && path in status.hidden,
                volume = vol,
            ),
        )
    }
    return out.map { (k, rows) -> FolderGroup(k, vols[k], rows) }
}

/** How many removable storages hold library folders: with two or more, each is told apart by its id. */
fun removableCount(status: LibraryStatus): Int = status.folders.mapNotNull { volumeOf(it) }.filter { !it.internal }.map { it.key }.toSet().size
