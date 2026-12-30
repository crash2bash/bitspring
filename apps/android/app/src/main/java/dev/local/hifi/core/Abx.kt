package dev.local.hifi.core

import kotlinx.serialization.Serializable

// The blind test (ABX): what the commands answer (api.ts AbxPrepared, AbxResult; the engine's
// abx.rs), the request (abx.svelte.ts), and the pure parts of AbxDialog.svelte: the dialog's
// state as answers come in, and the notes on what was done to make the two comparable.

/** The long filter a side was upsampled with (filter against filter). */
@Serializable
data class AbxFilter(val kind: String, val taps: Int)

/** One side of a blind test, as it was found and as it plays. */
@Serializable
data class AbxSide(
    val rate: Int,
    val bits: Int? = null,
    /** Brought to the other one's sample rate for the test. */
    val resampled: Boolean = false,
    /** Turned down by this much to match the other (0 or negative), dB. */
    val gainDb: Double = 0.0,
    /** Filter against filter: the long filter (null: the standard one). */
    val filter: AbxFilter? = null,
)

/** What was done to make the two comparable. */
@Serializable
data class AbxPrepared(
    /** The rate both play at. */
    val rate: Int,
    val a: AbxSide,
    val b: AbxSide,
    /** How much later B's music started than A's (ms, negative: earlier); already cut away. */
    val offsetMs: Double = 0.0,
    /** 1 = the same waveform, near 0 = different music. */
    val likeness: Double = 1.0,
    val seconds: Double = 0.0,
    /** The music is longer than what is compared. */
    val shortened: Boolean = false,
    /** Sample for sample the same: nothing to hear. */
    val identical: Boolean = false,
)

@Serializable
data class AbxTrial(val xIsA: Boolean, val saidA: Boolean)

@Serializable
data class AbxResult(
    val correct: Int,
    val total: Int,
    /** The chance of doing at least this well by guessing. */
    val p: Double,
    val trials: List<AbxTrial> = emptyList(),
)

@Serializable
data class AbxInfo(val prepared: AbxPrepared, val trials: Int)

@Serializable
data class AbxProgress(val done: Int, val total: Int, val result: AbxResult? = null)

/**
 * A blind test asked for (the Enhancers sheet's two buttons). The phone has two kinds: the
 * playing file as it is (A) against it through the processing (B), and the playing track
 * upsampled with the standard filter (A) against the long filter playing it (B). (The web's
 * third, two files, is for computers: a phone's file picker hands out copies.)
 */
data class AbxRequest(val kind: Kind, val path: String, val title: String) {
    enum class Kind(val id: String) { Processing("processing"), Filters("filters") }
}

/** The trial counts offered before the first answer. */
val ABX_TRIALS = listOf(8, 12, 16, 24)

/** A streaming track or one on the network can't be tested: only files (Enhancers.svelte's `canTest`). */
fun abxFile(path: String?): Boolean = path != null && path.isNotEmpty() && !Regex("^(qobuz|tidal):").containsMatchIn(path) && !isNetworkPath(path)

/** "Blind test: do I hear it?" is offered: a file plays and processing that reshapes the sound is on. */
fun canTestProcessing(path: String?, eqName: String?, settings: DspSettings): Boolean =
    abxFile(path) && (eqName != null || settings.convolution != null || settings.crossfeed != null)

/** "Compare with the standard filter, blind": a long filter plays this track, and no DSD output
 *  runs (the test plays PCM: it wouldn't be what is heard). */
fun canTestFilter(path: String?, signal: Signal?): Boolean =
    abxFile(path) && signal?.upsampleFilter != null && signal.dsdOut == null

/**
 * The dialog's state (AbxDialog.svelte's `$state`s), changed only by the functions below, each
 * a step the page takes: the two prepared, a switch, an answer, "Test again", a new trial count.
 */
