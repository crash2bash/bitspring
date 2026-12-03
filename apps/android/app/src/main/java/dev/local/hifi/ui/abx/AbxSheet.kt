package dev.local.hifi.ui.abx

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.local.hifi.R
import dev.local.hifi.core.ABX_TRIALS
import dev.local.hifi.core.AbxFilter
import dev.local.hifi.core.AbxPrepared
import dev.local.hifi.core.AbxRequest
import dev.local.hifi.core.AbxResult
import dev.local.hifi.core.AbxView
import dev.local.hifi.core.abxNotes
import dev.local.hifi.core.chancePercent
import dev.local.hifi.core.clock
import dev.local.hifi.core.errorText
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import dev.local.hifi.ui.components.FullSheet
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.Segment
import dev.local.hifi.ui.components.SegmentedRow
import dev.local.hifi.ui.library.PillButton
import dev.local.hifi.ui.player.SeekBar
import dev.local.hifi.ui.theme.BarlowSemiCondensed
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type

/**
 * The blind test (AbxDialog.svelte), over the whole screen as the web's dialogs are on a phone:
 * which is A and which B, the three keys of which X is the unknown, the position, the answer
 * with the number of trials (chosen before the first answer), the result with the chance of
 * guessing as well and a mark per trial, and the notes on what was done to make the two fair.
 */
@Composable
fun AbxSheet(state: AbxState) {
    val s = LocalStrings.current
    val request = state.request
    var last by remember { mutableStateOf<AbxRequest?>(null) }
    if (request != null) last = request
    FullSheet(request != null, s.t("abx.title"), onClose = state::close) {
        val r = last ?: return@FullSheet
        AbxContent(r, state)
    }
}

@Composable
private fun AbxContent(request: AbxRequest, state: AbxState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val v = state.view
    val p = v.prepared
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, bottom = 32.dp).widthIn(max = 560.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Text(request.title, style = Type.bodyLarge, color = c.mist)
        Sides(request, p)
        val error = v.error
        when {
            error != null -> Text(s.t("abx.failed", "error" to s.errorText(error)), style = Type.body, color = c.alarm, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Assertive })
            p == null -> {
                Text(s.t(if (request.kind == AbxRequest.Kind.Filters) "abx.preparingFilters" else "abx.preparing"), style = Type.body, color = c.mist)
                LinearProgressIndicator(Modifier.fillMaxWidth().height(2.dp), color = c.on, trackColor = c.track, gapSize = 0.dp)
            }
            p.identical -> Text(s.t("abx.identical"), style = Type.body, color = c.mist)
            else -> {
                if (p.likeness < 0.3) Text(s.t("abx.unlike"), style = Type.body, color = c.alarm)
                Keys(v, state::listen)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    PauseKey(v.paused, state::togglePause)
                    SeekBar(
                        position = state::positionAt,
                        duration = state.duration,
                        playing = !v.paused,
                        enabled = true,
                        onSeek = state::seek,
                        modifier = Modifier.weight(1f).padding(start = 12.dp),
                    )
                }
                val result = v.result
                if (result != null) Result(result, state::again) else Ask(v, state)
                Notes(request.kind, p)
            }
        }
    }
}

/** A and B: which is which is known from the start; the test is about X. */
@Composable
private fun Sides(request: AbxRequest, p: AbxPrepared?) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val (a, b) = when (request.kind) {
        AbxRequest.Kind.Filters -> s.t("abx.filter", "filter" to s.filterName(null)) to (p?.let { s.t("abx.filter", "filter" to s.filterName(it.b.filter)) } ?: s.t("abx.longFilter"))
        AbxRequest.Kind.Processing -> s.t("abx.asIs") to s.t("abx.processed")
    }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        listOf("A" to a, "B" to b).forEach { (k, text) ->
            Row {
                Text(k, fontFamily = BarlowSemiCondensed, fontWeight = FontWeight.SemiBold, fontSize = 15.sp, color = c.on, modifier = Modifier.width(22.dp))
                Text(text, style = Type.body, color = c.mist)
            }
        }
    }
}

