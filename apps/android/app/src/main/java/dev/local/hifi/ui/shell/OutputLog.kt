package dev.local.hifi.ui.shell

import android.app.Activity
import android.content.ClipData
import android.content.Context
import android.content.Intent
import androidx.core.content.FileProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

private const val SUBJECT = "BitSpring output log"

/** The log files' names: [LOG_PREFIX]<millis>.txt in the cache folder. */
private const val LOG_PREFIX = "bitspring-output-log-"

/** Older log files than this go when a new one is written (the app it was sent to has read
 *  it by then). */
private const val KEEP_MS = 60 * 60 * 1000L

/** Longer than this, the log goes as a file: messengers cut a long text into many messages
 *  (Telegram's are 4096 characters), and a big text can pass Android's limit for one intent. */
private const val MAX_INLINE = 16_000

/**
 * Opens Android's share sheet with the output log (the core's `output_log`): a short one as
 * text, a longer one as a .txt file through the app's FileProvider (the cache folder, which
 * res/xml/file_paths.xml shares): a new file each time, so a send still reading the last one
 * isn't cut short. [title] heads the share sheet.
 */
suspend fun shareOutputLog(context: Context, text: String, title: String) {
    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_SUBJECT, SUBJECT)
    if (text.length <= MAX_INLINE) {
        send.putExtra(Intent.EXTRA_TEXT, text)
    } else {
        val now = System.currentTimeMillis()
        val file = File(context.cacheDir, "$LOG_PREFIX$now.txt")
        withContext(Dispatchers.IO) {
            context.cacheDir.listFiles { f -> f.name.startsWith(LOG_PREFIX) && f.name.endsWith(".txt") && now - f.lastModified() > KEEP_MS }
                ?.forEach { it.delete() }
            file.writeText(text)
        }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        send.putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        // (The grant reaches the app picked in the share sheet through the clip.)
        send.clipData = ClipData.newRawUri(SUBJECT, uri)
    }
    val chooser = Intent.createChooser(send, title)
    if (context !is Activity) chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    context.startActivity(chooser)
}
