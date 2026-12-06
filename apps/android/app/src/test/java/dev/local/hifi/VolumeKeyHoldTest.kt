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
            listOf(Out.Step(1), Out.Released(1, 150)),
            run(1000L to 1, 1150L to 0, 1700L to null),
        )
    }

    @Test
    fun longPressWithTheScreenOffTicksOnTheTimerAndSkipsOnRelease() {
        // (Screen off: no repeats, only the press and the release.)
        val hold = VolumeKeyHold()
        assertEquals(Out.Step(-1), hold.adjust(-1, 0))
        assertEquals(700L, hold.dueAt())
        assertEquals(Out.None, hold.tick(699))
        assertEquals(Out.Held(-1), hold.tick(700))
        assertNull(hold.dueAt())
        assertEquals(Out.None, hold.tick(800))
        assertEquals(Out.Skip(-1, 900), hold.adjust(0, 900))
    }

    @Test
    fun aReleaseAtTheThresholdSkipsEvenIfTheTimerRanLate() {
        assertEquals(listOf(Out.Step(1), Out.Skip(1, 700)), run(0L to 1, 700L to 0))
        assertEquals(listOf(Out.Step(1), Out.Released(1, 699)), run(0L to 1, 699L to 0))
    }

    @Test
    fun aControllersLoneStepNeverSkips() {
        // (MediaController.adjustVolume(ADJUST_RAISE) from a watch or another app: a +1 and no
        // release. The timer still fires, then nothing more comes.)
        val hold = VolumeKeyHold()
        val out = run(0L to 1, 700L to null, 5000L to null, 60_000L to null, hold = hold)
        assertEquals(listOf(Out.Step(1), Out.Held(1)), out)
        assertEquals(false, out.any { it is Out.Skip })
    }

    @Test
    fun aControllersStepsAreStepsEachOneSecondsApart() {
        // (Several lone +1s, more than the stale gap apart: each is a step of its own.)
        assertEquals(
            listOf(Out.Step(1), Out.Step(1), Out.Step(1)),
            run(0L to 1, 2500L to 1, 5000L to 1),
        )
    }

    @Test
    fun aKeyPressAfterAControllersStepIsAPressOfItsOwn() {
        // A controller's lone +1, then a real short press seconds later: a step, released
        // short, no skip (its hold is counted from its own press, not the controller's step).
        assertEquals(
            listOf(Out.Step(1), Out.Step(1), Out.Released(1, 150)),
            run(0L to 1, 3000L to 1, 3150L to 0),
        )
    }

    @Test
    fun threeSecondHoldWithRepeatsTicksOnceAndSkipsOnce() {
        // (Screen on: repeats from 400 ms, every 50 ms.)
        val events = mutableListOf<Pair<Long, Int?>>(0L to 1)
        var t = 400L
        while (t < 3000) {
            events += t to 1
            if (t == 700L) events += t to null
            t += 50
        }
        events += 3000L to 0
        assertEquals(listOf(Out.Step(1), Out.Held(1), Out.Skip(1, 3000)), run(*events.toTypedArray()))
    }

    @Test
    fun repeatsAloneMakeThePressLong() {
        // (A timer that ran late: the repeat past 700 ms decides the tick; the skip still waits.)
        assertEquals(listOf(Out.Step(1), Out.Held(1)), run(0L to 1, 400L to 1, 750L to 1, 800L to 1))
    }

    @Test
    fun aLongDelayBeforeTheFirstRepeatStaysOnePress() {
        // (Touch & hold delay 1.5 s: the first repeat comes 800 ms after the tick.)
        assertEquals(
            listOf(Out.Step(1), Out.Held(1), Out.Skip(1, 1700)),
            run(0L to 1, 700L to null, 1500L to 1, 1550L to 1, 1600L to 1, 1700L to 0),
        )
    }

    @Test
    fun twoQuickPressesAreTwoSteps() {
        assertEquals(
            listOf(Out.Step(1), Out.Released(1, 100), Out.Step(1), Out.Released(1, 100)),
            run(0L to 1, 100L to 0, 200L to 1, 300L to 0, 700L to null, 900L to null),
        )
    }

    @Test
    fun downWithoutUpNeverSkipsThenTheNextPressIsNew() {
        val hold = VolumeKeyHold()
        assertEquals(
            listOf(Out.Step(1), Out.Held(1)),
            run(0L to 1, 700L to null, 5000L to null, hold = hold),
        )
        // The release was lost; a press seconds later is a press of its own.
        assertEquals(listOf(Out.Step(1), Out.Released(1, 100)), run(9000L to 1, 9100L to 0, hold = hold))
    }

    @Test
    fun theOtherKeyStartsANewPress() {
        assertEquals(
            listOf(Out.Step(1), Out.Step(-1), Out.Held(-1), Out.Skip(-1, 900)),
            run(0L to 1, 300L to -1, 1000L to null, 1200L to 0),
        )
    }

    @Test
    fun aReleaseWithNoPressDoesNothing() {
        assertEquals(emptyList<Out>(), run(0L to 0, 700L to null))
    }

    @Test
    fun resetForgetsThePress() {
        // (The music paused, stopped or moved to another track while the key was held.)
        val hold = VolumeKeyHold()
        hold.adjust(1, 0)
        hold.reset()
        assertNull(hold.dueAt())
        assertEquals(Out.None, hold.tick(800))
        assertEquals(Out.None, hold.adjust(0, 900))
    }

    @Test
    fun resetAfterTheTickStillMeansNoSkip() {
        val hold = VolumeKeyHold()
        assertEquals(listOf(Out.Step(-1), Out.Held(-1)), run(0L to -1, 700L to null, hold = hold))
        hold.reset()
        assertEquals(Out.None, hold.adjust(0, 1500))
    }
}
