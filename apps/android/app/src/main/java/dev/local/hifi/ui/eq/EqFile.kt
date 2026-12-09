package dev.local.hifi.ui.eq

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContract
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import dev.local.hifi.core.EngineError
import dev.local.hifi.i18n.LocalStrings
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.nio.file.Files

/** Bigger than any preset or backup of them: a file this size was picked by mistake. */
private const val MAX_EQ_FILE = 4L shl 20

/** The file could not be brought in; [error] says why, as the engine would. */
class EqFileError(val error: EngineError) : Exception(error.code)

/** What the save dialog is to save: the name it suggests, the file's type and its text. */
class EqSave(val name: String, val mime: String, val text: String)

/** ACTION_CREATE_DOCUMENT with the type of each file (the stock contract fixes one type). */
private class CreateEqDocument : ActivityResultContract<EqSave, Uri?>() {
    override fun createIntent(context: Context, input: EqSave): Intent =
        Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType(input.mime).putExtra(Intent.EXTRA_TITLE, input.name)

    override fun parseResult(resultCode: Int, intent: Intent?): Uri? = intent?.data?.takeIf { resultCode == Activity.RESULT_OK }
}

/**
 * The system's file dialogs for EQ files, handed to [state]: the picker to import one
 * ([EqualizerState.openFile]) and the save dialog to export or back up ([EqualizerState.saveFile]).
 * Registered once, with the shell's sheets: the portrait and landscape layouts are different
 * compositions, and a launcher inside the one that is left on rotation would miss the answer.
 *
 * Any type is offered to import: .txt, .cfg, .json, .csv and .feq files come with whatever MIME
 * type the provider guesses, and the engine tells the format from the content anyway.
 */
@Composable
fun EqFilePicker(state: EqualizerState) {
    val ctx = LocalContext.current.applicationContext
    val s = LocalStrings.current
    val open = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) state.importFile({ copyForImport(ctx, uri) }, temporary = true, s)
    }
    // What the open save dialog is saving: it hands back only the document.
    val pending = remember { mutableStateOf<EqSave?>(null) }
    val save = rememberLauncherForActivityResult(CreateEqDocument()) { uri ->
        val what = pending.value
        pending.value = null
        if (uri == null) return@rememberLauncherForActivityResult
        if (what == null) {
            // The app was gone meanwhile and the text with it: no empty file left behind, and
            // word that nothing was saved. Only an empty document goes: one the listener chose
            // to replace (an earlier backup) is left as it was.
            if (documentSize(ctx, uri) == 0L) runCatching { DocumentsContract.deleteDocument(ctx.contentResolver, uri) }
            state.error = EngineError(code = "writeFailed", detail = "the app was restarted while the save dialog was open")
            return@rememberLauncherForActivityResult
        }
        state.saved(what, { text -> writeDocument(ctx, uri, text) }, s)
    }
    SideEffect {
        state.openFile = {
            try {
                open.launch(arrayOf("*/*"))
            } catch (e: ActivityNotFoundException) {
                // (Some TVs have no document picker: pasting still works there.)
                state.error = EngineError(code = "profileUnreadable", detail = e.message ?: "no file picker")
            }
        }
        state.saveFile = saveFile@{ what ->
            // One dialog at a time: a second export tapped while the first was being prepared
            // would take its slot and have its text written into the first one's document.
            if (pending.value != null) return@saveFile true
            try {
                pending.value = what
                save.launch(what)
                true
            } catch (e: ActivityNotFoundException) {
                pending.value = null
                false
            }
        }
    }
}

/** The document's size as its provider gives it; null where it gives none. */
private fun documentSize(ctx: Context, uri: Uri): Long? = runCatching {
    ctx.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { c ->
        if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else null
    }
}.getOrNull()

