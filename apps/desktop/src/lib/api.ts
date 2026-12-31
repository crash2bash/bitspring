// Typed wrapper over the Rust commands in src-tauri/src/lib.rs.
// Outside Tauri (plain browser, for layout work) it falls back to mock data.
import { invoke } from "@tauri-apps/api/core";
import { mock, mockCover, mockListen } from "./mock";
import { num, t, tn } from "./i18n.svelte";
import type { Repeat } from "./playOrder";
import { filePath, folderName, isNetworkPath } from "./paths";
import { isNetworkUid } from "./outputPlug";

export interface Device {
  uid: string;
  /** What the output's processing settings (and DoP switch) are remembered under: the uid, but
   *  on Android the connection and name (the uid there changes each time a device is plugged in). */
  key: string;
  name: string;
  transport: string;
  channels: number;
  rates: number[];
  nominalRate: number;
  isDefault: boolean;
  bitPerfectCapable: boolean;
  /** Highest DSD the device could take as DoP (64, 128, 256…), if any. */
  maxDop: number | null;
  /** A network player (UPnP/DLNA): streamed to over the network. */
  network: boolean;
  /** A network player's maker and model. */
  model: string | null;
  /** A network player's protocol: "UPnP" or "Chromecast". */
  protocol: string | null;
}

export interface Signal {
  sourceRate: number;
  /** The source's bit depth as stored (32 for a float file too). */
  sourceBits: number | null;
  /** PCM with more significant bits than the engine's 24 carry: the lowest are cut. Not a
   *  32-bit float file, nor 24-bit audio padded out to 32. Can settle after the start: see
   *  `signalNow`. (Missing from an older engine: false.) */
  sourceTruncated?: boolean;
  /** A float file: when cut, rounded to a grid far finer than hearing, not shorn of a byte. */
  sourceFloat?: boolean;
  /** What a cut source is cut to: the fewest bits a step on the way holds (older engine: 24). */
  sourceKeptBits?: number | null;
  deviceRate: number;
  dacBits: number | null;
  dacFloat: boolean;
  integerMode: boolean;
  exclusive: boolean;
  transport: string;
  resampled: boolean;
  eq: string | null;
  eqLinear: boolean;
  /** Name of the impulse response convolved with. */
  convolution: string | null;
  crossfeed: Crossfeed | null;
  sourceLossy: boolean;
  /** What the source is where its file's type doesn't say it ("DTS-CD"); null = what the type says. */
  sourceFormat?: string | null;
  headroomDb: number | null;
  headroomMeasured: boolean;
  restoreFromHz: number | null;
  /** The gain this track plays at (volume levelling or peak headroom), dB. */
  levelDb: number | null;
  /** What it is based on; "peak": headroom only; "unknown": not measured yet, plays as it is. */
  levelBasis: "track" | "album" | "peak" | "unknown" | null;
  /** The gain was held back to keep the track's peak under full scale. */
  levelLimited: boolean;
  /** DSD source: its 1-bit rate in Hz. */
  dsdRate: number | null;
  /** DSD goes to the DAC as DoP (otherwise it was converted to PCM). */
  dop: boolean;
  /** Why DoP was asked for but this file plays as PCM. */
  dsdNote: DsdNote | null;
  /** The source's channels as the engine names them: "Stereo", "Mono", "5.1", "10 ch". */
  layout: string;
  /** A multichannel source folded down to the device's speakers (gainDb keeps it from clipping). */
  downmix: { to: string; gainDb: number } | null;
  /** The long upsampling filter that runs; null: the standard resampler, or no upsampling. */
  upsampleFilter: UpsampleFilter | null;
  /** Its length in taps (null for apodizing, which has one length). */
  upsampleTaps: number | null;
  /** PCM encoded to DSD and sent as DoP: the DSD multiple that runs (64, 128, 256). It can be
   *  lower than the one asked for, where the device goes no higher. Null: PCM goes out, or a
   *  DSD file goes as DoP (that is `dop`). */
  dsdOut: number | null;
  /** The modulator's order with `dsdOut`. */
  dsdOutOrder: DsdOrder | null;
  /** Why DSD output was asked for and doesn't run (null when it runs or wasn't asked for). */
  dsdOutNote: DsdOutNote | null;
  bitPerfect: boolean;
}

/** The long upsampling filters (null in settings: the standard one). */
export type UpsampleFilter = "linear" | "minimum" | "apodizing";
/** The two lengths offered, in taps: 64k and 1M. */
export type UpsampleTaps = 65536 | 1048576;

export type Crossfeed = "light" | "medium" | "strong";

/** DSD output rates, as multiples of 44.1 kHz. */
export type DsdOut = 64 | 128 | 256;
/** The order of the sigma-delta modulator that makes the DSD stream. */
export type DsdOrder = 5 | 7;

/** Why DSD output was asked for and PCM plays (worded by dsdOutNoteText). */
export type DsdOutNote =
  | { kind: "exclusive" }
  | { kind: "device" }
  | { kind: "volume" }
  | { kind: "network" }
  | { kind: "rate"; device: string; dsd: string; khz: number }
  | { kind: "refused"; device: string; dsd: string; khz: number };

/** Why a DSD file plays as PCM although DoP was asked for (worded by dsdNoteText). */
export type DsdNote =
  | { kind: "exclusive" }
  | { kind: "volume" }
  | { kind: "dsp" }
  | { kind: "level" }
  | { kind: "rate"; device: string; khz: number; dsd: string }
  | { kind: "channels"; channels: number };

/** The queue stopped at a track it couldn't play. */
export interface AdvanceError {
  name: string;
  error: EngineError;
}

/**
 * An error from the engine, as a code with parameters (hifi_engine::UserError), worded by
 * errorText(). Commands reject with one; Status.error and AdvanceError.error carry one.
 */
export type EngineError =
  | {
      code:
        | "deviceBusy" | "audioBusy" | "deviceUnplugged" | "deviceStalled" | "deviceNotFound" | "noDevice"
        | "formatRefused" | "exclusiveDisabled" | "dopVolume" | "profileEmpty" | "noAppFolder" | "folderNotOnDevice"
        | "playlistNotFound" | "playlistNoTracks" | "playlistFormat" | "streamingOff" | "signInCancelled"
        | "eqFormat" | "eqEmpty" | "eqNotFound" | "irEmpty" | "installNotAllowed"
        | "abxChannels" | "abxNetwork" | "abxNothing" | "abxNotFile" | "abxNoFilter";
    }
  | { code: "audioSetup" | "outputFailed" | "profileUnreadable" | "playlistUnreadable" | "writeFailed" | "irUnreadable" | "updateFailed" | "catalogUnavailable"; detail: string }
  | { code: "irChannels"; channels: number }
  | { code: "irTooLong"; seconds: number }
  | { code: "signInNeeded" | "signInExpired" | "streamPreview" | "streamEncrypted" | "streamRestricted" | "streamChanged"; service: string }
  | { code: "serviceUnreachable"; service: string; detail: string }
  | { code: "noRates"; device: string }
  | { code: "rateRefused"; khz: number }
  | { code: "rateStuck"; khz: number; current: number }
  | { code: "resample" | "abxFilterRate"; from: number; to: number }
  | { code: "dopRefused"; device: string; dsd: string; khz: number }
  | { code: "openFailed"; device: string; detail: string }
  | { code: "otherFormat"; device: string; khz: number }
  | { code: "copyFailed"; name: string; detail: string }
  | { code: "rendererUnreachable" | "rendererSilent"; device: string }
  | { code: "rendererRefused"; device: string; detail: string }
  /** An SMB server wants a user name and password, or refused the ones given (`server`: its host). */
  | { code: "networkLogin"; server: string }
  | { code: "networkUnreachable"; server: string; detail: string }
  /** No code: the failing part's own words (a corrupt file, an OS error). */
  | { code: "other"; message: string };

