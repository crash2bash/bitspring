package dev.local.hifi.ui.library

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.snapshotFlow
import dev.local.hifi.core.Album
import dev.local.hifi.core.FolderTree
import dev.local.hifi.core.IcuOrder
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.LibFilter
import dev.local.hifi.core.LibView
import dev.local.hifi.core.LibraryIndex
import dev.local.hifi.core.LibraryState
import dev.local.hifi.core.MarksStore
import dev.local.hifi.core.TrackSort
import dev.local.hifi.core.artistLabel
import dev.local.hifi.core.favTracksIn
import dev.local.hifi.core.groupAlbums
import dev.local.hifi.core.searchTerm
import dev.local.hifi.core.sortTracks
import dev.local.hifi.core.visibleAlbums
import dev.local.hifi.core.visibleTracks
import dev.local.hifi.i18n.LocalStrings
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.withContext

/**
 * Works the library's lists out whenever what they depend on changes: the sort keys once per
 * library and language, then the albums (and their artist and genre groups) and, while the
 * Tracks section is open, the tracks. Off the main thread: tens of thousands of tracks sort in a
 * moment there, and a search typed meanwhile cancels the sort it makes stale. Inputs equal to the
 * last ones (the tab opened again) cost nothing.
 */
@Composable
fun KeepLibraryLists(library: LibraryState, marks: MarksStore, nav: LibraryNav) {
    val s = LocalStrings.current
    val tag = s.locale.tag
    LaunchedEffect(library, s) {
        snapshotFlow { Triple(library.albums, library.tracks, tag) }.collectLatest { (albums, tracks, tag) ->
            val now = nav.index
            if (now != null && now.albums === albums && now.tracks === tracks && now.tag == tag) return@collectLatest
            nav.index = withContext(Dispatchers.Default) { LibraryIndex.build(albums, tracks, tag, IcuOrder(tag)) { s.artistLabel(it) } }
        }
    }
    LaunchedEffect(library, marks, nav) {
        snapshotFlow {
            val filter = LibFilter(nav.hiResOnly, nav.favOnly, searchTerm(nav.query))
            // Under the heart filter an album shows for its own heart or a heart on any of its tracks.
            val favAlbums = if (filter.favOnly) {
                marks.albums.keys + favTracksIn(marks.tracks.filterValues { it.fav }.keys, library.albumOfPath).keys
            } else null
            AlbumInputs(nav.index, filter, nav.albumSort, favAlbums)
        }.distinctUntilChanged().collectLatest { inputs ->
            val index = inputs.index ?: return@collectLatest
            if (inputs == nav.albumInputs) return@collectLatest
            val (albums, artists, genres) = withContext(Dispatchers.Default) {
                val visible = visibleAlbums(index.albumRows, inputs.filter, inputs.sort) { inputs.favAlbums?.contains(it.id) == true }
                Triple(visible.map { it.album }, groupAlbums(visible, byGenre = false), groupAlbums(visible, byGenre = true))
            }
            nav.albumsShown = albums
            nav.artistGroups = artists
            nav.genreGroups = genres
            nav.albumInputs = inputs
            nav.albumsReady = true
        }
    }
    LaunchedEffect(library, marks, nav) {
        snapshotFlow {
            if (nav.view != LibView.Tracks) return@snapshotFlow null
            val filter = LibFilter(nav.hiResOnly, nav.favOnly, searchTerm(nav.query))
            val sort = nav.trackSort
            // The marks only where the filter or the order reads them: a heart given elsewhere
            // doesn't sort the list again.
            val marked = if (filter.favOnly || sort == TrackSort.Fav || sort == TrackSort.Rating) marks.tracks else null
            TrackInputs(nav.index, filter, sort, nav.trackAsc, marked)
        }.distinctUntilChanged().collectLatest { inputs ->
            val index = inputs?.index ?: return@collectLatest
            if (inputs == nav.trackInputs) {
                nav.tracksReady = true
                return@collectLatest
            }
            nav.tracksReady = false
            val marked = inputs.marked ?: emptyMap()
            val sorted = withContext(Dispatchers.Default) {
                val visible = visibleTracks(index.trackRows, inputs.filter) { marked[it]?.fav == true }
                sortTracks(visible, inputs.sort, inputs.asc, IcuOrder(index.tag), { marked[it]?.fav == true }, { marked[it]?.rating ?: 0 }).map { it.track }
            }
            nav.tracksShown = sorted
            nav.trackInputs = inputs
            nav.tracksReady = true
        }
    }
    // The Folders section's tree, while it is open: the library's tracks under its folders, less
    // what the hi-res and heart filters leave out (a folder with nothing left goes).
    LaunchedEffect(library, marks, nav, tag) {
        snapshotFlow {
            if (nav.view != LibView.Folders) return@snapshotFlow null
            val favs = if (nav.favOnly) marks.tracks.filterValues { it.fav }.keys else null
            FolderInputs(library.tracks, library.status?.folders.orEmpty(), library.albums, nav.hiResOnly, favs, tag)
        }.distinctUntilChanged().collectLatest { inputs ->
            if (inputs == null || inputs == nav.folderInputs) return@collectLatest
            val tree = withContext(Dispatchers.Default) {
                val covers = inputs.albums.filter { it.hasCover }.mapTo(HashSet()) { it.id }
                val tracks = inputs.tracks.filter { (!inputs.hiResOnly || it.hiRes) && (inputs.favs == null || it.path in inputs.favs) }
                FolderTree.build(tracks, inputs.folders, IcuOrder(inputs.tag)) { it in covers }
            }
            nav.folderTree = tree
            nav.folderInputs = inputs
        }
    }
}

private data class FolderInputs(val tracks: List<LibTrack>, val folders: List<String>, val albums: List<Album>, val hiResOnly: Boolean, val favs: Set<String>?, val tag: String)

private data class AlbumInputs(val index: LibraryIndex?, val filter: LibFilter, val sort: dev.local.hifi.core.AlbumSort, val favAlbums: Set<String>?)

private data class TrackInputs(val index: LibraryIndex?, val filter: LibFilter, val sort: TrackSort, val asc: Boolean, val marked: Map<String, dev.local.hifi.core.Mark>?)
