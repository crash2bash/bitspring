package dev.local.hifi.core

import java.math.BigDecimal
import java.math.RoundingMode
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

// The equaliser's response, as the web UI computes it (apps/desktop/src/lib/eqmath.ts, which
// mirrors the engine's crates/engine/src/dsp/eq.rs): RBJ cookbook biquads, Butterworth
// cascades, the curve's log-frequency interpolation, auto preamp, balance. Every expression is
// written in the same order as there, so the drawn curve is the one the engine plays; the
// tests hold it to numbers the TypeScript produced (src/test/resources/eq).

/** The rate the screens design at, as the web's curve and preamp do. */
const val EQ_FS = 48000.0
private const val GAIN_LIMIT = 30.0

fun hasGain(k: FilterKind) = k == FilterKind.Peak || k == FilterKind.LowShelf || k == FilterKind.HighShelf
fun hasSlope(k: FilterKind) = k == FilterKind.LowPass || k == FilterKind.HighPass

/** One second-order section, normalised (a0 = 1). */
data class Biquad(val b0: Double, val b1: Double, val b2: Double, val a1: Double, val a2: Double)

/**
 * Sections' coefficients, five doubles each, in one array that grows when it must and is
 * reused after that: the curve is designed into it at every move of a dragged band without
 * making garbage.
 */
class Sections {
    var data = DoubleArray(5 * 16)
        private set
    var count = 0
        private set

    fun clear() {
        count = 0
    }

    private fun slot(): Int {
        if ((count + 1) * 5 > data.size) data = data.copyOf(data.size * 2)
        return count++ * 5
    }

    /** norm(): divided through by a0. */
    fun add(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double) {
        val i = slot()
        data[i] = b0 / a0
        data[i + 1] = b1 / a0
        data[i + 2] = b2 / a0
        data[i + 3] = a1 / a0
        data[i + 4] = a2 / a0
    }

    /** Already normalised. */
    fun addNormalised(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        val i = slot()
        data[i] = b0
        data[i + 1] = b1
        data[i + 2] = b2
        data[i + 3] = a1
        data[i + 4] = a2
    }

    operator fun get(n: Int): Biquad = (n * 5).let { Biquad(data[it], data[it + 1], data[it + 2], data[it + 3], data[it + 4]) }

    /** The summed magnitude (dB) of every section, at the angle whose cos/sin of w and 2w are given. */
    fun magnitudeDb(c1: Double, s1: Double, c2: Double, s2: Double): Double {
        var sum = 0.0
        for (n in 0 until count) {
            val i = n * 5
            sum += magnitudeDb(data[i], data[i + 1], data[i + 2], data[i + 3], data[i + 4], c1, s1, c2, s2)
        }
        return sum
    }
}

private fun rbj(kind: FilterKind, f: Double, gainDb: Double, q: Double, fs: Double, out: Sections) {
    val a = 10.0.pow(gainDb / 40)
    val w0 = (2 * PI * f) / fs
    val sin = sin(w0)
    val cos = cos(w0)
    val alpha = sin / (2 * q)
    when (kind) {
        FilterKind.Peak -> out.add(1 + alpha * a, -2 * cos, 1 - alpha * a, 1 + alpha / a, -2 * cos, 1 - alpha / a)
        FilterKind.LowShelf -> {
            val s = 2 * sqrt(a) * alpha
            out.add(a * (a + 1 - (a - 1) * cos + s), 2 * a * (a - 1 - (a + 1) * cos), a * (a + 1 - (a - 1) * cos - s), a + 1 + (a - 1) * cos + s, -2 * (a - 1 + (a + 1) * cos), a + 1 + (a - 1) * cos - s)
        }
        FilterKind.HighShelf -> {
            val s = 2 * sqrt(a) * alpha
            out.add(a * (a + 1 + (a - 1) * cos + s), -2 * a * (a - 1 + (a + 1) * cos), a * (a + 1 + (a - 1) * cos - s), a + 1 - (a - 1) * cos + s, 2 * (a - 1 - (a + 1) * cos), a + 1 - (a - 1) * cos - s)
        }
        FilterKind.LowPass -> out.add((1 - cos) / 2, 1 - cos, (1 - cos) / 2, 1 + alpha, -2 * cos, 1 - alpha)
        FilterKind.HighPass -> out.add((1 + cos) / 2, -(1 + cos), (1 + cos) / 2, 1 + alpha, -2 * cos, 1 - alpha)
        FilterKind.BandPass -> out.add(alpha, 0.0, -alpha, 1 + alpha, -2 * cos, 1 - alpha)
        FilterKind.Notch -> out.add(1.0, -2 * cos, 1.0, 1 + alpha, -2 * cos, 1 - alpha)
        FilterKind.AllPass -> out.add(1 - alpha, -2 * cos, 1 + alpha, 1 + alpha, -2 * cos, 1 - alpha)
    }
}

