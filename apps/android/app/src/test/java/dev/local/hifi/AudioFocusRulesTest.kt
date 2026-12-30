package dev.local.hifi

import android.media.AudioManager
import dev.local.hifi.core.AudioFocusRules
import dev.local.hifi.core.AudioFocusRules.Do
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AudioFocusRulesTest {
    private val granted = AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    private val delayed = AudioManager.AUDIOFOCUS_REQUEST_DELAYED
    private val failed = AudioManager.AUDIOFOCUS_REQUEST_FAILED
    private val gain = AudioManager.AUDIOFOCUS_GAIN
    private val call = AudioManager.AUDIOFOCUS_LOSS_TRANSIENT
    private val otherPlayer = AudioManager.AUDIOFOCUS_LOSS
    private val notification = AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK

    private fun playing() = AudioFocusRules().apply {
        assertEquals(Do.Request, sounds(true))
        assertEquals(Do.Nothing, answered(granted))
    }

    @Test fun aCallPausesAndTheMusicGoesOnAfterIt() {
        val f = playing()
        assertEquals(Do.Yield, f.changed(call))
        // (The pause we made ourselves keeps the request: it tells of the call's end.)
        assertEquals(Do.Nothing, f.sounds(false))
        assertEquals(Do.Resume, f.changed(gain))
        assertEquals(Do.Nothing, f.asks())
        assertEquals(Do.Nothing, f.sounds(true))
        assertEquals(Do.Nothing, f.startTimedOut())
        assertEquals(Do.Yield, f.changed(call))
    }

    @Test fun musicPausedBeforeTheCallStaysPaused() {
        val f = playing()
        assertEquals(Do.Abandon, f.sounds(false))
        assertEquals(Do.Nothing, f.changed(call))
        assertEquals(Do.Nothing, f.changed(gain))
    }

    @Test fun pausedDuringTheCallStaysPaused() {
        val f = playing()
        f.changed(call)
        f.sounds(false)
        assertEquals(Do.Abandon, f.staysPaused())
        assertEquals(Do.Nothing, f.changed(gain))
    }

    /** A call right after the sleep timer's end, before the player has said that it paused. */
    @Test fun aCallAfterTheSleepTimerStartsNothing() {
        val f = playing()
        assertEquals(Do.Abandon, f.ended())
        assertEquals(Do.Nothing, f.changed(call))
        assertEquals(Do.Nothing, f.changed(gain))
        assertEquals(Do.Nothing, f.sounds(false))
        // Play asks for the focus as ever.
        assertEquals(Do.Request, f.sounds(true))
    }

    @Test fun anotherPlayerPausesForGood() {
        val f = playing()
        assertEquals(Do.Yield, f.changed(otherPlayer))
        assertEquals(Do.Nothing, f.sounds(false))
        assertEquals(Do.Nothing, f.changed(gain))
        // Play takes it back.
        assertEquals(Do.Request, f.sounds(true))
    }

    @Test fun anotherPlayerStartedDuringTheCall() {
        val f = playing()
        f.changed(call)
        f.sounds(false)
        assertEquals(Do.Nothing, f.changed(otherPlayer))
        assertEquals(Do.Nothing, f.changed(gain))
    }

    @Test fun aNotificationIsPlayedThrough() {
        val f = playing()
        assertEquals(Do.Nothing, f.changed(notification))
        assertEquals(Do.Nothing, f.changed(gain))
        assertEquals(Do.Abandon, f.sounds(false))
    }

    @Test fun startedDuringACallWaitsForItsEnd() {
        val f = AudioFocusRules()
        assertEquals(Do.Request, f.sounds(true))
        assertEquals(Do.Yield, f.answered(delayed))
        assertEquals(Do.Nothing, f.sounds(false))
        assertEquals(Do.Resume, f.changed(gain))
    }

    @Test fun refusedItPlaysAndIsAskedAgain() {
        val f = AudioFocusRules()
        f.sounds(true)
        assertEquals(Do.Nothing, f.answered(failed))
        assertTrue(f.refused)
        assertEquals(Do.Nothing, f.answered(granted))
        assertFalse(f.refused)
        assertEquals(Do.Yield, f.changed(call))
    }

    @Test fun aSecondCallBeforeTheMusicIsBack() {
        val f = playing()
        f.changed(call)
        f.sounds(false)
        assertEquals(Do.Resume, f.changed(gain))
        assertEquals(Do.Yield, f.changed(call))
        assertEquals(Do.Resume, f.changed(gain))
    }

    @Test fun aCallOverBeforeThePauseWasReported() {
        val f = playing()
        f.changed(call)
        assertEquals(Do.Resume, f.changed(gain))
        // The listener's pause lets go at once, even if nothing was reported in between.
        assertFalse(f.starting)
        assertEquals(Do.Abandon, f.sounds(false))
        assertEquals(Do.Nothing, f.changed(call))
        assertEquals(Do.Nothing, f.changed(gain))
    }

    @Test fun anotherPlayerStartedWhileTheTrackOpened() {
        val f = AudioFocusRules()
        f.asks()
        f.answered(granted)
        assertEquals(Do.Yield, f.changed(otherPlayer))
        // The start's own report, before the pause: the other player keeps the focus.
        assertEquals(Do.Nothing, f.sounds(true))
        assertFalse(f.refused)
        assertEquals(Do.Nothing, f.sounds(false))
        // Play takes it back.
        assertEquals(Do.Request, f.asks())
    }

    @Test fun aVoiceMessageWhileTheTrackOpened() {
        val f = AudioFocusRules()
        f.asks()
        f.answered(granted)
        assertEquals(Do.Yield, f.changed(call))
        assertEquals(Do.Nothing, f.sounds(true))
        assertEquals(Do.Nothing, f.sounds(false))
        assertEquals(Do.Resume, f.changed(gain))
        assertEquals(Do.Nothing, f.sounds(true))
    }

    @Test fun musicThatCouldNotGoOnIsNotStartedByALaterCall() {
        val f = playing()
        f.changed(call)
        f.sounds(false)
        assertEquals(Do.Resume, f.changed(gain))
        assertEquals(Do.Abandon, f.startTimedOut())
        assertEquals(Do.Nothing, f.changed(call))
        assertEquals(Do.Nothing, f.changed(gain))
    }

    @Test fun theSessionsEndLetsGo() {
        val f = playing()
        assertEquals(Do.Abandon, f.ended())
        assertEquals(Do.Nothing, f.ended())
        assertEquals(Do.Nothing, f.changed(gain))
        assertEquals(Do.Request, f.sounds(true))
    }

    @Test fun askedBeforeTheStart() {
        val f = AudioFocusRules()
        assertEquals(Do.Request, f.asks())
        assertEquals(Do.Nothing, f.answered(granted))
        assertFalse(f.waits)
        assertTrue(f.starting)
        // Its own report asks nothing more.
        assertEquals(Do.Nothing, f.sounds(true))
        assertFalse(f.starting)
        assertEquals(Do.Nothing, f.asks())
        assertEquals(Do.Abandon, f.sounds(false))
    }

    @Test fun askedDuringACallItWaits() {
        val f = AudioFocusRules()
        assertEquals(Do.Request, f.asks())
        assertEquals(Do.Yield, f.answered(delayed))
        assertTrue(f.waits)
        // (Loaded paused.)
        assertEquals(Do.Nothing, f.sounds(false))
        assertEquals(Do.Resume, f.changed(gain))
        assertFalse(f.waits)
        assertEquals(Do.Nothing, f.sounds(true))
    }

    @Test fun aStartThatFailedLetsGo() {
        val f = AudioFocusRules()
        f.asks()
        f.answered(granted)
        assertEquals(Do.Abandon, f.startTimedOut())
        assertEquals(Do.Nothing, f.changed(gain))
    }

    @Test fun refusedBeforeTheStartIsAskedAgainOnItsReport() {
        val f = AudioFocusRules()
        f.asks()
        assertEquals(Do.Nothing, f.answered(failed))
        assertFalse(f.waits)
        assertEquals(Do.Request, f.sounds(true))
    }

    @Test fun movedToANetworkPlayerDuringTheCall() {
        val f = playing()
        f.changed(call)
        f.sounds(false)
        assertEquals(Do.Abandon, f.ended())
        assertEquals(Do.Nothing, f.sounds(false))
        assertEquals(Do.Nothing, f.changed(gain))
    }
}
