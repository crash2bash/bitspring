package dev.local.hifi.core

import kotlinx.serialization.Serializable
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

// The quality check, the rip check and the dynamics as the commands answer them (api.ts
// QualityReport, RipResult, Dynamics, DynamicsUpdate), and the pure parts of quality.ts,
// QualityDialog.svelte's chart and Library.svelte's album page that decide what is said.

@Serializable
data class QualityVerdict(
    /** "genuine" | "upsampled" | "fromLossy" | "padded" | "lossy" | "dsd" | "inconclusive" */
    val kind: String,
    /** "padded": the bits the file really holds. */
    val bits: Int? = null,
)

/** What the quality check concludes about a file (the engine's quality.rs). */
@Serializable
data class QualityReport(
    val verdict: QualityVerdict,
    val sampleRate: Int,
    val bits: Int? = null,
    val effectiveBits: Int? = null,
    /** Where the music ends (Hz); null: it fills the file's whole range. */
    val cutoffHz: Double? = null,
    /** It ends at a wall rather than fading out. */
    val wall: Boolean = false,
    /** Average spectrum in dB, evenly from 0 Hz to half the sample rate. */
    val spectrum: List<Double> = emptyList(),
    val peakDb: Double = 0.0,
    val clipped: Long = 0,
    val analysedSecs: Double = 0.0,
)

/** What checking a CD rip against other people's rips came to (`kind` "checked" or "unfit"). */
@Serializable
data class RipResult(
    val kind: String,
    /** checked: "verified" | "partly" | "different" | "unknown" */
    val status: String? = null,
    /** Rips in the database with this very audio. */
    val matching: Int = 0,
    /** Rips of this disc in the database, whatever their audio. */
    val known: Int = 0,
    /** The shift in samples at which it matched (another pressing when not 0). */
    val offset: Long = 0,
    /** When partly: per track, the same as in the database (null: can't tell). */
    val tracks: List<Boolean?> = emptyList(),
    val checkedAt: Long = 0,
    /** unfit: "format" | "frames" | "length" */
    val why: String? = null,
)

/** What was measured of the dynamics of a track, or of an album as a whole. */
@Serializable
data class Dynamics(
    /** The DR figure (not rounded). */
    val dr: Double? = null,
    /** Loudness range, LU. */
    val lra: Double? = null,
    /** Integrated loudness, LUFS. */
    val lufs: Double? = null,
    /** True peak, dBFS. */
    val peakDb: Double? = null,
)

@Serializable
data class DynamicsUpdate(
    /** Changes whenever something new was measured. */
    val rev: Long,
    /** By track path; null when nothing changed since the rev asked with. */
    val tracks: Map<String, Dynamics>? = null,
    /** By album id, for the albums measured whole. */
    val albums: Map<String, Dynamics>? = null,
)

/** Verdicts that say the file is less than it claims (quality.ts SUSPECT). */
val SUSPECT = setOf("upsampled", "fromLossy", "padded")

/** How a verdict's badge looks: suspect in alarm, genuine as a tick, the rest in mist. */
enum class BadgeTone { Suspect, Ok, Open }

fun badgeTone(kind: String): BadgeTone = when {
    kind in SUSPECT -> BadgeTone.Suspect
    kind == "genuine" -> BadgeTone.Ok
    else -> BadgeTone.Open
}

/**
 * A sentence to translate: its key, and the figures that go into it in kHz (formatted with one
 * decimal at most, quality.ts's `khz`).
 */
data class Words(val key: String, val khz: Map<String, Double> = emptyMap())

/** One or two sentences on what the check found (quality.ts verdictDetail). */
fun verdictDetail(r: QualityReport): Words {
    val cut = r.cutoffHz?.let { it / 1000 }
    val cutParam = if (cut != null) mapOf("khz" to cut) else emptyMap()
    return when (r.verdict.kind) {
        "genuine" -> when {
            r.cutoffHz == null -> Words("q.d.genuineFull")
            r.cutoffHz > 22_500 -> Words("q.d.genuineHigh", cutParam)
            else -> Words("q.d.genuineFade", cutParam)
        }
        // No wall: what gave it away is the music's mirror image above the old file's limit.
        "upsampled" -> if (!r.wall && r.cutoffHz != null) {
            Words("q.d.mirror", mapOf("khz" to cut!!, "rate" to r.sampleRate / 1000.0, "from" to r.cutoffHz * 2 / 1000))
        } else {
            Words("q.d.upsampled", cutParam + ("rate" to r.sampleRate / 1000.0))
        }
        "fromLossy" -> Words("q.d.fromLossy", cutParam)
        "padded" -> Words("q.d.padded")
        "lossy" -> Words("q.d.lossy")
        "dsd" -> Words("q.d.dsd")
        else -> when {
            r.analysedSecs < 3 -> Words("q.d.short")
            r.wall -> Words("q.d.wallAmbiguous", cutParam)
            else -> Words("q.d.gradualLow", cutParam)
        }
    }
}

