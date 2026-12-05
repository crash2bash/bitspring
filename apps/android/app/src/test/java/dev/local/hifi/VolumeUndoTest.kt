package dev.local.hifi

import dev.local.hifi.core.VolumeUndo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Taking back the step a long press of a volume key made, only over what that press left. */
class VolumeUndoTest {
    @Test
    fun nothingElseMovedItSoTheStepGoesBack() {
        val press = VolumeUndo(route = "speaker", before = 7, after = 6)
        assertEquals(7, press.target("speaker", 6))
    }

    @Test
    fun aWatchOrThePanelMovedItDuringTheHold() {
        // (The level isn't the one the press left: putting 7 back would undo that change.)
        val press = VolumeUndo(route = "speaker", before = 7, after = 6)
        assertNull(press.target("speaker", 9))
        assertNull(press.target("speaker", 7))
    }

    @Test
    fun theMusicMovedToAnotherOutput() {
        // (Bluetooth went away during the hold: the speaker has its own level, maybe the same
        // number; the headphones' old level must not land on it.)
        val press = VolumeUndo(route = listOf(42) to 0, before = 12, after = 11)
        assertNull(press.target(listOf(2) to 1, 11))
        assertNull(press.target(listOf(42) to 1, 11))
        assertEquals(12, press.target(listOf(42) to 0, 11))
    }

    @Test
    fun anotherDacCameMeanwhile() {
        // (The DAC's volume went away and came back: a new generation, whatever its level.)
        val press = VolumeUndo(route = 3, before = 25, after = 26)
        assertNull(press.target(4, 26))
        assertEquals(25, press.target(3, 26))
    }

    @Test
    fun aStepThatMovedNothingPutsBackTheSameLevel() {
        // (At the top or the bottom the step changes nothing: the undo is harmless.)
        val press = VolumeUndo(route = 1, before = 50, after = 50)
        assertEquals(50, press.target(1, 50))
    }

    @Test
    fun noRouteKnownStillComparesTheLevel() {
        val press = VolumeUndo(route = null, before = 3, after = 4)
        assertEquals(3, press.target(null, 4))
        assertNull(press.target(null, 5))
    }
}
