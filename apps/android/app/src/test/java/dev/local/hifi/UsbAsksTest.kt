package dev.local.hifi

import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Access to a USB DAC asked for from two places at once: one dialog, one answer for both. */
class UsbAsksTest {
    private val asks = UsbAsks()
    private val shown = AtomicInteger()
    private val undone = AtomicInteger()
    @Volatile private var answer: (Boolean) -> Unit = {}
    private var up = CountDownLatch(1)
    /** Keeps the one who shows the dialog from starting to wait. */
    private var hold = CountDownLatch(0)

    private fun ask(id: Int = 1002, timeoutMs: Long = 10_000): CompletableFuture<Boolean?> {
        val got = CompletableFuture<Boolean?>()
        val t = Thread {
            try {
                got.complete(asks.ask(id, timeoutMs) { a ->
                    shown.incrementAndGet()
                    answer = a
                    up.countDown()
                    hold.await(5, TimeUnit.SECONDS);
                    { undone.incrementAndGet(); Unit }
                })
            } catch (e: Throwable) {
                got.completeExceptionally(e)
            }
        }
        t.start()
        threads += t
        return got
    }

    private val threads = mutableListOf<Thread>()

    private fun dialogUp() = assertTrue(up.await(5, TimeUnit.SECONDS))

    /** Every asker is waiting for the answer. */
    private fun allWait() {
        val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
        while (threads.any { it.isAlive && it.state != Thread.State.TIMED_WAITING }) {
            assertTrue("askers never came to wait", System.nanoTime() < until)
            Thread.sleep(5)
        }
    }

    private fun CompletableFuture<Boolean?>.now(): Boolean? = get(5, TimeUnit.SECONDS)

    private fun allLeft() = threads.forEach { it.join(5_000) }

    @Test
    fun twoAskersShareOneDialogAndItsAnswer() {
        for (said in listOf(true, false)) {
            up = CountDownLatch(1)
            shown.set(0)
            undone.set(0)
            val button = ask()
            dialogUp()
            val track = ask()
            allWait()
            answer(said)
            assertEquals(said, button.now())
            assertEquals(said, track.now())
            allLeft()
            assertEquals(1, shown.get())
            assertEquals(1, undone.get())
        }
    }

    @Test
    fun askedAgainAfterAnAnswerTheDialogComesUpAgain() {
        val first = ask()
        dialogUp()
        answer(false)
        assertEquals(false, first.now())
        up = CountDownLatch(1)
        val second = ask()
        dialogUp()
        answer(true)
        assertEquals(true, second.now())
        assertEquals(2, shown.get())
    }

    @Test
    fun oneWhoGivesUpLeavesTheDialogToTheOther() {
        hold = CountDownLatch(1)
        val button = ask(timeoutMs = 100)
        dialogUp()
        val track = ask()
        allWait()
        hold.countDown()
        assertNull(button.now())
        assertEquals(0, undone.get())
        answer(true)
        assertEquals(true, track.now())
        allLeft()
        assertEquals(1, shown.get())
        assertEquals(1, undone.get())
    }

    @Test
    fun unpluggedNobodyWaitsAndTheNextPlugIsAskedAnew() {
        val first = ask()
        dialogUp()
        asks.gone(7)
        assertTrue(!first.isDone)
        asks.gone(1002)
        assertNull(first.now())
        // The same device id again: its own dialog.
        up = CountDownLatch(1)
        val second = ask()
        dialogUp()
        answer(true)
        assertEquals(true, second.now())
        assertEquals(2, shown.get())
    }

    @Test
    fun twoDacsAreTwoQuestions() {
        val one = ask(1002)
        dialogUp()
        val answerOne = answer
        up = CountDownLatch(1)
        val two = ask(1003)
        dialogUp()
        answer(false)
        assertEquals(false, two.now())
        answerOne(true)
        assertEquals(true, one.now())
    }

    @Test
    fun aDialogThatFailsToComeUpBlocksNothing() {
        try {
            asks.ask(1002, 10_000) { throw SecurityException("no") }
            fail("the failure is the asker's to know")
        } catch (_: SecurityException) {
        }
        val next = ask()
        dialogUp()
        answer(true)
        assertEquals(true, next.now())
    }
}
