package dev.local.hifi

import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import java.io.File

/**
 * CUE sheets Android hides from us (Rust: android_media.rs, crates/engine/src/cue.rs).
 *
 * Under the audio and image permissions an app sees only audio and image files of shared
 * storage: an album ripped to one file shows its image but not the `.cue` next to it, and plays
 * as one long track. A folder the user gave the app through the system's folder picker can be
 * read whole, but only through the picker's grant (content:// URIs), never by path. So the
 * sheets in such folders are copied out, each to `<into><its own path>`, where the scanner looks
 * for what it can't see.
 */
object HiddenSheets {
  private const val AUTHORITY = "com.android.externalstorage.documents"
  /** A sheet is text of a few kilobytes; anything bigger is something else. */
  private const val MAX_BYTES = 1L shl 20

  /** A folder the user gave us: its grant, and where it is on disk. */
  private class Tree(val uri: Uri, val volume: String, val volumeRoot: String, val path: String)

  /** Where a storage volume is mounted: `primary` is internal storage, other ids are memory
   *  cards and USB drives under /storage (the same rule as folders.rs `tree_uri_path`). */
  private fun volumeRoot(volume: String): String? = when {
    volume == "primary" -> Environment.getExternalStorageDirectory().absolutePath
    volume.isNotEmpty() && volume.all { it.isLetterOrDigit() || it == '-' } -> "/storage/$volume"
    else -> null
  }

  private fun trees(ctx: Context): List<Tree> =
    ctx.contentResolver.persistedUriPermissions.filter { it.isReadPermission }.mapNotNull { grant ->
      val uri = grant.uri
      if (uri.authority != AUTHORITY) return@mapNotNull null
      val id = try { DocumentsContract.getTreeDocumentId(uri) } catch (_: Exception) { return@mapNotNull null }
      val volume = id.substringBefore(':', "")
      val inside = id.substringAfter(':', "").trim('/')
      val root = volumeRoot(volume) ?: return@mapNotNull null
      Tree(uri, volume, root, if (inside.isEmpty()) root else "$root/$inside")
    }

  /** The folders the user gave us, as paths. */
  @JvmStatic
  fun granted(ctx: Context): Array<String> = trees(ctx).map { it.path }.toTypedArray()

  /** The picker's starting place for `path` (a folder on a volume), or null. */
  fun documentUri(path: String): Uri? {
    val primary = Environment.getExternalStorageDirectory().absolutePath
    val (volume, root) = when {
      path == primary || path.startsWith("$primary/") -> "primary" to primary
      path.startsWith("/storage/") -> path.removePrefix("/storage/").substringBefore('/').let { it to "/storage/$it" }
      else -> return null
    }
    return DocumentsContract.buildDocumentUri(AUTHORITY, "$volume:${path.removePrefix(root).trim('/')}")
  }

  /**
   * Copy the sheets in each of `dirs` that a grant covers to `into` + the sheet's path, and drop
   * the copies of sheets no longer there. Returns the folders that were looked at (the others
   * have no grant, or couldn't be read). Blocks: call it off the UI thread.
   */
  @JvmStatic
  fun copy(ctx: Context, dirs: Array<String>, into: String): Array<String> {
    val trees = trees(ctx)
    if (trees.isEmpty()) return emptyArray()
    val resolver = ctx.contentResolver
    val looked = ArrayList<String>()
    for (dir in dirs) {
      val tree = trees.firstOrNull { dir == it.path || dir.startsWith(it.path + "/") } ?: continue
      val doc = "${tree.volume}:${dir.removePrefix(tree.volumeRoot).trim('/')}"
      val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree.uri, doc)
      val copies = File(into + dir)
      val kept = HashSet<String>()
      try {
        val columns = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_SIZE, Document.COLUMN_MIME_TYPE)
        resolver.query(children, columns, null, null, null)?.use { c ->
          while (c.moveToNext()) {
            val name = c.getString(1) ?: continue
            if (name.startsWith(".") || !name.endsWith(".cue", ignoreCase = true)) continue
            if (c.getString(3) == Document.MIME_TYPE_DIR || c.getLong(2) > MAX_BYTES) continue
            copies.mkdirs()
            val part = File(copies, ".$name.part")
            resolver.openInputStream(DocumentsContract.buildDocumentUriUsingTree(tree.uri, c.getString(0)))?.use { input ->
              part.outputStream().use { input.copyTo(it) }
            } ?: continue
            if (part.renameTo(File(copies, name))) kept += name
          }
        } ?: continue
      } catch (_: Exception) {
        // A folder gone since the walk, or a grant taken back in the system's settings.
        continue
      }
      // (folders in there hold the copies for the folders inside this one)
      copies.listFiles()?.forEach { if (it.isFile && it.name !in kept) it.delete() }
      looked += dir
    }
    return looked.toTypedArray()
  }
}
