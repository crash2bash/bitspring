package dev.local.hifi.ui.library

import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.referentialEqualityPolicy
import androidx.compose.runtime.setValue
import dev.local.hifi.core.Album
import dev.local.hifi.core.AlbumGroup
import dev.local.hifi.core.AlbumSort
import dev.local.hifi.core.FolderSort
import dev.local.hifi.core.FolderTree
import dev.local.hifi.core.LibView
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.LibraryGoto
import dev.local.hifi.core.LibraryIndex
import dev.local.hifi.core.TrackSort
import dev.local.hifi.core.UiSettings
import dev.local.hifi.core.LibTab
import dev.local.hifi.core.libraryTabs
import dev.local.hifi.core.openView
import dev.local.hifi.ui.components.SwipeGroup

/**
 * Where the library tab is and what it shows (Library.svelte's state): the section, the search,
 * the filters and orders (kept under the web's `lib.*` keys), the artist or genre chosen, the
 * album open, the Folders sheet; and the lists as last worked out. Kept by the shell, so leaving
 * the tab and coming back finds it as it was (scrolled where it was) without sorting again.
 */
class LibraryNav(private val settings: UiSettings) {
    /** The album open (its id), if any. */
    var album by mutableStateOf<String?>(null)

    /** The section open (see [openView]): a tab picked is kept between runs while it is shown. */
    var view: LibView
        get() = openView(settings.libraryTabs, LibView.entries.find { it.id == settings.string("lib.view", "") }, hiddenOpen)
        set(v) {
            if (settings.libraryTabs.any { it.view == v && it.shown }) {
                hiddenOpen = null
                settings.putString("lib.view", v.id)
            } else {
                hiddenOpen = v
            }
        }

    /** A section whose tab is hidden, open this run (see [view]). */
    private var hiddenOpen by mutableStateOf<LibView?>(null)

    /** The tabs in the listener's order, each shown or hidden (Settings → Library tabs). */
    val tabs: List<LibTab> get() = settings.libraryTabs
    var albumSort: AlbumSort
        get() = AlbumSort.of(settings.string("lib.albumSort", AlbumSort.Artist.id))
        set(v) = settings.putString("lib.albumSort", v.id)
    var trackSort: TrackSort
        get() = TrackSort.of(settings.string("lib.trackSort", TrackSort.Artist.id))
        set(v) = settings.putString("lib.trackSort", v.id)
    var trackAsc: Boolean
        get() = settings.bool("lib.trackAsc", true)
        set(v) = settings.putBool("lib.trackAsc", v)

    /** The order of a folder's tracks in the Folders section: its files by name, or as the Tracks list sorts. */
    var folderSort: FolderSort
        get() = FolderSort.of(settings.string("lib.folderSort", FolderSort.Name.id))
        set(v) = settings.putString("lib.folderSort", v.id)
    var hiResOnly: Boolean
        get() = settings.bool("lib.hiResOnly", false)
        set(v) = settings.putBool("lib.hiResOnly", v)

    /** Only what carries the listener's heart: favourite albums in the grids, favourite tracks in the list. */
    var favOnly: Boolean
        get() = settings.bool("lib.favOnly", false)
        set(v) = settings.putBool("lib.favOnly", v)

    var query by mutableStateOf("")
    var artist by mutableStateOf<String?>(null)
    var genre by mutableStateOf<String?>(null)
    var foldersOpen by mutableStateOf(false)

    /**
     * The folder open in the Folders section (its path; null: where the section starts). Kept
     * between visits: the next visit opens where the last one left.
     */
    var folder: String?
        get() = settings.string("lib.folder", "").ifEmpty { null }
        set(v) = settings.putString("lib.folder", v ?: "")

    /** The folder whose actions are offered (a long press, or its "more" button). */
    var folderMenu by mutableStateOf<String?>(null)

    /** The Folders section's tree as last worked out (with the filters), and what it was made from. */
    var folderTree by mutableStateOf<FolderTree?>(null)
    internal var folderInputs: Any? = null

    /** While a search runs in the Folders section: how many folders and tracks it found (the toolbar's count). */
    var folderFound by mutableStateOf<Pair<Int, Int>?>(null)

    /** Each folder's list position, by path: "Up" returns to where the folder below was. */
    val folderScroll = HashMap<String, Pair<Int, Int>>()

    /** The album page's "Don't show this folder" waits for a yes. */
    var hiding by mutableStateOf(false)

    /** A "go to album / artist" from the player, waiting for the library to have loaded. */
    var goto by mutableStateOf<LibraryGoto?>(null)
        private set
    private var gotoCount = 0
    var gotoApplied = 0

    fun requestGoto(kind: LibraryGoto.Kind, path: String, artist: String?, album: String?) {
        goto = LibraryGoto(kind, path, artist, album, ++gotoCount)
    }

    // Scroll positions: the grid's is where "Back" from an album returns to.
    val grid = LazyGridState()
    val tracksList = LazyListState()
    val chips = LazyListState()
    val swipes = SwipeGroup()

    fun openAlbum(a: Album) {
        album = a.id
        hiding = false
    }

    fun leaveAlbum() {
        album = null
        hiding = false
    }

    // ---- the lists as last worked out (LibraryLists.kt) ----
    var index by mutableStateOf<LibraryIndex?>(null)
    // (Each working-out is news, even when it comes to the same albums: see Browse's scroll.)
    var albumsShown by mutableStateOf<List<Album>>(emptyList(), referentialEqualityPolicy())
    var artistGroups by mutableStateOf<List<AlbumGroup>>(emptyList())
    var genreGroups by mutableStateOf<List<AlbumGroup>>(emptyList())
    var tracksShown by mutableStateOf<List<LibTrack>>(emptyList(), referentialEqualityPolicy())

    /** Whether the albums have been worked out once (until then nothing is said about an empty grid). */
    var albumsReady by mutableStateOf(false)

    /** Whether the track list shown is for the current inputs yet (false while it is worked out). */
    var tracksReady by mutableStateOf(false)
    internal var albumInputs: Any? = null
    internal var lastShelfKey: Any? = null
    internal var lastTracksKey: Any? = null
    internal var trackInputs: Any? = null

    /** The albums of the section shown: an artist's or a genre's when one is chosen, else all. */
    val shelf: List<Album>
        get() = when {
            view == LibView.Artists && artist != null -> artistGroups.find { it.name == artist }?.albums ?: emptyList()
            view == LibView.Genres && genre != null -> genreGroups.find { it.name == genre }?.albums ?: emptyList()
            else -> albumsShown
        }
}
