package dev.local.hifi.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.runtime.NonSkippableComposable
import androidx.compose.runtime.SideEffect
import dev.local.hifi.BuildConfig
import java.util.concurrent.ConcurrentHashMap

/**
 * Debug builds: how many times some of the player's composables have been composed, to measure
 * what a change does to the work per frame (`--es recomp reset`, then `--es recomp dump`: the
 * counts in logcat). Nothing in other builds: the calls compile away.
 */
object Recompositions {
    private val counts = ConcurrentHashMap<String, Int>()

    fun reset() = counts.clear()

    fun dump(): String = counts.entries.sortedBy { it.key }.joinToString(" ") { "${it.key}=${it.value}" }

    fun bump(name: String) {
        counts.merge(name, 1, Int::plus)
    }
}

/** Counts each composition of the calling composable's body (see [Recompositions]). Never
 *  skipped: its argument doesn't change, and a skipped call would count nothing. */
@NonSkippableComposable
@Composable
fun CountCompositions(name: String) {
    if (BuildConfig.DEBUG) SideEffect { Recompositions.bump(name) }
}
