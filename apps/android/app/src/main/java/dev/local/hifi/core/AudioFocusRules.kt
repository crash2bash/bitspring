package dev.local.hifi.core

import android.media.AudioManager

/**
 * Android's audio focus, as PlaybackService follows it: whose turn it is to be heard. Music asks
 * for it when it starts and gives it back when it pauses or stops. A call, a voice message or
 * another player takes it, and the music pauses; after a call or anything else that only borrows
 * it, the music goes on by itself. Without it Android only mutes what plays through its mixer
 * during a call (the track runs on unheard), and can't even mute our own USB driver.
 *
 * Only the rules: each call answers what to do next. Not thread-safe: PlaybackService takes
 * turns on it.
 */
internal class AudioFocusRules {
    enum class Do { Nothing, Request, Abandon, Yield, Resume }

    private enum class Hold {
        /** Not asked for, refused, or lost for good. */
        None,
        /** Ours. */
        Held,
        /** Someone borrows it: Android says when it is ours again. */
        Waiting,
    }

    private var hold = Hold.None
    /** Music is heard on this phone (or a DAC on it), as the player last said. */
    private var sounding = false
    /** The music goes on when the focus comes back: we paused it, not the listener. */
    private var resume = false
    /** The focus is ours and the music about to start, but the player hasn't said yet that it
     *  plays (see [startTimedOut]). */
    var starting = false
        private set

    /** The focus went while the music was starting: its first report, still on its way, says it
     *  plays, but it is about to be paused. That report doesn't take the focus back. */
    private var overtaken = false
    /** Android refused the last request. */
    private var denied = false

    /** Music is about to start on this phone: ask first, so nothing is heard, and no DAC taken
     *  from a call, before the answer. It may start unless [waits] after that. */
    fun asks(): Do = if (hold == Hold.Held) Do.Nothing else Do.Request

    /** The music has to wait: someone borrows the focus (a call). */
    val waits: Boolean get() = hold == Hold.Waiting

    /** Music plays on this phone now, or doesn't. */
    fun sounds(now: Boolean): Do {
        if (now == sounding) return Do.Nothing
        sounding = now
        if (now) {
            starting = false
            if (overtaken) {
                overtaken = false
                return Do.Nothing
            }
            // (Asked for already, before it started; not where a start asks nothing, as the
            // channel check's, or was refused.)
            return asks()
        }
        // (Paused because someone borrows the focus: the request stays, to hear it come back.)
        if (hold != Hold.Held || starting) return Do.Nothing
        hold = Hold.None
        return Do.Abandon
    }

    /** Android's answer to a request (AudioManager.AUDIOFOCUS_REQUEST_*). */
    fun answered(result: Int): Do {
        overtaken = false
        denied = false
        return when (result) {
            AudioManager.AUDIOFOCUS_REQUEST_GRANTED -> {
                hold = Hold.Held
                resume = false
                starting = !sounding
                Do.Nothing
            }
            // During a call: the music waits for its end.
            AudioManager.AUDIOFOCUS_REQUEST_DELAYED -> {
                hold = Hold.Waiting
                resume = true
                starting = false
                Do.Yield
            }
            // Refused (Android 15 on: no foreground service yet, see [refused]): it plays all the
            // same, as it always has.
            else -> {
                hold = Hold.None
                resume = false
                starting = false
                denied = true
                Do.Nothing
            }
        }
    }

    /** Music plays without the focus: worth asking again once the service is foreground. */
    val refused: Boolean get() = sounding && denied

    /** Android's word on the focus we hold or wait for (AudioManager.AUDIOFOCUS_*). */
    fun changed(change: Int): Do = when (change) {
        AudioManager.AUDIOFOCUS_GAIN -> when {
            hold != Hold.Waiting -> Do.Nothing
            resume -> {
                hold = Hold.Held
                resume = false
                overtaken = false
                // (Over before the pause was even reported: nothing to wait for.)
                starting = !sounding
                Do.Resume
            }
            else -> {
                hold = Hold.None
                Do.Abandon
            }
        }
        // Another player: it doesn't come back.
        AudioManager.AUDIOFOCUS_LOSS -> {
            val heard = hold == Hold.Held
            hold = Hold.None
            resume = false
            if (starting) overtaken = true
            starting = false
            if (heard) Do.Yield else Do.Nothing
        }
        AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> if (hold != Hold.Held) Do.Nothing else {
            hold = Hold.Waiting
            resume = sounding || starting
            overtaken = starting
            starting = false
            Do.Yield
        }
        // A notification's sound or a navigator's voice: the music plays on.
        else -> Do.Nothing
    }

    /** A while after [starting] began: music that isn't heard by then (its DAC is gone, its file
     *  didn't open) isn't started by the end of some later call. */
    fun startTimedOut(): Do {
        if (!starting) return Do.Nothing
        starting = false
        if (sounding || hold != Hold.Held) return Do.Nothing
        hold = Hold.None
        return Do.Abandon
    }

    /** The listener paused, or the output went (headphones off): no going on by itself. */
    fun staysPaused(): Do {
        if (hold != Hold.Waiting) return Do.Nothing
        hold = Hold.None
        resume = false
        return Do.Abandon
    }

    /** The session ended, the music moved to a network player, or the sleep timer ended it. */
    fun ended(): Do {
        val had = hold != Hold.None
        hold = Hold.None
        sounding = false
        resume = false
        starting = false
        overtaken = false
        denied = false
        return if (had) Do.Abandon else Do.Nothing
    }
}
