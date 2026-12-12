package dev.local.hifi.ui.settings

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import dev.local.hifi.BuildConfig
import dev.local.hifi.R
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.SettingsBackup
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.library.PillButton
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.IOException
import java.time.LocalDate

/**
 * The settings group's rows for [SettingsBackup]: save them all to a file (the system's save
 * dialog, where the user chooses: a backup inside the app's folders would go with the app), and
 * bring them back from one, which replaces the current ones and starts the app again.
 */
@Composable
fun ColumnScope.BackupRows(player: PlayerState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val ctx = LocalContext.current.applicationContext
    val scope = rememberCoroutineScope()
    // What the last save or read said, as a key and its one value (shown in the language of
    // the moment): a name saved to, or why it failed.
    var note by rememberSaveable { mutableStateOf<String?>(null) }
    var noteValue by rememberSaveable { mutableStateOf("") }
    // A backup read and waiting for the user's yes: its text and the version that saved it.
    var pending by remember { mutableStateOf<Pair<String, String>?>(null) }

    fun say(key: String, value: String = "") {
        note = key
        noteValue = value
    }

    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            try {
                val text = withContext(Dispatchers.IO) { SettingsBackup.pack(ctx.dataDir, BuildConfig.VERSION_NAME) }
                // (Checked as a restore will check it: a backup that couldn't be restored isn't one.)
                val back = withContext(Dispatchers.IO) { SettingsBackup.read(text) }
                if (back == null || !player.backupReads(back)) throw IOException("the settings don't read back")
                val name = withContext(Dispatchers.IO) { write(ctx, uri, text) }
                say("settings.backupSaved", name)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                say("settings.backupFailed", (e.message ?: e.toString()))
            }
        }
    }
    val open = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            try {
                // (Read and checked off the main thread: a backup can be large.)
                val (text, backup) = withContext(Dispatchers.IO) { readText(ctx, uri).let { it to SettingsBackup.read(it) } }
                // (And by the core's own readers: a playlist it wouldn't read would leave none.)
                if (backup == null || backup.isEmpty || !player.backupReads(backup)) {
                    say("settings.backupNotOne")
                } else {
                    note = null
                    pending = text to backup.app
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                say("settings.backupFailed", (e.message ?: e.toString()))
            }
        }
    }

    Row(
        Modifier.fillMaxWidth().heightIn(min = 64.dp).clickable(role = Role.Button) {
            note = null
            try {
                save.launch("BitSpring settings ${LocalDate.now()}.json")
            } catch (e: ActivityNotFoundException) {
                say("settings.backupFailed", "no file dialog")
            }
        }.padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(s.t("settings.backupSave"), style = Type.bodyLarge, color = c.on)
            Text(s.t("settings.backupSaveHelp"), style = Type.body, color = c.mist, modifier = Modifier.padding(top = 2.dp))
        }
        Ic(R.drawable.ic_chevron_right, c.mist, Modifier.padding(start = 4.dp), size = 20.dp)
    }
    HorizontalDivider(Modifier.padding(horizontal = 16.dp), thickness = 1.dp, color = c.outline.copy(alpha = 0.5f))
    Row(
        Modifier.fillMaxWidth().heightIn(min = 64.dp).clickable(role = Role.Button) {
            note = null
            pending = null
            try {
                // (Any type: a file sent over a messenger or kept in the cloud comes as whatever the provider guesses.)
                open.launch(arrayOf("*/*"))
            } catch (e: ActivityNotFoundException) {
                say("settings.backupFailed", "no file picker")
            }
        }.padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(s.t("settings.backupRestore"), style = Type.bodyLarge, color = c.on, modifier = Modifier.weight(1f))
        Ic(R.drawable.ic_chevron_right, c.mist, Modifier.padding(start = 4.dp), size = 20.dp)
    }
    pending?.let { (text, version) ->
        Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 16.dp)) {
            Text(s.t("settings.backupConfirm", "version" to version.ifEmpty { "?" }), style = Type.body, color = c.on)
            Row(Modifier.padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                PillButton(s.t("settings.backupRestoreNow"), primary = true) {
                    scope.launch {
                        try {
                            withContext(Dispatchers.IO) { SettingsBackup.stage(ctx.dataDir, text) }
                            restart(ctx)
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            pending = null
                            say("settings.backupFailed", (e.message ?: e.toString()))
                        }
                    }
                }
                PillButton(s.t("pl.cancel"), primary = false) { pending = null }
            }
        }
    }
    note?.let { key ->
        val text = when (key) {
            "settings.backupSaved" -> s.t(key, "name" to noteValue)
            "settings.backupFailed" -> s.t(key, "detail" to noteValue)
            else -> s.t(key)
        }
        Text(text, style = Type.body, color = if (key == "settings.backupSaved") c.mist else c.alarm, modifier = Modifier.padding(start = 16.dp, end = 16.dp, bottom = 16.dp))
    }
}

/** [text] into the document the save dialog made; the name it has. */
private fun write(ctx: Context, uri: Uri, text: String): String {
    val resolver = ctx.contentResolver
    // "wt" where the provider has it: a backup saved over an older, longer one is cut to size.
    val out = runCatching { resolver.openOutputStream(uri, "wt") }.getOrNull() ?: resolver.openOutputStream(uri, "w")
    (out ?: throw IOException("no stream")).use { it.write(text.toByteArray()) }
    return runCatching {
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
    }.getOrNull() ?: uri.lastPathSegment.orEmpty()
}

private fun readText(ctx: Context, uri: Uri): String {
    val input = ctx.contentResolver.openInputStream(uri) ?: throw IOException("no stream")
    return input.use {
        val out = java.io.ByteArrayOutputStream()
        val buf = ByteArray(64 shl 10)
        while (true) {
            val n = it.read(buf)
            if (n < 0) break
            out.write(buf, 0, n)
            if (out.size() > SettingsBackup.MAX_BYTES) throw IOException("the file is too big for a settings backup")
        }
        out.toString(Charsets.UTF_8.name())
    }
}

/** The app from its first screen, in a new process: the next start puts the staged backup in place. */
private fun restart(ctx: Context) {
    val launch = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName) ?: throw IOException("no launch screen")
    ctx.startActivity(Intent.makeRestartActivityTask(launch.component))
    Runtime.getRuntime().exit(0)
}
