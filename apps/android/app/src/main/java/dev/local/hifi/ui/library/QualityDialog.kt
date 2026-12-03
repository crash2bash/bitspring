package dev.local.hifi.ui.library

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.local.hifi.core.AlbumChecks
import dev.local.hifi.core.Dynamics
import dev.local.hifi.core.LibTrack
import dev.local.hifi.core.QualityReport
import dev.local.hifi.core.SpectrumChart
import dev.local.hifi.core.khz
import dev.local.hifi.core.resolution
import dev.local.hifi.core.verdictDetail
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.FullSheet
import dev.local.hifi.ui.theme.Barlow
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type
import kotlin.math.roundToInt

/**
 * A track's quality report (QualityDialog.svelte), over the whole screen as the web's dialogs are
 * on a phone: the verdict in a word and a sentence, the average spectrum with the CD's limit and
 * where the music stops, and the facts — the range, the bits in use, the peak, clipping and the
 * dynamics. ("Compare to another file" is the computers': a phone's file picker hands out copies.)
 */
@Composable
fun QualitySheet(checks: AlbumChecks, dynamics: Map<String, Dynamics>) {
    val s = LocalStrings.current
    val open = checks.shown?.takeIf { it.path in checks.quality }
    // (The last one stays drawn while the sheet slides away.)
    var last by remember { mutableStateOf<LibTrack?>(null) }
    if (open != null) last = open
    FullSheet(open != null, s.t("q.dialog"), onClose = { checks.shown = null }) {
        val track = last ?: return@FullSheet
        val report = checks.quality[track.path] ?: return@FullSheet
        QualityContent(track, report, dynamics[track.path])
    }
}

@Composable
private fun QualityContent(track: LibTrack, report: QualityReport, dynamics: Dynamics?) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, bottom = 32.dp).widthIn(max = 680.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Column {
            Text(track.title, style = Type.title, color = c.on)
            Text(s.fileFormat(track), style = Type.body, color = c.mist, modifier = Modifier.padding(top = 2.dp))
        }
        Verdict(report)
        if (report.spectrum.isNotEmpty()) Spectrum(report)
        Facts(report, dynamics)
        Text(s.t("q.note"), style = Type.caption, color = c.mistDim)
    }
}

/** "FLAC 24/96", "MP3 44,1 kHz": the file as it says it is. */
private fun Strings.fileFormat(tr: LibTrack): String =
    if (tr.lossless && tr.bits != null) "${tr.format} ${resolution(tr.bits, tr.sampleRate)}" else "${tr.format} ${khz(tr.sampleRate)} ${t("unit.khz")}"

/** The verdict on a tonal panel, its edge porcelain, alarm when the file is less than it claims, mist when it can't tell. */
@Composable
private fun Verdict(report: QualityReport) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val chart = SpectrumChart(0f, report)
    val edge = when {
        chart.suspect -> c.alarm
        report.verdict.kind == "inconclusive" -> c.mist
        else -> c.on
    }
    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min).clip(RoundedCornerShape(16.dp)).background(c.raised)) {
        Box(Modifier.width(3.dp).fillMaxHeight().background(edge))
        Column(Modifier.padding(start = 12.dp, end = 14.dp, top = 12.dp, bottom = 12.dp)) {
            Text(s.verdictLabel(report.verdict.kind), style = Type.bodyLarge.copy(fontWeight = FontWeight.SemiBold), color = c.on)
            Text(s.say(verdictDetail(report)), style = Type.body.copy(lineHeight = 20.sp), color = c.mist, modifier = Modifier.padding(top = 4.dp))
        }
    }
}

/**
 * The average spectrum, drawn as the web draws its SVG: 120 dB under the loudest point on 30 dB
 * labels, kHz along the bottom at about one label per 60 dp, the trace over a fill that fades
 * down, the CD's limit dashed where the file claims more, and the cutoff where the music stops.
 */
