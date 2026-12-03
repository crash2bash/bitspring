package dev.local.hifi.ui.eq

import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import dev.local.hifi.core.CurveScale
import dev.local.hifi.core.EqBand
import dev.local.hifi.core.hasGain
import dev.local.hifi.core.nodeDb
import dev.local.hifi.core.roundF
import dev.local.hifi.core.roundG
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.i18n.Strings
import kotlin.math.pow

/**
 * The curve's bands for a screen reader (EqCurve.svelte's focusable dots): one node per band,
 * over its dot, read as "Band 3, Peak, 1000 Hz, +2 dB, Q 1.41". A swipe up or down changes its
 * gain by half a decibel (a band without a gain: its Q), the actions menu moves its frequency by
 * a sixth of an octave (the web's Shift+arrow), and a double tap selects it for the table below.
 * Nothing is drawn: the dots are the curve's own drawing.
 */
@Composable
internal fun CurveBands(state: EqualizerState, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val p = state.draft ?: return
    Layout(
        content = {
            p.bands.forEachIndexed { i, b ->
                Box(
                    Modifier.semantics {
                        contentDescription = s.bandLabel(b, i)
                        selected = state.selectedBand == i
                        onClick { state.selectedBand = i; true }
                        if (hasGain(b.kind)) {
                            progressBarRangeInfo = ProgressBarRangeInfo(b.gain.toFloat().coerceIn(-MAX_GAIN, MAX_GAIN), -MAX_GAIN..MAX_GAIN, steps = GAIN_STEPS)
                            setProgress { v -> state.patchBand(i) { it.copy(gain = roundG(v.toDouble().coerceIn(-30.0, 30.0))) }; true }
                        } else {
                            progressBarRangeInfo = ProgressBarRangeInfo(b.q.toFloat().coerceIn(0.05f, 50f), 0.05f..50f)
                            setProgress { v -> state.patchBand(i) { it.copy(q = Math.round(v.toDouble().coerceIn(0.05, 50.0) * 1000) / 1000.0) }; true }
                        }
                        customActions = listOf(
                            CustomAccessibilityAction(s.t("eq.a11y.freqUp")) {
                                state.patchBand(i) { it.copy(freq = roundF(minOf(22000.0, it.freq * SIXTH))) }
                                true
                            },
                            CustomAccessibilityAction(s.t("eq.a11y.freqDown")) {
                                state.patchBand(i) { it.copy(freq = roundF(maxOf(10.0, it.freq / SIXTH))) }
                                true
                            },
                        )
                    },
                )
            }
        },
        modifier = modifier,
    ) { measurables, constraints ->
        val w = constraints.maxWidth
        val h = constraints.maxHeight
        // The same scale the curve draws with (EqCurve: 10 dp above, 22 dp below for the labels).
        val scale = CurveScale(w.toFloat(), h.toFloat(), state.range, 10.dp.toPx(), 22.dp.toPx())
        val side = 32.dp.roundToPx()
        val placed = measurables.map { it.measure(Constraints.fixed(side, side)) }
        layout(w, h) {
            placed.forEachIndexed { i, pl ->
                val b = p.bands.getOrNull(i) ?: return@forEachIndexed
                val x = (scale.x(b.freq) - side / 2).toInt().coerceIn(0, (w - side).coerceAtLeast(0))
                val y = (scale.y(nodeDb(b)) - side / 2).toInt().coerceIn(0, (h - side).coerceAtLeast(0))
                pl.place(x, y)
            }
        }
    }
}

/** EqCurve.svelte's nodeLabel. */
private fun Strings.bandLabel(b: EqBand, i: Int): String = listOfNotNull(
    t("eq.band", "n" to (i + 1)),
    t("eq.kind.${b.kind.id}"),
    "${num(b.freq, 1)} ${t("unit.hz")}",
    if (hasGain(b.kind)) "${signed(b.gain)} ${t("unit.db")}" else null,
    "Q ${num(b.q, 2)}",
).joinToString(", ")

private const val MAX_GAIN = 30f
/** Half a decibel a swipe: ±30 dB in 120 steps. */
private const val GAIN_STEPS = 119
private val SIXTH = 2.0.pow(1.0 / 6)