export type FilterKind = "peak" | "lowShelf" | "highShelf" | "lowPass" | "highPass" | "bandPass" | "notch" | "allPass";
export type BandChannels = "both" | "left" | "right";

export interface EqBand {
  enabled: boolean;
  kind: FilterKind;
  freq: number;
  /** dB (peak and shelves). */
  gain: number;
  q: number;
  /** dB per octave for low/high-pass: 6 … 48. */
  slope: number;
  channels: BandChannels;
}

export interface EqPreset {
  name: string;
  preamp: number;
  autoPreamp: boolean;
  /** dB; positive turns the left channel down. */
  balance: number;
  bands: EqBand[];
  /** [Hz, dB] points (GraphicEQ). */
  curve: [number, number][];
  phase: "minimum" | "linear";
}

export interface StoredPreset extends EqPreset {
  id: string;
  updated: number;
}

/** What an output does with the EQ. An output without one plays without the EQ (but see `EqState.enabled`). */
export type DeviceEq = { mode: "off" } | { mode: "preset"; id: string };

export interface EqState {
  presets: StoredPreset[];
  /** The preset chosen last, on any output: what the editor shows on an output with none of its own. */
  activeId: string | null;
  /** Earlier versions' one switch for every output: while `perDevice` is false, `activeId` plays on
   *  every output without a binding. The adoption at start-up (`eqAdopt`) switches it off for good. */
  enabled: boolean;
  /** The EQ belongs to each output: set by the adoption. */
  perDevice: boolean;
  bypass: boolean;
  /** Each output's binding, by settings key (`Device.key`). */
  devices: Record<string, DeviceEq>;
  /** The preset each output last played, by settings key: what switching it on again comes back to. */
  last: Record<string, string>;
  /** The settings key of the output that plays now, and the preset in effect there. */
  playingOn: string | null;
  effectiveId: string | null;
}

export interface EqChanged {
  state: EqState;
  /** New signal path when playback had to restart. */
  signal: Signal | null;
}

export type EqFormat = "apo" | "graphicEq" | "easyEffects" | "csv" | "hifi";

export interface IrInfo {
  name: string;
  channels: number;
  rate: number;
  seconds: number;
}

export interface DspSettings {
  upsampleKhz: number | null;
  /** Upsample through a long filter where the DAC runs at twice the source's rate or more; null: the standard one. */
  upsampleFilter: UpsampleFilter | null;
  /** Its length (Linear and Minimum only; phones always get the shorter). */
  upsampleTaps: UpsampleTaps;
  crossfeed: Crossfeed | null;
  /** Impulse response file to convolve with. */
  convolution: string | null;
  /** Lossy files only: lower the level by exactly the decoded overshoot. */
  headroom: boolean;
  /** Lossy files only: synthesise the octave above the encoder's low-pass. */
  restoreHighs: boolean;
  /** Volume levelling (ReplayGain / EBU R128): every track, or every album, equally loud. */
  level: LevelMode | null;
  /** With other processing on: lower a track whose true peak would overshoot full scale. */
  peakHeadroom: boolean;
  /** Encode PCM to DSD at this rate and send it as DoP (null: off). Phones take 64 only. */
  dsdOut: DsdOut | null;
  /** The modulator for it. */
  dsdOrder: DsdOrder;
}

export type LevelMode = "track" | "album";

/** How much of the library has its loudness measured. */
export interface LoudnessStatus {
  analysed: number;
  tracks: number;
  /** [done, total] while the background analysis runs. */
  running: [number, number] | null;
  /** Measured files whose tags could take the result and don't hold it yet. */
  untagged: number;
  /** [done, total] while the tags are being written. */
  tagging: [number, number] | null;
  /** [written, failed] of the last run of this session, once it has finished. */
  tagged: [number, number] | null;
}

export interface DspResult {
  signal: Signal | null;
  convolution: IrInfo | null;
}

export interface NowPlaying {
  path: string;
  title: string;
  artist: string | null;
  album: string | null;
  year: string | null;
  cover: string | null;
  channels: number;
  duration: number;
  deviceName: string;
  signal: Signal;
  /** The status nowRev this track started as. */
  rev: number;
}

/** A line of a song's lyrics; `time` (seconds) is null for lyrics not timed to the music. */
export interface LyricsLine {
  time: number | null;
  /** Empty: an instrumental break. */
  text: string;
}

export interface Lyrics {
  lines: LyricsLine[];
  synced: boolean;
  /** An .lrc file beside the track, the file's tags, or LRCLIB. */
  source: "sidecar" | "embedded" | "online";
}

export interface Status {
  active: boolean;
  position: number;
  duration: number;
  paused: boolean;
  finished: boolean;
  peakDb: number | null;
  underruns: number;
  buffering: boolean;
  buffered: number;
  /** Playback hit a problem (decoding stopped, the device went away, iOS volume during DoP). */
  error: EngineError | null;
  /** Queue position of the playing track; the backend moves it on at the end of a track. */
  queueIndex: number | null;
  /** Changes whenever a different track starts — then fetch nowPlaying(). */
  nowRev: number;
  /** The queue stopped at a track it couldn't play. */
  advanceError: AdvanceError | null;
  /** iOS: system volume 0…1 (below 1 iOS may scale the samples). Null elsewhere. */
  systemVolume: number | null;
  /** iOS: the volume slider on a wired output, where systemVolume is null (see the engine). */
  wiredVolume?: number | null;
  /** The processing's share of one core (0 until measured); null on the direct path. */
  load: number | null;
  /** The processor couldn't keep up: the backend stepped the upsampling filter down and plays on with it. */
  filterStep: FilterStep | null;
  /** The processor couldn't keep up: the backend stepped the DSD output down and plays on with it. */
  dsdStep: DsdStep | null;
  /** A crossfade is under way: the end of the track before still sounds under this one. */
  crossfading: boolean;
  /** The player's software volume is below 100 (Android, a USB DAC with no volume of its own):
   *  the samples are scaled by this many dB (below 0; −144 = silence), so nothing is
   *  bit-perfect whatever `signal.bitPerfect` says of the rest of the path. Null at 100 and
   *  wherever there is no such volume. */
  volumeDb: number | null;
  /** The gain the track heard now plays at, when one applies. A track nobody measured before
   *  is measured as it loads, so this can settle a moment after the start. The player's
   *  software volume is not part of it. */
  level: Level | null;
  /** `signal.bitPerfect` and `signal.sourceTruncated` as they are now (see `signalNow`); null
   *  when nothing plays or the track heard isn't nowPlaying's yet. */
  bitPerfect?: boolean | null;
  sourceTruncated?: boolean | null;
  /** The sleep timer while one is set (`set_sleep_timer`): when the music pauses, in ms on the
   *  engine's clock (`boot_clock.rs`), which a page can't read, and how many ms that is from
   *  this answer on. Both null for the end of the track. */
  sleep?: { endsAt: number | null; leftMs: number | null } | null;
}

