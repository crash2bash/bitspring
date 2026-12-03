package dev.local.hifi.ui.library

import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.Album
import dev.local.hifi.core.AlbumChecks
import dev.local.hifi.core.BadgeTone
import dev.local.hifi.core.Dynamics
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.QualityReport
import dev.local.hifi.core.RipResult
import dev.local.hifi.core.Words
import dev.local.hifi.core.badgeTone
import dev.local.hifi.core.errorText
import dev.local.hifi.core.ripBad
import dev.local.hifi.core.ripBadTracks
import dev.local.hifi.core.verdictCounts
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type
import kotlin.math.abs
import kotlin.math.roundToInt

// The album page's word on its files (Library.svelte's `album-files` strip and the track
// markers): the rip check's question and verdict, the quality summary, the album's dynamics,
// and the badges on the tracks.

fun Strings.verdictLabel(kind: String): String = t("q.v.$kind")

/** A sentence of the quality check, its kHz figures in this language's style. */
fun Strings.say(w: Words): String = t(w.key, *w.khz.map { (k, v) -> k to num(v, 1) }.toTypedArray())

/** The rip check's verdict in a sentence (written to follow "Rip:", so it starts small). */
fun Strings.ripText(rip: RipResult, numbers: List<Int?>): String = when {
    rip.kind == "unfit" -> t("rip.unfit.${rip.why}")
    rip.status == "verified" -> sentences(tn("rip.verified", rip.matching), if (rip.offset != 0L) t("rip.pressing", "n" to num(abs(rip.offset))) else null)
    rip.status == "partly" -> ripBadTracks(rip, numbers).map { num(it) }.let { bad -> tn("rip.partly", bad.size, "tracks" to list(*bad.toTypedArray())) }
    rip.status == "different" -> tn("rip.different", rip.known)
    else -> t("rip.unknown")
}

/** "Upsampled (11), Looks genuine (1)": the album's verdicts, most common first. */
fun Strings.qualitySummary(reports: List<QualityReport>): String {
    val counts = verdictCounts(reports)
    return list(*counts.map { (k, n) -> if (counts.size > 1) "${verdictLabel(k)} (${num(n)})" else verdictLabel(k) }.toTypedArray())
}

/** The album's figures as one line: "DR 9, loudness range 7 LU". */
fun Strings.albumDynamics(d: Dynamics?): String = if (d == null) "" else list(
    d.dr?.let { t("dyn.dr", "n" to num(it.roundToInt())) },
    d.lra?.let { t("dyn.lra", "n" to num(it.roundToInt())) },
)

/**
 * What the player found out about the album's files, under its head: the rip check's question
 * (it is the one thing here that goes online, so it asks), a failed check, and the facts — the
 * rip's verdict, the quality summary, the dynamic range.
 */
