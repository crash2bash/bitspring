package dev.local.hifi

import dev.local.hifi.core.VolumeKeyHold
import dev.local.hifi.core.VolumeKeyHold.Out
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Long presses of the volume keys from the steps a remote volume session receives. */
class VolumeKeyHoldTest {
    /** Runs [events] (time ms to step; null = the timer at that time) and gives what came out. */
    private fun run(vararg events: Pair<Long, Int?>, hold: VolumeKeyHold = VolumeKeyHold()): List<Out> =
        events.map { (t, step) -> if (step == null) hold.tick(t) else hold.adjust(step, t) }.filter { it != Out.None }

    @Test
    fun shortPressStepsOnce() {
        assertEquals(
            listOf(Out.Step(1), Out.Released(1, 150, false)),
            run(1000L to 1, 1150L to 0, 1700L to null),
        )
    }

    @Test
    fun longPressWithTheScreenOffSkipsOnTheTimer() {
        // (Screen off: no repeats, only the press and the release.)
        val hold = VolumeKeyHold()
        assertEquals(Out.Step(-1), hold.adjust(-1, 0))
        assertEquals(700L, hold.dueAt())
        assertEquals(Out.None, hold.tick(699))
        assertEquals(Out.Skip(-1), hold.tick(700))
        assertNull(hold.dueAt())
        assertEquals(Out.Released(-1, 900, true), hold.adjust(0, 900))
    }

    @Test
    fun threeSecondHoldWithRepeatsSkipsOnce() {
        // (Screen on: repeats from 400 ms, every 50 ms.)
        val events = mutableListOf<Pair<Long, Int?>>(0L to 1)
        var t = 400L
        while (t < 3000) {
            events += t to 1
            if (t == 700L) events += t to null
            t += 50
        }
        events += 3000L to 0
        assertEquals(listOf(Out.Step(1), Out.Skip(1), Out.Released(1, 3000, true)), run(*events.toTypedArray()))
    }

    @Test
    fun repeatsAloneMakeThePressLong() {
        // (A timer that ran late: the repeat past 700 ms decides.)
        assertEquals(listOf(Out.Step(1), Out.Skip(1)), run(0L to 1, 400L to 1, 750L to 1, 800L to 1))
    }

    @Test
    fun aLongDelayBeforeTheFirstRepeatStaysOnePress() {
        // (Touch & hold delay 1.5 s: the first repeat comes 800 ms after the skip.)
        assertEquals(
            listOf(Out.Step(1), Out.Skip(1), Out.Released(1, 1700, true)),
            run(0L to 1, 700L to null, 1500L to 1, 1550L to 1, 1600L to 1, 1700L to 0),
        )
    }

    @Test
    fun twoQuickPressesAreTwoSteps() {
        assertEquals(
            listOf(Out.Step(1), Out.Released(1, 100, false), Out.Step(1), Out.Released(1, 100, false)),
            run(0L to 1, 100L to 0, 200L to 1, 300L to 0, 700L to null, 900L to null),
        )
    }

    @Test
    fun downWithoutUpSkipsOnceThenTheNextPressIsNew() {
        val hold = VolumeKeyHold()
        assertEquals(
            listOf(Out.Step(1), Out.Skip(1)),
            run(0L to 1, 700L to null, 5000L to null, hold = hold),
        )
        // The release was lost; a press seconds later is a press of its own.
        assertEquals(listOf(Out.Step(1), Out.Released(1, 100, false)), run(9000L to 1, 9100L to 0, hold = hold))
    }

    @Test
    fun theOtherKeyStartsANewPress() {
        assertEquals(
            listOf(Out.Step(1), Out.Step(-1), Out.Skip(-1)),
            run(0L to 1, 300L to -1, 700L to null, 1000L to null),
        )
    }

    @Test
    fun aReleaseWithNoPressDoesNothing() {
        assertEquals(emptyList<Out>(), run(0L to 0, 700L to null))
    }

    @Test
    fun resetForgetsThePress() {
        val hold = VolumeKeyHold()
        hold.adjust(1, 0)
        hold.reset()
        assertEquals(Out.None, hold.tick(800))
        assertEquals(Out.None, hold.adjust(0, 900))
    }
}
