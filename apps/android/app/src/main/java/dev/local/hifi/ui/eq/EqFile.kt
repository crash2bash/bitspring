package dev.local.hifi.ui.eq

import android.content.ActivityNotFoundException
import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.produceState
import androidx.compose.ui.platform.LocalContext
import dev.local.hifi.core.EngineError
import dev.local.hifi.i18n.LocalStrings
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.nio.file.Files

/** Bigger than any preset or backup of them: a file this size was picked by mistake. */
private const val MAX_EQ_FILE = 4L shl 20

/** The file could not be brought in; [error] says why, as the engine would. */
class EqFileError(val error: EngineError) : Exception(error.code)

/**
 * The system's file picker for an EQ file, handed to [state] as [EqualizerState.openFile].
 * Registered once, with the shell's sheets: the portrait and landscape layouts are different
 * compositions, and a launcher inside the one that is left on rotation would miss the answer.
 *
 * Any type is offered: .txt, .cfg, .json, .csv and .feq files come with whatever MIME type the
 * provider guesses, and the engine tells the format from the content anyway.
 */
@Composable
fun EqFilePicker(state: EqualizerState) {
    val ctx = LocalContext.current.applicationContext
    val s = LocalStrings.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) state.importFile({ copyForImport(ctx, uri) }, temporary = true, s)
    }
    SideEffect {
        state.openFile = {
            try {
                launcher.launch(arrayOf("*/*"))
            } catch (e: ActivityNotFoundException) {
                // (Some TVs have no document picker: pasting still works there.)
                state.error = EngineError(code = "profileUnreadable", detail = e.message ?: "no file picker")
            }
        }
    }
}

/**
 * The newest backup "Back up all presets" left in the app's own Music folder (null: none). The
 * system's picker can't open that folder (Android/data is hidden from it since Android 11), so
 * the backup is offered by itself. Looked up again when [key] changes (a backup just written).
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
