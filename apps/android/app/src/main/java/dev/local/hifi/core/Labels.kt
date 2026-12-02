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

    operator fun get(path: String): Label? = labels[path]

    fun labelOf(path: String): String = labels[path]?.title ?: trackName(path)
}
