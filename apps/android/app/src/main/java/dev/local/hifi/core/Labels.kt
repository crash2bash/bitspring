package dev.local.hifi.core

import androidx.compose.runtime.mutableStateMapOf

/**
 * What to call queue entries whose file names don't say it (labels.svelte.ts): the tracks of an
 * album ripped to one file (a CUE sheet's tracks share their file), streaming tracks. Filled
 * wherever such tracks reach the app, read by the queue and the error messages.
 */
class Labels {
    data class Label(val title: String, val artist: String?)

    private val labels = mutableStateMapOf<String, Label>()

    fun remember(list: List<LibTrack>) {
        for (t in list) labels[t.path] = Label(t.title, t.artist)
    }

    /** A playlist's entries about to be queued (labels.svelte.ts's `remember` of entries). */
    fun rememberEntries(list: List<DetailEntry>) {
        for (e in list) e.uri?.let { labels[it] = Label(e.title, e.artist) }
    }

    operator fun get(path: String): Label? = labels[path]

    /** The labels kept with the remembered queue (ResumeStore), back at a start: what the
     *  library or a playlist says since then comes first. */
    fun restore(saved: Map<String, SavedLabel>) {
        for ((path, l) in saved) if (path !in labels) labels[path] = Label(l.title, l.artist)
    }

    fun labelOf(path: String): String = labels[path]?.title ?: trackName(path)
}
