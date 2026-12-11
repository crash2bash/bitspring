package dev.local.hifi.core

import dev.local.hifi.i18n.Strings

/** What the signal lamp says: the file reaches the DAC untouched, it is processed, it failed, or
 *  nothing plays. [Plain]: the app sends the file's own samples at its own rate, and what happens
 *  after Android is out of its sight (the native-rate path): neither brass nor violet. */
enum class Tone { Ok, Dsp, Alarm, Off, Plain }

/** One link of the File → Engine → DAC → Headphones chain: a reason when it alters the signal. */
data class ChainLink(val altered: String?)

/**
 * The signal readout in words, worked out from what plays the way Display.svelte does it: the
 * lamp, the big numbers, the "File: …" line, the chain and the verdict sentence.
 */
data class Readout(
    val tone: Tone,
    val lamp: String,
    /** "FiiO Q7, USB" */
    val where: String?,
    /** The big numbers: rate and bits, or a DSD name with [dsdUnit]. Null: nothing plays ("– –"). */
    val rate: String?,
    val bits: String?,
    val dsd: String?,
    val source: String,
    val chain: List<Pair<String, String>>?,
    val links: List<ChainLink>,
    val verdict: String,
    /** "FLAC 192/24": the one-line form, for the strip under a cover. */
    val rates: String?,
    /** The big numbers are the DAC's own format, so they can be captioned as such: only where our
     *  own USB driver plays (exclusive), whose format is what the DAC gets. Through Android's
     *  mixer (the speaker, a USB DAC without the driver, Bluetooth) only the stream handed to
     *  the system is known. */
    val atDac: Boolean = false,
    /** What the DSD name goes with: "DoP", or the word for native. */
    val dsdUnit: String = "DoP",
)

/** What reaches the DAC, in the two colours that mean it: what `live` and the glass halo go by. */
enum class SignalState { None, BitPerfect, Processed }

/** As the web page's `signalState`: bit-perfect when the DAC gets the file's own samples. */
fun signalState(now: NowPlaying?, status: Status): SignalState = when {
    now == null -> SignalState.None
    signalNow(now, status).bitPerfect && status.volumeDb == null -> SignalState.BitPerfect
    // (The file's own samples at its own rate through Android: no halo, as the lamp is plain.)
    nativeUntouched(now, status) -> SignalState.None
    else -> SignalState.Processed
}

/**
 * What plays goes out at the file's own rate through Android's own audio ([Signal.nativeRate])
 * and nothing on our side changes its samples: none of the readout's processing steps (keep the
 * two in step), no volume, no lossy source, no bits cut on the way in, no crossfade. The lamp
 * is then plain.
 */
fun nativeUntouched(now: NowPlaying, status: Status): Boolean {
    val s = now.signal
    val live = status.active && now.rev == status.nowRev
    return s.nativeRate != null && !s.sourceLossy && !signalNow(now, status).sourceTruncated &&
        !(s.dsdRate != null && !s.dop) && s.downmix == null && !s.resampled && s.eq == null &&
        s.convolution == null && s.crossfeed == null && s.headroomDb == null && s.restoreFromHz == null &&
        (if (live) status.level == null else true) && !(s.levelBasis != null && s.levelDb != null) &&
        s.dsdOut == null && status.volumeDb == null && !status.crossfading
}

/** Whether what plays goes through Android's mixer: any shared access, the file's own rate
 *  ([Signal.nativeRate]) too, as that is still a shared Android stream. */
fun throughMixer(signal: Signal): Boolean = !signal.exclusive

/**
 * The verdict key of a track that goes out at its own rate through Android's own audio
 * ([Signal.nativeRate]) with its samples untouched: "verdict.nativeRateConfirmed" where Android said
 * its output runs at that rate, else "verdict.nativeRateUnconfirmed". The lamp then says "Native
 * rate" in plain, or "Bit-perfect · unverified" in Bit-perfect mode, never brass "Bit-perfect":
 * what the firmware does after Android the app can't see. Null: the
 * usual words, as the path isn't native, or something changes the samples ([processed]: the
 * engine's steps or a volume; [cut]: bits cut on the way in; a lossy source, whose decoded
 * samples are rounded to our grid), or it is bit-perfect after all.
 */
fun nativeRateVerdict(signal: Signal?, processed: Boolean, exact: Boolean, cut: Boolean): String? = when {
    signal?.nativeRate == null || signal.sourceLossy || processed || exact || cut -> null
    signal.nativeRate == "confirmed" -> "verdict.nativeRateConfirmed"
    else -> "verdict.nativeRateUnconfirmed"
}