/** A track's gain (volume levelling or peak headroom): what `Signal`'s level fields say, as it stands now. */
export interface Level {
  db: number;
  basis: "track" | "album" | "peak" | "unknown";
  limited: boolean;
}

/** An output's volume. `kind`: "device" = the output's own; "software" = the player's, for a
 *  USB DAC with none of its own (below 100 the samples are scaled); "fixed" = it can't be
 *  moved (DSD as DoP to such a DAC plays at full level; Mac: the listener wants the device
 *  there, see `setFixedVolumeOutputs`). */
export interface OutputVolume {
  level: number;
  kind: "device" | "software" | "fixed";
}

/** An automatic step down of the upsampling filter. `seq` grows with each; `filter: null` = the standard one now. */
export interface FilterStep {
  seq: number;
  filter: UpsampleFilter | null;
  taps: number | null;
  /** The settings key of the output whose settings it changed (the one that played). */
  deviceKey: string;
}

/** An automatic step down of the DSD output: a lower rate, or the 5th-order modulator (`order`
 *  comes with every rate), or `dsdOut: null` = DSD output off, PCM plays. `seq` grows with each. */
export interface DsdStep {
  seq: number;
  dsdOut: number | null;
  order: number | null;
  /** The settings key of the output whose settings it changed (the one that played). */
  deviceKey: string;
}

export interface LibraryStatus {
  folders: string[];
  /** Folders the scan leaves out, with everything in them. */
  skipped: string[];
  /** The folders of `folders` a phone always has: they can be skipped, not removed. */
  fixed: string[];
  /** [done, total] while a scan runs; [found so far, 0] while its files are still being looked for. */
  scanning: [number, number] | null;
  albums: number;
  tracks: number;
  failed: number;
  revision: number;
  /** Android: folders of `folders` whose CUE sheets Android hides from the app until it is
   *  given the folder in the system's picker (`libraryAllowFolder`). */
  hidden?: string[];
}

/** A folder holding library tracks, in the "skip a folder" list. */
export interface LibrarySubfolder {
  path: string;
  name: string;
  /** Tracks in it, at any depth. */
  tracks: number;
  hasSubfolders: boolean;
}

export interface Album {
  id: string;
  title: string;
  artist: string;
  year: string | null;
  genre: string | null;
  tracks: number[];
  duration: number;
  maxRate: number;
  maxBits: number | null;
  format: string;
  hiRes: boolean;
  hasCover: boolean;
  trackCount: number;
}

export interface LibTrack {
  path: string;
  title: string;
  artist: string | null;
  albumArtist: string | null;
  album: string | null;
  genre: string | null;
  year: string | null;
  trackNumber: number | null;
  discNumber: number | null;
  duration: number;
  sampleRate: number;
  bits: number | null;
  channels: number;
  format: string;
  lossless: boolean;
  hasCover: boolean;
  size: number;
  mtime: number;
  albumId: string;
  hiRes: boolean;
  /** Its tags can be written: not DSD (DSF, DFF, DSD in WavPack), not a part of a CUE image or
   *  SACD ISO, a format the engine writes (hifi_engine::tags::can_edit_track). */
  tagsEditable: boolean;
}

/** What checking a CD rip against other people's rips came to (hifi_engine::ripcheck). */
export type RipResult =
  | {
      kind: "checked";
      /** verified: the whole disc is the same audio as rips in the database. partly: some
       *  tracks are, the others differ. different: nothing matches. unknown: the database
       *  doesn't hold this disc. */
      status: "verified" | "partly" | "different" | "unknown";
      /** Rips in the database with this very audio. */
      matching: number;
      /** Rips of this disc in the database, whatever their audio. */
      known: number;
      /** The shift in samples at which it matched (another pressing when not 0). */
      offset: number;
      /** When partly: per track, the same as in the database (null: can't tell). */
      tracks: (boolean | null)[];
      checkedAt: number;
    }
  /** Not a CD rip that could be checked. */
  | { kind: "unfit"; why: "format" | "frames" | "length" };

export type AbxWhich = "a" | "b" | "x";

/** One side of a blind test, as it was found and as it plays (hifi_engine::abx). */
export interface AbxSide {
  rate: number;
  bits: number | null;
  /** Brought to the other one's sample rate for the test. */
  resampled: boolean;
  /** Turned down by this much to match the other (0 or negative), dB. */
  gainDb: number;
  /** Filter against filter: the long filter it was upsampled with (null: the standard one). */
  filter: { kind: UpsampleFilter; taps: number } | null;
}

/** What was done to make the two comparable. */
export interface AbxPrepared {
  /** The rate both play at. */
  rate: number;
  a: AbxSide;
  b: AbxSide;
  /** How much later B's music started than A's (ms, negative: earlier); already cut away. */
  offsetMs: number;
  /** 1 = the same waveform, near 0 = different music. */
  likeness: number;
  seconds: number;
  /** The music is longer than what is compared. */
  shortened: boolean;
  /** Sample for sample the same: nothing to hear. */
  identical: boolean;
}

export interface AbxResult {
  correct: number;
  total: number;
  /** The chance of doing at least this well by guessing. */
  p: number;
  trials: { xIsA: boolean; saidA: boolean }[];
}

/** What was measured of the dynamics of a track, or of an album as a whole. */
export interface Dynamics {
  /** The DR figure (not rounded): how far the peaks stand above the loudest passages. */
  dr: number | null;
  /** Loudness range (LRA) in LU: how far the quiet passages are from the loud ones. */
  lra: number | null;
  /** Integrated loudness, LUFS. */
  lufs: number | null;
  /** True peak, dBFS. */
  peakDb: number | null;
}

/** What the listener marked a track with (hifi_engine::marks). */
export interface Mark {
  fav: boolean;
  /** 1 to 5 stars; 0: not rated. */
  rating: number;
  /** When it became a favourite (Unix seconds). */
  at: number;
}

/** Everything marked: favourite tracks and albums, ratings. */
export interface Marks {
  /** Changes with every mark made or taken away. */
  rev: number;
  /** By track path; a track that isn't here carries no mark. */
  tracks: Record<string, Mark>;
  /** Favourite albums, by id. */
  albums: Record<string, { at: number }>;
}

export interface DynamicsUpdate {
  /** Changes whenever something new was measured. */
  rev: number;
  /** By track path; null when nothing changed since the `rev` asked with. */
  tracks: Record<string, Dynamics> | null;
  /** By album id, for the albums measured whole. */
  albums: Record<string, Dynamics> | null;
}

/** A request to show something in the library ("go to this artist / album / folder"), or where
 *  the queue was started (the Tracks section, a playlist). */
export interface LibraryGoto {
  kind: "artist" | "album" | "folder" | "tracks" | "playlist";
  /** kind "playlist": which one. */
  playlist?: string;
  /** The playing file — the surest way to find its album in the library. */
  path: string;
  artist: string | null;
  album: string | null;
  /** Bumped on every request, so asking for the same thing twice still navigates. */
  n: number;
}

// --- playlists ---------------------------------------------------------------------------------

export interface PlaylistEntry {
  /** File path or streaming id (qobuz:track:…); null = not found when imported. */
  uri: string | null;
  title: string;
  artist: string | null;
  album: string | null;
  duration: number | null;
  isrc?: string | null;
}

