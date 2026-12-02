package dev.local.hifi

import dev.local.hifi.ui.components.SwipeMath
import dev.local.hifi.ui.components.SwipeMath.Release
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The swiped row's numbers, as swipe.ts has them. */
class SwipeMathTest {
    @Test
    fun aGestureDecidesPastTheSlopOnly() {
        assertNull(SwipeMath.decide(9f, 9f, hasSide = true))
        assertEquals(true, SwipeMath.decide(12f, 2f, hasSide = true))
        // More up-and-down than sideways: the list's scroll.
        assertEquals(false, SwipeMath.decide(12f, 10f, hasSide = true))
        assertEquals(false, SwipeMath.decide(2f, 30f, hasSide = true))
        // Nothing on that side: never a swipe.
        assertEquals(false, SwipeMath.decide(-30f, 0f, hasSide = false))
    }

    @Test
    fun theRowStaysWithinItsReach() {
        assertEquals(0f, SwipeMath.offset(120f, 400f, hasSide = false))
        assertEquals(120f, SwipeMath.offset(120f, 400f, hasSide = true))
        assertEquals(-340f, SwipeMath.offset(-390f, 400f, hasSide = true))
    }

    @Test
    fun lettingGo() {
        val w = 400f
        assertFalse(SwipeMath.isFull(199f, w))
        assertTrue(SwipeMath.isFull(-200f, w))
        assertEquals(Release.Act, SwipeMath.release(210f, w, hasSide = true, openWidth = 96f))
        assertEquals(Release.Open(-96f), SwipeMath.release(-60f, w, hasSide = true, openWidth = 96f))
        assertEquals(Release.Close, SwipeMath.release(51f, w, hasSide = true, openWidth = 96f))
        assertEquals(Release.Close, SwipeMath.release(300f, w, hasSide = false, openWidth = 96f))
    }

    @Test
    fun theOpenButtonFitsItsLabel() {
        assertEquals(84f, SwipeMath.openWidth(10f))
        assertEquals(100f, SwipeMath.openWidth(64f))
        assertEquals(180f, SwipeMath.openWidth(400f))
        assertEquals(0f, SwipeMath.shown(20f))
        assertEquals(1f, SwipeMath.shown(80f))
    }
}
