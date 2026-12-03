package dev.local.hifi.ui.shell

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.local.hifi.core.CrashReports
import dev.local.hifi.core.ISSUES_URL
import dev.local.hifi.core.Updates
import dev.local.hifi.core.errorText
import dev.local.hifi.core.plainNotes
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Dot
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.library.PillButton
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween

/**
 * A floating notice's card, as the headphone hint's: glass in that look, a raised panel with a
 * shadow in the other; a porcelain dot before its title (nothing is processed: no signal colour).
 */
@Composable
fun NoticeCard(title: String, modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    val t = LocalTokens.current
    val c = t.colors
    val shape = RoundedCornerShape(24.dp)
    val surface = if (t.look == Look.Glass) {
        Modifier.glass(shape)
    } else {
        Modifier.dropShadow(shape, Shadow(radius = 30.dp, color = Color(0x8C050C0F), offset = DpOffset(0.dp, 12.dp)))
            .clip(shape).background(c.raised).border(1.dp, c.outline, shape)
    }
    Column(
        modifier.widthIn(max = 520.dp).fillMaxWidth().then(surface)
            .semantics {
                paneTitle = title
                liveRegion = LiveRegionMode.Polite
            }
            .padding(start = 18.dp, end = 18.dp, top = 16.dp, bottom = 12.dp),
    ) {
        Row(verticalAlignment = Alignment.Top) {
            Dot(c.on, Modifier.padding(top = 7.dp), size = 7.dp)
            Text(title, style = Type.label, color = c.on, modifier = Modifier.padding(start = 10.dp))
        }
        content()
    }
}

/**
 * The error report of an earlier run (CrashNotice.svelte): what it holds and that it stays on
 * the phone, the text itself on request, Copy, the GitHub issue page in the browser (the text is
 * pasted there by hand: nothing goes in the address) and Delete. It sends nothing by itself.
 */
@Composable
fun CrashNotice(crashes: CrashReports, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val context = LocalContext.current
    val uri = LocalUriHandler.current
    val report = crashes.report ?: return
    var shown by remember { mutableStateOf(false) }
    var copied by remember { mutableStateOf(false) }
    NoticeCard(s.t("crash.title"), modifier) {
        Text(s.t("crash.sub"), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 6.dp))
        QuietLink(s.t(if (shown) "crash.hide" else "crash.show"), { shown = !shown }, Modifier.padding(top = 2.dp))
        if (shown) {
            val box = RoundedCornerShape(12.dp)
            SelectionContainer {
                Text(
                    report,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 11.sp,
                    lineHeight = 15.sp,
                    color = c.mist,
                    modifier = Modifier.fillMaxWidth().heightIn(max = 220.dp).clip(box).background(c.control)
                        .verticalScroll(rememberScrollState()).padding(10.dp),
                )
            }
        }
        FlowRow(Modifier.padding(top = 10.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            PillButton(s.t(if (copied) "eq.copied" else "crash.copy"), primary = true) {
                val clipboard = context.getSystemService(ClipboardManager::class.java)
                if (clipboard != null) {
                    clipboard.setPrimaryClip(ClipData.newPlainText(s.t("crash.title"), report))
                    copied = true
                } else {
                    // No clipboard: the text is on screen to select by hand.
                    shown = true
                }
            }
            PillButton(s.t("crash.github"), primary = false) { runCatching { uri.openUri(ISSUES_URL) } }
            PillButton(s.t("crash.delete"), primary = false, onClick = crashes::dismiss)
        }
    }
}

/**
 * A newer version (UpdateNotice.svelte, Android's words): the version and the one installed,
 * "What's new" as plain lines, then "Download and install" with Android's note and "Later"; while
 * it downloads, a bar and the percent. Android's installer then asks the user to confirm.
 */
@Composable
fun UpdateNotice(updates: Updates, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val update = updates.update ?: return
    var notesOpen by remember { mutableStateOf(false) }
    val notes = remember(update.notes) { plainNotes(update.notes) }
    NoticeCard(s.t("upd.available", "version" to update.version), modifier) {
        Text(s.t("upd.current", "version" to updates.current), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 4.dp))
        if (notes.isNotEmpty()) {
            QuietLink(s.t("upd.whatsNew"), { notesOpen = !notesOpen }, Modifier.padding(top = 2.dp))
            if (notesOpen) {
                Column(Modifier.heightIn(max = 200.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    notes.forEach { Text(it, style = Type.small, color = c.mist) }
                }
            }
        }
        if (updates.installing) {
            val p = updates.progress
            DownloadBar(p, Modifier.padding(top = 12.dp))
            Text(
                if (p == null) s.t("upd.downloading") else s.t("upd.downloadingPct", "percent" to s.num(Math.round(p * 100))),
                style = Type.small, color = c.mist, modifier = Modifier.padding(top = 6.dp, bottom = 4.dp),
            )
        } else {
            Text(s.t("upd.androidNote"), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 6.dp))
            Row(Modifier.padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                PillButton(s.t("upd.installAndroid"), primary = true, onClick = updates::install)
                QuietLink(s.t("upd.later"), { updates.dismissed = update.version })
            }
        }
        updates.error?.let { Text(s.errorText(it), style = Type.small, color = c.alarm, modifier = Modifier.padding(top = 8.dp)) }
    }
}

/** The download's bar: porcelain over the track, a short stub while the size isn't known. */
@Composable
private fun DownloadBar(progress: Double?, modifier: Modifier = Modifier) {
    val c = LocalTokens.current.colors
    val shown by animateFloatAsState((progress ?: 0.04).toFloat(), tween(200), label = "download")
    Box(
        modifier.fillMaxWidth().height(4.dp).clip(RoundedCornerShape(2.dp)).background(c.track)
            .semantics { progressBarRangeInfo = ProgressBarRangeInfo(progress?.toFloat() ?: 0f, 0f..1f) },
    ) {
        Box(Modifier.fillMaxWidth(if (progress == null) 0.3f else shown).height(4.dp).background(c.played))
    }
}
