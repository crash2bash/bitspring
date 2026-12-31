package dev.local.hifi.core

import kotlinx.serialization.Serializable

// The backend's data, as the commands answer it. Field names are those of
// apps/desktop/src/lib/api.ts (the Rust side serialises camelCase), so one JSON reads in both.

@Serializable
data class Device(
    val uid: String,
    /** What the output's processing settings are remembered under (see api.ts). */
    val key: String,
    val name: String,
    val transport: String,
    val channels: Int,
    // (f64 on the Rust side: "48000.0")
    val rates: List<Double>,
    val nominalRate: Double,
    val isDefault: Boolean,
    val bitPerfectCapable: Boolean,
    val maxDop: Int? = null,
    /** Native DSD through our own USB driver (Android): null where it offers none. */
    val nativeDsd: NativeDsd? = null,
    val network: Boolean = false,
    val model: String? = null,
    val protocol: String? = null,
)

/** Native DSD a DAC offers: [confirmed] (bit-perfect: heard clean, or known) or not yet, and the
 *  DSD rates it carries natively (Hz). */
@Serializable
data class NativeDsd(val confirmed: Boolean, val rates: List<Int> = emptyList())

/** A DSD wire sent natively: its layout ("DSD_U32_BE"), frame rate (Hz) and word bits. */
@Serializable
data class NativeWire(val layout: String, val frameRate: Int, val bits: Int, val confirmed: Boolean)

/** Why DoP or native DSD was asked for and a DSD file plays as PCM; `kind` picks which fields are
 *  set ([remembered]: `nativeRefused`, the DAC set another rate, so this rate stays PCM). */
@Serializable
data class DsdNote(
    val kind: String,
    val device: String? = null,
    val khz: Double? = null,
    val dsd: String? = null,
    val channels: Int? = null,
    val remembered: Boolean? = null,
)

/** Why DSD output was asked for and PCM plays. */
@Serializable
data class DsdOutNote(
    val kind: String,
    val device: String? = null,
    val dsd: String? = null,
    val khz: Double? = null,
)

@Serializable
data class Downmix(val to: String, val gainDb: Double)

@Serializable
data class Signal(
    val sourceRate: Int,
    /** As stored (32 for a float file too). */
    val sourceBits: Int? = null,
    /** PCM with more significant bits than the engine's 24 carry: the lowest are cut. Not a 32-bit
     *  float file, nor 24-bit audio padded out to 32. Can settle after the start: see [signalNow].
     *  (Missing from an older engine: false.) */
    val sourceTruncated: Boolean = false,
    /** A float file: when cut, rounded to a grid far finer than hearing, not shorn of a byte. */
    val sourceFloat: Boolean = false,
    /** What a cut source is cut to: the fewest bits a step on the way holds (older engine: null, 24). */
    val sourceKeptBits: Int? = null,
    /** f64 on the Rust side ("96000.0"). */
    val deviceRate: Double,
    val dacBits: Int? = null,
    val dacFloat: Boolean = false,
    val integerMode: Boolean = false,
    val exclusive: Boolean = false,
    val transport: String,
    val resampled: Boolean = false,
    val eq: String? = null,
    val eqLinear: Boolean = false,
    val convolution: String? = null,
    /** "light" | "medium" | "strong" */
    val crossfeed: String? = null,
    val sourceLossy: Boolean = false,
    /** What the source is where its file's type doesn't say it ("DTS-CD"); null = what the type says. */
    val sourceFormat: String? = null,
    val headroomDb: Double? = null,
    val headroomMeasured: Boolean = false,
    val restoreFromHz: Double? = null,
    val levelDb: Double? = null,
    /** "track" | "album" | "peak" | "unknown" */
    val levelBasis: String? = null,
    val levelLimited: Boolean = false,
    val dsdRate: Int? = null,
    val dop: Boolean = false,
    /** DSD sent natively (not as DoP): the physical stream. */
    val native: NativeWire? = null,
    val dsdNote: DsdNote? = null,
    /** Native DSD was the mode asked for: [dsdNote] says why native isn't used, not DoP. */
    val dsdNative: Boolean = false,
    val layout: String = "Stereo",
    val downmix: Downmix? = null,
    /** "linear" | "minimum" | "apodizing" */
    val upsampleFilter: String? = null,
    val upsampleTaps: Int? = null,
    val dsdOut: Int? = null,
    val dsdOutOrder: Int? = null,
    val dsdOutNote: DsdOutNote? = null,
    /** Android, through its own audio (not our USB driver): the file's samples go out at the
     *  file's own rate, for a DAC whose firmware passes such a stream through. "confirmed":
     *  Android said its output runs at that rate (Android 14 and later); "unconfirmed": it can't
     *  say (the "Always" setting). Null: the usual path (Android's mixer, our resampler). Never
     *  bit-perfect: what the firmware does after Android the app can't see. */
    val nativeRate: String? = null,
    /** Our own USB driver plays on the DAC, not Android (whose bit-perfect mixer is [exclusive] too). */
    val usbDriver: Boolean = false,
    val bitPerfect: Boolean,
)

@Serializable
data class NowPlaying(
    val path: String,
    val title: String,
    val artist: String? = null,
    val album: String? = null,
    val year: String? = null,
    val cover: String? = null,
    val channels: Int,
    val duration: Double,
    val deviceName: String,
    val signal: Signal,
    /** The status nowRev this track started as. */
    val rev: Long,
)