export interface PlaylistSummary {
  id: string;
  name: string;
  count: number;
  duration: number;
  updated: number;
  /** Its tracks come from rules over the library. */
  smart: boolean;
}

export type SmartField =
  | "title" | "artist" | "album" | "albumArtist" | "genre" | "format" | "quality" | "dr" | "lra"
  | "year" | "sampleRate" | "bits" | "duration" | "added" | "hiRes" | "lossless"
  | "favorite" | "albumFavorite" | "rating";
export type SmartOp =
  | "contains" | "notContains" | "is" | "isNot" | "startsWith" | "greater" | "less" | "withinDays" | "isTrue" | "isFalse";
export type SmartSort = "album" | "artist" | "title" | "year" | "added" | "duration" | "rating" | "favorited" | "random";
export interface SmartRule {
  field: SmartField;
  op: SmartOp;
  value: string;
}
export interface SmartRules {
  matchAll: boolean;
  rules: SmartRule[];
  sort: SmartSort;
  limit: number | null;
}

export interface PlaylistDetail {
  id: string;
  name: string;
  entries: (PlaylistEntry & { available: boolean })[];
  smart: SmartRules | null;
}

export interface Imported {
  id: string;
  name: string;
  total: number;
  found: number;
  missing: string[];
}

// --- streaming -----------------------------------------------------------------------------------

export type Service = "qobuz" | "tidal";
export type StreamQuality = "cd" | "hires96" | "max";

export interface Account {
  service: Service;
  signedIn: boolean;
  user: string | null;
  note: string | null;
}

export interface StreamingStatus {
  /** This build has the services at all (never in App Store builds). */
  available: boolean;
  accounts: Account[];
  quality: StreamQuality;
}

export interface STrack {
  uri: string;
  service: Service | null;
  id: string;
  title: string;
  artist: string | null;
  album: string | null;
  albumId: string | null;
  albumArtist: string | null;
  year: string | null;
  duration: number;
  trackNumber: number | null;
  discNumber: number | null;
  cover: string | null;
  isrc: string | null;
  bits: number | null;
  rate: number | null;
  hiRes: boolean;
  streamable: boolean;
}

export interface SAlbum {
  id: string;
  service: Service | null;
  title: string;
  artist: string;
  year: string | null;
  genre: string | null;
  cover: string | null;
  trackCount: number;
  duration: number;
  bits: number | null;
  rate: number | null;
  hiRes: boolean;
}

export interface SPlaylist {
  id: string;
  service: Service | null;
  name: string;
  trackCount: number;
  cover: string | null;
  owner: string | null;
}

export const SERVICE_NAME: Record<Service, string> = { qobuz: "Qobuz", tidal: "TIDAL" };

/** "qobuz" for qobuz:track:…, null for a file. */
export function serviceOf(path: string | null | undefined): Service | null {
  const m = path?.match(/^(qobuz|tidal):track:\d+$/);
  return m ? (m[1] as Service) : null;
}

/** A streaming track in the shape the track table shows. */
export function streamToLib(t: STrack): LibTrack {
  return {
    path: t.uri, title: t.title, artist: t.artist, albumArtist: t.albumArtist, album: t.album, genre: null, year: t.year,
    trackNumber: t.trackNumber, discNumber: t.discNumber, duration: t.duration, sampleRate: t.rate ?? 0, bits: t.bits,
    channels: 2, format: t.rate ? "FLAC" : t.hiRes ? "FLAC hi-res" : "FLAC", lossless: true, hasCover: !!t.cover, size: 0, mtime: 0, albumId: t.albumId ?? "", hiRes: t.hiRes,
    tagsEditable: false,
  };
}

/** A streaming album in the shape the album tiles show. */
export function streamAlbumToLib(a: SAlbum): Album {
  return {
    id: a.id, title: a.title, artist: a.artist, year: a.year, genre: a.genre, tracks: [], duration: a.duration,
    maxRate: a.rate ?? 0, maxBits: a.bits, format: a.rate ? "FLAC" : a.hiRes ? "Hi-Res" : "FLAC", hiRes: a.hiRes,
    hasCover: !!a.cover, trackCount: a.trackCount,
  };
}

export function entryFromTrack(t: LibTrack): PlaylistEntry {
  return { uri: t.path, title: t.title, artist: t.artist ?? t.albumArtist, album: t.album, duration: t.duration || null };
}

export function entryFromStream(t: STrack): PlaylistEntry {
  return { uri: t.uri, title: t.title, artist: t.artist, album: t.album, duration: t.duration || null, isrc: t.isrc };
}

// --- network sources (DLNA media servers, SMB shares) ---------------------------------------------

/** A media server (UPnP/DLNA) or a computer with shared folders (SMB). */
export interface NetServer {
  /** "dlna:<udn>" or "smb://<host>". */
  id: string;
  kind: "dlna" | "smb";
  name: string;
  /** The model ("Synology DS220+"), or the host's address. */
  detail: string;
  /** Kept between runs (an SMB server added by hand, a media server browsed before). */
  saved: boolean;
  /** Seen on the network now (a saved media server may not be). */
  online: boolean;
}

/** One entry of a server's folder: a folder to open, or a track to play. */
export interface NetEntry {
  kind: "folder" | "track";
  /** A folder: what to browse (`network_browse`'s `folder`). A track: its address, the path
   *  that goes into the queue (`http://…` on a media server, `smb://…` on a share). */
  id: string;
  title: string;
  artist?: string | null;
  album?: string | null;
  albumArtist?: string | null;
  genre?: string | null;
  year?: number | null;
  trackNumber?: number | null;
  discNumber?: number | null;
  /** Seconds (media servers say; shares don't). */
  duration?: number | null;
  /** "FLAC 24/96", "DSF", "MP3". */
  format?: string | null;
  /** A picture to ask `network_art` for. */
  art?: string | null;
}

/** A track that is no file here (a streaming service's, or one on the network): the tag
 *  editor, the folder, the heart, the quality and rip checks and the blind test are not for it. */
export function isRemoteTrack(path: string | null | undefined): boolean {
  return !!path && (/^(qobuz|tidal):/.test(path) || isNetworkPath(path));
}

/** A network track in the shape the track table shows (`n`: its place in the folder, for a
 *  share's file, which has no track number). */
export function netToLib(e: NetEntry, n: number): LibTrack {
  const fmt = e.format ?? "";
  const res = /(\d+)\/(\d+(?:\.\d+)?)/.exec(fmt);
  const bits = res ? Number(res[1]) : 0;
  const khz = res ? Number(res[2]) : 0;
  return {
    path: e.id, title: e.title, artist: e.artist ?? null, albumArtist: e.albumArtist ?? null, album: e.album ?? null, genre: e.genre ?? null,
    year: e.year ? String(e.year) : null, trackNumber: e.trackNumber ?? n + 1, discNumber: e.discNumber ?? null, duration: e.duration ?? 0,
    sampleRate: 0, bits: null, channels: 2, format: fmt, lossless: !/^(MP3|AAC|M4A|OGG|OPUS|VORBIS|WMA)\b/i.test(fmt), hasCover: !!e.art,
    size: 0, mtime: 0, albumId: "", hiRes: bits > 16 || khz > 48 || /^(DSF|DFF|DSD|ISO)\b/i.test(fmt), tagsEditable: false,
  };
}

