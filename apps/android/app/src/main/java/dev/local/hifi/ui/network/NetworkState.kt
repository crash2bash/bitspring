package dev.local.hifi.ui.network

import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.local.hifi.core.EngineError
import dev.local.hifi.core.FolderSort
import dev.local.hifi.core.Labels
import dev.local.hifi.core.NetEntry
import dev.local.hifi.core.NetPin
import dev.local.hifi.core.NetServer
import dev.local.hifi.core.PinStep
import dev.local.hifi.core.netPins
import dev.local.hifi.core.withPin
import dev.local.hifi.core.withoutPin
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.UiSettings
import dev.local.hifi.core.engineError
import dev.local.hifi.core.foldersFirst
import dev.local.hifi.core.label
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** A folder opened on a server ([folder] null: its top), with its entries once they are in. */
data class NetLevel(val folder: String?, val title: String, val entries: List<NetEntry>? = null) {
    /** Where its list is kept scrolled to ("server|folder"). */
    fun key(server: NetServer) = server.id + "|" + folder.orEmpty()
}

/**
 * The SMB form ("Add a computer", or the sign-in a share asked for): what is typed, whether it
 * is being checked, and what the server said. [server]: the computer that asked for a sign-in
 * (its host filled in), whose folder opens once it takes the account.
 */
data class SmbForm(
    val host: String = "",
    val user: String = "",
    val password: String = "",
    val share: String = "",
    val name: String = "",
    val server: NetServer? = null,
    val busy: Boolean = false,
    val error: EngineError? = null,
)

/**
 * The Network tab's state (docs/network-sources.md): the media servers and computers known and
 * the search for more, the server open with the folders opened in it (each with its entries, so
 * Back shows the one above at once), the SMB form, and what the last command said.
 */