/**
 * An engine error as a code with parameters (hifi_engine::UserError). Every variant's fields
 * are optional here; `code` says which apply.
 */
@Serializable
data class EngineError(
    val code: String,
    val detail: String? = null,
    val message: String? = null,
    val service: String? = null,
    val device: String? = null,
    val name: String? = null,
    val dsd: String? = null,
    val khz: Double? = null,
    val current: Double? = null,
    val from: Double? = null,
    val to: Double? = null,
    val channels: Int? = null,
    val seconds: Double? = null,
    /** networkLogin, networkUnreachable: the media server or computer (its name or address). */
    val server: String? = null,
)

@Serializable
data class AdvanceError(val name: String, val error: EngineError)

@Serializable
data class FilterStep(val seq: Long, val filter: String? = null, val taps: Int? = null, val deviceKey: String)

@Serializable
data class DsdStep(val seq: Long, val dsdOut: Int? = null, val order: Int? = null, val deviceKey: String)

@Serializable
data class Level(
    val db: Double,
    /** "track" | "album" | "peak" | "unknown" */
    val basis: String,
    val limited: Boolean,
)

@Serializable
data class Status(
    val active: Boolean = false,
    val position: Double = 0.0,
    val duration: Double = 0.0,
    val paused: Boolean = false,
    val finished: Boolean = false,
    val peakDb: Double? = null,
    val underruns: Long = 0,
    val buffering: Boolean = false,
    val buffered: Double = 0.0,
    val error: EngineError? = null,
    val queueIndex: Int? = null,
    val nowRev: Long = 0,
    val advanceError: AdvanceError? = null,
    val systemVolume: Double? = null,
    val load: Double? = null,
    val filterStep: FilterStep? = null,
    val dsdStep: DsdStep? = null,
    val crossfading: Boolean = false,
    val volumeDb: Double? = null,
    val level: Level? = null,
    /** The signal's bitPerfect and sourceTruncated as they are now (see [signalNow]); null when
     *  nothing plays or the track heard isn't now_playing's yet. */
    val bitPerfect: Boolean? = null,
    val sourceTruncated: Boolean? = null,
    val sleep: SleepTimer? = null,
) {
    // A finished track can still hold its output briefly, but it is no longer playing.
    val playing: Boolean get() = active && !paused && !finished
}

// ---- the library (api.ts LibraryStatus, Album, LibTrack) ----

@Serializable
data class LibraryStatus(
    val folders: List<String> = emptyList(),
    val skipped: List<String> = emptyList(),
    val fixed: List<String> = emptyList(),
    /** [done, total] while a scan runs. */
    val scanning: List<Int>? = null,
    val albums: Int = 0,
    val tracks: Int = 0,
    val failed: Int = 0,
    /** Changes whenever the albums or tracks do: what to fetch them again by. */
    val revision: Long = 0,
    /** Library folders whose CUE sheets Android hides until the folder is given in the picker. */
    val hidden: List<String> = emptyList(),
    /** Android: the folders given in the system's picker: their sheets are read ([sheetFolder]). */
    val granted: List<String> = emptyList(),
)

@Serializable
data class Album(
    val id: String,
    val title: String,
    val artist: String,
    val year: String? = null,
    val genre: String? = null,
    /** Indices into the track list, in play order. */
    val tracks: List<Int>,
    val duration: Double,
    val maxRate: Int,
    val maxBits: Int? = null,
    val format: String,
    val hiRes: Boolean = false,
    val hasCover: Boolean = false,
    val trackCount: Int = 0,
)

@Serializable
data class LibTrack(
    val path: String,
    val title: String,
    val artist: String? = null,
    val albumArtist: String? = null,
    val album: String? = null,
    val genre: String? = null,
    val year: String? = null,
    val trackNumber: Int? = null,
    val discNumber: Int? = null,
    val duration: Double,
    val sampleRate: Int,
    val bits: Int? = null,
    val channels: Int,
    val format: String,
    val lossless: Boolean = true,
    val hasCover: Boolean = false,
    /** When the file last changed (seconds): the albums' "recently added" order. */
    val mtime: Long = 0,
    val albumId: String = "",
    val hiRes: Boolean = false,
)

/** A folder holding library tracks, in the Folders sheet's "skip a folder" walk. */
@Serializable
data class LibrarySubfolder(
    val path: String,
    val name: String,
    /** Tracks in it, at any depth. */
    val tracks: Int,
    val hasSubfolders: Boolean = false,
)

// ---- playlists (api.ts PlaylistEntry, PlaylistSummary) ----

@Serializable
data class PlaylistEntry(
    /** File path or streaming id; null: not found when imported. */
    val uri: String?,
    val title: String,
    val artist: String? = null,
    val album: String? = null,
    val duration: Double? = null,
    /** A streaming track's recording code (what finds it again on another service). Kept, so
     *  saving a playlist back doesn't lose it. */
    val isrc: String? = null,
)

/** api.ts entryFromTrack. */
fun LibTrack.entry() = PlaylistEntry(uri = path, title = title, artist = artist ?: albumArtist, album = album, duration = duration.takeIf { it > 0 })

@Serializable
data class PlaylistSummary(
    val id: String,
    val name: String,
    val count: Int,
    val duration: Double = 0.0,
    val updated: Long = 0,
    /** Its tracks come from rules over the library: nothing is added to it by hand. */
    val smart: Boolean = false,
)