/** A side's filter by its names in the Enhancers sheet: "Linear phase, 1M"; the standard one for none. */
fun Strings.filterName(f: AbxFilter?): String {
    if (f == null) return t("enh.filter.standard")
    val name = t("enh.filter.${f.kind}")
    if (f.kind == "apodizing") return name
    val length = if (f.taps == 65536 || f.taps == 1048576) t("enh.len.${f.taps}") else num(f.taps)
    return "$name, $length"
}

/**
 * The three keys: big enough to hit without looking, X between the two and set apart (wider,
 * its edge dashed) as the one nobody knows. The one listened to is lit in solid porcelain.
 */
@Composable
private fun Keys(v: AbxView, onListen: (Char) -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val tall = if (maxWidth < 380.dp) 76.dp else 92.dp
        Row(Modifier.fillMaxWidth().semantics { contentDescription = s.t("abx.listenTo") }, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            listOf('a', 'x', 'b').forEach { w ->
                val on = v.listening == w
                val shape = RoundedCornerShape(28.dp)
                val edge = c.outline
                Box(
                    Modifier.weight(if (w == 'x') 1.25f else 1f).height(tall).clip(shape)
                        .background(if (on) c.mark else c.raised)
                        .then(
                            when {
                                on -> Modifier
                                w == 'x' -> Modifier.drawBehind {
                                    val inset = 0.5.dp.toPx()
                                    drawRoundRect(
                                        edge,
                                        topLeft = androidx.compose.ui.geometry.Offset(inset, inset),
                                        size = androidx.compose.ui.geometry.Size(size.width - 2 * inset, size.height - 2 * inset),
                                        cornerRadius = CornerRadius(28.dp.toPx()),
                                        style = Stroke(1.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(6.dp.toPx(), 5.dp.toPx()))),
                                    )
                                }
                                else -> Modifier.border(1.dp, edge, shape)
                            },
                        )
                        .selectable(on, enabled = v.ready && !v.busy, role = Role.Button) { onListen(w) }
                        .semantics { contentDescription = s.t("abx.listen", "which" to w.uppercase()) },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        w.uppercase(),
                        fontFamily = BarlowSemiCondensed,
                        fontWeight = FontWeight.SemiBold,
                        fontSize = if (tall < 90.dp) 30.sp else 36.sp,
                        color = if (on) c.onMark else c.mist,
                    )
                }
            }
        }
    }
}

@Composable
private fun PauseKey(paused: Boolean, onToggle: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Box(
        Modifier.size(44.dp).clip(CircleShape).border(1.dp, c.outline, CircleShape).clickable(role = Role.Button, onClick = onToggle),
        contentAlignment = Alignment.Center,
    ) {
        Ic(if (paused) R.drawable.ic_play_arrow_fill else R.drawable.ic_pause_fill, c.on, size = 22.dp, label = s.t(if (paused) "common.play" else "common.pause"))
    }
}

/** The trial, the two answers, and before the first answer the number of trials and how it works. */
@Composable
private fun Ask(v: AbxView, state: AbxState) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(s.t("abx.trial", "n" to s.num(v.done + 1), "total" to s.num(v.total)), style = Type.body.copy(fontFeatureSettings = "tnum"), color = c.mist)
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Answer(s.t("abx.isA"), !v.busy, Modifier.weight(1f)) { state.answer(true) }
            Answer(s.t("abx.isB"), !v.busy, Modifier.weight(1f)) { state.answer(false) }
        }
        if (v.choosesTrials) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(s.t("abx.trials"), style = Type.body, color = c.mist, modifier = Modifier.padding(end = 12.dp))
                SegmentedRow(ABX_TRIALS.map { Segment(it, s.num(it)) }, v.total, state::setTrials, Modifier.weight(1f))
            }
            Text(s.t("abx.how"), style = Type.body.copy(lineHeight = 20.sp), color = c.mist)
        }
    }
}

