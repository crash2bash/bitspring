package dev.local.hifi.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** Where a report can go, if the user decides to send it (CrashNotice.svelte). Nothing is put in
 *  the address: they paste the text themselves. */
const val ISSUES_URL = "https://github.com/crash2bash/bitspring/issues/new"

/**
 * Error reports from earlier runs, kept on this device (crash.rs; App.kt writes Java's): read
 * once at start. The app sends them nowhere; the notice offers to copy one and open GitHub's
 * new-issue page, or to delete it.
 */
class CrashReports(private val api: PlayerApi, private val scope: CoroutineScope) {
    var report by mutableStateOf<String?>(null)
        private set

    fun load() {
        scope.launch { report = runCatching { api.crashReport() }.getOrNull()?.takeIf { it.isNotBlank() } }
    }

    /** The user has dealt with the reports (sent them or not): forget them. */
    fun dismiss() {
        report = null
        scope.launch { runCatching { api.crashDismiss() } }
    }
}
