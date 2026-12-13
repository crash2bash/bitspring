package dev.local.hifi.core

// The library's tabs as the listener sets them (Settings → Library tabs): in their order, each
// shown or hidden. Kept as "lib.tabs", a list of the views' ids in that order, a hidden one
// written "-id": ["albums", "folders", "-artists", …]. Part of ui-settings.json, so a settings
// backup carries it.

/** One of the library's tabs: its view, and whether the tab row shows it. */
data class LibTab(val view: LibView, val shown: Boolean)

/**
 * The tabs a stored list makes: every view once, in the stored order (ids not known are left out,
 * a view stored twice counts where it is first), the views it doesn't name after it, shown (a
 * section added in a later version). At least one shows: a list hiding all shows the first.
 */
fun libTabs(stored: List<String>): List<LibTab> {
    val tabs = mutableListOf<LibTab>()
    for (id in stored) {
        val view = LibView.entries.find { it.id == id.removePrefix("-") } ?: continue
        if (tabs.none { it.view == view }) tabs += LibTab(view, shown = !id.startsWith("-"))
    }
    LibView.entries.filter { v -> tabs.none { it.view == v } }.forEach { tabs += LibTab(it, shown = true) }
    if (tabs.none { it.shown }) tabs[0] = tabs[0].copy(shown = true)
    return tabs
}

/** [tabs] as they are stored (see [libTabs]). */
fun storedTabs(tabs: List<LibTab>): List<String> = tabs.map { if (it.shown) it.view.id else "-${it.view.id}" }

/**
 * The tabs the row shows, in order: those shown, and [current] where it stands among them when it
 * is hidden (the library went there from elsewhere: an album's artist, "Show in folder", the
 * player's "go to"). It goes from the row once another tab is picked.
 */
fun rowTabs(tabs: List<LibTab>, current: LibView): List<LibView> = tabs.filter { it.shown || it.view == current }.map { it.view }

/** [tabs] with [view] shown or hidden; the last one shown stays. */
fun withShown(tabs: List<LibTab>, view: LibView, shown: Boolean): List<LibTab> {
    if (!shown && tabs.count { it.shown } <= 1) return tabs
    return tabs.map { if (it.view == view) it.copy(shown = shown) else it }
}

/** [tabs] with [view] moved [by] places (-1: up), as far as the list goes. */
fun moved(tabs: List<LibTab>, view: LibView, by: Int): List<LibTab> {
    val from = tabs.indexOfFirst { it.view == view }
    if (from < 0) return tabs
    val to = (from + by).coerceIn(0, tabs.lastIndex)
    return tabs.toMutableList().apply { add(to, removeAt(from)) }
}

/**
 * The section the library is on: [hiddenOpen], a section whose tab is hidden that it went to this
 * run (from an album or the player), else [picked], the tab last picked while it is shown, else
 * the first tab shown. Only a shown tab is kept between runs: the next one opens on the row.
 */
fun openView(tabs: List<LibTab>, picked: LibView?, hiddenOpen: LibView?): LibView =
    hiddenOpen ?: picked?.takeIf { v -> tabs.any { it.view == v && it.shown } } ?: tabs.first { it.shown }.view

/** The library's tabs, as set. (A tab hidden while the library is on it: see `LibraryNav.view`.) */
var UiSettings.libraryTabs: List<LibTab>
    get() = libTabs(stringList("lib.tabs"))
    set(tabs) = putStringList("lib.tabs", storedTabs(tabs))
