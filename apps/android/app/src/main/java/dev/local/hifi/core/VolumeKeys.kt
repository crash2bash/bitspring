package dev.local.hifi.core

/** Settings → Playback: a long press of a volume key skips a track (on unless switched off). */
var UiSettings.volumeSkip: Boolean
    get() = bool("volumeSkip", true)
    set(v) = putBool("volumeSkip", v)

/**
 * The step a volume key's press made, to take back once the press turns out long: [before] the
 * level it was, [after] the level the step left, on [route] (where the sound went: an output
 * device, a DAC). Something else may move the volume while the key is held (a watch, the volume
 * panel, Bluetooth going away so the music moves to the speaker, whose level is its own): then
 * putting [before] back would undo that instead, maybe louder on another output. So it goes back
 * only if the route is the same and the level still exactly the one the press left.
 */
data class VolumeUndo(val route: Any?, val before: Int, val after: Int) {
    /** The level to put back, given the route and level now, or null to leave it as it is. */
    fun target(routeNow: Any?, levelNow: Int): Int? =
        if (routeNow == route && levelNow == after) before else null
}

/**
 * Short and long presses of the volume keys, told apart from what a media session with a remote
 * volume receives (PlaybackService's providers). What Android sends there for a key
 * (MediaSessionService.dispatchVolumeKeyEventLocked, Android 9 to 17 alike): a step of +1 / -1
 * when the key goes down, the same again for each of the key's repeats, and a step of 0 when it
 * comes up. Repeats come from the long-press delay (400 ms by default, up to 1.5 s with
 * Accessibility's "touch & hold delay"), every 50 ms; some phones send them with the screen off
 * too (the Nothing Phone does), others only the press and the release. Either way a repeat only
 * counts towards the hold: the volume moves once per press.
 *
 * A media controller (a watch, another app: MediaController.adjustVolume) sends a lone ±1 and
 * never the 0 of a release. PlaybackService keeps those away from here by their sender, but
 * should one get through it must not skip: so a press is long only once it has ended, with its
 * 0, at least [longMs] after it began. A press begins with a step ([Out.Step]: the volume moves
 * at once, as with no app); held [longMs] it is [Out.Held] (the caller asks [tick] at [dueAt], as
 * no event comes at that moment with the screen off: a tick to feel, so the hand knows it can
 * let go); its release then says [Out.Skip] (take the step back and skip, once, however long it
 * was held) or, if it was short, [Out.Released] (the step stays). A ±1 with no release after it
 * stays the one step it made.
 *
 * A release that never comes (a controller's lone ±1, or the session stopped being the one the
 * keys go to between press and release) must not swallow the next press: a ±1 more than
 * [staleMs] after the last one starts a new press (longer than any gap between a press's
 * repeats).
 */
class VolumeKeyHold(private val longMs: Long = LONG_MS, private val staleMs: Long = STALE_MS) {
    sealed interface Out {
        /** Nothing to do. */
        data object None : Out
        /** A press began: change the volume one step now, as a short press does. */
        data class Step(val direction: Int) : Out
        /** The press has been held [LONG_MS]: its release will skip. Feedback only: nothing
         *  is skipped before the release. */
        data class Held(val direction: Int) : Out
        /** A long press ended after [heldMs]: take its step back and skip (+1 next, -1 previous). */
        data class Skip(val direction: Int, val heldMs: Long) : Out
        /** A short press ended after [heldMs]: its step stays. */
        data class Released(val direction: Int, val heldMs: Long) : Out
    }

    private var direction = 0
    private var start = 0L
    private var last = 0L
    private var held = false

    /** A step from the session ([step]: +1, -1, or 0 for a release) at [now] ms. */
    fun adjust(step: Int, now: Long): Out {
        if (step == 0) {
            if (direction == 0) return Out.None
            val d = direction
            val ms = now - start
            reset()
            return if (ms >= longMs) Out.Skip(d, ms) else Out.Released(d, ms)
        }
        val d = if (step > 0) 1 else -1
        if (d == direction && now - last <= staleMs) {
            // A repeat of the key held.
            last = now
            return tick(now)
        }
        // A new press (also after a release lost, or the other key while one was held).
        direction = d
        start = now
        last = now
        held = false
        return Out.Step(d)
    }

    /** The press, if one is held [longMs] by [now], becomes long (said once). */
    fun tick(now: Long): Out {
        if (direction == 0 || held || now - start < longMs) return Out.None
        held = true
        return Out.Held(direction)
    }

    /** When a press held now becomes long (for a timer), or null. */
    fun dueAt(): Long? = if (direction != 0 && !held) start + longMs else null

    /** Forget a press in progress (the session went away, the music paused or moved on): its
     *  release, when it comes, does nothing. */
    fun reset() {
        direction = 0
        held = false
    }

    companion object {
        /** A press held this long skips. A tap on a volume key lasts about 80-250 ms; 700 ms is
         *  a clear, deliberate hold, past Android's own long-press delay (400 ms). */
        const val LONG_MS = 700L
        /** Longer than the widest gap inside one held press (the first repeat comes up to
         *  1.5 s after the press; later ones every 50 ms). */
        const val STALE_MS = 2000L
    }
}
