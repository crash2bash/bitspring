package dev.local.hifi.ui.abx

import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.local.hifi.core.AbxRequest
import dev.local.hifi.core.AbxView
import dev.local.hifi.core.Interrupted
import dev.local.hifi.core.PlayerApi
import dev.local.hifi.core.PlayerState
import dev.local.hifi.core.engineError
import dev.local.hifi.core.pausedAfterAbx
import dev.local.hifi.core.resumeAfterAbx
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * The blind test while it is open (AbxDialog.svelte with the page's part of it): asked for by
 * the Enhancers sheet, it notes what the player was playing, prepares the two on the picked
 * output, follows the position (and starts the music over when it has run out), and when it is
 * closed stops its sound and plays the queue's track on from where it was.
 */
class AbxState(private val api: PlayerApi, private val player: PlayerState, private val scope: CoroutineScope) {
    var request by mutableStateOf<AbxRequest?>(null)
        private set
    var view by mutableStateOf(AbxView())
        private set
    var position by mutableDoubleStateOf(0.0)
        private set
    var duration by mutableDoubleStateOf(0.0)
        private set
    /** When [position] was read (uptime ms): the bar runs on smoothly between reads. */
    private var positionRead = 0L

    /** The position at an uptime, for the seek bar. */
    fun positionAt(uptimeMs: Long): Double =
        if (view.paused || positionRead == 0L) position else (position + (uptimeMs - positionRead) / 1000.0).coerceAtMost(duration)

    /** What the test interrupted. */
    private var interrupted: Interrupted? = null
    /** When the sleep timer set before the test pauses the music (SystemClock.elapsedRealtime). */
    private var sleepsAt: Long? = null
    /** Each test its own number: answers for a closed one are dropped. */
    private var generation = 0
    private var timer: Job? = null

    fun start(next: AbxRequest) {
        if (request != null) return
        interrupted = player.interruption()
        sleepsAt = player.sleep?.endsAt
        player.blindTest = true
        val mine = ++generation
        view = AbxView()
        position = 0.0
        positionRead = 0L
        duration = 0.0
        request = next
        scope.launch {
            try {
                val info = api.abxStart(next.kind.id, next.path, player.selected, player.exclusive, view.total)
                if (mine != generation) return@launch
                view = view.prepared(info)
                duration = info.prepared.seconds
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (mine == generation) view = view.failed(engineError(e))
            }
        }
        timer = scope.launch { follow(mine) }
    }

    /** The position, and the music starting over when it has run out (every 200 ms, as the web's timer). */
    private suspend fun follow(mine: Int) {
        while (isActiveTest(mine)) {
            delay(200)
            val v = view
            if (!v.ready || v.error != null) continue
            val s = runCatching { api.status() }.getOrNull() ?: continue
            if (!isActiveTest(mine)) return
            if (s.active && !s.finished) {
                position = s.position
                positionRead = SystemClock.uptimeMillis()
                view = view.copy(paused = s.paused)
            } else if (!view.busy && !view.paused) {
                runCatching { api.abxListen(view.listening) }
            }
        }
    }

    private suspend fun isActiveTest(mine: Int) = mine == generation && request != null && kotlin.coroutines.coroutineContext.isActive

    fun listen(which: Char) {
        val next = view.listen(which) ?: return
        view = next
        val mine = generation
        scope.launch {
            try {
                api.abxListen(which)
                if (mine == generation) view = view.listened()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (mine == generation) view = view.failed(engineError(e))
            }
        }
    }

    fun answer(isA: Boolean) {
        val next = view.answer() ?: return
        view = next
        val mine = generation
        scope.launch {
            try {
                val p = api.abxAnswer(isA)
                if (mine == generation) view = view.answered(p)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (mine == generation) view = view.failed(engineError(e))
            }
        }
    }

    fun again() {
        view = view.again()
        scope.launch { runCatching { api.abxAgain() } }
    }

    fun setTrials(n: Int) {
        if (!view.choosesTrials) return
        val mine = generation
        scope.launch {
            val total = runCatching { api.abxSetTrials(n) }.getOrNull() ?: return@launch
            if (mine == generation) view = view.copy(total = total)
        }
    }

    fun togglePause() {
        val paused = !view.paused
        view = view.copy(paused = paused)
        scope.launch { runCatching { api.setPaused(paused) } }
    }

    fun seek(seconds: Double) {
        position = seconds
        positionRead = SystemClock.uptimeMillis()
        scope.launch { runCatching { api.seek(seconds) } }
    }

    /** Closed: the test's sound stops, and what it interrupted plays on from where it was. */
    fun close() {
        if (request == null) return
        val was = interrupted
        interrupted = null
        request = null
        generation++
        timer?.cancel()
        player.blindTest = false
        scope.launch {
            runCatching { api.abxStop() }
            // (Closed before the test had taken the output: the music never stopped.)
            val active = runCatching { api.status().active }.getOrDefault(false)
            if (!resumeAfterAbx(was, player.queue, active)) return@launch
            player.resumeAt(was!!.index, was.position, pausedAfterAbx(was, sleepsAt, SystemClock.elapsedRealtime()))
        }
    }
}