@Composable
private fun Spectrum(report: QualityReport) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val measurer = rememberTextMeasurer()
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val chart = SpectrumChart(maxWidth.value, report)
        Canvas(
            Modifier.fillMaxWidth().height(chart.h.dp).semantics { contentDescription = s.t("q.chart") },
        ) {
            val k = size.width / chart.w
            fun px(v: Float) = v * k
            val tick = TextStyle(fontFamily = Barlow, fontSize = 10.sp, color = c.mistDim, fontFeatureSettings = "tnum")
            for (d in chart.yTicks) {
                val y = px(chart.y(d.toDouble()))
                drawLine(c.outline, Offset(px(chart.padL), y), Offset(px(chart.w - chart.padR), y), strokeWidth = 1.dp.toPx())
                label(measurer, s.num(d), tick, px(chart.padL - 6), y + px(3f), Anchor.End)
            }
            for (hz in chart.xTicks) {
                label(measurer, s.num(hz / 1000), tick, px(chart.x(hz.toDouble())), px(chart.h - 6), if (hz == 0) Anchor.Start else Anchor.Middle)
            }
            label(measurer, s.t("unit.khz"), tick, px(chart.w - chart.padR), px(chart.h - 6), Anchor.End)

            val points = chart.points()
            if (points.isNotEmpty()) {
                val line = Path().apply {
                    points.forEachIndexed { i, (x, y) -> if (i == 0) moveTo(px(x), px(y)) else lineTo(px(x), px(y)) }
                }
                val floor = px(chart.y(chart.bottom))
                val area = Path().apply {
                    addPath(line)
                    lineTo(px(chart.x(chart.nyquist)), floor)
                    lineTo(px(chart.x(0.0)), floor)
                    close()
                }
                drawPath(area, Brush.verticalGradient(listOf(c.on.copy(alpha = 0.45f), c.on.copy(alpha = 0.02f)), startY = px(chart.padT), endY = floor))
                drawPath(line, c.on, style = Stroke(width = 1.3.dp.toPx(), join = StrokeJoin.Round))
            }
            val top = px(chart.padT)
            val bottom = px(chart.padT + chart.ph)
            if (chart.showCd) {
                val x = px(chart.x(SpectrumChart.CD_HZ))
                drawLine(c.mist, Offset(x, top), Offset(x, bottom), strokeWidth = 1.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 4.dp.toPx())))
                label(measurer, s.t("q.cd"), tick.copy(color = c.mist), x + px(4f), top + px(10f), Anchor.Start)
            }
            chart.cutoff?.let { hz ->
                val x = px(chart.x(hz))
                val color = if (chart.suspect) c.alarm else c.mist
                drawLine(color, Offset(x, top), Offset(x, bottom), strokeWidth = 1.5.dp.toPx())
                val text = "${s.khz(hz)} ${s.t("unit.khz")}"
                val style = tick.copy(fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = color)
                // (Kept inside the chart: a cutoff near the top of the range would push it out.)
                val wide = measurer.measure(text, style).size.width
                val right = x + px(4f) + wide > size.width
                label(measurer, text, style, if (right) x - px(4f) else x + px(4f), bottom - px(6f), if (right) Anchor.End else Anchor.Start)
            }
        }
    }
}

private enum class Anchor { Start, Middle, End }

/** Text placed by its baseline, as SVG's `text` with its `text-anchor`. */
private fun DrawScope.label(measurer: TextMeasurer, text: String, style: TextStyle, x: Float, baseline: Float, anchor: Anchor) {
    val r = measurer.measure(text, style)
    val left = when (anchor) {
        Anchor.Start -> x
        Anchor.Middle -> x - r.size.width / 2f
        Anchor.End -> x - r.size.width
    }
    drawText(r, topLeft = Offset(left, baseline - r.firstBaseline))
}

/** The facts, two to a row: what the file holds and how it was mastered. */
@Composable
private fun Facts(report: QualityReport, dynamics: Dynamics?) {
    val s = LocalStrings.current
    val facts = buildList {
        val dsd = report.verdict.kind == "dsd"
        if (!dsd) add(Triple(s.t("q.range"), report.cutoffHz?.let { s.t("q.upTo", "khz" to s.khz(it)) } ?: s.t("q.full"), false))
        if (report.effectiveBits != null && report.bits != null) {
            add(Triple(s.t("q.bitsUsed"), s.t("q.bitsOf", "n" to report.effectiveBits, "of" to report.bits), report.effectiveBits < report.bits))
        }
        if (!dsd) {
            add(Triple(s.t("q.peak"), "${s.num(report.peakDb, 1)} dBFS", false))
            add(Triple(s.t("q.clipping"), if (report.clipped > 0) s.num(report.clipped) else s.t("q.none"), report.clipped > 0))
        }
        dynamics?.dr?.let { add(Triple(s.t("dyn.label"), s.t("dyn.dr", "n" to s.num(it.roundToInt())), false)) }
        dynamics?.lra?.let { add(Triple(s.t("dyn.range"), "${s.num(it, 1)} LU", false)) }
        dynamics?.lufs?.let { add(Triple(s.t("dyn.loudness"), "${s.num(it, 1)} LUFS", false)) }
    }
    val c = LocalTokens.current.colors
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        facts.chunked(2).forEach { row ->
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                row.forEach { (label, value, bad) ->
                    Column(Modifier.weight(1f)) {
                        Text(label, style = Type.small, color = c.mist)
                        Text(value, style = Type.body.copy(fontFeatureSettings = "tnum"), color = if (bad) c.alarm else c.on, modifier = Modifier.padding(top = 2.dp))
                    }
                }
                if (row.size == 1) Box(Modifier.weight(1f))
            }
        }
    }
}
