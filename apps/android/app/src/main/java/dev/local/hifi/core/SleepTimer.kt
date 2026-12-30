package dev.local.hifi.core

import kotlinx.serialization.Serializable

/**
 * The sleep timer the core has set ([Status.sleep]; null there: none). It runs in the core, with
 * the queue: the music pauses with the screen off and the app out of sight too.
 *
 * @param endsAt when the music pauses, on Android's clock since the start
 *   (SystemClock.elapsedRealtime, which the time of day being set doesn't move); null: when the
 *   track that plays ends
 */
@Serializable
data class SleepTimer(val endsAt: Long? = null) {
    /** Seconds left at [now] (on the same clock), whole ones, rounded up: 0 only once it is over. Null for
     *  the end of the track. */
    fun secondsLeft(now: Long): Long? = endsAt?.let { (maxOf(0L, it - now) + 999) / 1000 }
}

/** The times offered, in minutes. */
val SLEEP_MINUTES = listOf(10, 15, 20, 30, 45, 60, 90, 120)