private fun firstOrder(high: Boolean, f: Double, fs: Double, out: Sections) {
    val k = tan((PI * f) / fs)
    val a0 = k + 1
    val a1 = (k - 1) / a0
    if (high) out.addNormalised(1 / a0, -1 / a0, 0.0, a1, 0.0) else out.addNormalised(k / a0, k / a0, 0.0, a1, 0.0)
}

private fun magnitudeDb(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double, c1: Double, s1: Double, c2: Double, s2: Double): Double {
    val nr = b0 + b1 * c1 + b2 * c2
    val ni = -(b1 * s1 + b2 * s2)
    val dr = 1 + a1 * c1 + a2 * c2
    val di = -(a1 * s1 + a2 * s2)
    return 10 * log10(max(1e-30, (nr * nr + ni * ni) / (dr * dr + di * di)))
}

/** The biquads that realise [b] at [fs], added to [out]. */
fun sectionsInto(b: EqBand, fs: Double, out: Sections, asIfOn: Boolean = false) {
    if (!b.enabled && !asIfOn) return
    val limit = fs * 0.49
    val q = min(50.0, max(0.05, b.q))
    val gain = min(GAIN_LIMIT, max(-GAIN_LIMIT, b.gain))
    val f = b.freq
    val k = b.kind
    if ((k == FilterKind.Peak || k == FilterKind.Notch || k == FilterKind.AllPass || k == FilterKind.LowPass) && f >= limit) return
    if (k == FilterKind.BandPass && f >= limit) return rbj(FilterKind.BandPass, limit, 0.0, q, fs, out)
    if (k == FilterKind.HighShelf && f >= fs / 2) return
    if (hasGain(k) && gain == 0.0) return
    if (hasSlope(k)) {
        val high = k == FilterKind.HighPass
        val fc = min(f, limit)
        val order = min(48, max(6, b.slope)) / 6
        if (order == 2) return rbj(k, fc, 0.0, q, fs, out)
        if (order % 2 == 1) firstOrder(high, fc, fs, out)
        for (n in 1..order / 2) {
            val theta = if (order % 2 == 0) ((2 * n - 1) * PI) / (2 * order) else (n * PI) / order
            rbj(k, fc, 0.0, 1 / (2 * cos(theta)), fs, out)
        }
        return
    }
    rbj(k, min(f, limit), gain, q, fs, out)
}

/** The biquads that realise [b] at [fs]. */
fun sections(b: EqBand, fs: Double): List<Biquad> = Sections().also { sectionsInto(b, fs, it) }.let { s -> List(s.count) { s[it] } }

private fun covers(b: EqBand, ch: Int) = b.channels == BandChannels.Both || (if (b.channels == BandChannels.Left) ch == 0 else ch == 1)

