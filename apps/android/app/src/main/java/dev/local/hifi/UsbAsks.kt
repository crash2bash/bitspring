package dev.local.hifi

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * One question to the user per USB device at a time: "Ask again" and a track that starts may
 * both want access to the same DAC, and whoever comes second waits for the answer to the
 * question already on the screen instead of putting a second dialog over it.
 */
internal class UsbAsks {
  private class Ask {
    val answered = CountDownLatch(1)
    @Volatile var granted: Boolean? = null
    var waiting = 0
    var done: () -> Unit = {}

    fun answer(granted: Boolean?) {
      if (answered.count == 0L) return
      this.granted = granted
      answered.countDown()
    }
  }

  private val asks = HashMap<Int, Ask>()

  /**
   * The user's answer about device [id], waited for up to [timeoutMs]; null: none in time, or
   * the device went ([gone]). With no question about it open, [show] puts one: it is handed
   * where the answer goes, and returns what to undo once nobody waits any more. Blocks.
   */
  fun ask(id: Int, timeoutMs: Long, show: (answer: (Boolean) -> Unit) -> (() -> Unit)): Boolean? {
    var first = false
    val ask = synchronized(asks) {
      // (One already answered is over, though those who waited for it may not have left yet.)
      val open = asks[id]?.takeIf { it.answered.count > 0 }
      (open ?: Ask().also { asks[id] = it; first = true }).also { it.waiting++ }
    }
    try {
      if (first) {
        try {
          ask.done = show { granted -> synchronized(asks) { ask.answer(granted) } }
        } catch (e: Throwable) {
          // The question never came up: nobody is left waiting for its answer.
          synchronized(asks) { ask.answer(null) }
          throw e
        }
      }
      ask.answered.await(timeoutMs, TimeUnit.MILLISECONDS)
      return ask.granted
    } finally {
      val last = synchronized(asks) {
        (--ask.waiting == 0).also { if (it && asks[id] === ask) asks.remove(id) }
      }
      if (last) ask.done()
    }
  }

  /** Device [id] was unplugged: nobody waits for an answer about it any more. */
  fun gone(id: Int) = synchronized(asks) { asks.remove(id)?.answer(null) ?: Unit }
}
