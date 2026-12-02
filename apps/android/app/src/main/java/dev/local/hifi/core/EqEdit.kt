package dev.local.hifi.core

import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

// The editor's rules, as Equalizer.svelte and EqCurve.svelte have them: which preset the screen
// shows, whether it is heard, the curve's scale and grid, how a dragged band's numbers are
// rounded, where "Add band" puts a band. Pure: the tests check them against the web's numbers.

/** The curve's frequency span. */
const val CURVE_LO = 20.0
const val CURVE_HI = 20000.0

/** The vertical lines (every 10, 100, 1000 Hz…) and the ones drawn stronger. */
val GRID_F = doubleArrayOf(20.0, 30.0, 40.0, 50.0, 60.0, 70.0, 80.0, 90.0, 100.0, 200.0, 300.0, 400.0, 500.0, 600.0, 700.0, 800.0, 900.0, 1000.0, 2000.0, 3000.0, 4000.0, 5000.0, 6000.0, 7000.0, 8000.0, 9000.0, 10000.0, 20000.0)
fun isDecade(f: Double) = f == 100.0 || f == 1000.0 || f == 10000.0

/** The frequencies written under the curve. */
val LABEL_F = doubleArrayOf(20.0, 50.0, 100.0, 200.0, 500.0, 1000.0, 2000.0, 5000.0, 10000.0, 20000.0)

/** The ±dB ranges offered. */
val EQ_RANGES = listOf(6, 12, 24)

/**
 * EqCurve.svelte's scale for a curve [width] × [height] px showing ±[range] dB, with [padT] and
 * [padB] px kept free above and below the plot (the web's 10 and 22, as px of the density).
 */
class CurveScale(val width: Float, val height: Float, val range: Int, val padT: Float, val padB: Float) {
    val plotH = height - padT - padB

    fun x(f: Double): Float = ((log10(f / CURVE_LO) / log10(CURVE_HI / CURVE_LO)) * width).toFloat()

    fun fx(px: Float): Double = CURVE_LO * (CURVE_HI / CURVE_LO).pow(min(1.0, max(0.0, px.toDouble() / width)))

    fun y(db: Double): Float = (padT + plotH / 2 - (max(-range * 1.2, min(range * 1.2, db)) / range) * (plotH / 2)).toFloat()

    fun dby(py: Float): Double = ((padT + plotH / 2 - py) / (plotH / 2)).toDouble() * range
}

/** The dB grid's step at a range: 2, 3 or 6 dB. */
fun dbStep(range: Int): Int = if (range <= 6) 2 else if (range <= 12) 3 else 6

/** The dB lines, from −range to +range. */
fun dbLines(range: Int): IntArray {
    val step = dbStep(range)
    val half = range / step
    return IntArray(half * 2 + 1) { (it - half) * step }
}

/** How many points the curve is drawn with at [width] px. */
fun curvePoints(width: Float): Int = max(64, Math.round(width / 2))

/** A dragged band's frequency: tenths below 100 Hz, whole hertz below 1 kHz, tens above. */
fun roundF(f: Double): Double = if (f < 100) Math.round(f * 10) / 10.0 else if (f < 1000) Math.round(f).toDouble() else Math.round(f / 10) * 10.0

/** A dragged band's gain: tenths of a dB. */
fun roundG(g: Double): Double = Math.round(g * 10) / 10.0

/** Where a band's dot sits: its gain, or for a kind without one its response at its frequency. */
fun nodeDb(b: EqBand): Double = if (hasGain(b.kind)) b.gain else bandDb(b, b.freq, EQ_FS)

/** A band's Q after a pinch that spread the fingers by [ratio] (the web's wheel: 6 % a step,
 *  three decimals). Spreading widens the band, so Q goes down. */
fun pinchedQ(q: Double, ratio: Double): Double = Math.round(min(50.0, max(0.05, q / ratio)) * 1000) / 1000.0

/** "Add band": in the widest gap between existing bands (log scale), rounded as a person would. */
fun newBandFreq(bands: List<EqBand>): Double {
    val fs = listOf(20.0) + bands.map { it.freq }.sorted() + 20000.0
    var best = 1000.0
    var gap = 0.0
    for (i in 1 until fs.size) {
        val g = ln(fs[i] / fs[i - 1])
        if (g > gap) {
            gap = g
            best = sqrt(fs[i] * fs[i - 1])
        }
    }
    return if (best < 100) Math.round(best).toDouble() else Math.round(best / 10) * 10.0
}

/** [base], else "[base] 2", "[base] 3"… whichever no preset is called yet. */
fun uniqueName(base: String, names: Collection<String>): String {
    if (base !in names) return base
    var i = 2
    while ("$base $i" in names) i++
    return "$base $i"
}

/**
 * A typed number (Equalizer.svelte's `parse` + `numInput`): spaces dropped, a typographic minus
 * and a decimal comma taken, and with [k] a "k" suffix for thousands ("2.5k"). Null when it
 * isn't one (the field then goes back to what it was).
 */
fun parseTyped(raw: String, k: Boolean = false): Double? {
    var s = raw.trim()
    var mult = 1.0
    if (k && s.endsWith("k", ignoreCase = true)) {
        mult = 1000.0
        s = s.dropLast(1)
    }
    // (JavaScript's parseFloat: the longest number at the start, the rest ignored.)
    val clean = s.replace(Regex("\\s"), "").replaceFirst("−", "-").replaceFirst(",", ".")
    val m = Regex("^[+-]?(\\d+\\.?\\d*|\\.\\d+)([eE][+-]?\\d+)?").find(clean) ?: return null
    val v = m.value.toDoubleOrNull() ?: return null
    return if (v.isFinite()) v * mult else null
}

/** The preset the editor shows on the output with settings key [key]: the one it plays, else
 *  the one it played last, else the one chosen last anywhere. Switching the EQ on there plays it. */
fun editIdOf(s: EqState, key: String): String? {
    val b = s.devices[key]
    if (b?.mode == "preset") return b.id
    val own = s.last[key]
    if (own != null && s.presets.any { it.id == own }) return own
    return s.activeId ?: s.presets.firstOrNull()?.id
}

/** Whether the preset shown is heard on that output (no binding but the earlier versions'
 *  switch on: the moment before the start-up adoption, when every output played the one preset). */
fun heardOn(s: EqState, key: String): Boolean {
    val editing = s.presets.any { it.id == editIdOf(s, key) }
    if (!editing) return false
    val b = s.devices[key]
    return if (b != null) b.mode == "preset" else !s.perDevice && s.enabled
}

/** The headphone hint's question, as +page.svelte's `eqHintFor`: the picked output, when profiles
 *  may be offered for it (in the list, on Bluetooth, its EQ never set up there, not declined),
 *  once the EQ state is in and adopted. */
fun eqHintFor(adopted: Boolean, state: EqState?, device: Device?, dismissed: List<String>): Device? {
    if (!adopted || state == null || device == null || device.transport != "Bluetooth") return null
    if (state.devices.containsKey(device.key) || state.last.containsKey(device.key) || device.key in dismissed) return null
    return device
}
