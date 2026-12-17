package dev.local.hifi.ui.library

import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.PlayedFrom
import dev.local.hifi.core.AlbumSort
import dev.local.hifi.core.FolderSort
import dev.local.hifi.core.LibView
import dev.local.hifi.core.rowTabs
import dev.local.hifi.core.LibraryState
import dev.local.hifi.core.PlayerState
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.ChipText
import dev.local.hifi.ui.components.FieldBox
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.ScrollTabs
import dev.local.hifi.ui.components.Segment
import dev.local.hifi.ui.components.TickBox
import dev.local.hifi.ui.components.ToolChip
import dev.local.hifi.ui.components.sheetColor
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type

/**
 * The library's toolbar on a phone (Library.svelte's `.toolbar`): the sections, the search, and
 * a row of the album order, "Shuffle" (tracks), "Hi-res only" and the heart, with the count at
 * its end, which opens the Folders sheet (or says how far a scan has got).
 */
@Composable
fun LibraryToolbar(nav: LibraryNav, library: LibraryState, player: PlayerState, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val view = nav.view
    val keyboard = LocalSoftwareKeyboardController.current
    val focus = LocalFocusManager.current
    Column(modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        ScrollTabs(
            rowTabs(nav.tabs, view).map { Segment(it, s.t("lib.${it.id}")) },
            selected = view,
            onSelect = {
                nav.view = it
                nav.leaveAlbum()
            },
            modifier = Modifier.semantics { contentDescription = s.t("lib.section") },
        )
        FieldBox(
            nav.query,
            { nav.query = it },
            placeholder = s.t(if (view == LibView.Folders) "lib.searchFolders" else "lib.search"),
            modifier = Modifier.semantics { contentDescription = s.t("lib.searchLabel") },
            leading = R.drawable.ic_search,
            clearLabel = s.t("q.close"),
            imeAction = ImeAction.Search,
            // The keyboard's search key: the list is there already; the keyboard gets out of its way.
            onAction = {
                keyboard?.hide()
                focus.clearFocus()
            },
        )
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Row(
                Modifier.weight(1f).horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (view != LibView.Tracks && view != LibView.Playlists && view != LibView.Folders) SortChip(nav)
                if (view == LibView.Folders) TrackSortChip(nav.folderSort, FolderSort.entries, "lib.trackSort.name", onSelect = { nav.folderSort = it })
                if (view == LibView.Tracks) {
                    // Everything listed: the whole library, or what the search and the filters leave of it.
                    val shown = nav.tracksShown
                    ToolChip(onClick = { player.playShuffled(shown.map { it.path }, PlayedFrom(PlayedFrom.Kind.Tracks)) }, enabled = nav.tracksReady && shown.isNotEmpty()) {
                        Ic(R.drawable.ic_shuffle, c.mist, size = 18.dp)
                        ChipText(s.t("common.shuffle"), false)
                    }
                }
                if (view != LibView.Playlists) {
                    val hi = nav.hiResOnly
                    ToolChip(onClick = { nav.hiResOnly = !hi }, on = hi, role = Role.Checkbox) {
                        TickBox(hi)
                        ChipText(s.t("lib.hiresOnly"), hi)
                    }
                    val fav = nav.favOnly
                    ToolChip(onClick = { nav.favOnly = !fav }, on = fav, role = Role.Checkbox, label = s.t("fav.only")) {
                        Ic(if (fav) R.drawable.ic_favorite_fill else R.drawable.ic_favorite, if (fav) c.on else c.mist, size = 18.dp, label = s.t("fav.only"))
                    }
                }
            }
            CountButton(nav, library)
        }
    }
}

/** The album order, as a chip that opens the four choices. */
@Composable
private fun SortChip(nav: LibraryNav) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    var open by remember { mutableStateOf(false) }
    Box {
        ToolChip(onClick = { open = true }, label = s.t("lib.sortLabel")) {
            ChipText(s.t("lib.sort.${nav.albumSort.id}"), false)
            Ic(R.drawable.ic_arrow_drop_down, c.mist, Modifier.padding(start = 0.dp), size = 20.dp)
        }
        DropdownMenu(open, onDismissRequest = { open = false }, containerColor = sheetColor(), shape = RoundedCornerShape(16.dp)) {
            AlbumSort.entries.forEach { k ->
                val on = k == nav.albumSort
                DropdownMenuItem(
                    text = { Text(s.t("lib.sort.${k.id}"), style = Type.bodyLarge, color = c.on) },
                    onClick = {
                        nav.albumSort = k
                        open = false
                    },
                    trailingIcon = if (on) ({ Ic(R.drawable.ic_check, c.on, size = 18.dp) }) else null,
                    colors = MenuDefaults.itemColors(textColor = c.on),
                )
            }
        }
    }
}

/** "1,234 albums" (the list as shown, so a filter or a search is seen to work) or "Scanning 12 of
 *  340": opens the Folders sheet. */
@Composable
private fun CountButton(nav: LibraryNav, library: LibraryState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val status = library.status ?: return
    val scanning = status.scanning?.takeIf { it.size == 2 }
    val text = when {
        // (Total 0: the files are still being looked for, and done is how many were found.)
        scanning != null && scanning[1] == 0 -> s.t("lib.looking", "tracks" to s.tn("lib.nTracks", scanning[0]))
        scanning != null -> s.t("lib.scanning", "done" to s.num(scanning[0]), "total" to s.num(scanning[1]))
        nav.view == LibView.Tracks -> s.tn("lib.nTracks", nav.tracksShown.size)
        // The folders of the level shown; in a folder of files only, its tracks.
        nav.view == LibView.Folders -> nav.folderTree?.let { tree ->
            val node = shownFolder(tree, nav.folder)
            val found = nav.folderFound
            when {
                // A search's finds: the tracks found, or the folders when only folders were.
                found != null -> if (found.second > 0 || found.first == 0) s.tn("lib.nTracks", found.second) else s.tn("lib.nFolders", found.first)
                node == null -> s.tn("lib.nFolders", tree.roots.size)
                node.folders.isEmpty() -> s.tn("lib.nTracks", node.tracks.size)
                else -> s.tn("lib.nFolders", node.folders.size)
            }
        } ?: ""
        // (Playlists are not the library's own list: there it stays the library's size.)
        nav.view == LibView.Playlists -> s.tn("lib.nAlbums", status.albums)
        else -> s.tn("lib.nAlbums", nav.shelf.size)
    }
    Row(
        Modifier.padding(start = 8.dp).widthIn(max = 180.dp).heightIn(min = 40.dp).clip(RoundedCornerShape(20.dp))
            .clickable(role = Role.Button, onClickLabel = s.t("lib.foldersDialog")) { nav.foldersOpen = true }
            .padding(horizontal = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(text, style = Type.small, color = c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
        Ic(R.drawable.ic_folder, c.mistDim, Modifier.padding(start = 6.dp), size = 16.dp)
    }
}
