package dev.local.hifi.ui.library

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.local.hifi.core.DetailEntry
import dev.local.hifi.core.EngineError
import dev.local.hifi.core.Imported
import dev.local.hifi.core.Labels
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.PlaylistDetail
import dev.local.hifi.core.PlaylistEntry
import dev.local.hifi.core.PlaylistSummary
import dev.local.hifi.core.Removed
import dev.local.hifi.core.SERVICE_NAME
import dev.local.hifi.core.SmartRules
import dev.local.hifi.core.StreamingStatus
import dev.local.hifi.core.engineError
import dev.local.hifi.core.movedEntries
import dev.local.hifi.core.playableFrom
import dev.local.hifi.core.putBack
import dev.local.hifi.i18n.Strings
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** The smart playlist being set up: [id] null for a new one. */
data class SmartEdit(val id: String?, val name: String, val rules: SmartRules?)

/**
 * The Playlists section (Playlists.svelte's state and its work): the playlists, the one open
 * on its page, the paste form and its report, the error and note lines, rename, edit mode and
 * the entry just taken out. Kept by the shell, so leaving the tab and coming back finds the
 * same playlist open. Commands run on the app's main-thread scope; a failure shows as the
 * error line.
 */
class PlaylistsState(private val api: PlayerApi, private val scope: CoroutineScope, private val labels: Labels) {
    /** Null until they are first fetched. */
    var lists by mutableStateOf<List<PlaylistSummary>?>(null)
        private set

    /** The playlist whose page is open (its id), if any. */
    var open by mutableStateOf<String?>(null)
        private set

    /** The open playlist as last fetched. */
    var detail by mutableStateOf<PlaylistDetail?>(null)
        private set

    var streaming by mutableStateOf<StreamingStatus?>(null)
        private set

    var report by mutableStateOf<List<Imported>?>(null)
    var error by mutableStateOf<EngineError?>(null)
    var note by mutableStateOf<String?>(null)
    private var running by mutableIntStateOf(0)

    /** A command is under way (the buttons that would start another wait). */
    val busy: Boolean get() = running > 0

    var renaming by mutableStateOf(false)
    var newName by mutableStateOf("")
    var pasting by mutableStateOf(false)
    var pasteText by mutableStateOf("")
    var pasteName by mutableStateOf("")

    /** The page's edit mode: each entry gets its remove and move keys. */
    var editing by mutableStateOf(false)

    /** The entry just taken out, until it is put back or another change is made. */
    var undo by mutableStateOf<Removed?>(null)
        private set

    /** "Delete" asked once: a second tap within a few seconds deletes. */
    var confirmDelete by mutableStateOf(false)
        private set
    private var confirmTimer: Job? = null

    var smartEdit by mutableStateOf<SmartEdit?>(null)

    // ---- loading ----

    /** The lists and the open playlist again (the section shown, the library changed). */
    fun load() = work { refresh() }

    /** Whether the streaming services are signed in to (for "Find missing on …" and the paste hint). */
    fun loadStreaming() {
        scope.launch { streaming = runCatching { api.streamingStatus() }.getOrNull() }
    }

    private suspend fun refresh(keep: String? = open) {
        val all = api.playlists()
        lists = all
        if (keep != null && all.any { it.id == keep }) {
            open = keep
            detail = api.playlist(keep)
        } else {
            // (Deleted, here or elsewhere: back to the list.)
            leavePage()
        }
    }

    fun openPage(id: String) {
        if (open != id) {
            detail = null
            undo = null
            // (A page of its own on a phone: another playlist's report or note doesn't follow.)
            report = null
            note = null
        }
        open = id
        renaming = false
        editing = false
        confirmDelete = false
        work { detail = api.playlist(id) }
    }

    fun leavePage() {
        // A name being typed is kept, as the web keeps it when the field loses focus.
        if (renaming) rename()
        if (open != null) {
            report = null
            note = null
        }
        open = null
        detail = null
        renaming = false
        editing = false
        undo = null
        confirmDelete = false
    }

    // ---- playing ----

