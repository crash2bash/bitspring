package dev.local.hifi.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Updates for the builds from the website, as updates.svelte.ts keeps them: checked quietly a
 * little after start and once a day, and when asked in Settings. Store builds answer
 * `enabled: false` and Settings shows none of it. (Installing is the update notice's, which
 * isn't in this app yet: Settings says a newer version exists.)
 */
class Updates(private val api: PlayerApi, private val scope: CoroutineScope) {
    var enabled by mutableStateOf(false)
        private set
    /** The version the core reports; empty until the first check. */
    var current by mutableStateOf("")
        private set
    var update by mutableStateOf<UpdateInfo?>(null)
        private set
    var checking by mutableStateOf(false)
        private set
    /** A check asked for found nothing newer (for the line in Settings). */
    var upToDate by mutableStateOf(false)
        private set
    /** Why a check asked for failed (a quiet one stays quiet). */
    var error by mutableStateOf<EngineError?>(null)
        private set

    fun check(manual: Boolean = false) {
        if (checking) return
        checking = true
        upToDate = false
        if (manual) error = null
        scope.launch {
            try {
                val r = api.updateCheck()
                enabled = r.enabled
                current = r.current
                update = r.update
                upToDate = manual && r.update == null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // A failed background check (offline) stays quiet; one asked for says why.
                if (manual) error = engineError(e)
            } finally {
                checking = false
            }
        }
    }

    /** First a little after start, then daily, for as long as the process lives. */
    fun start() {
        scope.launch {
            delay(8_000)
            while (true) {
                check()
                delay(24 * 3600 * 1000L)
            }
        }
    }
}