/** An answer: outlined in porcelain, the one action that counts here. */
@Composable
private fun Answer(label: String, enabled: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = LocalTokens.current.colors
    val shape = RoundedCornerShape(22.dp)
    Box(
        modifier.heightIn(min = 48.dp).clip(shape).border(1.dp, c.on, shape)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick).alpha(if (enabled) 1f else 0.6f),
        contentAlignment = Alignment.Center,
    ) {
        Text(label, style = Type.label.copy(fontWeight = FontWeight.SemiBold), color = c.on, textAlign = TextAlign.Center)
    }
}

/** The score, what it means, the chance of guessing as well, and per trial what X was, right or wrong. */
@Composable
private fun Result(r: AbxResult, onAgain: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val (pct, digits) = chancePercent(r.p)
    Column(Modifier.semantics { liveRegion = LiveRegionMode.Polite }, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(
            s.t("abx.result", "correct" to s.num(r.correct), "total" to s.num(r.total)),
            fontFamily = BarlowSemiCondensed, fontWeight = FontWeight.SemiBold, fontSize = 30.sp, lineHeight = 34.sp, color = c.on,
        )
        Text(s.t(if (r.p < 0.05) "abx.heard" else "abx.notHeard"), style = Type.bodyLarge, color = c.on)
        Text(s.t("abx.chance", "percent" to s.num(pct, digits)), style = Type.body, color = c.mist)
        FlowRow(
            Modifier.padding(top = 6.dp, bottom = 8.dp).semantics { contentDescription = s.t("abx.answers") },
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            r.trials.forEachIndexed { i, tr ->
                val right = tr.xIsA == tr.saidA
                val x = if (tr.xIsA) "A" else "B"
                val shape = RoundedCornerShape(8.dp)
                val color = if (right) c.on else c.alarm
                Row(
                    Modifier.height(28.dp).clip(shape)
                        .then(if (right) Modifier.background(c.raised) else Modifier.border(1.dp, c.alarm, shape))
                        .semantics(mergeDescendants = true) { contentDescription = s.t("abx.mark", "n" to s.num(i + 1), "x" to x, "said" to if (tr.saidA) "A" else "B") }
                        .padding(horizontal = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                ) {
                    Text(x, style = Type.caption.copy(fontWeight = FontWeight.SemiBold), color = color)
                    Ic(if (right) R.drawable.ic_check else R.drawable.ic_close, color, size = 12.dp)
                }
            }
        }
        PillButton(s.t("abx.again"), primary = false, onClick = onAgain)
    }
}

/** What was done to make the two comparable, under a hairline: small print, but all of it. */
@Composable
private fun Notes(kind: AbxRequest.Kind, p: AbxPrepared) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    HorizontalDivider(thickness = 1.dp, color = c.outline)
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        abxNotes(kind, p).forEach { n ->
            val params = n.params.map { (k, v) ->
                k to when {
                    k == "time" -> clock(v as Double)
                    v is Double -> s.num(v, 1)
                    else -> v
                }
            }.toMutableList()
            var text: String
            if (n.key == "abx.n.filters") {
                val name = s.filterName(n.filter)
                params += "filter" to name
                text = s.t(n.key, *params.toTypedArray())
                // A name that ends with an abbreviation's dot ("1 Mio.") ends the sentence with that dot.
                if (name.endsWith(".")) text = text.replace("$name.", name)
            } else {
                text = s.t(n.key, *params.toTypedArray())
            }
            Row {
                Text("•", style = Type.caption, color = c.mistDim, modifier = Modifier.width(14.dp))
                Text(text, style = Type.caption.copy(lineHeight = 17.sp), color = c.mistDim)
            }
        }
    }
}
