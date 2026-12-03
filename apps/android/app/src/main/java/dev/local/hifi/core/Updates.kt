package dev.local.hifi.core

import androidx.compose.runtime.getValue
import dev.local.hifi.BuildConfig
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Updates for the builds from the website, as updates.svelte.ts keeps them: checked quietly a
 * little after start and once a day, and when asked in Settings. Store builds answer
 * `enabled: false` and Settings shows none of it. Installing is the update notice's: the APK is
 * downloaded with its progress and handed to Android's installer.
 *
 * Only the website's release build ([BuildConfig.UPDATES]) asks or installs anything: the core
 * is built for release in every build type and would say `enabled` in the website's debug and
 * benchmark builds too, whose package must never be replaced by the published APK. Elsewhere no
 * request is made and Settings shows no update row, but in a debug build [pretend] (`--es update
 * ok|notAllowed|failed`) shows a made-up update and a made-up download, so the screens can be
 * looked at; it never reaches the real `update_install`.
 */
class Updates(
    private val api: PlayerApi,
    private val scope: CoroutineScope,
    /** This build may check for and install updates ([BuildConfig.UPDATES]; tests say). */
    private val allowed: Boolean = BuildConfig.UPDATES,
) {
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
    /** Why a check asked for, or the install, failed (a quiet check stays quiet). */
    var error by mutableStateOf<EngineError?>(null)
        private set
    var installing by mutableStateOf(false)
        private set
    /** 0…1 while downloading, or null while the size isn't known. */
    var progress by mutableStateOf<Double?>(null)
        private set
    /** "Later" for this version, until the app starts again. */
    var dismissed by mutableStateOf<String?>(null)

    /** Debug builds: the pretend update ("ok", "notAllowed", "failed"), null for none. */
    var pretend by mutableStateOf<String?>(null)
        private set

    /** The update notice is up: an update found and not put off with "Later". */
    val noticeShown: Boolean get() = update?.let { it.version != dismissed } == true

    fun check(manual: Boolean = false) {
        if (!allowed || checking || installing || pretend != null) return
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
                if (manual && r.update != null) dismissed = null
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

    /** Download the update and hand it to Android's installer (which asks the user to confirm).
     *  Android may first need this app allowed to install apps: the core opens that setting and
     *  answers `installNotAllowed`, whose words say to press the button again. */
    fun install() {
        if (installing) return
        // (Never the real installer outside the website's release build: see the class.)
        if (!allowed && pretend == null) return
        installing = true
        error = null
        progress = null
        val pretending = pretend != null
        scope.launch {
            val watch = launch {
                while (true) {
                    delay(250)
                    val p = if (pretending) pretendProgress() else runCatching { api.updateProgress() }.getOrNull()
                    if (p != null && p.size == 2) progress = if (p[1] > 0) minOf(1.0, p[0].toDouble() / p[1]) else null
                }
            }
            try {
                // (Decided once, here: a pretend update taken away mid-way doesn't become real.)
                if (pretending) pretendInstall() else api.updateInstall()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = engineError(e)
            } finally {
                watch.cancel()
                installing = false
                progress = null
            }
        }
    }

    // ---- debug builds: a pretend update ----

    private var pretendStarted = 0L

    /** Show [kind]'s pretend update: "ok" downloads and ends as if the installer had opened,
     *  "notAllowed" ends as Android's refusal would, "failed" as a broken download; "-" takes it away. */
    fun pretend(kind: String) {
        if (!BuildConfig.DEBUG) return
        if (kind == "-") {
            pretend = null
            update = null
            return
        }
        pretend = kind
        enabled = true
        if (current.isEmpty()) current = BuildConfig.VERSION_NAME
        dismissed = null
        error = null
        update = UpdateInfo(
            version = "0.27.0",
            notes = "## What's new\n\n- **Quality check** on the phone: a spectrum per track\n- Blind test (`ABX`) of the processing\n* Streaming from Qobuz and TIDAL\n\nFixes:\n- The crash notice keeps the report",
            date = null,
        )
    }

    /** Four seconds of a pretend 24 MB download, its size known after the first half second. */
    private fun pretendProgress(): List<Long> {
        val ms = System.currentTimeMillis() - pretendStarted
        val total = 24_000_000L
        return if (ms < 500) listOf(0L, 0L) else listOf(minOf(total, total * (ms - 500) / 3500), total)
    }

    private suspend fun pretendInstall() {
        pretendStarted = System.currentTimeMillis()
        delay(if (pretend == "notAllowed") 300 else 4_200)
        when (pretend) {
            "notAllowed" -> throw BackendError("""{"code":"installNotAllowed"}""")
            "failed" -> throw BackendError("""{"code":"updateFailed","detail":"the download was cut off"}""")
        }
    }

    /** First a little after start, then daily, for as long as the process lives (the website's
     *  release build only). */
    fun start() {
        if (!allowed) return
        scope.launch {
            delay(8_000)
            while (true) {
                check()
                delay(24 * 3600 * 1000L)
            }
        }
    }
}

/** Release notes as plain lines (they are written in Markdown on GitHub): updates.svelte.ts plainNotes. */
fun plainNotes(notes: String?): List<String> {
    if (notes == null) return emptyList()
    return notes.split("\n")
        .map { it.replace("**", "").replace(Regex("^\\s*[-*]\\s+"), "• ").replace("`", "").trim() }
        .filter { it.isNotEmpty() }
        .take(12)
}