@Composable
fun AlbumFiles(album: Album, tracks: List<LibTrack>, checks: AlbumChecks, dynamics: Dynamics?, quality: List<QualityReport>) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    if (checks.ripAsking == album.id) {
        // It opens under the album's buttons, often below the fold: brought into sight, or the
        // greyed-out button looks like a check that runs and never ends.
        val sight = remember { BringIntoViewRequester() }
        LaunchedEffect(Unit) { sight.bringIntoView() }
        Column(Modifier.fillMaxWidth().bringIntoViewRequester(sight).padding(bottom = 8.dp).semantics { liveRegion = LiveRegionMode.Polite }) {
            Text(s.t("rip.ask"), style = Type.body, color = c.on)
            Row(Modifier.padding(top = 2.dp), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                QuietLink(s.t("rip.go"), onClick = { checks.checkRip(album, tracks) })
                QuietLink(s.t("pl.cancel"), onClick = { checks.ripAsking = null })
            }
        }
    }
    checks.ripError?.takeIf { it.first == album.id }?.let { (_, e) ->
        Text(s.t("rip.error", "error" to s.errorText(e)), style = Type.body, color = c.alarm, modifier = Modifier.padding(bottom = 8.dp))
    }
    checks.qualityError?.takeIf { it.first == album.id }?.let { (_, name, e) ->
        Text(s.t("q.error", "name" to name, "error" to s.errorText(e)), style = Type.body, color = c.alarm, modifier = Modifier.padding(bottom = 8.dp))
    }
    val rip = checks.rips[album.id]
    val showRip = rip != null && checks.ripping?.album != album.id
    val showQuality = quality.isNotEmpty() && checks.checking?.album != album.id
    val dyn = s.albumDynamics(dynamics)
    if (showRip || showQuality || dyn.isNotEmpty()) {
        Column(Modifier.fillMaxWidth().padding(bottom = 10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (showRip && rip != null) Fact(s.t("rip.label"), s.ripText(rip, tracks.map { it.trackNumber }).replaceFirstChar { it.uppercase() }, bad = ripBad(rip))
            if (showQuality) Fact(s.t("q.summary"), s.qualitySummary(quality))
            if (dyn.isNotEmpty()) Fact(s.t("dyn.label"), dyn)
        }
    }
}

/** One of the facts: its name over it, dim; what was found in mist (alarm when it is bad news). */
@Composable
private fun Fact(label: String, value: String, bad: Boolean = false) {
    val c = LocalTokens.current.colors
    Column(Modifier.widthIn(max = 560.dp)) {
        Text(label, style = Type.small, color = c.mistDim)
        Text(value, style = Type.body, color = if (bad) c.alarm else c.mist, modifier = Modifier.padding(top = 2.dp))
    }
}

/**
 * A track's markers after its title: "differs" when the database's rips disagree with it, and
 * the quality check's verdict, which opens its report. A genuine file gets a tick, not a word.
 */
@Composable
fun TrackMarkers(ripMiss: Boolean, report: QualityReport?, onOpen: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    if (ripMiss) Badge(s.t("rip.track"), c.alarm, Modifier.padding(start = 6.dp))
    if (report != null) {
        val kind = report.verdict.kind
        val tone = badgeTone(kind)
        val color = when (tone) {
            BadgeTone.Suspect -> c.alarm
            BadgeTone.Ok -> c.on
            BadgeTone.Open -> c.mist
        }
        val shape = RoundedCornerShape(50)
        Box(
            // (A finger's height to tap, the pill itself small.)
            Modifier.padding(start = 4.dp).heightIn(min = 40.dp).clip(shape)
                .clickable(role = Role.Button, onClickLabel = s.t("q.dialog"), onClick = onOpen).padding(horizontal = 2.dp),
            contentAlignment = Alignment.Center,
        ) {
            if (tone == BadgeTone.Ok) Ic(R.drawable.ic_check, color, size = 16.dp, label = s.verdictLabel(kind))
            else Badge(s.verdictLabel(kind), color)
        }
    }
}

@Composable
private fun Badge(text: String, color: androidx.compose.ui.graphics.Color, modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(50)
    Text(
        text,
        style = Type.caption.copy(fontWeight = FontWeight.Medium),
        color = color,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
        modifier = modifier.widthIn(max = 120.dp).border(1.dp, color, shape).padding(horizontal = 7.dp, vertical = 1.dp),
    )
}

/** The album's own actions after the four of every album: "Check quality" and "Verify the rip", with their progress. */
fun Strings.checkLabel(checks: AlbumChecks, album: Album): String =
    checks.checking?.takeIf { it.album == album.id }?.let { t("q.checking", "done" to num(it.done), "total" to num(it.total)) } ?: t("q.check")

fun Strings.ripLabel(checks: AlbumChecks, album: Album): String =
    checks.ripping?.takeIf { it.album == album.id }?.let { t("rip.reading", "done" to num(it.done), "total" to num(it.total)) } ?: t("rip.check")