/** The GraphicEQ curve's gain at [f]: interpolated on log frequency, held flat past its ends. */
fun curveDb(curve: List<List<Double>>, f: Double): Double {
    if (curve.isEmpty()) return 0.0
    if (f <= curve[0][0]) return curve[0][1]
    if (f >= curve[curve.size - 1][0]) return curve[curve.size - 1][1]
    var i = 1
    while (curve[i][0] <= f) i++
    val f0 = curve[i - 1][0]
    val g0 = curve[i - 1][1]
    val f1 = curve[i][0]
    val g1 = curve[i][1]
    return g0 + ((g1 - g0) * ln(f / f0)) / ln(f1 / f0)
}

/** Response of one band alone (dB), drawn as if it were on. */
fun bandDb(b: EqBand, f: Double, fs: Double, scratch: Sections = Sections()): Double {
    scratch.clear()
    sectionsInto(b, fs, scratch, asIfOn = true)
    val w = (2 * PI * f) / fs
    return scratch.magnitudeDb(cos(w), sin(w), cos(2 * w), sin(2 * w))
}

/**
 * The preset's sections per channel at [fs], for drawing many points fast (eqmath.ts's
 * `designer`). [design] reuses its arrays, so a curve redrawn at every move of a band makes no
 * garbage once they are big enough.
 */
class EqDesign(var fs: Double = EQ_FS) {
    val perChannel = arrayOf(Sections(), Sections())
    var curve: List<List<Double>> = emptyList()
        private set

    fun design(p: EqPreset, fs: Double = this.fs): EqDesign {
        this.fs = fs
        curve = p.curve
        for (ch in 0..1) {
            val out = perChannel[ch]
            out.clear()
            for (b in p.bands) if (b.enabled && covers(b, ch)) sectionsInto(b, fs, out)
        }
        return this
    }

    /** The EQ's shape (no preamp) on channel [ch] at [f]. */
    fun shape(f: Double, ch: Int): Double {
        val w = (2 * PI * f) / fs
        return shapeAt(f, ch, cos(w), sin(w), cos(2 * w), sin(2 * w))
    }

    /** The same, with the angle's cosines and sines worked out once for many curves. */
    fun shapeAt(f: Double, ch: Int, c1: Double, s1: Double, c2: Double, s2: Double): Double =
        curveDb(curve, f) + perChannel[ch].magnitudeDb(c1, s1, c2, s2)
}

fun designer(p: EqPreset, fs: Double): EqDesign = EqDesign(fs).design(p)

/** The highest the EQ goes above 0 dB on either channel, up to 22 kHz (0 for a cut-only EQ). */
fun maxBoostDb(p: EqPreset, fs: Double = EQ_FS): Double = maxBoostDb(p, designer(p, fs))

/** The same with [d] already designed for [p] (the curve's own, reused at every move of a band). */
fun maxBoostDb(p: EqPreset, d: EqDesign): Double {
    val fs = d.fs
    val top = min(fs / 2, 22000.0)
    val channels = if (p.bands.any { it.channels != BandChannels.Both }) 2 else 1
    var max = 0.0
    for (ch in 0 until channels) {
        for (i in 0..480) max = max(max, d.shape(10 * (top / 10).pow(i / 480.0), ch))
        for (b in p.bands) if (b.enabled && b.freq < top) max = max(max, d.shape(b.freq, ch))
        for (point in p.curve) if (point[0] < top) max = max(max, d.shape(point[0], ch))
    }
    return max
}

fun effectivePreamp(p: EqPreset, fs: Double = EQ_FS): Double = if (p.autoPreamp) -maxBoostDb(p, fs) else p.preamp

/** The preamp with the balance on channel [ch] (0 left, 1 right). */
fun channelGainDb(p: EqPreset, ch: Int, fs: Double = EQ_FS): Double {
    val pre = effectivePreamp(p, fs)
    return if (ch == 0) pre - max(0.0, p.balance) else pre - max(0.0, -p.balance)
}