/** [text] into the document the save dialog made (replacing what was there); the name it has. */
private suspend fun writeDocument(ctx: Context, uri: Uri, text: String): String = withContext(Dispatchers.IO) {
    val resolver = ctx.contentResolver
    try {
        // "wt" where the provider has it (some, Drive among them, only take "w": fine for a new,
        // empty document, but "w" needn't cut an earlier, longer backup it replaces short).
        val out = runCatching { resolver.openOutputStream(uri, "wt") }.getOrNull()
            ?: if ((documentSize(ctx, uri) ?: 0L) > 0L) {
                throw IOException("this place can't replace the file: save it under a new name")
            } else {
                resolver.openOutputStream(uri, "w")
            }
        (out ?: throw IOException("no stream")).use { it.write(text.toByteArray()) }
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        throw EqFileError(EngineError(code = "writeFailed", detail = e.message ?: e.toString()))
    }
    runCatching {
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
    }.getOrNull() ?: uri.lastPathSegment.orEmpty()
}

/**
 * The newest backup in the app's own Music folder (null: none): where "Back up all presets" put
 * it before it asked where (0.28.x), and still puts it on a device with no save dialog. The
 * system's picker can't open that folder (Android/data is hidden from it since Android 11), so
 * the copy is offered by itself ("Restore the copy kept in the app"). Looked up again when [key] changes (a backup just written).
 */
@Composable
fun rememberEqBackup(key: Any?): State<File?> {
    val ctx = LocalContext.current.applicationContext
    return produceState<File?>(null, key) {
        value = withContext(Dispatchers.IO) { runCatching { findBackup(ctx) }.getOrNull() }
    }
}

/** A backup is the engine's lossless JSON (`"format": "hifi-eq"`). A backup of several presets is
 *  "BitSpring EQ.json", and it wins: one preset exported as JSON is the same kind of file, named
 *  after that preset, and must not stand in for the whole set. With no such file (a backup made
 *  when there was a single preset takes that preset's name), the newest of the rest. */
private fun findBackup(ctx: Context): File? {
    val dir = ctx.getExternalFilesDir(Environment.DIRECTORY_MUSIC) ?: return null
    val backups = dir.listFiles { f -> f.isFile && f.name.endsWith(".json", ignoreCase = true) && f.length() in 1..MAX_EQ_FILE }
        ?.filter { f ->
            val head = f.inputStream().use { input -> ByteArray(256).let { b -> String(b, 0, input.read(b).coerceAtLeast(0)) } }
            head.contains("\"hifi-eq\"")
        }
        .orEmpty()
    return backups.find { it.name == "BitSpring EQ.json" } ?: backups.maxByOrNull { it.lastModified() }
}

/** The document into the cache under its own name (the engine names the preset after it), in a
 *  folder of its own so two imports of same-named files never share a copy. */
private suspend fun copyForImport(ctx: Context, uri: Uri): File = withContext(Dispatchers.IO) {
    val resolver = ctx.contentResolver
    val shown = runCatching {
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }
    }.getOrNull()
    // Only the last part of the name, without anything that would leave the folder.
    val name = shown?.substringAfterLast('/')?.trim()?.takeIf { it.isNotEmpty() && it != "." && it != ".." } ?: "EQ.txt"
    val root = File(ctx.cacheDir, "eq-import").apply { mkdirs() }
    val dir = Files.createTempDirectory(root.toPath(), "pick").toFile()
    val file = File(dir, name)
    try {
        val input = resolver.openInputStream(uri) ?: throw unreadable("no data")
        input.use { from ->
            file.outputStream().use { to ->
                val buf = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val n = from.read(buf)
                    if (n < 0) break
                    total += n
                    if (total > MAX_EQ_FILE) throw EqFileError(EngineError(code = "eqFormat"))
                    to.write(buf, 0, n)
                }
            }
        }
    } catch (e: Throwable) {
        dir.deleteRecursively()
        throw when (e) {
            is EqFileError, is CancellationException -> e
            is Exception -> unreadable(e.message ?: e.toString())
            else -> e
        }
    }
    file
}

private fun unreadable(detail: String) = EqFileError(EngineError(code = "profileUnreadable", detail = detail))