export const inTauri = typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;

export const isWindows = typeof navigator !== "undefined" && navigator.userAgent.includes("Windows");
/** iPhone / iPad (an iPad asks for desktop sites and says "Macintosh", but has a touch screen). */
export const isIOS =
  typeof navigator !== "undefined" &&
  (/iPhone|iPad|iPod/.test(navigator.userAgent) ||
    (navigator.userAgent.includes("Mac") && navigator.maxTouchPoints > 1) ||
    // layout work in a desktop browser: append ?ios to the URL
    (!("__TAURI_INTERNALS__" in window) && new URLSearchParams(location.search).has("ios")));
export const isAndroid =
  typeof navigator !== "undefined" &&
  (/Android/.test(navigator.userAgent) || (!("__TAURI_INTERNALS__" in window) && new URLSearchParams(location.search).has("android")));
/** Linux desktops (or, for layout work in a browser elsewhere, ?linux). */
export const isLinux =
  typeof navigator !== "undefined" &&
  ((navigator.userAgent.includes("Linux") && !navigator.userAgent.includes("Android")) ||
    (!("__TAURI_INTERNALS__" in window) && new URLSearchParams(location.search).has("linux")));
export const isMac = typeof navigator !== "undefined" && navigator.userAgent.includes("Mac") && !isIOS && !isAndroid && !isLinux;
/** Below maximum iOS may scale the samples. The engine reports the volume only where it can
 *  (the speaker, Bluetooth…): on a wired DAC iOS hands it to the DAC or locks it at full scale,
 *  and there it is null. Full from 0.999, as the engine counts it for DoP. */
/** Whether the path is bit-perfect and the source loses bits on the way in, as it stands now.
 *  A 32-bit file's significant bits are known only once some of it is decoded, which can be a
 *  moment after the start: the status says where it stands (once it speaks of this track). */
export function signalNow(now: NowPlaying, status: Status): { bitPerfect: boolean; sourceTruncated: boolean } {
  const live = status.active && status.nowRev === now.rev;
  return {
    bitPerfect: (live ? status.bitPerfect : null) ?? now.signal.bitPerfect,
    sourceTruncated: (live ? status.sourceTruncated : null) ?? now.signal.sourceTruncated ?? false,
  };
}
export function systemVolumeAtUnity({ systemVolume }: Pick<Status, "systemVolume">): boolean {
  return systemVolume === null || systemVolume >= 0.999;
}
/** The system mixer that shared mode goes through. */
/** What a cut source loses: a float one is rounded to `sourceKeptBits` bits (with how far below
 *  full scale the difference lies, ~6 dB a bit), an integer one shorn down to them. */
export function truncation(signal: Signal): string {
  const bits = signal.sourceBits ?? 32;
  const to = signal.sourceKeptBits ?? 24;
  return signal.sourceFloat ? t("step.roundFloat", { bits, to, db: roundingFloorDb(signal.sourceBits, to) }) : t("step.truncate", { bits, to });
}

/** How far below full scale a float source's rounding to `to` bits lies, floored so the claim
 *  holds: at most half the last bit, 2^-to (−6.02 dB a bit; 32 bits: −192.66 dB). A 64-bit float
 *  is rounded twice, to the engine's f32 samples (2^-25 at most below 1) and then to `to` bits:
 *  24 bits are then −140.97 dB, not −144.49. */
export function roundingFloorDb(sourceBits: number | null | undefined, to: number): number {
  const error = 2 ** -to + ((sourceBits ?? 32) > 32 ? 2 ** -25 : 0);
  return Math.floor(-20 * Math.log10(error));
}

export function osMixer(): string {
  return t(isWindows ? "mixer.windows" : isIOS ? "mixer.ios" : isAndroid ? "mixer.android" : "mixer.mac");
}

function call<T>(cmd: string, args?: Record<string, unknown>): Promise<T> {
  return inTauri ? invoke<T>(cmd, args) : mock<T>(cmd, args);
}

/** Hears `event` of the core's from now on; answers with what stops it. (In a browser: the
 *  stand-in's, see mock.ts.) */
export async function listenTo<T>(event: string, run: (payload: T) => void): Promise<() => void> {
  if (!inTauri) return mockListen(event, run as (payload: unknown) => void);
  const { listen } = await import("@tauri-apps/api/event");
  return listen<T>(event, ({ payload }) => run(payload));
}

/** What the quality check concludes about a file (see the engine's quality.rs). */
export type QualityVerdict = "genuine" | "upsampled" | "fromLossy" | "padded" | "lossy" | "dsd" | "inconclusive";

export interface QualityReport {
  verdict: { kind: QualityVerdict; bits?: number };
  sampleRate: number;
  bits: number | null;
  effectiveBits: number | null;
  /** Where the music ends (Hz); null: it fills the file's whole range. */
  cutoffHz: number | null;
  /** It ends at a wall rather than fading out. */
  wall: boolean;
  /** Average spectrum in dB, evenly from 0 Hz to half the sample rate. */
  spectrum: number[];
  peakDb: number;
  clipped: number;
  analysedSecs: number;
}