/** "Upsampled (11), Genuine (1)": the album's verdicts, most common first (counts only when
 *  there is more than one kind). The kinds with their counts, in that order. */
fun verdictCounts(reports: List<QualityReport>): List<Pair<String, Int>> {
    val counts = LinkedHashMap<String, Int>()
    for (r in reports) counts[r.verdict.kind] = (counts[r.verdict.kind] ?: 0) + 1
    return counts.entries.sortedByDescending { it.value }.map { it.key to it.value }
}

/** What a CD holds: 16 bits, 44.1 kHz, stereo, and not a lossy copy of it (Library.svelte `ripFit`). */
fun ripFit(tracks: List<LibTrack>): Boolean =
    tracks.isNotEmpty() && tracks.all { it.lossless && it.bits == 16 && it.sampleRate == 44_100 && it.channels == 2 }

/** "Verify the rip" is offered: nothing known yet, or the database didn't have the disc (and may by now). */
fun ripOffer(fit: Boolean, rip: RipResult?): Boolean = fit && (rip == null || (rip.kind == "checked" && rip.status == "unknown"))

/** The database's rips disagree with track [i] (its badge). */
fun ripMiss(rip: RipResult?, i: Int): Boolean = rip?.kind == "checked" && rip.status == "partly" && rip.tracks.getOrNull(i) == false

/** The answer says something is wrong with the rip (the line in alarm). */
fun ripBad(rip: RipResult?): Boolean = rip?.kind == "checked" && (rip.status == "partly" || rip.status == "different")

/** The track numbers (or places, counted from 1) of the tracks that differ, for "partly". */
fun ripBadTracks(rip: RipResult, numbers: List<Int?>): List<Int> =
    rip.tracks.withIndex().filter { it.value == false }.map { (i, _) -> numbers.getOrNull(i) ?: (i + 1) }

/** The album has every track checked and measured: "Check quality" isn't offered any more. */
fun albumChecked(paths: List<String>, quality: Map<String, QualityReport>, dynamics: Map<String, Dynamics>): Boolean =
    paths.isNotEmpty() && paths.all { it in quality && it in dynamics }

/**
 * The spectrum chart's geometry (QualityDialog.svelte), for a chart [width] wide: its height,
 * the plot's place, the dB range (120 dB under the loudest point, on 10 dB lines), the ticks, the
 * CD line where the file claims to go beyond it, and the cutoff line where the music stops at a
 * wall or an upsampled file's mirror image begins. Everything in the chart's own units (px or
 * dp, whatever [width] is in).
 */
class SpectrumChart(width: Float, val report: QualityReport) {
    val w = max(280f, width)
    val h = Math.round(min(210f, max(160f, w * 0.4f))).toFloat()
    val padL = 38f
    val padR = 10f
    val padT = 10f
    val padB = 24f
    val pw = w - padL - padR
    val ph = h - padT - padB
    val nyquist = report.sampleRate / 2.0
    private val spec = report.spectrum
    val top: Double = ceil(max(-200.0, spec.maxOrNull() ?: -200.0) / 10) * 10
    val bottom = top - 120

    fun x(hz: Double): Float = (padL + (hz / nyquist) * pw).toFloat()
    fun y(db: Double): Float = (padT + ((top - max(bottom, min(top, db))) / (top - bottom)) * ph).toFloat()

    /** The trace's points, each band at its middle. */
    fun points(): List<Pair<Float, Float>> = spec.mapIndexed { i, d -> x((i + 0.5) / spec.size * nyquist) to y(d) }

    /** About one label per 60 units. */
    val xStep: Int = listOf(2_000, 5_000, 10_000, 20_000, 50_000).firstOrNull { (nyquist / it) * 60 <= pw } ?: 50_000
    val xTicks: List<Int> = (0..floor(nyquist / xStep).toInt()).map { it * xStep }
    val yTicks: List<Int> = (0 until 5).map { (top - it * 30).toInt() }

    val suspect = report.verdict.kind in SUSPECT
    /** The CD's limit is worth a line only where the file claims to go beyond it. */
    val showCd = nyquist > 24_000
    val cutoff: Double? = report.cutoffHz?.takeIf { report.wall || report.verdict.kind == "upsampled" }

    companion object {
        const val CD_HZ = 22_050.0
    }
}