/**
 * The bits Android outputs where that is fewer than the file has, said after the native verdict
 * ("verdict.nativeBits"): a 24-bit file on a 16-bit stream loses its lowest bits. A 32-bit file
 * counts as 24, as the native verdict only stands where none of its bits are cut on the way in
 * (a float file, or 24-bit audio padded out to 32). Null: nothing to add, as there is no native
 * verdict ([native] null), the output is float or its bits aren't known, or it has as many.
 */
fun nativeBitsLost(signal: Signal?, native: String?): Int? {
    if (native == null || signal == null || signal.dacFloat) return null
    val out = signal.dacBits ?: return null
    val file = signal.sourceBits?.coerceAtMost(24) ?: return null
    return out.takeIf { it < file }
}

/** Whether the path is bit-perfect and the source loses bits on the way in, as it stands now. */
data class SignalNow(val bitPerfect: Boolean, val sourceTruncated: Boolean)

/**
 * As api.ts `signalNow`: a 32-bit file's significant bits are known only once some of it is
 * decoded, which can be a moment after the start, so the status says where it stands (once it
 * speaks of this track); else the signal's own count.
 */
fun signalNow(now: NowPlaying, status: Status): SignalNow {
    val live = status.active && now.rev == status.nowRev
    return SignalNow(
        bitPerfect = (if (live) status.bitPerfect else null) ?: now.signal.bitPerfect,
        sourceTruncated = (if (live) status.sourceTruncated else null) ?: now.signal.sourceTruncated,
    )
}

/** What a cut source loses: a float one is rounded to [Signal.sourceKeptBits] bits (with how far
 *  below full scale the difference lies, ~6 dB a bit), an integer one shorn down to them. */
/** How far below full scale a float source's rounding to [to] bits lies, floored so the claim holds:
 *  at most half the last bit, 2^-to (−6.02 dB a bit; 32 bits: −192.66 dB). A 64-bit float is
 *  rounded twice, to the engine's f32 samples (2^-25 at most below 1) and then to [to] bits: 24
 *  bits are then −140.97 dB, not −144.49. */
internal fun roundingFloorDb(sourceBits: Int?, to: Int): Int {
    val error = Math.pow(2.0, -to.toDouble()) + if ((sourceBits ?: 32) > 32) Math.pow(2.0, -25.0) else 0.0
    return Math.floor(-20 * Math.log10(error)).toInt()
}

internal fun Strings.truncation(signal: Signal?): String {
    val from = signal?.sourceBits ?: 32
    val to = signal?.sourceKeptBits ?: 24
    return if (signal?.sourceFloat == true) t("step.roundFloat", "bits" to from, "to" to to, "db" to roundingFloorDb(signal.sourceBits, to))
    else t("step.truncate", "bits" to from, "to" to to)
}

/** [playerError]: the player's own error (a track that didn't start), shown before the engine's.
 *  [testing]: [now] is the channel test's stand-in (no file: no format, no rates, its own words). */
