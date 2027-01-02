package dev.local.hifi.core

import android.os.SystemClock

/**
 * When the Google Play build opens Play's own rating window (StoreReview): once in the app's life,
 * to someone who has heard enough of it to say something. Asked only when ([due])
 *
 * - [TRACKS] tracks have played to their end,
 * - this isn't the app's first opening (whoever came back has a use for it),
 * - nothing went wrong with the playback or the output in this opening,
 *
 * and then only at a quiet moment on the Library tab (MainActivity.offerRating). Play's rules
 * forbid asking the listener anything before it ("Do you like the app?"), and Play tells the app
 * neither whether the window showed nor what was given, so there is no second try to decide on.
 *
 * An opening: the screens come into sight in a new process, or after [AWAY_MS] out of it (the
 * process of a player lives on for days, so its starts alone would say little). All on the main
 * thread. Kept in the UI settings, so a backup restored on a new phone doesn't ask again.
 */
class RatingAsk(private val settings: UiSettings, private val clock: () -> Long = SystemClock::elapsedRealtime) {
    /** How many tracks have played to their end (up to [TRACKS]). */
    val tracks: Int get() = settings.double(TRACKS_KEY, 0.0).toInt()
    private val asked: Boolean get() = settings.bool(ASKED_KEY, false)

    /** The app was opened before this opening. */
    private var cameBack = false
    private var troubled = false
    private var refused = false

    /** When the screens last went out of sight; null in a process that hasn't shown them yet. */
    private var hiddenAt: Long? = null

    val due: Boolean get() = !asked && cameBack && !troubled && !refused && tracks >= TRACKS

    /** A track played to its end. */
    fun trackPlayed() {
        if (asked || tracks >= TRACKS) return
        settings.putDouble(TRACKS_KEY, tracks + 1.0)
    }

    /** The screens came into sight. */
    fun opened() {
        val since = hiddenAt
        if (since != null && clock() - since < AWAY_MS) return
        cameBack = settings.bool(OPENED_KEY, false)
        settings.putBool(OPENED_KEY, true)
        troubled = false
        refused = false
    }

    /** The screens went out of sight. */
    fun hidden() {
        hiddenAt = clock()
    }

    /** A track didn't play, or the output failed: not in this opening. */
    fun trouble() {
        troubled = true
    }

    /** The Play Store had no window to give (no store, no account, offline): the one try isn't
     *  spent on that, it waits for another opening. */
    fun refused() {
        refused = true
    }

    /** The window opens now: that was the one time. */
    fun asked() {
        settings.putBool(ASKED_KEY, true)
    }

    companion object {
        const val TRACKS = 10
        const val AWAY_MS = 30 * 60 * 1000L

        private const val TRACKS_KEY = "rating.tracks"
        private const val OPENED_KEY = "rating.opened"
        private const val ASKED_KEY = "rating.asked"
    }
}

/** How far before its end a track may be left and still have played out (seconds): the place is
 *  reckoned from the engine's last word, which with no screen up may be the track's start. */
private const val END_SLACK = 5.0

/**
 * The track left at [position] of [duration] seconds had played out: the next one took over at its
 * end, a crossfade ([crossfade] seconds) before it at most. Not one skipped from: the
 * notification's Next moves the engine on by itself just as a track's end does.
 */
fun playedOut(position: Double, duration: Double, crossfade: Double): Boolean =
    duration > 0 && position >= duration - crossfade - END_SLACK && position >= duration / 2