export const api = {
  /** Write tags (path → what to change); returns the files that failed and why. */
  editTags: (edits: [string, TagEdit][]) => call<{ path: string; error: string }[]>("edit_tags", { edits }),
  remoteStatus: () => call<RemoteStatus>("remote_status"),
  remoteEnable: (enabled: boolean) => call<RemoteStatus>("remote_enable", { enabled }),
  remoteNewAddress: () => call<RemoteStatus>("remote_new_address"),
  /** `search`: also look for network players (asks macOS for local network access once). */
  listDevices: (search = false) => call<Device[]>("list_devices", { search }),
  /** The network player's own volume (0…100), or null. */
  outputVolume: (uid: string) => call<OutputVolume | null>("output_volume", { uid }),
  setOutputVolume: (uid: string, volume: number) => call<void>("set_output_volume", { uid, volume }),
  /** The outputs (settings keys) held at full volume while something plays on them, all of them (Mac). */
  setFixedVolumeOutputs: (keys: string[]) => call<void>("set_fixed_volume_outputs", { keys }),
  systemLocales: () => call<string[]>("system_locales"),
  setMenuLabels: (labels: Record<string, string>) => call<void>("set_menu_labels", { labels }),
  updateCheck: () => call<{ enabled: boolean; current: string; update: { version: string; notes: string | null; date: string | null } | null }>("update_check"),
  updateInstall: () => call<void>("update_install"),
  updateProgress: () => call<[number, number]>("update_progress"),
  expandPaths: (paths: string[]) => call<{ path: string; title: string | null; artist: string | null }[]>("expand_paths", { paths }),
  playFile: (path: string, deviceUid: string, exclusive: boolean, startAt = 0, dop = false, index: number | null = null, paused = false) =>
    call<NowPlaying>("play_file", { path, deviceUid, exclusive, startAt, dop, index, paused }),
  setQueue: (paths: string[], index: number | null, rev: number) => call<void>("set_queue", { paths, index, rev }),
  /** How the shuffle and repeat keys stand: the backend goes by them when a track ends. */
  setPlayModes: (shuffle: boolean, repeat: Repeat) => call<void>("set_play_modes", { shuffle, repeat }),
  nowPlaying: () => call<NowPlaying | null>("now_playing"),
  /** The track's own lyrics, else (with `online`) LRCLIB's; null when there are none. */
  lyrics: (now: Pick<NowPlaying, "path" | "title" | "artist" | "album" | "duration">, online: boolean) =>
    call<Lyrics | null>("lyrics", { path: now.path, title: now.title, artist: now.artist, album: now.album, duration: now.duration, online }),
  importFiles: (paths: string[]) => call<string[]>("import_files", { paths }),
  /** The processing of output `deviceUid`; what plays restarts with it only if it plays there. */
  setDsp: (deviceUid: string, s: DspSettings) => call<DspResult>("set_dsp", { ...s, deviceUid }),
  /** Fade over a few ms at pause, seek, stop and a change of track (applies at once). */
  setFades: (on: boolean) => call<void>("set_fades", { on }),
  /** Crossfades between tracks of different albums, `secs` long; 0 = off. */
  setCrossfade: (secs: number) => call<void>("set_crossfade", { secs }),
  /** The sleep timer: the music pauses `minutes` from now, or when the track that plays ends;
   *  neither turns it off. It runs in the core and shows in the status (`sleep`). */
  setSleepTimer: (minutes: number | null, endOfTrack = false) => call<void>("set_sleep_timer", { minutes, endOfTrack }),
  /** The outputs (settings keys) in Bit-perfect mode, all of them: no processing, no EQ, no
   *  crossfade or fades there, whatever is kept for them. What plays restarts in place if its
   *  output came in or left: its new signal path, else null. `restart` false: what plays isn't
   *  restarted for it (the caller is about to restart it). */
  setBitPerfectOutputs: (keys: string[], restart = true) => call<Signal | null>("set_bit_perfect_outputs", { keys, restart }),
  /** Every setting to the file `path` (the save dialog's): the core's stores and the page's own
   *  `ui` (see uiBackup.ts). The name it was saved under. */
  /** Whether Settings → Backup is offered here (not on Windows: the native app has its own). */
  settingsBackupAvailable: () => call<boolean>("settings_backup_available"),
  settingsBackupSave: (path: string, ui: unknown) => call<string>("settings_backup_save", { path, ui }),
  /** The file `path` read as a settings backup: the version of the app that saved it, or null
   *  when it is not one (another file, a newer format, a part the core couldn't read). */
  settingsBackupOpen: (path: string) => call<{ app: string } | null>("settings_backup_open", { path }),
  /** Put the backup in `path` in place of the current settings at the next start, and start the
   *  app again (it doesn't come back, but with an error). */
  settingsBackupRestore: (path: string) => call<void>("settings_backup_restore", { path }),
  eqState: () => call<EqState>("eq_state"),
  /** Take over the EQ of an earlier version, once (later calls do nothing): its one preset goes to
   *  output `deviceUid`, the one picked when it was set up, and every other output starts without. */
  eqAdopt: (deviceUid: string) => call<EqChanged>("eq_adopt", { deviceUid }),
  /** Edit preset `id`; an unknown or null id makes a new one, which plays on output `deviceUid` only. */
  eqSave: (id: string | null, preset: EqPreset, persist: boolean, deviceUid: string | null) => call<EqChanged>("eq_save", { id, preset, persist, deviceUid }),
  eqDelete: (id: string) => call<EqChanged>("eq_delete", { id }),
  eqSetBypass: (bypass: boolean) => call<EqChanged>("eq_set_bypass", { bypass }),
  /** What output `deviceUid` plays: off, or a preset (which then starts playing there). */
  eqBindDevice: (deviceUid: string, binding: DeviceEq) => call<EqChanged>("eq_bind_device", { deviceUid, binding }),
  // New presets: the first plays on output `deviceUid` and only there (null: only added).
  eqImportFile: (path: string, deviceUid: string | null) => call<EqChanged & { ids: string[] }>("eq_import_file", { path, deviceUid }),
  eqImportText: (text: string, name: string, deviceUid: string | null) => call<EqChanged & { ids: string[] }>("eq_import_text", { text, name, deviceUid }),
  /** Built-in headphone profiles (AutoEQ): name and whose measurement. */
  eqHeadphones: () => call<{ name: string; source: string }[]>("eq_headphones"),
  eqAddHeadphone: (name: string, deviceUid: string | null) => call<EqChanged & { ids: string[] }>("eq_add_headphone", { name, deviceUid }),
  /** AutoEQ's whole catalog, downloaded from our site once a month (`refresh`: now). */
  eqCatalog: (refresh: boolean) => call<{ name: string; source: string; rig: string | null }[]>("eq_catalog", { refresh }),
  /** The headphone model a Bluetooth output named `name` is, when there are correction profiles for
   *  it, as the profiles write it ("AirPods Pro", "WH-1000XM4"): to offer them, typed into the
   *  headphone picker's search. Null for other transports and when unsure. Never goes online. */
  eqSuggest: (name: string, transport: string) => call<string | null>("eq_suggest", { name, transport }),
  /** Catalog entry `index` as eqCatalog listed it; name and source check it's still that one. */
  eqAddCatalog: (index: number, name: string, source: string, deviceUid: string | null) => call<EqChanged & { ids: string[] }>("eq_add_catalog", { index, name, source, deviceUid }),
  eqExport: (ids: string[], format: EqFormat, path: string | null) => call<string>("eq_export", { ids, format, path }),
  eqExportText: (ids: string[], format: EqFormat) => call<string>("eq_export_text", { ids, format }),
  channelTest: (deviceUid: string) => call<Signal>("channel_test", { deviceUid }),
  status: () => call<Status>("status"),
  libraryStatus: () => call<LibraryStatus>("library_status"),
  libraryAlbums: () => call<Album[]>("library_albums"),
  libraryTracks: () => call<LibTrack[]>("library_tracks"),
  libraryAddFolder: (path: string) => call<LibraryStatus>("library_add_folder", { path }),
  libraryRemoveFolder: (path: string) => call<LibraryStatus>("library_remove_folder", { path }),
  /** Android: add a folder chosen in the system's picker. Null: nothing was chosen. */
  libraryPickFolder: () => call<LibraryStatus | null>("library_pick_folder"),
  /** Android: give the app `path` in the system's folder picker (opened there), so its CUE
   *  sheets can be read. null: the picker was closed. */
  libraryAllowFolder: (path: string) => call<LibraryStatus | null>("library_allow_folder", { path }),
  librarySkipFolder: (path: string) => call<LibraryStatus>("library_skip_folder", { path }),
  libraryUnskipFolder: (path: string) => call<LibraryStatus>("library_unskip_folder", { path }),
  /** Folders with library tracks right inside `path`; null: the library's own folders. */
  librarySubfolders: (path: string | null) => call<LibrarySubfolder[]>("library_subfolders", { path }),
  libraryRescan: () => call<LibraryStatus>("library_rescan"),
  qualityCached: (paths: string[]) => call<(QualityReport | null)[]>("quality_cached", { paths }),
  qualityCheck: (path: string) => call<QualityReport>("quality_check", { path }),
  /** Error reports kept on this device from earlier runs (null: none). The app never sends them. */
  crashReport: () => call<string | null>("crash_report"),
  crashDismiss: () => call<void>("crash_dismiss"),
  loudnessStatus: () => call<LoudnessStatus>("loudness_status"),
  /** An earlier check of this album (its tracks' paths, in disc order), if its files are as they were. */
  ripCached: (paths: string[]) => call<RipResult | null>("rip_cached", { paths }),
  /** [done, total] tracks read by the check that runs now. */
  ripProgress: () => call<[number, number] | null>("rip_progress"),
  /** Check an album against the CUETools Database: one request, carrying the disc's track lengths. */
  ripCheck: (paths: string[]) => call<RipResult>("rip_check", { paths }),
  /** Prepare a blind test and start playing A (takes a while: both sides are decoded). */
  abxStart: (kind: "files" | "processing" | "filters", a: string, b: string | null, deviceUid: string, exclusive: boolean, trials: number) =>
    call<{ prepared: AbxPrepared; trials: number }>("abx_start", { kind, a, b, deviceUid, exclusive, trials }),
  abxListen: (which: AbxWhich) => call<void>("abx_listen", { which }),
  abxSetTrials: (trials: number) => call<number>("abx_set_trials", { trials }),
  /** "X is A" (or B). The result comes with the last answer. */
  abxAnswer: (isA: boolean) => call<{ done: number; total: number; result: AbxResult | null }>("abx_answer", { isA }),
  abxAgain: () => call<void>("abx_again"),
  abxStop: () => call<void>("abx_stop"),
  /** The dynamics measured so far, unless nothing changed since `rev`. */
  dynamics: (rev: number | null) => call<DynamicsUpdate>("dynamics", { rev }),
  marks: () => call<Marks>("marks"),
  /** Each answers with the marks' new `rev`. */
  markFavorite: (path: string, on: boolean) => call<number>("mark_favorite", { path, on }),
  markRating: (path: string, rating: number) => call<number>("mark_rating", { path, rating }),
  markAlbum: (id: string, on: boolean) => call<number>("mark_album", { id, on }),
  /** Measure every library track not measured yet, in the background (false: stop). */
  loudnessAnalyze: (start: boolean) => call<void>("loudness_analyze", { start }),
  /** Write what was measured into the files' tags (ReplayGain), in the background (false: stop). */
  loudnessWriteTags: (start: boolean) => call<void>("loudness_write_tags", { start }),
  meter: () => call<[number, number]>("meter"),
  playlists: () => call<PlaylistSummary[]>("playlists_list"),
  playlist: (id: string) => call<PlaylistDetail>("playlist_get", { id }),
  playlistCreate: (name: string, entries: PlaylistEntry[], smart: SmartRules | null = null) => call<PlaylistSummary>("playlist_create", { name, entries, smart }),
  playlistUpdate: (id: string, name: string | null, entries: PlaylistEntry[] | null, smart: SmartRules | null = null) =>
    call<PlaylistSummary>("playlist_update", { id, name, entries, smart }),
  /** Adds what the playlist doesn't hold yet (a track is in a playlist once). */
  playlistAdd: (id: string, entries: PlaylistEntry[]) => call<PlaylistSummary>("playlist_add", { id, entries }),
  /** Ids of the playlists that hold this file or stream (not smart ones). */
  playlistsWith: (uri: string) => call<string[]>("playlists_with", { uri }),
  playlistRemoveUri: (id: string, uri: string) => call<PlaylistSummary>("playlist_remove_uri", { id, uri }),
  playlistDelete: (id: string) => call<void>("playlist_delete", { id }),
  playlistImportFile: (path: string) => call<Imported[]>("playlist_import_file", { path }),
  playlistImportText: (text: string, name: string) => call<Imported[]>("playlist_import_text", { text, name }),
  playlistExport: (id: string, path: string | null, format: string | null = null) => call<string>("playlist_export", { id, path, format }),
  streamingStatus: () => call<StreamingStatus>("streaming_status"),
  streamingSetQuality: (quality: StreamQuality) => call<void>("streaming_set_quality", { quality }),
  streamingLogin: (service: Service) => call<Account[]>("streaming_login", { service }),
  streamingLogout: (service: Service) => call<void>("streaming_logout", { service }),
  streamingSearch: (service: Service, query: string) => call<{ albums: SAlbum[]; tracks: STrack[] }>("streaming_search", { service, query }),
  streamingAlbum: (service: Service, id: string) => call<{ album: SAlbum; tracks: STrack[] }>("streaming_album", { service, id }),
  streamingFavorites: (service: Service) => call<SAlbum[]>("streaming_favorites", { service }),
  streamingPlaylists: (service: Service) => call<SPlaylist[]>("streaming_playlists", { service }),
  streamingPlaylist: (service: Service, id: string) => call<{ playlist: SPlaylist; tracks: STrack[] }>("streaming_playlist", { service, id }),
  streamingImportPlaylist: (service: Service, id: string) => call<Imported>("streaming_import_playlist", { service, id }),
  streamingFindMissing: (playlistId: string, service: Service) => call<number>("streaming_find_missing", { playlistId, service }),
  /** Servers known now, without looking: saved ones and those found lately. */
  networkServers: () => call<NetServer[]>("network_servers"),
  /** Look for media servers and shared folders on the network (about three seconds). */
  networkDiscover: () => call<NetServer[]>("network_discover"),
  /** A folder's entries (no `folder`: the server's top). */
  networkBrowse: (server: string, folder?: string) => call<NetEntry[]>("network_browse", { server, folder: folder ?? null }),
  /** Add (or change) an SMB server, checked before it is kept; an empty `user` is a guest. */
  networkAddSmb: (host: string, user: string, password: string, name?: string, share?: string) =>
    call<NetServer>("network_add_smb", { host, user, password, name: name || null, share: share || null }),
  /** Forget a saved server (and its password). */
  networkForget: (server: string) => call<void>("network_forget", { server }),
  /** A picture an entry named (its `art`), as a data: URL; null: there is none. */
  networkArt: (url: string) => call<string | null>("network_art", { url }),
  setPaused: (paused: boolean) => call<void>("set_paused", { paused }),
  seek: (seconds: number) => call<void>("seek", { seconds }),
  stop: () => call<void>("stop"),
};