fun Strings.readout(
    now: NowPlaying?,
    status: Status,
    deviceName: String,
    playerError: String? = null,
    testing: Boolean = false,
    restoredTitle: String? = null,
    /** The output what plays on is in Bit-perfect mode: its native-rate lamp says so, with what
     *  the app can't check. */
    bitPerfectMode: Boolean = false,
): Readout {
    val signal = now?.signal
    // (A DTS-CD is what the engine says, not its FLAC or WAV.)
    val format = now?.takeIf { !testing }?.let { signal?.sourceFormat ?: formatOf(it.path) }
    val layout = signal?.layout?.takeIf { it != "Stereo" }?.let { layoutName(it) }

    val trackLevel: Level? = when {
        signal == null -> null
        status.active && now.rev == status.nowRev && status.level != null -> status.level
        signal.levelBasis != null && signal.levelDb != null -> Level(signal.levelDb, signal.levelBasis, signal.levelLimited)
        else -> null
    }

    val processing = buildList {
        if (signal == null) return@buildList
        if (signal.dsdRate != null && !signal.dop) add(t("step.dsdToPcm", "dsd" to dsdName(signal.dsdRate), "rate" to khz(signal.sourceRate)))
        signal.downmix?.let { add(t("step.downmix", "from" to layoutName(signal.layout), "to" to layoutName(it.to), "db" to num(it.gainDb))) }
        if (signal.resampled) {
            val rates = arrayOf("from" to khz(signal.sourceRate), "to" to khz(signal.deviceRate))
            when (val f = signal.upsampleFilter) {
                "apodizing" -> add(t("step.resampleApodizing", *rates))
                null -> add(t("step.resample", *rates))
                else -> add(t(if (f == "linear") "step.resampleLinear" else "step.resampleMinimum", *rates, "length" to t("enh.len.${signal.upsampleTaps}")))
            }
        }
        signal.eq?.let { add(t(if (signal.eqLinear) "step.eqLinear" else "step.eq", "name" to it)) }
        signal.convolution?.let { add(t("step.convolution", "name" to it)) }
        signal.crossfeed?.let { add(t("step.crossfeed.$it")) }
        signal.headroomDb?.let { add(t(if (signal.headroomMeasured) "step.headroom" else "step.headroomPending", "db" to num(it))) }
        signal.restoreFromHz?.let { add(t("step.restore", "rate" to khz(it))) }
        trackLevel?.let {
            // A gain shows its sign: +2.1 dB lifts a quiet track, −6.3 dB tames a loud one.
            val db = (if (it.db > 0.05) "+" else "") + num(it.db)
            val limited = if (it.limited && it.basis != "peak") "Limited" else ""
            add(t("step.level.${it.basis}${if (it.basis == "unknown") "" else limited}", "db" to db))
        }
        signal.dsdOut?.let {
            val native = signal.native
            if (native != null) add(t(if (signal.dsdOutOrder == 5) "step.pcmToNative5" else "step.pcmToNative7", "dsd" to "DSD$it", "rate" to khz(native.frameRate.toDouble())))
            else add(t(if (signal.dsdOutOrder == 5) "step.pcmToDsd5" else "step.pcmToDsd7", "dsd" to "DSD$it", "rate" to khz(signal.deviceRate)))
        }
        status.volumeDb?.let { add(t("step.volume", "db" to if (it <= -120) "−∞" else num(it))) }
    }

    val bits = now?.let { signalNow(it, status) }
    val exact = bits?.bitPerfect == true && status.volumeDb == null
    val decode = if (bits?.sourceTruncated == true) truncation(signal) else null
    val toDac = signal?.let { list(*processing.toTypedArray(), if (throughMixer(it)) osMixer() else null).ifEmpty { null } }
    val native = nativeRateVerdict(signal, processing.isNotEmpty(), exact, decode != null)
    val out = when (signal?.transport) {
        "Bluetooth" -> t("step.bluetooth")
        "AirPlay" -> t("step.airplay")
        else -> null
    }
    val clipping = status.peakDb != null && status.peakDb > -0.1
    val dsdShown = when {
        // (Native and encoding: what the encoder sends, not the file's rate.)
        signal?.native != null && signal.dsdOut != null -> "DSD${signal.dsdOut}"
        (signal?.dop == true || signal?.native != null) && signal.dsdRate != null -> dsdName(signal.dsdRate)
        signal?.dsdOut != null -> "DSD${signal.dsdOut}"
        else -> null
    }
    val error = playerError ?: status.error?.let { errorText(it) }

    val (tone, lamp) = when {
        error != null -> Tone.Alarm to t("lamp.error")
        restoredTitle != null -> Tone.Off to t("signal.resumeReady")
        signal == null -> Tone.Off to t("lamp.noSignal")
        testing -> Tone.Ok to t("test.title")
        clipping -> Tone.Alarm to t("lamp.clipping")
        status.crossfading -> Tone.Dsp to t("lamp.crossfade")
        exact -> Tone.Ok to t("signal.bitPerfect")
        // (Native, not confirmed for this DAC yet: the file's bits, but not called bit-perfect.)
        signal.native != null && processing.isEmpty() -> Tone.Ok to t("signal.native")
        processing.isNotEmpty() -> Tone.Dsp to t("signal.processing")
        // (Not where Android already said it outputs fewer bits than the file has.)
        native != null && bitPerfectMode && nativeBitsLost(signal, native) == null -> Tone.Plain to t("lamp.bitPerfectUnverified")
        native != null -> Tone.Plain to t("lamp.nativeRate")
        signal.sourceLossy && signal.exclusive -> Tone.Ok to t("lamp.unchanged")
        else -> Tone.Dsp to t("lamp.altered")
    }

    fun steady(): String {
        if (signal == null) return t("verdict.empty")
        signal.native?.let { n ->
            val wire = "${khz(n.frameRate.toDouble())} ${t("unit.khz")} × ${t("source.bits", "bits" to n.bits)}"
            if (exact || (n.confirmed && processing.isEmpty())) return t("verdict.native", "wire" to wire)
            if (processing.isEmpty()) return t("verdict.nativeUnconfirmed", "wire" to wire)
        }
        if (exact && signal.dop) return t("verdict.dop")
        val noDsdOut = signal.dsdOutNote?.let { t("verdict.noDsdOut", "reason" to dsdOutNoteText(it)) }
        if (exact) return sentences(t(if (signal.transport == "Network") "verdict.network" else "verdict.bitPerfect"), noDsdOut)
        if (native != null) return sentences(
            t(native, "rate" to khz(signal.deviceRate)),
            if (bitPerfectMode && nativeBitsLost(signal, native) == null) t("verdict.bitPerfectUnverified") else null,
            nativeBitsLost(signal, native)?.let { t("verdict.nativeBits", "bits" to it) },
            if (clipping) t("verdict.clip") else null,
            noDsdOut,
        )
        val reasons = list(decode, toDac, out)
        // Bit-perfect mode on an output Android plays itself, and this track went through its
        // mixer all the same (Android said it runs the output at another rate, or the stream
        // couldn't be had): said first, before why.
        val missed = if (bitPerfectMode && signal.nativeRate == null && throughMixer(signal) &&
            (signal.transport == "BuiltIn" || signal.transport.startsWith("Other"))) t("verdict.bitPerfectMissed") else null
        if (reasons.isEmpty() && signal.sourceLossy) return sentences(t("verdict.lossy"), noDsdOut)
        return sentences(
            missed,
            t(if (processing.isNotEmpty()) "verdict.processed" else "verdict.changed", "reasons" to reasons),
            if (clipping) t("verdict.clip") else null,
            signal.dsdNote?.let {
                val native = signal.dsdNative || it.kind.startsWith("native")
                t(if (native) "verdict.noNative" else "verdict.noDop", "reason" to dsdNoteText(it, native))
            },
            noDsdOut,
        )
    }

    val verdict = when {
        error != null -> error
        restoredTitle != null -> t("signal.resumeHint")
        signal == null -> t("verdict.empty")
        testing -> t("verdict.test")
        // (Not the file's own rate's "unchanged": two tracks are mixed now.)
        status.crossfading -> sentences(t("verdict.crossfade"), if (exact) t("verdict.crossfadeAfter") else if (native != null) null else steady())
        else -> steady()
    }

    val source = when {
        restoredTitle != null -> restoredTitle
        signal == null -> t("source.waiting")
        testing -> t("source.test")
        signal.dsdRate != null -> t(
            "source.file",
            "details" to list(dsdName(signal.dsdRate), "${num(signal.dsdRate / 1e6, 2)} ${t("unit.mhz")}", format, layout),
        )
        else -> t(
            "source.file",
            "details" to list("${khz(signal.sourceRate)} ${t("unit.khz")}", signal.sourceBits?.let { t("source.bits", "bits" to it) }, format, layout),
        )
    }

    val chain = signal?.let {
        listOf(
            t("chain.file") to (format ?: t("chain.test")),
            t("chain.engine") to t(if (processing.isNotEmpty()) "chain.processing" else "chain.unchanged"),
            deviceLabel(deviceName) to t(if (it.integerMode) "chain.integer" else if (it.dacFloat) "chain.float" else "chain.hal"),
            t("chain.headphones") to t(if (out != null) "chain.lossy" else "chain.lossless"),
        )
    }

    val rates = signal?.takeIf { !testing }?.let {
        val from = it.dsdRate?.let(::dsdName) ?: listOfNotNull(khz(it.sourceRate), it.sourceBits).joinToString("/")
        val unit = if (it.native != null) t("unit.native") else "DoP"
        val to = dsdShown?.let { d -> "$d $unit" } ?: "${khz(it.deviceRate)}/${it.dacBits}"
        val same = to == from || to == "$from $unit"
        listOfNotNull(format, if (same) to else "$from → $to").joinToString(" ")
    }

    return Readout(
        tone = tone,
        lamp = lamp,
        where = signal?.let { list(deviceLabel(deviceName), transportLabel(it.transport)) },
        rate = signal?.takeIf { dsdShown == null }?.let { khz(it.deviceRate) },
        bits = signal?.takeIf { dsdShown == null }?.dacBits?.toString(),
        dsd = dsdShown,
        source = source,
        chain = chain,
        links = listOf(ChainLink(decode), ChainLink(toDac), ChainLink(out)),
        verdict = verdict,
        rates = rates,
        atDac = signal != null && signal.exclusive && signal.transport != "Bluetooth" && signal.transport != "AirPlay",
        dsdUnit = if (signal?.native != null) t("unit.native") else "DoP",
    )
}

/**
 * The status as the readout and the seek bar's length need it: without what moves at every poll
 * while a track plays (the position, what is buffered, the dropouts and the processing load, the
 * system volume) and with the peak only as far as the readout says it (clipping or not). Equal
 * from poll to poll of a steady track, so a screen made from it isn't composed again for each.
 */
fun Status.steady(): Status = copy(
    position = 0.0,
    buffered = 0.0,
    underruns = 0,
    load = null,
    systemVolume = null,
    peakDb = if (peakDb != null && peakDb > -0.1) 0.0 else null,
)