    /** What can play, from entry [from] on (and their names for the queue). */
    fun playable(from: Int = 0): Pair<List<String>, Int> {
        val (ok, start) = playableFrom(detail?.entries.orEmpty(), from)
        labels.rememberEntries(ok)
        return ok.mapNotNull(DetailEntry::uri) to start
    }

    // ---- editing ----

    private suspend fun save(entries: List<PlaylistEntry>) {
        val d = detail ?: return
        api.playlistUpdate(d.id, null, entries)
        refresh(d.id)
    }

    private fun entries(): List<PlaylistEntry> = detail?.entries.orEmpty().map(DetailEntry::entry)

    fun move(i: Int, by: Int) {
        val next = movedEntries(entries(), i, by) ?: return
        undo = null
        work { save(next) }
    }

    fun removeEntry(i: Int) {
        val d = detail ?: return
        val list = entries().toMutableList()
        if (i !in list.indices) return
        val gone = list.removeAt(i)
        undo = Removed(d.id, i, gone)
        work { save(list) }
    }

    /** Puts the entry just taken out back where it was. */
    fun putBackRemoved() {
        val u = undo ?: return
        undo = null
        val d = detail ?: return
        if (d.id != u.id) return
        work { save(putBack(entries(), u)) }
    }

    /** A new, empty playlist, open with its name ready to be typed over. */
    fun create(s: Strings) = work {
        val made = api.playlistCreate(s.t("pl.defaultName"), emptyList())
        refresh(made.id)
        newName = made.name
        renaming = true
    }

    fun saveSmart(name: String, rules: SmartRules) {
        val edit = smartEdit ?: return
        smartEdit = null
        work {
            if (edit.id != null) {
                api.playlistUpdate(edit.id, name, null, rules)
                refresh(edit.id)
            } else {
                refresh(api.playlistCreate(name, emptyList(), rules).id)
            }
        }
    }

    fun startRename() {
        newName = detail?.name ?: return
        renaming = true
    }

    /** The name typed (an empty one leaves it as it was). */
    fun rename() {
        if (!renaming) return
        renaming = false
        val d = detail ?: return
        val name = newName.trim()
        if (name.isEmpty() || name == d.name) return
        work {
            api.playlistUpdate(d.id, name, null)
            refresh(d.id)
        }
    }

    /** The first tap asks ("Really delete?" for four seconds), the second deletes. */
    fun delete() {
        val d = detail ?: return
        if (!confirmDelete) {
            confirmDelete = true
            confirmTimer?.cancel()
            confirmTimer = scope.launch {
                delay(4000)
                confirmDelete = false
            }
            return
        }
        confirmTimer?.cancel()
        confirmDelete = false
        work {
            api.playlistDelete(d.id)
            refresh(null)
        }
    }

    // ---- import / export ----

    fun importText(s: Strings) = work {
        val made = api.playlistImportText(pasteText, pasteName.trim().ifEmpty { s.t("pl.importedName") })
        report = made
        error = null
        pasting = false
        pasteText = ""
        pasteName = ""
        refresh(made.firstOrNull()?.id ?: open)
    }

    /** Into the app's own folder (a phone has no save dialog); answers the line saying where. */
    fun export(s: Strings, ext: String, onSaved: (String) -> Unit) {
        val d = detail ?: return
        work { onSaved(s.t("pl.saved", "path" to api.playlistExport(d.id, null, ext))) }
    }

    fun findMissing(s: Strings, service: String) {
        val d = detail ?: return
        val missing = d.entries.count { !it.available }
        val name = SERVICE_NAME[service] ?: service
        work {
            val n = api.streamingFindMissing(d.id, service)
            note = if (n > 0) s.tn("pl.foundOn", n, "service" to name, "missing" to s.num(missing)) else s.t("pl.foundNone", "service" to name)
            refresh(d.id)
        }
    }

    /** Runs [block] on the app's scope; its failure is the error line. While it runs, [busy]. */
    private fun work(block: suspend () -> Unit) {
        scope.launch {
            running++
            try {
                block()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = engineError(e)
            } finally {
                running--
            }
        }
    }
}