export const AUDIO_EXTENSIONS = ["flac", "wav", "aif", "aiff", "m4a", "alac", "mp3", "ogg", "opus", "caf", "mka", "dsf", "dff", "ape", "wv", "tta", "iso", "dts"];

/** Archives the library lists the music of, and the queue takes it from (see `expandPaths`). */
export const ARCHIVE_EXTENSIONS = ["zip", "rar"];

export function isAudioPath(p: string): boolean {
  const ext = p.split(".").pop()?.toLowerCase() ?? "";
  return AUDIO_EXTENSIONS.includes(ext);
}

export function khz(hz: number): string {
  return num(hz / 1000);
}

export function clock(secs: number): string {
  const s = Math.max(0, Math.floor(secs));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
}

export { filePath, isNetworkPath, isNetworkUid };

export function fileName(p: string): string {
  // (A backslash parts folders in a Windows path only: see paths.ts.)
  return folderName(filePath(p)).replace(/\.[^.]+$/, "");
}

/** File name without a leading track number ("01 So What" → "So What"). */
export function trackName(p: string): string {
  const name = fileName(p);
  return name.replace(/^\d{1,3}(?:[\s._-]+|$)/, "") || name;
}

/** URL of an album's artwork (served by the backend's cover:// protocol). `small`: a copy at
 *  most 512 px a side, for tiles (a full cover can be 4000 px). */