data class AbxView(
    val prepared: AbxPrepared? = null,
    val error: EngineError? = null,
    val total: Int = 16,
    val done: Int = 0,
    val result: AbxResult? = null,
    val listening: Char = 'a',
    val paused: Boolean = false,
    /** A switch or an answer is on its way to the player. */
    val busy: Boolean = false,
) {
    /** The two are prepared and differ: the keys work. */
    val ready: Boolean get() = prepared != null && !prepared.identical

    fun prepared(info: AbxInfo) = copy(prepared = info.prepared, total = info.trials)
    fun failed(e: EngineError) = copy(error = e, busy = false)

    /** A key pressed: null when it does nothing now. */
    fun listen(which: Char): AbxView? = if (!ready || busy) null else copy(listening = which, busy = true)
    fun listened() = copy(paused = false, busy = false)

    /** An answer given: null when it does nothing now (not ready, busy, or the test is over). */
    fun answer(): AbxView? = if (!ready || busy || result != null) null else copy(busy = true)
    fun answered(p: AbxProgress) = copy(done = p.done, result = p.result, busy = false)

    fun again() = copy(result = null, done = 0, listening = 'a')

    /** The trial count can change only before the first answer. */
    val choosesTrials: Boolean get() = done == 0 && result == null
}

/**
 * What was done to make the two comparable, in the order it matters to a listener: keys with
 * their parameters ([Note.filter]: the long filter, named by the caller, goes in as `filter`).
 */
data class Note(val key: String, val params: Map<String, Any> = emptyMap(), val filter: AbxFilter? = null)

fun abxNotes(kind: AbxRequest.Kind, p: AbxPrepared): List<Note> {
    val out = mutableListOf<Note>()
    if (kind == AbxRequest.Kind.Filters) {
        // The same track at the same rate, lined up and equally loud by construction: what
        // differs is the filter, and any gain is the same on both.
        out += Note("abx.n.filters", mapOf("from" to p.a.rate / 1000.0, "to" to p.rate / 1000.0), filter = p.b.filter)
        if (p.a.gainDb < -0.01) out += Note("abx.n.filtersGain", mapOf("db" to -p.a.gainDb))
        if (p.shortened) out += Note("abx.n.short", mapOf("time" to p.seconds))
        out += Note("abx.n.fade")
        return out
    }
    out += Note("abx.n.processing")
    if (p.a.resampled || p.b.resampled) {
        val side = if (p.a.resampled) p.a else p.b
        out += Note("abx.n.rate", mapOf("rate" to p.rate / 1000.0, "which" to if (p.a.resampled) "A" else "B", "from" to side.rate / 1000.0))
    }
    out += if (p.a.gainDb < -0.01) Note("abx.n.both", mapOf("db" to -p.a.gainDb)) else Note("abx.n.matched")
    if (p.shortened) out += Note("abx.n.short", mapOf("time" to p.seconds))
    out += Note("abx.n.fade")
    return out
}

/** What a blind test interrupted: it plays on from there when the test is closed (+page.svelte). */
data class Interrupted(val path: String, val index: Int, val position: Double, val paused: Boolean)

/** Whether to play [was] again once the test is closed: it was there, the queue still holds its
 *  track at its place, and nothing else has started meanwhile. */
fun resumeAfterAbx(was: Interrupted?, queue: List<String>, active: Boolean): Boolean =
    was != null && queue.getOrNull(was.index) == was.path && !active

/** Whether [was] comes back paused: it was, or the sleep timer it was playing under ([sleepsAt],
 *  on SystemClock.elapsedRealtime, as [now]) ran out during the test. */
fun pausedAfterAbx(was: Interrupted, sleepsAt: Long?, now: Long): Boolean =
    was.paused || (sleepsAt != null && now >= sleepsAt)

/** The chance in percent at two significant digits (the web's `maximumSignificantDigits: 2`):
 *  the value and how many decimals to show it with. */
fun chancePercent(p: Double): Pair<Double, Int> {
    val pct = p * 100
    if (pct <= 0.0) return 0.0 to 0
    val magnitude = kotlin.math.floor(kotlin.math.log10(pct)).toInt()
    val decimals = (1 - magnitude).coerceAtLeast(0)
    val scale = Math.pow(10.0, (1 - magnitude).toDouble())
    return Math.round(pct * scale) / scale to decimals
}
