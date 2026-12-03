package dev.local.hifi.ui.streaming

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.local.hifi.core.EngineError
import dev.local.hifi.core.Imported
import dev.local.hifi.core.Labels
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.SAlbum
import dev.local.hifi.core.SERVICES
import dev.local.hifi.core.SPlaylist
import dev.local.hifi.core.STrack
import dev.local.hifi.core.SearchResult
import dev.local.hifi.core.StreamingAccount
import dev.local.hifi.core.StreamingStatus
import dev.local.hifi.core.UiSettings
import dev.local.hifi.core.engineError
import dev.local.hifi.core.label
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable

/** A page over the lists: an album or a playlist of the service, with its tracks. */
sealed interface StreamPage {
    val tracks: List<STrack>
    data class AlbumPage(val album: SAlbum, override val tracks: List<STrack>) : StreamPage
    data class PlaylistPage(val playlist: SPlaylist, override val tracks: List<STrack>) : StreamPage
}

/** The `streaming-login` event: the sign-in page to show, and the address it ends at. */
@Serializable
data class LoginPage(val url: String, val redirect: String)

/**
 * The Streaming tab's state (Streaming.svelte and the page's part of it): whether the build has
 * the services and who is signed in, the service and the section picked (kept, as the web keeps
 * them), the search with its results, the favourites, the playlists, an open album or playlist,
 * the sign-in with its page, and what the last command said.
 */