export function coverUrl(albumId: string, small = false): string {
  if (!inTauri) return mockCover(albumId);
  const path = small ? `${albumId}/small` : albumId;
  // Tauri serves custom schemes as scheme://localhost on Apple platforms and Linux,
  // http://scheme.localhost on Windows and Android.
  return isWindows || isAndroid ? `http://cover.localhost/${path}` : `cover://localhost/${path}`;
}

/** "DSD64", "DSD256" from a 1-bit rate (Hz). */
export function dsdName(rate: number): string {
  const base = rate % 44100 === 0 ? 44100 : 48000;
  return `DSD${Math.round(rate / base)}`;
}

/** "24/96", "16/44,1" — the shorthand audiophiles read formats in. DSD (1 bit): "DSD64". */
export function resolution(bits: number | null, rate: number): string {
  if (bits === 1) return dsdName(rate);
  return `${bits ?? "?"}/${khz(rate)}`;
}

export function longDuration(secs: number): string {
  const m = Math.round(secs / 60);
  return m >= 60 ? t("dur.hm", { h: num(Math.floor(m / 60)), m: num(m % 60) }) : t("dur.m", { m: num(m) });
}

/** The library's name for music without an artist tag (set by the engine). */
export const UNKNOWN_ARTIST = "Unknown artist";

/** An artist name as shown: the untagged placeholder in the UI language. */
export function artistLabel(name: string): string {
  return name === UNKNOWN_ARTIST ? t("lib.unknownArtist") : name;
}

/** Built-in outputs the phone backends name themselves (the rest carry the OS's own names). */
const DEVICE_KEYS: Record<string, string> = {
  Speaker: "dev.speaker",
  Headphones: "dev.headphones",
  Dock: "dev.dock",
  "Audio output": "dev.output",
};

/** Tag changes for one file: a field left out stays as it is, "" removes it. */
export interface TagEdit {
  title?: string;
  artist?: string;
  album?: string;
  albumArtist?: string;
  genre?: string;
  year?: string;
  trackNumber?: string;
  discNumber?: string;
}

/** The phone remote (Settings): on or off, and where a phone finds it. */
export interface RemoteStatus {
  enabled: boolean;
  url: string | null;
  /** The address as a QR code (SVG markup). */
  qr: string | null;
  error: string | null;
}

/** A command from the phone remote, carried out by the window like its own buttons. */
export type RemoteCommand =
  | { kind: "toggle" | "next" | "prev" | "pause" | "resume" | "stop" }
  | { kind: "shuffle"; on?: boolean }
  | { kind: "repeat"; mode?: "off" | "all" | "one" }
  | { kind: "seek"; secs: number }
  | { kind: "jump"; index: number }
  | { kind: "play" | "enqueue"; paths: string[]; index: number };

/** A device name as shown. */
export function deviceLabel(name: string): string {
  const key = DEVICE_KEYS[name.trim()];
  return key ? t(key) : name;
}

/** Transports whose names are the same in every language; the others are translated. */
const TRANSPORT_NAMES: Record<string, string> = {
  Usb: "USB",
  Bluetooth: "Bluetooth",
  Hdmi: "HDMI",
  DisplayPort: "DisplayPort",
  Thunderbolt: "Thunderbolt",
  AirPlay: "AirPlay",
};
const TRANSPORT_KEYS = new Set(["BuiltIn", "Aggregate", "Virtual", "Network"]);

/** "USB", "Built-in" … for a device's transport. */
export function transportLabel(transport: string): string {
  return TRANSPORT_NAMES[transport] ?? (TRANSPORT_KEYS.has(transport) ? t(`transport.${transport}`) : transport);
}

/** A channel layout ("Stereo", "5.1", "10 ch" from the engine) in the UI language. */
export function layoutName(layout: string): string {
  if (layout === "Stereo") return t("layout.stereo");
  if (layout === "Mono") return t("layout.mono");
  const n = /^(\d+) ch$/.exec(layout);
  return n ? tn("layout.channels", +n[1]) : layout;
}

/** Why DoP isn't used, in the UI language. */
export function dsdNoteText(n: DsdNote): string {
  if (n.kind === "rate") return t("dsd.rate", { device: deviceLabel(n.device), rate: num(n.khz), dsd: n.dsd });
  if (n.kind === "channels") return t("dsd.channels", { n: num(n.channels) });
  return t(`dsd.${n.kind}`);
}

/** Why DSD output doesn't run, in the UI language. */
export function dsdOutNoteText(n: DsdOutNote): string {
  if (n.kind === "rate" || n.kind === "refused") return t(`dsdOutNote.${n.kind}`, { device: deviceLabel(n.device), rate: num(n.khz), dsd: n.dsd });
  return t(`dsdOutNote.${n.kind}`);
}

/**
 * Any error a command rejects with, in the UI language: an engine code is worded from the
 * error.* keys; plain text (from Tauri itself or a plugin) is shown as it is.
 */
export function errorText(e: unknown): string {
  if (e && typeof e === "object" && "code" in e && typeof (e as { code: unknown }).code === "string") {
    const err = e as EngineError;
    switch (err.code) {
      case "other":
        return err.message;
      case "rateRefused":
        return t("error.rateRefused", { rate: num(err.khz) });
      case "rateStuck":
        return t("error.rateStuck", { rate: num(err.khz), current: num(err.current) });
      case "resample":
      case "abxFilterRate":
        return t(`error.${err.code}`, { from: num(err.from, { useGrouping: false }), to: num(err.to, { useGrouping: false }) });
      case "dopRefused":
        return t("error.dopRefused", { device: deviceLabel(err.device), dsd: err.dsd, rate: num(err.khz) });
      case "otherFormat":
        return t("error.otherFormat", { device: deviceLabel(err.device), rate: num(err.khz) });
      case "noRates":
        return t("error.noRates", { device: deviceLabel(err.device) });
      case "openFailed":
        return t("error.openFailed", { device: deviceLabel(err.device), detail: err.detail });
      case "copyFailed":
        return t("error.copyFailed", { name: err.name, detail: err.detail });
      case "rendererUnreachable":
      case "rendererSilent":
        return t(`error.${err.code}`, { device: err.device });
      case "rendererRefused":
        return t("error.rendererRefused", { device: err.device, detail: err.detail });
      case "audioSetup":
      case "outputFailed":
      case "profileUnreadable":
      case "playlistUnreadable":
      case "writeFailed":
      case "irUnreadable":
      case "updateFailed":
      case "catalogUnavailable":
        return t(`error.${err.code}`, { detail: err.detail });
      case "irChannels":
        return t("error.irChannels", { channels: num(err.channels) });
      case "irTooLong":
        return t("error.irTooLong", { seconds: num(err.seconds) });
      case "signInNeeded":
      case "signInExpired":
      case "streamPreview":
      case "streamEncrypted":
      case "streamRestricted":
      case "streamChanged":
        return t(`error.${err.code}`, { service: err.service });
      case "serviceUnreachable":
        return t("error.serviceUnreachable", { service: err.service, detail: err.detail });
      case "networkLogin":
        return t("error.networkLogin", { server: err.server });
      case "networkUnreachable":
        return t("error.networkUnreachable", { server: err.server, detail: err.detail });
      default:
        return t(`error.${err.code}`);
    }
  }
  if (e instanceof Error) return e.message;
  return String(e);
}
