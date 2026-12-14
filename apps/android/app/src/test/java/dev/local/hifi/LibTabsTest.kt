package dev.local.hifi

import dev.local.hifi.core.LibTab
import dev.local.hifi.core.LibView
import dev.local.hifi.core.LibView.Albums
import dev.local.hifi.core.LibView.Artists
import dev.local.hifi.core.LibView.Folders
import dev.local.hifi.core.LibView.Genres
import dev.local.hifi.core.LibView.Playlists
import dev.local.hifi.core.LibView.Tracks
import dev.local.hifi.core.libTabs
import dev.local.hifi.core.moved
import dev.local.hifi.core.openView
import dev.local.hifi.core.rowTabs
import dev.local.hifi.core.storedTabs
import dev.local.hifi.core.withShown
import org.junit.Assert.assertEquals
import org.junit.Test

/** The library's tabs as the listener sets them (Settings → Library tabs). */
class LibTabsTest {
    private fun shown(tabs: List<LibTab>) = tabs.filter { it.shown }.map { it.view }

    @Test
    fun nothingSetIsEveryTabInTheAppsOrder() {
        val tabs = libTabs(emptyList())
        assertEquals(LibView.entries.toList(), shown(tabs))
        assertEquals(LibView.entries.map { it.id }, storedTabs(tabs))
    }

    @Test
    fun theStoredOrderAndHiddenTabsComeBack() {
        val tabs = libTabs(listOf("folders", "albums", "-artists", "tracks", "-genres", "playlists"))
        assertEquals(listOf(Folders, Albums, Artists, Tracks, Genres, Playlists), tabs.map { it.view })
        assertEquals(listOf(Folders, Albums, Tracks, Playlists), shown(tabs))
        assertEquals(listOf("folders", "albums", "-artists", "tracks", "-genres", "playlists"), storedTabs(tabs))
    }

    @Test
    fun aListFromAnotherVersionStillGivesEveryTabOnce() {
        // An id no longer known goes, a repeat counts where it is first, a view not named joins at the end.
        val tabs = libTabs(listOf("folders", "radio", "-folders", "albums"))
        assertEquals(listOf(Folders, Albums, Artists, Tracks, Genres, Playlists), tabs.map { it.view })
        assertEquals(tabs.map { it.view }, shown(tabs))
        // All hidden: the first shows.
        assertEquals(listOf(Genres), shown(libTabs(listOf("-genres") + LibView.entries.map { "-${it.id}" })))
    }

    @Test
    fun theLastTabShownStays() {
        var tabs = libTabs(LibView.entries.filter { it != Albums }.map { "-${it.id}" })
        assertEquals(listOf(Albums), shown(tabs))
        tabs = withShown(tabs, Albums, false)
        assertEquals(listOf(Albums), shown(tabs))
        tabs = withShown(tabs, Folders, true)
        tabs = withShown(tabs, Albums, false)
        assertEquals(listOf(Folders), shown(tabs))
    }

    @Test
    fun aTabMovesWithinTheList() {
        val tabs = libTabs(emptyList())
        assertEquals(listOf(Albums, Tracks, Artists, Genres, Folders, Playlists), moved(tabs, Tracks, -1).map { it.view })
        assertEquals(listOf(Artists, Albums, Tracks, Genres, Folders, Playlists), moved(tabs, Albums, 1).map { it.view })
        // At either end it stays.
        assertEquals(tabs, moved(tabs, Albums, -1))
        assertEquals(tabs, moved(tabs, Playlists, 1))
    }

    @Test
    fun aHiddenSectionOpenShowsItsTabWhereItStands() {
        val tabs = libTabs(listOf("albums", "-artists", "folders", "-tracks", "genres", "playlists"))
        assertEquals(listOf(Albums, Folders, Genres, Playlists), rowTabs(tabs, Folders))
        // An album's artist opened from the Albums tab: Artists is there, in its place, while it is open.
        assertEquals(listOf(Albums, Artists, Folders, Genres, Playlists), rowTabs(tabs, Artists))
    }

    @Test
    fun theLibraryOpensOnATabOfTheRow() {
        val tabs = libTabs(listOf("folders", "-albums"))
        // Nothing picked yet: the first tab shown.
        assertEquals(Folders, openView(tabs, null, null))
        assertEquals(Genres, openView(tabs, Genres, null))
        // The tab picked last, hidden since: the first shown again; picked again once it shows.
        assertEquals(Folders, openView(tabs, Albums, null))
        assertEquals(Albums, openView(withShown(tabs, Albums, true), Albums, null))
        // A hidden section reached this run stays open whatever is changed meanwhile.
        assertEquals(Albums, openView(moved(tabs, Genres, -1), Genres, Albums))
    }
}