class NetworkState(
    private val api: PlayerApi,
    private val scope: CoroutineScope,
    private val labels: Labels,
    private val player: PlayerState,
    private val settings: UiSettings,
) {
    /** The order of a folder's tracks on a media server: the server's own, or as the Tracks list sorts. */
    var sort: FolderSort
        get() = FolderSort.of(settings.string("net.sort", FolderSort.Name.id)).takeIf { it in FolderSort.network } ?: FolderSort.Name
        set(v) = settings.putString("net.sort", v.id)

    var servers by mutableStateOf<List<NetServer>>(emptyList())
        private set
    /** A search of the network runs (about 3 s). */
    var searching by mutableStateOf(false)
        private set
    /** A search has ended at least once (until then an empty list says nothing). */
    var searched by mutableStateOf(false)
        private set
    /** The server open; null: the list of servers. */
    var server by mutableStateOf<NetServer?>(null)
        private set
    /** The folders opened on [server], its top first. */
    var path by mutableStateOf<List<NetLevel>>(emptyList())
        private set
    var loading by mutableStateOf(false)
        private set
    var error by mutableStateOf<EngineError?>(null)
        private set
    var form by mutableStateOf<SmbForm?>(null)
        private set

    /** Each folder's place in its list, for coming back to it. */
    val scrolls = HashMap<String, Pair<Int, Int>>()

    val level: NetLevel? get() = path.lastOrNull()

    /** When the last search ended ([SystemClock.elapsedRealtime]). */
    private var searchedAt = 0L
    /** Only the latest folder asked for may change the list or the error. */
    private var requestId = 0

    /** The tab opened: the servers known at once, then a search, unless one has just been made. */
    fun opened() {
        scope.launch { runCatching { api.networkServers() }.getOrNull()?.let { servers = ordered(it) } }
        if (!searched || SystemClock.elapsedRealtime() - searchedAt > RESEARCH_MS) search()
    }

    /** Look for servers on the network ("Search again"). */
    fun search() {
        if (searching) return
        searching = true
        scope.launch {
            try {
                servers = ordered(api.networkDiscover())
                if (server == null) error = null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (server == null) error = engineError(e)
            } finally {
                searching = false
                searched = true
                searchedAt = SystemClock.elapsedRealtime()
            }
        }
    }

    // Those seen now first, each group in the core's order.
    private fun ordered(list: List<NetServer>) = list.filter { it.online } + list.filter { !it.online }

    private suspend fun reloadServers() {
        runCatching { api.networkServers() }.getOrNull()?.let { servers = ordered(it) }
    }

    fun open(s: NetServer) {
        server = s
        path = listOf(NetLevel(null, s.name))
        load()
    }

    // ---- folders pinned ----

    /** The folders pinned to the top of the server list. */
    val pins: List<NetPin> get() = settings.netPins

    /** What pinning the open folder ([entry] null) or a folder listed in it keeps; null: the server's top. */
    private fun pinOf(entry: NetEntry?): NetPin? {
        val s = server ?: return null
        val steps = path.drop(1).mapNotNull { lv -> lv.folder?.let { PinStep(it, lv.title) } } + listOfNotNull(entry?.let { PinStep(it.id, it.title) })
        return if (steps.isEmpty()) null else NetPin(s.id, s.kind, s.name, steps)
    }

    /** Whether the open folder ([entry] null) or one listed in it is pinned; null: it can't be (a server's top). */
    fun pinned(entry: NetEntry? = null): Boolean? = pinOf(entry)?.let { p -> pins.any { it.isOf(p.server, p.folder) } }

    /** The folders of the open server that are pinned, by id: for its rows, read once. */
    fun pinnedHere(): Set<String> = server?.let { s -> pins.filter { it.server == s.id }.mapTo(HashSet()) { it.folder } }.orEmpty()

    /** Pin the open folder ([entry] null) or one listed in it, or unpin it. */
    fun togglePin(entry: NetEntry? = null) {
        val p = pinOf(entry) ?: return
        settings.netPins = if (pinned(entry) == true) withoutPin(pins, p.server, p.folder) else withPin(pins, p)
    }

    fun unpin(pin: NetPin) {
        settings.netPins = withoutPin(pins, pin.server, pin.folder)
    }

    /** A pinned folder opened, the folders above it on the path (each loaded when gone up to). */
    fun openPin(pin: NetPin) {
        val s = servers.find { it.id == pin.server } ?: NetServer(pin.server, pin.kind, pin.serverName, saved = true, online = false)
        server = s
        path = listOf(NetLevel(null, s.name)) + pin.path.map { NetLevel(it.folder, it.title) }
        load()
    }

    fun openFolder(e: NetEntry) {
        if (server == null) return
        path = path + NetLevel(e.id, e.title)
        load()
    }

    /** To the folder at [index] of the path (0: the server's top). */
    fun goTo(index: Int) {
        if (index !in path.indices || index == path.lastIndex) return
        path = path.take(index + 1)
        settle()
    }

    /** Up a folder; from a server's top, back to the list of servers. */
    fun up() {
        if (path.size > 1) {
            path = path.dropLast(1)
            settle()
        } else {
            close()
        }
    }

    /** Back to the list of servers. */
    fun close() {
        server = null
        path = emptyList()
        clearRequest()
    }

    // A folder come back to: its entries were kept (else, as after an error, asked for again).
    private fun settle() {
        clearRequest()
        if (level?.entries == null) load()
    }

    private fun clearRequest() {
        requestId++
        loading = false
        error = null
    }

    /** The open folder's entries, asked for (again). */
    fun load() {
        val s = server ?: return
        val lv = level ?: return
        val id = ++requestId
        loading = true
        error = null
        scope.launch {
            try {
                val entries = foldersFirst(api.networkBrowse(s.id, lv.folder))
                if (id == requestId) path = path.dropLast(1) + lv.copy(entries = entries)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (id != requestId) return@launch
                val err = engineError(e)
                error = err
                // A share that wants a sign-in: the form, its host filled in; the folder opens
                // once the server takes the account (the error stays under it, with a way back
                // to the form, if it is closed).
                if (err.code == "networkLogin" && s.smb) signIn(s)
            } finally {
                if (id == requestId) loading = false
            }
        }
    }

    // The queue knows network tracks by their address: their names go to the labels first.
    fun play(tracks: List<NetEntry>, i: Int) {
        labels.remember(tracks.map { it.label() })
        player.playPaths(tracks.map { it.id }, i)
    }

    fun shuffle(tracks: List<NetEntry>) {
        labels.remember(tracks.map { it.label() })
        player.playShuffled(tracks.map { it.id })
    }

    fun enqueue(tracks: List<NetEntry>) {
        labels.remember(tracks.map { it.label() })
        player.enqueue(tracks.map { it.id })
    }

    // ---- computers with shared folders ----

    /** "Add a computer": the form, empty. */
    fun addComputer() {
        form = SmbForm()
    }

    /** A computer's user name and password, to give or change: the form with its address and name,
     *  and the share of the folder open on it (a pinned one, restored on another phone, comes without
     *  its server's saved share: one that hides its list of shares needs it named). */
    fun signIn(s: NetServer) {
        val share = path.getOrNull(1)?.folder?.takeIf { server?.id == s.id }?.substringBefore('/').orEmpty()
        // (By the name in the list only: a pin restored from a backup brings a name of its own, and
        // an account is given to the computer at the address.)
        val asked = if (servers.any { it.id == s.id }) s else s.copy(name = s.host)
        form = SmbForm(host = s.host, name = asked.name.takeIf { it != s.host }.orEmpty(), share = share, server = asked)
    }

    fun editForm(change: SmbForm.() -> SmbForm) {
        form = form?.let { if (it.busy) it else it.change() }
    }

    fun closeForm() {
        form = null
    }

    /** The form sent: the computer is checked with the account and, if it takes it, saved. */
    fun submitForm() {
        val f = form ?: return
        if (f.busy || f.host.isBlank()) return
        form = f.copy(busy = true, error = null)
        scope.launch {
            try {
                val saved = api.networkAddSmb(
                    host = f.host.trim(),
                    user = f.user.trim(),
                    password = f.password,
                    name = f.name.trim().ifEmpty { null },
                    share = f.share.trim().ifEmpty { null },
                )
                form = null
                reloadServers()
                // Asked for by a share: what was being opened opens now. Added by hand: its shares.
                val open = server
                if (f.server != null && open != null && open.id.equals(saved.id, ignoreCase = true)) {
                    server = saved
                    load()
                } else if (f.server == null) {
                    open(saved)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                form = form?.copy(busy = false, error = engineError(e))
            }
        }
    }

    /** A saved server forgotten (a computer's password with it). */
    fun forget(s: NetServer) {
        scope.launch {
            // (Not written away: it says why, and stays listed as the core still has it.)
            runCatching { api.networkForget(s.id) }.onFailure { error = engineError(it) }.onSuccess {
                // Its folders pinned go with it: they would open as a guest, or not at all.
                settings.netPins = pins.filter { it.server != s.id }
            }
            if (server?.id == s.id) close()
            reloadServers()
        }
    }

    private companion object {
        /** Coming back to the tab within this long, the last search's list stands. */
        const val RESEARCH_MS = 30_000L
    }
}
