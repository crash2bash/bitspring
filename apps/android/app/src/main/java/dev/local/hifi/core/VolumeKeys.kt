package dev.local.hifi.core

/** Settings → Playback: a long press of a volume key skips a track (on unless switched off). */
var UiSettings.volumeSkip: Boolean
    get() = bool("volumeSkip", true)
    set(v) = putBool("volumeSkip", v)

/**
 * Short and long presses of the volume keys, told apart from what a media session with a remote
 * volume receives (PlaybackService's providers). What Android sends there
 * (MediaSessionService.dispatchVolumeKeyEventLocked, Android 9 to 15 alike): a step of +1 / -1
 * when the key goes down, the same again for each of the key's repeats, and a step of 0 when it
 * comes up. Repeats come only while the screen is on (the window's key handling sends them, from
 * the long-press delay, 400 ms by default and up to 1.5 s with Accessibility's "touch & hold
 * delay", every 50 ms); with the screen off only the press and the release arrive.
 *
 * So a press starts with a ±1 and ends with the 0; it is long once it has been held [longMs]
 * (the caller asks [tick] at [dueAt], as no event comes at that moment with the screen off).
 * A long press skips once, however long it is held: with the screen off nothing shows where a
 * second skip would land. Its repeats, and its release, then do nothing.
 *
 * A release that never comes (the session stopped being the one the keys go to, or was made anew,
 * between press and release) must not swallow the next press: after a skip, a ±1 more than
 * [staleMs] after the last one starts a new press (longer than any gap between a press's repeats).
 */
class VolumeKeyHold(private val longMs: Long = LONG_MS, private val staleMs: Long = STALE_MS) {
    sealed interface Out {
        /** Nothing to do. */
        data object None : Out
        /** A press began: change the volume one step now, as a short press does. */
        data class Step(val direction: Int) : Out
        /** The press is long: take the step back and skip (+1 next, -1 previous). */
        data class Skip(val direction: Int) : Out
        /** The press ended after [heldMs]; [skipped] if it had become long. */
        data class Released(val direction: Int, val heldMs: Long, val skipped: Boolean) : Out
    }

    private var direction = 0
    private var start = 0L
    private var last = 0L
    private var skipped = false

    /** A step from the session ([step]: +1, -1, or 0 for a release) at [now] ms. */
    fun adjust(step: Int, now: Long): Out {
        if (step == 0) {
            if (direction == 0) return Out.None
            val out = Out.Released(direction, now - start, skipped)
            direction = 0
            return out
        }
        val d = if (step > 0) 1 else -1
        if (d == direction && !(skipped && now - last > staleMs)) {
            // A repeat of the key held.
            last = now
            return tick(now)
        }
        // A new press (also after a release lost, or the other key while one was held).
        direction = d
        start = now
        last = now
        skipped = false
        return Out.Step(d)
    }

    /** The press, if one is held [longMs] by [now], becomes long (once). */
    fun tick(now: Long): Out {
        if (direction == 0 || skipped || now - start < longMs) return Out.None
        skipped = true
        return Out.Skip(direction)
    }

    /** When a press held now becomes long (for a timer), or null. */
    fun dueAt(): Long? = if (direction != 0 && !skipped) start + longMs else null

    /** Forget a press in progress (the session went away). */
    fun reset() {
        direction = 0
        skipped = false
    }

    companion object {
        /** A press held this long skips. A tap on a volume key lasts about 80-250 ms; 700 ms is
         *  a clear, deliberate hold, past Android's own long-press delay (400 ms). */
        const val LONG_MS = 700L
        /** Longer than the widest gap inside one held press (the first repeat comes up to
         *  1.5 s after the press, so up to 800 ms after the skip; later ones every 50 ms). */
        const val STALE_MS = 2000L
    }
}