/** Whole response per channel at [freqs]. */
fun response(p: EqPreset, freqs: List<Double>, fs: Double = EQ_FS): Pair<List<Double>, List<Double>> {
    val d = designer(p, fs)
    val g0 = channelGainDb(p, 0, fs)
    val g1 = channelGainDb(p, 1, fs)
    return freqs.map { g0 + d.shape(it, 0) } to freqs.map { g1 + d.shape(it, 1) }
}

/** True when left and right differ (per-channel bands or balance). */
fun isSplit(p: EqPreset): Boolean = p.balance != 0.0 || p.bands.any { it.enabled && it.channels != BandChannels.Both }

/** The clip warning: a fixed preamp that lets the curve go over full scale. */
fun clips(p: EqPreset): Boolean = !p.autoPreamp && maxBoostDb(p) + p.preamp > 0.05

fun newBand(
    kind: FilterKind = FilterKind.Peak,
    freq: Double = 1000.0,
    gain: Double = 0.0,
    q: Double = 1.0,
    slope: Int = 12,
    channels: BandChannels = BandChannels.Both,
    enabled: Boolean = true,
) = EqBand(enabled, kind, freq, gain, q, slope, channels)

fun emptyPreset(name: String) = EqPreset(name = name, preamp = 0.0, autoPreamp = true, balance = 0.0, phase = "minimum")

/** Starting points for a new preset, by `eq.tpl.<key>`. */
val TEMPLATES: List<Pair<String, (String) -> EqPreset>> = listOf(
    "empty" to { name -> emptyPreset(name) },
    "graphic10" to { name ->
        emptyPreset(name).copy(bands = listOf(31.5, 63.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0).map { newBand(freq = it, q = 1.41) })
    },
    "graphic31" to { name ->
        emptyPreset(name).copy(
            bands = listOf(
                20.0, 25.0, 31.5, 40.0, 50.0, 63.0, 80.0, 100.0, 125.0, 160.0, 200.0, 250.0, 315.0, 400.0, 500.0, 630.0, 800.0, 1000.0, 1250.0,
                1600.0, 2000.0, 2500.0, 3150.0, 4000.0, 5000.0, 6300.0, 8000.0, 10000.0, 12500.0, 16000.0, 20000.0,
            ).map { newBand(freq = it, q = 4.32) },
        )
    },
    "tone" to { name ->
        emptyPreset(name).copy(bands = listOf(newBand(FilterKind.LowShelf, 105.0, q = 0.71), newBand(freq = 1000.0, q = 0.7), newBand(FilterKind.HighShelf, 10000.0, q = 0.71)))
    },
    "headphone" to { name ->
        emptyPreset(name).copy(
            bands = listOf(
                newBand(FilterKind.HighPass, 15.0, q = 0.71, slope = 12),
                newBand(FilterKind.LowShelf, 105.0, q = 0.71),
                newBand(freq = 200.0, q = 1.0),
                newBand(freq = 1000.0, q = 1.0),
                newBand(freq = 3000.0, q = 2.0),
                newBand(freq = 6000.0, q = 3.0),
                newBand(FilterKind.HighShelf, 10000.0, q = 0.71),
            ),
        )
    },
)

/** Log-spaced frequencies from [lo] to [hi]. */
fun logspace(lo: Double, hi: Double, n: Int): DoubleArray = DoubleArray(n) { lo * (hi / lo).pow(it / (n - 1).toDouble()) }

/** "1.2k", "350", "31.5": JavaScript's `+x.toFixed(d)` (the double's exact value rounded half up). */
fun freqLabel(f: Double): String = when {
    f >= 10000 -> fixed(f / 1000, 1) + "k"
    f >= 1000 -> fixed(f / 1000, 2) + "k"
    f >= 100 -> Math.round(f).toString()
    else -> fixed(f, 1)
}

private fun fixed(v: Double, digits: Int): String =
    BigDecimal(v).setScale(digits, RoundingMode.HALF_UP).stripTrailingZeros().toPlainString()