class StreamingState(
    private val api: PlayerApi,
    private val scope: CoroutineScope,
    private val settings: UiSettings,
    private val labels: Labels,
    private val player: PlayerState,
) {
    /** Null until known; `available` false in a build without the services. */
    var status by mutableStateOf<StreamingStatus?>(null)
        private set
    var service by mutableStateOf(settings.string("stream.service", "qobuz").takeIf { it in SERVICES } ?: "qobuz")
        private set
    var tab by mutableStateOf(settings.string("stream.tab", "search").takeIf { it in TABS } ?: "search")
        private set
    var query by mutableStateOf("")
    var results by mutableStateOf<SearchResult?>(null)
        private set
    var favorites by mutableStateOf<List<SAlbum>?>(null)
        private set
    var lists by mutableStateOf<List<SPlaylist>?>(null)
        private set
    var open by mutableStateOf<StreamPage?>(null)
        private set
    var loading by mutableStateOf(false)
        private set
    var error by mutableStateOf<EngineError?>(null)
        private set
    /** "Saved a copy": what was imported, until hidden. */
    var note by mutableStateOf<Imported?>(null)
    var signingIn by mutableStateOf(false)
        private set
    /** The sign-in page to show (the core waits for its answer). */
    var login by mutableStateOf<LoginPage?>(null)
        private set

    val account: StreamingAccount? get() = status?.accounts?.find { it.service == service }
    val signedIn: Boolean get() = account?.signedIn == true

    /** What the lists were loaded for: another service or account, and they belong to the old one. */
    private var shownFor = ""
    /** Only the current screen's latest request may update its results or error. */
    private var catalogueRequestId = 0

    init {
        scope.launch {
            api.events.collect { e ->
                if (e.name == "streaming-login") {
                    runCatching { PlayerApi.json.decodeFromString(LoginPage.serializer(), e.payloadJson) }.getOrNull()?.let { login = it }
                }
            }
        }
    }

    fun refresh() {
        scope.launch {
            // (No answer: as a build without the services, the tab stays away.)
            status = runCatching { api.streamingStatus() }.getOrNull() ?: StreamingStatus(available = false)
            follow()
        }
    }

    /** A different service or sign-in: what was shown is cleared, and the section loads for the new one. */
    private fun follow() {
        val key = "$service|$signedIn"
        if (key == shownFor) return
        shownFor = key
        results = null
        favorites = null
        lists = null
        open = null
        clearCatalogueRequest()
        if (signedIn) loadTab()
    }

    fun pickService(next: String) {
        service = next
        settings.putString("stream.service", next)
        follow()
    }

    fun pickTab(next: String) {
        tab = next
        settings.putString("stream.tab", next)
        open = null
        clearCatalogueRequest()
        loadTab()
    }

    private fun clearCatalogueRequest() {
        catalogueRequestId++
        loading = false
        error = null
    }

    private fun <T> launchCatalogueRequest(request: suspend () -> T, onSuccess: (T) -> Unit) {
        val id = ++catalogueRequestId
        loading = true
        error = null
        scope.launch {
            try {
                val result = request()
                if (id == catalogueRequestId) onSuccess(result)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (id == catalogueRequestId) error = engineError(e)
            } finally {
                if (id == catalogueRequestId) loading = false
            }
        }
    }

    fun loadTab() {
        if (!signedIn) return
        val svc = service
        when (tab) {
            "favorites" -> if (favorites == null) {
                launchCatalogueRequest({ api.streamingFavorites(svc) }) { favorites = it }
            }
            "playlists" -> if (lists == null) {
                launchCatalogueRequest({ api.streamingPlaylists(svc) }) { lists = it }
            }
        }
    }

    fun search() {
        val q = query.trim()
        if (q.isEmpty()) return
        open = null
        val svc = service
        launchCatalogueRequest({ api.streamingSearch(svc, q) }) { results = it }
    }

    fun openAlbum(a: SAlbum) {
        val svc = service
        launchCatalogueRequest({ api.streamingAlbum(svc, a.id) }) { page ->
            val album = page.album.copy(cover = page.album.cover ?: a.cover)
            open = StreamPage.AlbumPage(album, page.tracks)
        }
    }

    fun openPlaylist(p: SPlaylist) {
        val svc = service
        launchCatalogueRequest({ api.streamingPlaylist(svc, p.id) }) { page ->
            val playlist = p.copy(
                name = page.playlist.name.ifEmpty { p.name },
                cover = page.playlist.cover ?: p.cover,
                owner = page.playlist.owner ?: p.owner,
                trackCount = page.tracks.size,
            )
            open = StreamPage.PlaylistPage(playlist, page.tracks)
        }
    }

    fun back() {
        open = null
        clearCatalogueRequest()
    }

    // The queue knows streamed tracks by their uri: their names go to the labels first.
    fun play(list: List<STrack>, i: Int) {
        labels.remember(list.map { it.label() })
        player.playPaths(list.map { it.uri }, i)
    }

    fun shuffle(list: List<STrack>) {
        labels.remember(list.map { it.label() })
        player.playShuffled(list.map { it.uri })
    }

    fun enqueue(list: List<STrack>) {
        labels.remember(list.map { it.label() })
        player.enqueue(list.map { it.uri })
    }

    /** The service's sign-in page opens (the `streaming-login` event); this waits until the page
     *  answers or is closed. A closed page is no error. */
    fun signIn() {
        if (signingIn) return
        signingIn = true
        error = null
        val svc = service
        scope.launch {
            try {
                api.streamingLogin(svc)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                val err = engineError(e)
                if (err.code != "signInCancelled") error = err
            } finally {
                signingIn = false
                // The core has its answer, whichever way it ended: the page goes.
                login = null
            }
            refresh()
        }
    }

    /** The sign-in page went to the address the sign-in waits for. */
    fun loginRedirected(url: String) {
        // (A debug build's test page: no sign-in waits for it, so the page goes now.)
        if (!signingIn) login = null
        scope.launch { runCatching { api.streamingLoginResult(url) } }
    }

    /** The sign-in page was closed by the user. */
    fun loginClosed() {
        login = null
        scope.launch { runCatching { api.streamingLoginResult(null) } }
    }

    /** Debug builds: the sign-in page at a test address, as if the core had asked (see SignInSheet). */
    fun pretendLogin(page: LoginPage?) {
        login = page
    }

    fun signOut() {
        val svc = service
        scope.launch {
            runCatching { api.streamingLogout(svc) }
            refresh()
        }
    }

    fun setQuality(q: String) {
        scope.launch {
            runCatching { api.streamingSetQuality(q) }
            refresh()
        }
    }

    fun importPlaylist(p: SPlaylist) {
        val svc = service
        launchCatalogueRequest({ api.streamingImportPlaylist(svc, p.id) }) { note = it }
    }

    companion object {
        val TABS = listOf("search", "favorites", "playlists")
    }
}
