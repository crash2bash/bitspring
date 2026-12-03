package dev.local.hifi.core

import kotlinx.serialization.Serializable

// A song's words as the `lyrics` command answers them (api.ts Lyrics), and Lyrics.svelte's
// timing: which line is sung at a position, and where the position is between two polls.

@Serializable
data class LyricsLine(
    /** Seconds into the track; null for lyrics not timed to the music. */
    val time: Double? = null,
    /** Empty: an instrumental break. */
    val text: String = "",
)

@Serializable
data class Lyrics(
    val lines: List<LyricsLine> = emptyList(),
    /** Every line has a time. */
    val synced: Boolean = false,
    /** "sidecar" (an .lrc beside the track) | "embedded" (the file's tags) | "online" (LRCLIB). */
    val source: String = "embedded",
)

object LyricsTiming {
    /** A line shows this much before its time: the eye gets there as the voice does. */
    const val LEAD = 0.15

    /** Between two polls the position runs on from the last one, never more than this: a
     *  stall must not run the words ahead. */
    const val MAX_RUN_ON = 0.6

    /** After the listener scrolls, the view leaves them be for this long (ms). */
    const val HANDS_OFF_MS = 4000L

    /** Where the sung line rests: this far down the box (a third, where the eye rests). */
    const val REST = 0.36f

    /** The lines to show: a long intro gets the break marker too, so the first words aren't
     *  lit before they're sung. */
    fun rows(l: Lyrics): List<LyricsLine> {
        val r = l.lines
        return if (l.synced && (r.firstOrNull()?.time ?: 0.0) > 4) listOf(LyricsLine(0.0, "")) + r else r
    }

    /** The line sung at [pos] (seconds): the last whose time has come, [LEAD] early; -1 before the first. */
    fun lineAt(rows: List<LyricsLine>, pos: Double): Int {
        var i = -1
        for (k in rows.indices) {
            val time = rows[k].time ?: break
            if (time > pos + LEAD) break
            i = k
        }
        return i
    }

    /** The position now: the last report's, run on by the time since it came while the music runs. */
    fun position(reported: Double, reportedAtMs: Long, nowMs: Long, running: Boolean): Double =
        if (running) reported + minOf((nowMs - reportedAtMs).coerceAtLeast(0) / 1000.0, MAX_RUN_ON) else reported
}

/**
 * Lyrics already looked up this run, by track and whether online was allowed: going back to the
 * Lyrics face or to a track shows them at once (Lyrics.svelte's `found`). "None" is kept too; a
 * failed lookup is not.
 */
object LyricsCache {
    private val found = HashMap<String, Lyrics?>()

    fun key(path: String, online: Boolean) = "$path\n$online"

    @Synchronized
    fun has(key: String) = key in found

    @Synchronized
    operator fun get(key: String): Lyrics? = found[key]

    @Synchronized
    operator fun set(key: String, l: Lyrics?) {
        found[key] = l
    }
}
