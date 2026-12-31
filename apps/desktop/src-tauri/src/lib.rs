//! Desktop app backend: a thin command layer over `hifi-engine`.
//!
//! The UI never touches audio directly; it calls these commands and polls `status`.
//! All playback state lives here, in Rust.

#[cfg(target_os = "android")]
mod android_media;
#[cfg(any(target_os = "ios", target_os = "macos"))]
mod apple_media;
#[cfg(windows)]
mod windows_media;
#[cfg(target_os = "linux")]
mod linux_media;
mod abx;
/// The computer doesn't go to sleep while music plays.
#[cfg(any(target_os = "linux", test))]
mod awake;
mod bookmarks;
mod crash;
mod crossfade;
mod device_key;
mod dsd_out;
mod eq;
mod folders;
mod headphone_hint;
/// Calls, other apps and changes of route on the iPhone.
#[cfg(target_os = "ios")]
mod ios_session;
mod library;
/// The logger's last lines, for the output log a tester sends (Android; tested everywhere).
#[cfg(any(target_os = "android", test))]
mod log_ring;
mod loudness;
mod lyrics;
mod marks;
/// What media keys and the system's player ask for, in turn.
#[cfg(not(target_os = "android"))]
mod media_keys;
mod network;
/// The door for a native UI (Jetpack Compose, SwiftUI, WinUI 3) in the build without Tauri.
#[cfg(native_shell)]
pub mod native;
#[cfg(target_os = "linux")]
mod pad;
mod playlists;
mod quality;
mod queue;
mod remote;
mod remote_api;
mod ripcheck;
mod secrets;
mod settings_backup;
mod sleep;
mod upsampling;
/// Qobuz and TIDAL: the real thing outside the App Store, a stand-in inside it.
#[cfg_attr(all(feature = "streaming", not(target_os = "ios")), path = "stream_on.rs")]
#[cfg_attr(not(all(feature = "streaming", not(target_os = "ios"))), path = "stream_off.rs")]
mod stream;
/// Updating from GitHub Releases: the real thing in website builds, nothing in App Store ones.
/// Without Tauri, Android and Windows have updaters of their own (the APK's; the native Windows
/// app's, crates/updater); the Mac's and the Tauri desktop's is Tauri's plugin.
#[cfg_attr(all(feature = "updater", not(target_os = "ios"), any(not(native_shell), target_os = "android", windows)), path = "update_on.rs")]
#[cfg_attr(not(all(feature = "updater", not(target_os = "ios"), any(not(native_shell), target_os = "android", windows))), path = "update_off.rs")]
mod update;
/// The system's player (lock screen, notification, Control Center, media keys) and the remote
/// controls that come from it, per OS. `cfg(system_media)` (set in build.rs) where there is one.
#[cfg(target_os = "android")]
use android_media as media;
#[cfg(any(target_os = "ios", target_os = "macos"))]
use apple_media as media;
#[cfg(windows)]
use windows_media as media;
#[cfg(target_os = "linux")]
use linux_media as media;

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, TryLockError};
use std::time::Duration;

use base64::Engine as _;
use hifi_engine::output::{self, PlayOptions, SignalPath};
use hifi_engine::player::{self as outputs, NativeAnswer, NativeTrust, Output, Player};
use hifi_engine::dsp::crossfeed::CrossfeedLevel;
use hifi_engine::dsp::fir::ImpulseResponse;
use hifi_engine::dsp::lossy::LossySettings;
use hifi_engine::dsp::loudness::{Basis, LevelMode, LevelSettings};
use hifi_engine::dsp::upsample;
use hifi_engine::dsp::{Convolution, DspSettings, Upsample};
use hifi_engine::dsd::{self, DsdMode};
use hifi_engine::{Track, UserError, boot_clock, open_file_at, testsignal};
use dsd_out::DsdOutNote;
use queue::{Queue, Repeat};
use sleep::{Sleep, SleepDto};
use serde::Serialize;
use tauri::State;

/// What is loaded right now, so processing changes can restart it in place.
struct Current {
    track: Arc<Track>,
    path: PathBuf,
    device_uid: String,
    /// The settings key of that device (see `device_key`): whose processing plays.
    key: String,
    exclusive: bool,
    /// How the user wants DSD carried to this device.
    wire: DsdWire,
    /// Why a DSD file plays as PCM although DoP (or native DSD) was asked for.
    dsd_note: Option<DsdNote>,
    /// Why PCM plays although DSD output was asked for (kept for a track that joins on).
    dsd_out_note: Option<DsdOutNote>,
}

/// How the listener wants DSD carried to a device: its DSD mode. DoP and Native are
/// exclusive; Native is only offered for a USB DAC on our own driver (Android), and a rate it
/// doesn't carry natively plays as PCM, never as DoP.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
enum DsdWire {
    #[default]
    Pcm,
    Dop,
    Native,
}

impl DsdWire {
    /// From the UI's switches (Native wins if both came set).
    fn of(dop: bool, native: bool) -> Self {
        if native {
            Self::Native
        } else if dop {
            Self::Dop
        } else {
            Self::Pcm
        }
    }

    /// DSD goes out as DSD (DoP or native) where the device carries it.
    fn dsd(self) -> bool {
        self != Self::Pcm
    }

    /// The device carries DSD at `rate` (1-bit Hz) the way this asks for.
    fn carries(self, device: &Output, rate: u32) -> bool {
        match self {
            Self::Pcm => false,
            Self::Dop => device.supports_dop(rate),
            Self::Native => device.carries_native(rate),
        }
    }
}

/// Why a DSD file plays as PCM although DoP was asked for. Sent as a code: the UI words it
/// in the user's language.
#[derive(Serialize, Clone, Debug)]
#[serde(tag = "kind", rename_all = "camelCase")]
enum DsdNote {
    /// DoP needs exclusive access to the device.
    Exclusive,
    /// Something system-wide blocks DoP (iOS: the volume is below maximum).
    Volume,
    /// The equalizer, convolution and crossfeed work on PCM.
    Dsp,
    /// Volume levelling works on PCM: DSD bits can't be turned down.
    Level,
    /// The device doesn't run at the PCM rate DoP needs (`khz`) for this DSD rate (`dsd`).
    Rate { device: String, khz: f64, dsd: String },
    /// The file has more channels (`channels`) than the device: DoP can't fold them down.
    Channels { channels: usize },
    /// Native DSD was asked for, and the DAC doesn't carry this DSD rate (`dsd`) natively.
    NativeRate { device: String, dsd: String },
    /// The DAC was opened for native DSD at `dsd` and didn't start. `remembered`: it set
    /// another rate, so this rate plays as PCM on this model from now on; otherwise it may
    /// work next time (a clock that didn't settle).
    NativeRefused { device: String, dsd: String, remembered: bool },
}

/// The queue stopped at a track it couldn't play: which one, and the engine's reason.
#[derive(Serialize, Clone, Debug)]
struct AdvanceError {
    name: String,
    error: UserError,
}

#[derive(Default)]
struct AppState {
    player: Mutex<Option<Player>>,
    current: Mutex<Option<Current>>,
    /// Each output's processing, by settings key (see `device_key`), as the UI last sent it;
    /// an output with none plays with [`default_dsp`]. The EQ in them comes from `eq`, per
    /// output. Kept in memory only: the UI saves the settings and sends them at start-up.
    dsp: Mutex<std::collections::HashMap<String, DspSettings>>,
    eq: Mutex<eq::EqStore>,
    /// The outputs (settings keys) the listener put in Bit-perfect mode: they play with no
    /// processing and no EQ, whatever is kept for them (kept as it is, for when the mode is
    /// off again), and Android's own outputs at the track's own rate (see `PlayOptions`).
    /// Kept in memory only: the UI saves the choice and sends it at start-up.
    bit_perfect: Mutex<std::collections::HashSet<String>>,
    /// The last impulse response loaded (path, response), so settings changes don't reload it.
    ir: Mutex<Option<(String, Arc<ImpulseResponse>)>>,
    queue: Mutex<Queue>,
    /// What plays now, as last sent to the UI (the queue thread changes it on its own).
    now: Mutex<Option<NowPlayingDto>>,
    /// Bumped whenever `now` changes, so the UI knows to fetch it.
    now_rev: AtomicU64,
    /// The `now_rev` the system's media controls (lock screen, notification) were last given a
    /// track under. `now_rev` also moves when the same track starts anew (Play after an output
    /// error or a long pause) or the signal path changes, with nothing new for them: the queue
    /// thread keeps their position and play state current under this one.
    media_rev: AtomicU64,
    /// One start at a time: a click in the UI and the queue's own advance can't race.
    play_lock: Mutex<()>,
    /// Which numbered starts may still begin (a UI that numbers them: the Windows app).
    play_gens: PlayGenerations,
    /// The user turned off the short fades at pause, seek and stop (on unless they did).
    fades_off: AtomicBool,
    /// How long tracks of different albums cross into each other, in seconds; 0 = they don't
    /// (see `crossfade`).
    crossfade_secs: AtomicU32,
    /// Why the queue stopped at a track it couldn't play.
    advance_error: Mutex<Option<AdvanceError>>,
    /// The last status sent to the UI, answered again while a track is starting.
    last_status: Mutex<Option<StatusDto>>,
    /// Tracks opened ahead to follow the current one without a break (see `follow_queue`).
    lined_up: Mutex<Vec<LinedUp>>,
    /// The queue entry (index, path) that failed to open ahead: not tried again every tick.
    line_up_failed: Mutex<Option<(usize, String)>>,
    /// The last automatic step down of the upsampling filter (see `step_down`), until
    /// the UI sends settings of its own for the output that plays.
    filter_step: Mutex<Option<upsampling::FilterStep>>,
    filter_step_seq: AtomicU64,
    /// The last automatic step down of the DSD output (see `step_down`), likewise.
    dsd_step: Mutex<Option<dsd_out::DsdStep>>,
    dsd_step_seq: AtomicU64,
    /// Where a player whose output was given back during a long pause (see [`PAUSE_RELEASE`])
    /// is to start again, when a seek there couldn't be done in place: Play starts it there.
    /// Cleared whenever a player starts. Locked on its own, never while taking another lock.
    resume_at: Mutex<Option<f64>>,
    /// The output is being given back after a long pause, with the player's lock held: a DAC going
    /// back to another rate takes its time. No track is starting then (see `status`).
    releasing: AtomicBool,
    /// How many times the sleep timer has ended the music (changes under `play_lock`): what was
    /// asked to play before it and is only getting there now stays paused.
    slept: AtomicU64,
    /// The `now_rev` of the track the timer last paused by the clock: should that track end all
    /// the same (its last samples were on their way out), the next one doesn't start.
    slept_in: AtomicU64,
    /// The last word from the system's controls (media keys, the lock screen, headphones): a track
    /// asked for before a Pause, and still opening then, is loaded paused.
    word: LastWord,
}

/// Play or Pause, whichever was pressed last, and how many presses there were.
#[derive(Default)]
struct LastWord(AtomicU64);

impl LastWord {
    fn said(&self, play: bool) {
        let mut was = self.now();
        while let Err(now) = self.0.compare_exchange_weak(was, (((was >> 1) + 1) << 1) | u64::from(!play), Ordering::AcqRel, Ordering::Acquire) {
            was = now;
        }
    }

    /// Where it stands, for [`Self::paused_since`].
    fn now(&self) -> u64 {
        self.0.load(Ordering::Acquire)
    }

    /// Something was pressed since `then`, and the last of it was Pause.
    fn paused_since(&self, then: u64) -> bool {
        let now = self.now();
        now != then && now & 1 == 1
    }
}

/// Play (`Some(true)`), Pause (`Some(false)`) or the one key for both was pressed: what it means
/// goes down as the last word. None: the one key while a track is starting, which its turn tells.
/// Never waits.
fn key_pressed(state: &AppState, play: Option<bool>) -> Option<bool> {
    let means = play.or_else(|| player_now(state).map(|p| p.as_ref().is_none_or(|p| p.is_paused() || p.is_finished() || p.output_error().is_some())));
    if let Some(play) = means {
        state.word.said(play);
    }
    means
}

/// A queue entry opened ahead of time, to join on after the current track (gapless).
struct LinedUp {
    index: usize,
    path: String,
    track: Arc<Track>,
    dsd_note: Option<DsdNote>,
    /// The DSD mode it was opened for: a change of mode makes it stale.
    wire: DsdWire,
    /// Played on its own, it would be encoded to DSD (DSD output on, and not a DSD file the
    /// DAC doesn't carry natively).
    encode: bool,
    /// The player can't join it on (another rate or kind): it starts anew when the current
    /// track ends — already decoded, at least.
    refused: bool,
    /// Its output was in Bit-perfect mode when it was opened: its gain is set for that mode.
    bit_perfect: bool,
}

/// What the window shows of the player, short of the position and the levels. The window asks
/// for the state often only while music plays; when this changes by itself (the next track,
/// the end of the queue, a device gone, waiting for a stream), the queue thread tells it at
/// once with a `player` event, so a window at rest needn't keep asking.
#[derive(PartialEq, Eq, Default)]
struct Pulse {
    now_rev: u64,
    queue_index: Option<usize>,
    active: bool,
    paused: bool,
    finished: bool,
    buffering: bool,
    error: bool,
    advance_error: bool,
    crossfading: bool,
    /// The software volume's cut in thousandths of a dB (see `StatusDto::volume_db`): the
    /// volume keys move it while the window is at rest too.
    volume_mdb: Option<i64>,
    filter_step_seq: u64,
    dsd_step_seq: u64,
    /// The sleep timer: over, the UI stops showing it.
    sleep: Option<Sleep>,
}

/// The [`Pulse`] now; None while a track is starting (the next tick sees how it went).
fn pulse(state: &AppState) -> Option<Pulse> {
    // (The other locks first, as `status` takes them: never one of them while holding the player.)
    let (queue_index, sleep) = {
        let q = state.queue.lock().unwrap();
        (q.index, q.sleep)
    };
    let advance_error = state.advance_error.lock().unwrap().is_some();
    let player = player_now(state)?;
    let p = player.as_ref();
    let pulse = Pulse {
        now_rev: state.now_rev.load(Ordering::Acquire),
        queue_index,
        active: p.is_some(),
        paused: p.is_some_and(|p| p.is_paused()),
        finished: p.is_some_and(|p| p.is_finished()),
        buffering: p.is_some_and(|p| p.is_buffering()),
        error: p.is_some_and(|p| p.source_error().is_some() || p.output_error().is_some()),
        advance_error,
        crossfading: p.is_some_and(|p| p.crossfading()),
        volume_mdb: p.and_then(|p| p.volume_db()).map(|db| (db * 1000.0).round() as i64),
        filter_step_seq: state.filter_step_seq.load(Ordering::Acquire),
        dsd_step_seq: state.dsd_step_seq.load(Ordering::Acquire),
        sleep,
    };
    Some(pulse)
}

/// The player, unless a track is starting right now. Starting holds this lock for as long as
/// the device takes to switch rates (up to seconds); the UI's polling must not wait for that.
fn player_now(state: &AppState) -> Option<MutexGuard<'_, Option<Player>>> {
    match state.player.try_lock() {
        Ok(g) => Some(g),
        Err(TryLockError::WouldBlock) => None,
        Err(TryLockError::Poisoned(p)) => Some(p.into_inner()),
    }
}

const CROSSFEED_LEVELS: [(&str, CrossfeedLevel); 3] = [
    ("light", CrossfeedLevel::JAN_MEIER),
    ("medium", CrossfeedLevel::CHU_MOY),
    ("strong", CrossfeedLevel::DEFAULT),
];

fn crossfeed_key(level: CrossfeedLevel) -> String {
    CROSSFEED_LEVELS.iter().find(|(_, l)| *l == level).map_or("custom", |(k, _)| k).to_string()
}

/// Errors cross to the UI as codes (`{ code, ...params }`), worded there in the user's language.
type CmdResult<T> = Result<T, UserError>;

/// The app, for code that runs outside a command (system media controls).
static APP: std::sync::OnceLock<tauri::AppHandle> = std::sync::OnceLock::new();

/// Hand a system media command to the UI, which handles it the same way as its own buttons.
pub(crate) fn remote_command(app: &tauri::AppHandle, kind: &str) {
    remote_command_with(app, serde_json::json!({ "kind": kind }));
}

/// The same for a command with more to it than its kind (`remote::checked` has them all).
pub(crate) fn remote_command_with(app: &tauri::AppHandle, command: serde_json::Value) {
    use tauri::Emitter;
    let _ = app.emit("remote", command);
}

fn err(e: impl Into<anyhow::Error>) -> UserError {
    UserError::of(&e.into())
}

// ---------------------------------------------------------------------------------------------
// DTOs sent to the UI
// ---------------------------------------------------------------------------------------------

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DeviceDto {
    uid: String,
    /// What the output's processing settings are remembered under (see `device_key`).
    key: String,
    name: String,
    transport: String,
    channels: u32,
    rates: Vec<f64>,
    nominal_rate: f64,
    is_default: bool,
    /// The connection itself can carry untouched PCM (false for Bluetooth/AirPlay).
    bit_perfect_capable: bool,
    /// Highest DSD rate (64, 128, 256, 512) the device's clock and formats could carry as DoP.
    max_dop: Option<u32>,
    /// Native DSD through our own USB driver (Android): how sure we are, and the highest rate.
    native_dsd: Option<NativeDsdDto>,
    /// A network player (UPnP/DLNA): no exclusive mode or DoP to set, maybe a volume.
    network: bool,
    /// A network player's maker and model ("WiiM Pro"), to tell it apart.
    model: Option<String>,
    /// A network player's protocol ("UPnP", "Chromecast"): a device may speak both.
    protocol: Option<String>,
}

impl From<&Output> for DeviceDto {
    fn from(d: &Output) -> Self {
        let transport = d.transport();
        Self {
            uid: d.uid().to_string(),
            key: device_key::of(d),
            name: d.name().trim().to_string(),
            transport: format!("{transport:?}"),
            channels: d.output_channels(),
            rates: hifi_engine::rate::candidate_rates(&d.rates()),
            nominal_rate: d.nominal_rate(),
            is_default: d.is_default(),
            bit_perfect_capable: transport.can_be_bit_perfect(),
            max_dop: (transport.can_be_bit_perfect() && !d.is_network())
                .then(|| [8u32, 4, 2, 1].into_iter().find(|m| d.supports_dop(dsd::DSD64 * m)).map(|m| 64 * m))
                .flatten(),
            native_dsd: d.native_dsd().map(|(trust, rates)| NativeDsdDto { confirmed: trust == NativeTrust::Confirmed, rates }),
            network: d.is_network(),
            model: match d {
                Output::Network(t) => Some(t.model()).filter(|m| !m.is_empty()),
                Output::Device(_) => None,
            },
            protocol: match d {
                Output::Network(t) => Some(t.protocol().to_string()),
                Output::Device(_) => None,
            },
        }
    }
}

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
struct SignalDto {
    source_rate: u32,
    /// As stored (32 for a float file too).
    source_bits: Option<u32>,
    /// PCM with more significant bits than the engine's 24 carry: the lowest are cut. A 32-bit
    /// float file, or 24-bit audio padded out to 32, is not (see `Track::significant_bits`).
    /// Can settle after the start: the status has it as it is now.
    source_truncated: bool,
    /// A float file: when cut, rounded to a finer grid than hearing (see `source_kept_bits`).
    source_float: bool,
    /// What a cut source is cut to: the fewest bits a step on the way holds.
    source_kept_bits: Option<u32>,
    device_rate: f64,
    dac_bits: Option<u32>,
    dac_float: bool,
    integer_mode: bool,
    exclusive: bool,
    transport: String,
    resampled: bool,
    eq: Option<String>,
    eq_linear: bool,
    convolution: Option<String>,
    crossfeed: Option<String>,
    /// Source is MP3/AAC/Vorbis/Opus.
    source_lossy: bool,
    /// What the source is where its file's type doesn't say it ("DTS-CD": DTS in a FLAC or
    /// WAV). None = what the file's type says.
    source_format: Option<&'static str>,
    /// Anti-clipping gain applied to this lossy track (dB, negative), if any.
    headroom_db: Option<f64>,
    /// Headroom measured on the whole track (false = safe default while a stream downloads).
    headroom_measured: bool,
    /// Encoder low-pass the highs are restored from (Hz), if restoration runs.
    restore_from_hz: Option<f64>,
    /// The gain this track plays at (volume levelling or peak headroom), dB.
    level_db: Option<f64>,
    /// What it is based on: "track", "album", "peak" (headroom only) or "unknown" (not
    /// measured yet: plays as it is).
    level_basis: Option<Basis>,
    /// The gain was held back to keep the track's peak under full scale.
    level_limited: bool,
    /// DSD source: its 1-bit rate (Hz).
    dsd_rate: Option<u32>,
    /// DSD goes out as DoP (false with `dsd_rate` set = converted to PCM).
    dop: bool,
    /// Why DoP was asked for but this DSD file plays as PCM.
    dsd_note: Option<DsdNote>,
    /// The source's channels: "Stereo", "Mono", "5.1", "10 ch"…
    layout: String,
    /// A multichannel source folded down to the device's speakers.
    downmix: Option<DownmixDto>,
    /// The long upsampling filter that runs ("linear", "minimum", "apodizing"); None = the
    /// standard resampler, or no upsampling.
    upsample_filter: Option<String>,
    /// Its length in taps (None for apodizing).
    upsample_taps: Option<u32>,
    /// PCM encoded to DSD and sent as DoP: the rate that runs (64, 128, 256), which may be
    /// lower than the one asked for (the device's limit). None = it doesn't run.
    dsd_out: Option<u32>,
    /// The modulator's order (5, 7) with `dsd_out`.
    dsd_out_order: Option<u32>,
    /// Why DSD output was asked for and doesn't run (None when it runs, and for a DSD file
    /// sent as DoP, which ignores it).
    dsd_out_note: Option<DsdOutNote>,
    /// The DSD goes out natively (not as DoP), as this.
    native: Option<NativeWireDto>,
    /// Native DSD is the DSD mode asked for on this device: `dsd_note` says why it isn't used
    /// (not why DoP isn't).
    dsd_native: bool,
    bit_perfect: bool,
    /// Android: the track plays at its own rate through Android's own output (never called
    /// bit-perfect): "confirmed" when Android reported the output runs at that rate,
    /// "unconfirmed" when kept without that (the "Always" mode). None elsewhere.
    native_rate: Option<&'static str>,
}

/// What native DSD a device offers. Only DACs it is offered on have one: "should work" when not
/// `confirmed`.
#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
struct NativeDsdDto {
    /// Our own test or the listener's check confirmed it on this DAC: bit-perfect.
    confirmed: bool,
    /// The DSD rates it carries natively, in Hz (1-bit samples per second).
    rates: Vec<u32>,
}

/// A DSD wire sent natively: the physical stream.
#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
struct NativeWireDto {
    /// "DSD_U32_BE"
    layout: String,
    /// The wire's frame rate, Hz, and the bits of each frame's word.
    frame_rate: u32,
    bits: u32,
    confirmed: bool,
}

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
struct DownmixDto {
    to: String,
    gain_db: f64,
}

impl From<&SignalPath> for SignalDto {
    fn from(p: &SignalPath) -> Self {
        let (upsample_filter, upsample_taps) = upsampling::names(p.upsample_filter);
        let (dsd_out, dsd_out_order) = dsd_out::names(p.dsd_out);
        Self {
            source_rate: p.source_rate,
            source_bits: p.source_bits,
            source_truncated: p.source_truncated,
            source_float: p.source_float,
            source_kept_bits: p.source_kept_bits,
            device_rate: p.device_rate,
            dac_bits: p.physical.map(|f| f.bits),
            dac_float: p.physical.is_some_and(|f| f.float),
            integer_mode: p.integer_mode,
            exclusive: p.exclusive,
            transport: format!("{:?}", p.transport),
            resampled: p.resampled,
            eq: p.eq.clone(),
            eq_linear: p.eq_linear,
            convolution: p.convolution.clone(),
            crossfeed: p.crossfeed.map(crossfeed_key),
            source_lossy: p.source_lossy,
            source_format: p.source_format,
            headroom_db: p.lossy.filter(|l| l.gain < 1.0).map(|l| l.gain_db()),
            headroom_measured: p.lossy.is_none_or(|l| l.gain_measured),
            restore_from_hz: p.lossy.and_then(|l| l.restore_from_hz),
            level_db: p.level.map(|l| l.gain_db()),
            level_basis: p.level.map(|l| l.basis),
            level_limited: p.level.is_some_and(|l| l.limited),
            dsd_rate: p.dsd.map(|d| d.rate),
            dop: p.dsd.is_some_and(|d| d.dop),
            dsd_note: None,
            layout: p.layout.clone(),
            downmix: p.downmix.as_ref().map(|d| DownmixDto { to: d.to.clone(), gain_db: d.gain_db }),
            upsample_filter,
            upsample_taps,
            dsd_out,
            dsd_out_order,
            dsd_out_note: None,
            native: p.native.map(|n| NativeWireDto {
                layout: n.layout.name(),
                frame_rate: n.layout.frame_rate(n.dsd),
                bits: 8 * n.layout.subslot_bytes() as u32,
                confirmed: n.confirmed,
            }),
            dsd_native: false,
            bit_perfect: p.bit_perfect,
            native_rate: p.native_rate.map(|n| if n.confirmed { "confirmed" } else { "unconfirmed" }),
        }
    }
}

#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
struct NowPlayingDto {
    path: String,
    title: String,
    artist: Option<String>,
    album: Option<String>,
    year: Option<String>,
    /// `data:` URL, ready for an <img src>.
    cover: Option<String>,
    channels: usize,
    duration: f64,
    device_name: String,
    /// The uid of that output (two may share a name).
    device_uid: String,
    signal: SignalDto,
    /// The `now_rev` this track started as.
    rev: u64,
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct StatusDto {
    active: bool,
    position: f64,
    duration: f64,
    paused: bool,
    finished: bool,
    /// Peak level after processing (dBFS); None on the bit-perfect path.
    peak_db: Option<f64>,
    underruns: u64,
    /// Waiting for audio not yet decoded/downloaded.
    buffering: bool,
    /// Seconds decoded so far (== duration once the whole track is in RAM).
    buffered: f64,
    /// Decoding stopped early (corrupt file, dropped connection), or the output hit a problem
    /// (device gone; iOS: volume below maximum during DoP).
    error: Option<UserError>,
    /// Queue position of the playing track (moves on by itself at the end of a track).
    queue_index: Option<usize>,
    /// Changes whenever a different track starts; then fetch `now_playing`.
    now_rev: u64,
    /// The queue stopped at a track it could not play.
    advance_error: Option<AdvanceError>,
    /// System volume 0…1 where the OS may scale our samples with it (iOS); else None.
    system_volume: Option<f32>,
    /// iOS: the volume slider on a wired output, where `system_volume` is None (the DAC takes
    /// the volume, or iOS locks it); for a reminder to keep it at maximum. Else None.
    wired_volume: Option<f32>,
    /// The processing's share of one core (0 until measured); None on the direct path.
    load: Option<f32>,
    /// The upsampling filter was stepped down because the processor couldn't keep up.
    filter_step: Option<upsampling::FilterStep>,
    /// The DSD output was stepped down (or off) because the processor couldn't keep up.
    dsd_step: Option<dsd_out::DsdStep>,
    /// A crossfade is under way: the end of the track before still sounds under this one.
    crossfading: bool,
    /// The player's software volume is below 100 % (Android, a USB DAC with no volume of its
    /// own): the samples are scaled by this many dB (below 0; −144 = silence), so nothing is
    /// bit-perfect, whatever `signal.bit_perfect` says of the rest of the path. None at 100 %
    /// and wherever there is no such volume.
    volume_db: Option<f64>,
    /// The gain the track heard now plays at (volume levelling, peak headroom), when one
    /// applies. A track nobody measured before is measured as it loads, so this can settle a
    /// moment after the start: the readout shows this rather than the signal path's copy.
    /// The player's software volume is not part of it.
    level: Option<LevelDto>,
    /// `signal.bit_perfect` and `signal.source_truncated` as they are now: what a 32-bit file's
    /// samples carry is known only once some are decoded, which can be a moment after the
    /// start (see `Track::significant_bits`). None when nothing plays, or the track heard isn't
    /// `now_playing`'s yet; then the signal's own count.
    bit_perfect: Option<bool>,
    source_truncated: Option<bool>,
    /// The sleep timer, while one is set (see `set_sleep_timer`).
    sleep: Option<SleepDto>,
}

/// A track's gain as the readout shows it (see `SignalDto`'s `level_*`).
#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct LevelDto {
    db: f64,
    basis: Basis,
    limited: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct IrDto {
    name: String,
    channels: usize,
    rate: u32,
    seconds: f64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DspResult {
    /// New signal path if something was playing and got restarted with the new settings.
    signal: Option<SignalDto>,
    convolution: Option<IrDto>,
}

// ---------------------------------------------------------------------------------------------
// Commands
// ---------------------------------------------------------------------------------------------

fn find_device(uid: &str) -> CmdResult<Output> {
    outputs::find(uid).map_err(err)?.ok_or(UserError::DeviceNotFound)
}

/// Output `uid` for Play, which starts a track anew there (see [`set_playing`]). iPhone: the
/// route may have changed while the app slept through a long pause (AirPods back in their case),
/// with no one to notice, or as it played (see `follow_route`). iOS has one route at a time and
/// chooses it itself, so Play goes to the one there is now, as in any player. With how DSD goes
/// to it (see [`wire_on`]).
fn find_device_to_play_on(uid: &str, wire: DsdWire) -> CmdResult<(Output, DsdWire)> {
    let device = match find_device(uid) {
        #[cfg(target_os = "ios")]
        Err(UserError::DeviceNotFound) => outputs::outputs().map_err(err)?.into_iter().next().ok_or(UserError::DeviceNotFound)?,
        found => found?,
    };
    let wire = wire_on(device.uid(), uid, wire);
    Ok((device, wire))
}

/// How DSD goes to output `uid`, taking over from output `was`, where it went as `wire`. The DSD
/// mode is the listener's choice for one DAC: another one that knows nothing of DoP would play
/// it as loud noise. There it is PCM, until the UI says what was chosen for that one.
fn wire_on(uid: &str, was: &str, wire: DsdWire) -> DsdWire {
    if uid == was { wire } else { DsdWire::Pcm }
}

/// The DAC report of a USB DAC our own driver opened (Android), for the listener to copy and
/// send us: None where there is none. `mode`: the DSD mode chosen for it ("PCM", "DoP",
/// "Native").
#[tauri::command]
fn dac_report(app: tauri::AppHandle, device_uid: String, mode: Option<String>) -> CmdResult<Option<String>> {
    let device = find_device(&device_uid)?;
    let version = format!("{} {}", app.package_info().name, app.package_info().version);
    Ok(device.dac_report(&version, mode.as_deref()))
}

/// The DSD mode the UI chose for output `device_uid` changed while what plays didn't need to
/// start again (a PCM track): the queue's next DSD track goes out the new way. Nothing restarts.
#[tauri::command]
fn set_dsd_wire(state: State<'_, AppState>, device_uid: String, dop: bool, native: bool) {
    let _one = state.play_lock.lock().unwrap();
    if !state.current.lock().unwrap().as_ref().is_some_and(|c| c.device_uid == device_uid) {
        return;
    }
    // What was lined up was opened for the old way (a DSD file decoded to PCM, say): the
    // player lets go of it first, so it can't start in the old way from here on. One it has
    // already taken in (rendered, not heard yet) plays as it is: its entry stays, so that it
    // is shown as what plays when it is heard; the rest go.
    let committed = state.player.lock().unwrap().as_ref().and_then(|p| {
        p.clear_next();
        p.upcoming()
    });
    took_over(&state);
    state.lined_up.lock().unwrap().retain(|e| committed.as_ref().is_some_and(|c| Arc::ptr_eq(c, &e.track)));
    if let Some(cur) = state.current.lock().unwrap().as_mut().filter(|c| c.device_uid == device_uid) {
        cur.wire = DsdWire::of(dop, native);
    }
}

/// While the listening check `token` runs on `device_uid` (`cap`: percent), a stream on that
/// DAC starts with its own volume no higher than that; None ends it (that check's only).
#[tauri::command]
fn set_listening_cap(device_uid: String, cap: Option<u32>, token: u64) -> CmdResult<bool> {
    // Lifting it needs no device: the DAC may be unplugged already.
    if cap.is_none() {
        return Ok(Output::lift_listening_cap(&device_uid, token));
    }
    Ok(find_device(&device_uid)?.set_listening_cap(cap, token))
}

/// The listener's answer to the one-time listening check of native DSD on a DAC: "clean",
/// "noise", "oneSide" or "silent". False when the device has no native stream to answer for.
#[tauri::command]
fn set_native_heard(state: State<'_, AppState>, device_uid: String, answer: String) -> CmdResult<bool> {
    let answer = match answer.as_str() {
        "clean" => NativeAnswer::Clean,
        "noise" => NativeAnswer::Noise,
        "oneSide" => NativeAnswer::OneSide,
        "silent" => NativeAnswer::Silent,
        _ => return Ok(false),
    };
    let saved = find_device(&device_uid)?.set_native_heard(answer);
    if saved && answer == NativeAnswer::Clean {
        confirm_playing_native(&state, &device_uid);
    }
    Ok(saved)
}

/// The listener confirmed native DSD on `device_uid`: what plays there natively is shown as
/// confirmed (and bit-perfect, where it is) at once, not only from the next stream on. Tracks
/// that join on after it inherit that (see `SignalPath::for_next`).
fn confirm_playing_native(state: &AppState, device_uid: &str) {
    let _one = state.play_lock.lock().unwrap();
    if !state.current.lock().unwrap().as_ref().is_some_and(|c| c.device_uid == device_uid) {
        return;
    }
    let mut player = state.player.lock().unwrap();
    let Some(p) = player.as_mut() else { return };
    if !p.path.confirm_native() {
        return;
    }
    let mut signal = SignalDto::from(&p.path);
    drop(player);
    if let Some(now) = state.now.lock().unwrap().as_mut() {
        signal.dsd_note = now.signal.dsd_note.clone();
        signal.dsd_out_note = now.signal.dsd_out_note.clone();
        signal.dsd_native = now.signal.dsd_native;
        now.signal = signal;
    }
}

/// Where a Play that can't start leaves the track loaded, paused, with the reason (see [`start`]).
const PLACE_STAYS: bool = cfg!(not(target_os = "android"));

/// Stop whatever plays and start `track` on `device`. The old player is dropped *first*, so
/// its hog mode is released and the device restored before we claim it again.
///
/// `dsd_out_note`: why the DSD output asked for doesn't run (see [`dsp_for`]), for the signal
/// path. A device that was opened for DSD output and failed to start (for any reason) gets
/// one more try with PCM, and the signal path says why.
///
/// `resuming`: Play on what is loaded, not another track. Should it not start, a player whose
/// output was given back in a long pause stays (another app may have the DAC by now; iPhone: a
/// call has the audio): it still has the place, and Play can be pressed again.
fn start(state: &AppState, device: &Output, track: Arc<Track>, opts: PlayOptions, dsd_out_note: Option<DsdOutNote>, resuming: bool) -> CmdResult<SignalDto> {
    // (Whatever was to resume has been read by now: the new player has its own position.)
    let resume_at = state.resume_at.lock().unwrap().take();
    let mut slot = state.player.lock().unwrap();
    // (It holds nothing of the device any more. Android's driver still keeps books on it.)
    let waiting = slot.take_if(|p| resuming && PLACE_STAYS && p.output_released());
    if let Some(p) = slot.take() {
        // What sounds now ends in a short fade, not a click.
        p.fade_out();
    }
    match start_player(device, &track, &opts, dsd_out_note) {
        Ok((player, signal)) => {
            *slot = Some(player);
            Ok(signal)
        }
        Err(e) => {
            if waiting.is_some() {
                // (As it was: without a jump the player itself has the place, and a crossfade under
                // way there goes on at the next try.)
                *state.resume_at.lock().unwrap() = resume_at;
                *slot = waiting;
            }
            Err(e)
        }
    }
}

/// [`start`]'s own: a player for `track` on `device`, and its signal path.
fn start_player(device: &Output, track: &Arc<Track>, opts: &PlayOptions, dsd_out_note: Option<DsdOutNote>) -> CmdResult<(Player, SignalDto)> {
    let mut refused = None;
    let player = match (Player::start(device, track.clone(), opts).map_err(err), opts.dsp.dsd_out) {
        // Opened for DSD output and failed, whatever the reason (the device refused DoP, or
        // the format, or the rate, or didn't open at that rate at all): once more with PCM.
        // Should that fail too, its error is the one to show: it is about plain playback.
        (Err(_e), Some(asked)) if !track.is_dop() => {
            #[cfg(target_os = "android")]
            log::warn!("DSD output didn't start ({_e:?}): PCM instead");
            refused = Some(DsdOutNote::refused(device.name(), asked, opts.native_dsd));
            // The track's gain stays as it was set for the encoder (`set_level`): levelling
            // gives the same gain either way, and the peak headroom it adds (a dB or so, at
            // most what keeps the true peaks at full scale) applies only if this playback
            // processes at all; a bit-perfect one ignores the gain. At worst the track plays
            // that much quieter, never louder, and bit-perfect playback stays bit-perfect.
            let pcm = PlayOptions { dsp: DspSettings { dsd_out: None, ..opts.dsp.clone() }, ..opts.clone() };
            Player::start(device, track.clone(), &pcm).map_err(err)?
        }
        (r, _) => r?,
    };
    let mut signal = SignalDto::from(&player.path);
    signal.dsd_out_note = if signal.dsd_out.is_some() || track.is_dop() { None } else { refused.or(dsd_out_note) };
    Ok((player, signal))
}

/// [`start`], and for a DSD file the DAC turned down as native DSD, once more as PCM (never as
/// DoP: in Native a rate native can't carry plays as PCM), with no DSD output either: the note
/// says it plays as PCM. Returns what plays and the DSD note for it (`dsd_note` if it started
/// as asked).
#[allow(clippy::too_many_arguments)]
fn start_or_pcm(
    state: &AppState,
    device: &Output,
    file: &std::path::Path,
    track: Arc<Track>,
    opts: PlayOptions,
    dsd_out_note: Option<DsdOutNote>,
    dsd_note: Option<DsdNote>,
    resuming: bool,
) -> CmdResult<(Arc<Track>, SignalDto, Option<DsdNote>)> {
    match start(state, device, track.clone(), opts.clone(), dsd_out_note, resuming) {
        Err(UserError::NativeRefused { device: name, dsd, remembered }) if track.is_dop() => {
            #[cfg(target_os = "android")]
            log::warn!("{name} turned native {dsd} down: PCM instead");
            let dsp = DspSettings { dsd_out: None, ..opts.dsp.clone() };
            let pcm = open_for_at(file, DsdMode::Pcm, opts.start_at)?;
            // (Its gain for the PCM decode, under the settings it plays with.)
            set_level(&dsp, file, &pcm);
            let signal = start(state, device, pcm.clone(), PlayOptions { dsp, ..opts }, None, resuming)?;
            Ok((pcm, signal, Some(DsdNote::NativeRefused { device: name, dsd, remembered })))
        }
        // PCM encoded to native DSD that the DAC can't take now: the PCM plays as it is, and
        // the note says why the encoder didn't run.
        Err(UserError::NativeRefused { device: name, dsd, .. }) if opts.dsp.dsd_out.is_some() => {
            #[cfg(target_os = "android")]
            log::warn!("{name} turned native {dsd} down: PCM without the DSD encoder");
            let dsp = DspSettings { dsd_out: None, ..opts.dsp.clone() };
            let note = DsdOutNote::NativeRefused { device: name, dsd };
            let signal = start(state, device, track.clone(), PlayOptions { dsp, ..opts }, Some(note), resuming)?;
            Ok((track, signal, dsd_note))
        }
        r => Ok((track, r?, dsd_note)),
    }
}

/// How to carry a DSD file to this device. DoP only when the user switched it on for the
/// device, the device can take it, we have exclusive access, and no EQ/crossfeed has to run
/// (those need PCM). Native the same, through our own USB driver; the engine reads a DSD
/// track the same way for both (`DsdMode::Dop`), and `PlayOptions::native_dsd` sends it
/// natively. Returns the mode and, for a PCM fallback, the reason.
/// Whether `path` is DSD. A network track by its copy in the cache, as [`dsd_mode`] decides:
/// its address may not say (a media server's has no extension, a WavPack file is DSD only
/// inside).
fn is_dsd_track(path: &std::path::Path) -> bool {
    match path.to_str().filter(|p| network::is_uri(p)) {
        Some(uri) => network::cached_copy(uri).is_some_and(|copy| dsd::is_dsd_path(&copy)),
        None => dsd::is_dsd_path(path),
    }
}

fn dsd_mode(path: &std::path::Path, device: &Output, exclusive: bool, wire: DsdWire, dsp: &DspSettings) -> (DsdMode, Option<DsdNote>) {
    // A DSD file on the network plays from its copy in the cache (see network::prepare),
    // fetched now if it isn't there yet: a queue moving on to it gets here before opening it,
    // and opening would fetch it anyway.
    let copy = path.to_str().filter(|p| network::is_uri(p)).and_then(|p| {
        if wire.dsd() {
            // (Failing, it fails again with its reason when the track opens.)
            let _ = network::prepare(p);
        }
        network::cached_copy(p)
    });
    let path = copy.as_deref().unwrap_or(path);
    if !wire.dsd() || !dsd::is_dsd_path(path) {
        return (DsdMode::Pcm, None);
    }
    let (rate, channels) = match dsd::probe(path) {
        Ok(h) => (h.rate, h.channels),
        Err(_) => return (DsdMode::Pcm, None),
    };
    let note = if !exclusive {
        Some(DsdNote::Exclusive)
    } else if output::dop_blocker().is_some() {
        Some(DsdNote::Volume)
    } else if dsp.eq.is_some() || dsp.convolution.is_some() || dsp.crossfeed.is_some() {
        Some(DsdNote::Dsp)
    } else if dsp.level.mode != LevelMode::Off {
        Some(DsdNote::Level)
    } else if channels > 2 && (wire == DsdWire::Native || channels > device.output_channels() as usize) {
        // (A native stream is two channels: the DAC's raw-data alt carries no more.)
        Some(DsdNote::Channels { channels })
    } else if wire == DsdWire::Native && !device.carries_native(rate) {
        Some(DsdNote::NativeRate { device: device.name().trim().to_string(), dsd: dsd::dsd_name(rate) })
    } else if !wire.carries(device, rate) {
        Some(DsdNote::Rate {
            device: device.name().trim().to_string(),
            khz: rate as f64 / 16_000.0,
            dsd: dsd::dsd_name(rate),
        })
    } else {
        None
    };
    (if note.is_none() { DsdMode::Dop } else { DsdMode::Pcm }, note)
}

/// Open a library file — or a Qobuz/TIDAL track, whose "path" is its id (`qobuz:track:…`), or
/// a track on a media server or a share (`http://…`, `smb://…`).
fn open_for(path: &std::path::Path, mode: DsdMode) -> CmdResult<Arc<Track>> {
    open_for_at(path, mode, 0.0)
}

/// [`open_for`], decoding from `start_secs` on (a streaming service's track always starts at
/// its beginning).
fn open_for_at(path: &std::path::Path, mode: DsdMode, start_secs: f64) -> CmdResult<Arc<Track>> {
    match path.to_str() {
        Some(uri) if stream::is_uri(uri) => stream::open(uri).map_err(|e| UserError::of(&e)),
        Some(uri) if network::is_uri(uri) => network::open(uri, mode, start_secs).map_err(|e| UserError::of(&e)),
        _ => open_file_at(path, mode, start_secs).map_err(err),
    }
}

/// Not a file of this device: a streaming service's track, or one on the network.
pub(crate) fn is_remote_uri(path: &str) -> bool {
    stream::is_uri(path) || network::is_uri(path)
}

/// The OS's preferred UI languages, best first (BCP 47, e.g. "de-DE", "zh-Hant-TW"). The web
/// view's navigator.languages can't be trusted for this: WKWebView reports the languages the
/// app bundle declares rather than the user's own.
#[tauri::command]
fn system_locales() -> Vec<String> {
    // Android: the app's own configuration, which includes a language picked for this app in
    // Settings → Apps → BitSpring → Language (sys-locale reads only the system-wide one).
    #[cfg(target_os = "android")]
    {
        let own = android_media::locales();
        if !own.is_empty() {
            return own;
        }
    }
    sys_locale::get_locales().collect()
}

/// macOS menu bar in the UI's language: the UI sends its translations of the `menu.*` keys
/// (with the app name filled in) whenever the language changes. Elsewhere there is no menu bar.
#[tauri::command]
fn set_menu_labels(app: tauri::AppHandle, labels: std::collections::HashMap<String, String>) -> CmdResult<()> {
    #[cfg(all(target_os = "macos", not(native_shell)))]
    {
        let menu = mac_menu(&app, &labels).map_err(err)?;
        app.set_menu(menu).map_err(err)?;
    }
    #[cfg(any(not(target_os = "macos"), native_shell))]
    let _ = (app, labels);
    Ok(())
}

/// The standard app, Edit, View and Window menus (as Tauri's default one), with our labels.
#[cfg(all(target_os = "macos", not(native_shell)))]
fn mac_menu(app: &tauri::AppHandle, labels: &std::collections::HashMap<String, String>) -> tauri::Result<tauri::menu::Menu<tauri::Wry>> {
    use tauri::menu::{AboutMetadata, Menu, PredefinedMenuItem as P, Submenu};
    let l = |k: &str| labels.get(k).map(String::as_str);
    let name = app.package_info().name.clone();
    let about = AboutMetadata { name: Some(name.clone()), version: Some(app.package_info().version.to_string()), ..Default::default() };
    let app_menu = Submenu::with_items(
        app,
        &name,
        true,
        &[
            &P::about(app, l("menu.about"), Some(about))?,
            &P::separator(app)?,
            &P::services(app, l("menu.services"))?,
            &P::separator(app)?,
            &P::hide(app, l("menu.hide"))?,
            &P::hide_others(app, l("menu.hideOthers"))?,
            &P::show_all(app, l("menu.showAll"))?,
            &P::separator(app)?,
            &P::quit(app, l("menu.quit"))?,
        ],
    )?;
    let edit = Submenu::with_items(
        app,
        l("menu.edit").unwrap_or("Edit"),
        true,
        &[
            &P::undo(app, l("menu.undo"))?,
            &P::redo(app, l("menu.redo"))?,
            &P::separator(app)?,
            &P::cut(app, l("menu.cut"))?,
            &P::copy(app, l("menu.copy"))?,
            &P::paste(app, l("menu.paste"))?,
            &P::select_all(app, l("menu.selectAll"))?,
        ],
    )?;
    let view = Submenu::with_items(app, l("menu.view").unwrap_or("View"), true, &[&P::fullscreen(app, l("menu.fullscreen"))?])?;
    let window = Submenu::with_items(
        app,
        l("menu.window").unwrap_or("Window"),
        true,
        &[
            &P::minimize(app, l("menu.minimize"))?,
            &P::maximize(app, l("menu.zoom"))?,
            &P::separator(app)?,
            &P::close_window(app, l("menu.close"))?,
        ],
    )?;
    // macOS lists the open windows in it and adds its own window commands.
    window.set_as_windows_menu_for_nsapp()?;
    Menu::with_items(app, &[&app_menu, &edit, &view, &window])
}

const AUDIO_EXTENSIONS: [&str; 18] = ["flac", "wav", "aif", "aiff", "m4a", "alac", "mp3", "ogg", "opus", "caf", "mka", "dsf", "dff", "ape", "wv", "tta", "iso", "dts"];

/// Turn dropped files and folders into a flat, ordered list of audio files.
/// Folders are walked recursively and sorted by path, so an album lands in track order. A zip or
/// rar archive gives the music inside it, as a folder does.
#[tauri::command(async)]
fn expand_paths(paths: Vec<String>) -> Vec<ExpandedDto> {
    fn is_audio(p: &std::path::Path) -> bool {
        p.extension()
            .and_then(|e| e.to_str())
            .is_some_and(|e| AUDIO_EXTENSIONS.contains(&e.to_ascii_lowercase().as_str()))
            || hifi_engine::archive::is_archive(p)
    }
    fn walk(dir: &std::path::Path, out: &mut Vec<PathBuf>) {
        let Ok(entries) = std::fs::read_dir(dir) else { return };
        let mut entries: Vec<PathBuf> = entries.filter_map(|e| e.ok().map(|e| e.path())).collect();
        entries.sort();
        for p in entries {
            let hidden = p.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with('.'));
            if hidden {
                continue;
            }
            if p.is_dir() {
                walk(&p, out);
            } else if is_audio(&p) {
                out.push(p);
            }
        }
    }
    let mut out = Vec::new();
    for p in paths.iter().map(PathBuf::from) {
        if p.is_dir() {
            walk(&p, &mut out);
        } else if is_audio(&p) {
            out.push(p);
        }
    }
    // An album ripped to one file with a CUE sheet goes in as its tracks, an archive as its music,
    // each in its place among the others.
    hifi_engine::cue::expand(out)
        .into_iter()
        .map(|(path, meta)| {
            let meta = meta.unwrap_or_default();
            ExpandedDto { path, title: meta.title, artist: meta.artist }
        })
        .collect()
}

/// A file to queue, with the title and artist a CUE sheet gives it (the UI shows the file name
/// of anything else until it plays).
#[derive(Serialize)]
struct ExpandedDto {
    path: String,
    title: Option<String>,
    artist: Option<String>,
}

#[tauri::command(async)]
fn list_devices(search: Option<bool>) -> CmdResult<Vec<DeviceDto>> {
    // Someone is looking at the list (or a network player is the chosen output): look for
    // network players (again, at most every so often).
    if search.unwrap_or(false) {
        outputs::refresh();
    }
    Ok(outputs::outputs().map_err(err)?.iter().map(DeviceDto::from).collect())
}

#[derive(Serialize, Clone, Copy)]
#[serde(rename_all = "camelCase")]
pub(crate) struct VolumeDto {
    /// 0…100.
    pub(crate) level: u32,
    /// "device": the output's own volume. "software": the player's, for a USB DAC with none
    /// of its own (below 100 the samples are scaled). "fixed": shown, but it can't be moved
    /// (DSD as DoP to such a DAC plays at full level; Mac: the listener wants the device at
    /// full level, see `set_fixed_volume_outputs`).
    kind: &'static str,
}

/// An output's volume: a network player's; (Android) that of a USB DAC our USB driver plays
/// on: the DAC's own where it has one, else the player's software volume; or (Mac) a device's
/// own, where it has one we may set. None for other outputs. Local outputs are never listed
/// for this: the picker asks every second while it is open.
#[tauri::command(async)]
fn output_volume(uid: String) -> Option<VolumeDto> {
    if !hifi_engine::net::is_network_uid(&uid) {
        return outputs::output_volume(&uid).map(|v| VolumeDto {
            level: v.percent,
            kind: match v.kind {
                outputs::VolumeKind::Device => "device",
                outputs::VolumeKind::Software => "software",
                outputs::VolumeKind::Fixed => "fixed",
            },
        });
    }
    match outputs::find(&uid).ok()?? {
        Output::Network(t) if t.has_volume() => t.volume().ok().map(|level| VolumeDto { level, kind: "device" }),
        _ => None,
    }
}

#[tauri::command(async)]
fn set_output_volume(uid: String, volume: u32) {
    if !hifi_engine::net::is_network_uid(&uid) {
        outputs::set_output_volume(&uid, volume);
    } else if let Ok(Some(Output::Network(t))) = outputs::find(&uid) {
        let _ = t.set_volume(volume);
    }
}

/// The outputs the listener wants at full volume, by settings key (all of them: those not named
/// are let go, and stay where they are): a DAC with a volume control of its own. While
/// something plays on one, its volume is held at 100 %. Mac only so far, where the key is the
/// uid; elsewhere it is taken and does nothing.
#[tauri::command(async)]
fn set_fixed_volume_outputs(keys: Vec<String>) {
    outputs::set_fixed_volume_outputs(keys);
}

/// The processing of an output the UI has sent no settings for: what the UI starts every
/// output with. Nothing that changes the signal; the lossy headroom (lossy files only, which
/// are never bit-perfect) and the peak headroom (only while other processing runs) are on.
fn default_dsp() -> DspSettings {
    DspSettings {
        lossy: LossySettings { headroom: true, restore_highs: false },
        level: LevelSettings { mode: LevelMode::Off, headroom: true },
        ..Default::default()
    }
}

/// The processing asked for on `device`: its own settings plus its EQ. Its `dsd_out` is a
/// wish, not yet what can run: never hand this to the engine or to `set_level` as it is, go
/// through [`dsp_for`] (a playback) or [`dsp_offline`] (none).
fn wanted_dsp(state: &AppState, device: &Output) -> DspSettings {
    // (Everything off, the lossy headroom too: `default_dsp` is what an output starts with.)
    if in_bit_perfect_mode(state, &device_key::of(device)) {
        return DspSettings::default();
    }
    let mut dsp = state.dsp.lock().unwrap().get(&device_key::of(device)).cloned().unwrap_or_else(default_dsp);
    let eq = state.eq.lock().unwrap();
    dsp.eq = eq.effective(&device_key::of(device));
    dsp.eq_bypass = eq.bypass;
    dsp
}

/// The output with settings key `key` is in the listener's Bit-perfect mode: its processing and
/// EQ are passed by (see `AppState::bit_perfect`).
fn in_bit_perfect_mode(state: &AppState, key: &str) -> bool {
    state.bit_perfect.lock().unwrap().contains(key)
}

/// The processing for one playback on `device`, `exclusive` as asked and `wire` the device's
/// DSD mode, and why the DSD output asked for doesn't run, if it doesn't.
///
/// Invariant: every `DspSettings` that reaches the engine (`PlayOptions`) or `set_level` for
/// a playback comes from here, so its `dsd_out` is what can run on that device for that
/// playback (see `dsd_out::resolve`), not the user's wish. A wish left in would make
/// `set_level` see processing (`reshapes`) and give the track a peak headroom cut meant for
/// the encoder, which a playback that then can't encode would still apply wherever it
/// processes for another reason; and the signal path couldn't say why nothing was encoded.
/// (The engine itself falls back to PCM silently.) A DSD file sent as DoP ignores `dsd_out`
/// in the engine and gets no note (`start` drops it).
fn dsp_for(state: &AppState, device: &Output, exclusive: bool, wire: DsdWire) -> (DspSettings, Option<DsdOutNote>) {
    let mut dsp = wanted_dsp(state, device);
    let (out, note) = dsd_out::resolve(dsp.dsd_out, device, exclusive, wire.dsd(), wire == DsdWire::Native, &|hz| wire.carries(device, hz));
    dsp.dsd_out = out;
    (dsp, note)
}

/// The processing asked for on `device`, for work that plays nothing through it (an offline
/// render): no DSD output.
fn dsp_offline(state: &AppState, device: &Output) -> DspSettings {
    DspSettings { dsd_out: None, ..wanted_dsp(state, device) }
}

/// Set the gain `track` plays at with these settings (volume levelling, peak headroom): call
/// after opening it, before it starts or is lined up. It never waits: a track nothing is
/// known about is measured while it is decoded, and its gain follows (see `Loudness::level`).
fn set_level(dsp: &DspSettings, file: &std::path::Path, track: &Arc<Track>) {
    use tauri::Manager;
    let Some(app) = APP.get() else { return };
    let (levels, lib) = (app.state::<loudness::Loudness>(), app.state::<library::Library>());
    let shuffled = app.state::<AppState>().queue.lock().unwrap().shuffle;
    levels.level(&lib, &level_for(dsp, shuffled), &file.to_string_lossy(), track);
}

/// The settings a track's gain goes by. An album's one gain keeps its quiet tracks quiet next
/// to its loud ones — right when the album plays through, wrong in a shuffled queue, where a
/// track follows one from another album: there every track is levelled by itself.
fn level_for(dsp: &DspSettings, shuffled: bool) -> std::borrow::Cow<'_, DspSettings> {
    if shuffled && dsp.level.mode == LevelMode::Album {
        let mut by_track = dsp.clone();
        by_track.level.mode = LevelMode::Track;
        return std::borrow::Cow::Owned(by_track);
    }
    std::borrow::Cow::Borrowed(dsp)
}

/// Start `file` (already opened as `track`) and record it as what plays now. `taken`: the
/// [`audio_taken`] of when it was asked for, before its file was opened.
#[allow(clippy::too_many_arguments)]
fn begin(
    state: &AppState,
    taken: u64,
    device: &Output,
    file: PathBuf,
    track: Arc<Track>,
    exclusive: bool,
    start_at: f64,
    start_paused: bool,
    wire: DsdWire,
    dsd_note: Option<DsdNote>,
) -> CmdResult<NowPlayingDto> {
    let (mut dsp, mut dsd_out_note) = dsp_for(state, device, exclusive, wire);
    // A DSD file the DAC doesn't carry natively plays as PCM, as its note says: not encoded
    // back to DSD either.
    if matches!(dsd_note, Some(DsdNote::NativeRate { .. })) {
        dsp.dsd_out = None;
        dsd_out_note = None;
    }
    let bit_perfect_mode = in_bit_perfect_mode(state, &device_key::of(device));
    // During a call: loaded paused, and through Android, as our own driver would take a USB DAC
    // from the call by just opening it (iPhone: with no output at all, iOS gives none). Play, by
    // itself after the call, starts it anew on the output as asked for (`current` keeps that).
    let waits = !start_paused && !may_sound(device.uid(), taken);
    let aside = waits && exclusive && cfg!(target_os = "android");
    // (Nor does a track that is only to wait take the audio back from another app.)
    #[cfg(target_os = "ios")]
    let no_output = {
        if start_paused {
            ios_session::stays_paused();
        }
        waits || (start_paused && (hifi_engine::ios_out::audio_away() || hifi_engine::ios_out::other_audio_playing()))
    };
    #[cfg(not(target_os = "ios"))]
    let no_output = false;
    let track = if aside && track.is_dop() {
        let pcm = open_for_at(&file, DsdMode::Pcm, start_at)?;
        set_level(&dsp, &file, &pcm);
        pcm
    } else {
        track
    };
    if aside {
        dsp.dsd_out = None;
    }
    let opts = PlayOptions {
        exclusive: exclusive && !aside,
        dsp,
        start_at,
        start_paused: start_paused || waits,
        // (Bit-perfect mode changes no sample, a seek's included.)
        fades: !state.fades_off.load(Ordering::Relaxed) && !bit_perfect_mode,
        native_dsd: wire == DsdWire::Native && !aside,
        bit_perfect_mode,
        crossfade: None,
        no_output,
    };
    let (track, mut signal, dsd_note) = start_or_pcm(state, device, &file, track, opts, dsd_out_note, dsd_note, false)?;
    if aside && let Some(p) = state.player.lock().unwrap().as_mut() {
        p.let_go();
    }
    signal.dsd_note = dsd_note.clone();
    signal.dsd_native = wire == DsdWire::Native;
    let current = Current {
        track,
        path: file,
        device_uid: device.uid().to_string(),
        key: device_key::of(device),
        exclusive,
        wire,
        dsd_note,
        dsd_out_note: signal.dsd_out_note.clone(),
    };
    Ok(record_now(state, current, device.name().trim().to_string(), signal))
}

/// Whether music may start on output `uid` now. The phones: not during a call, unless a network
/// player plays it; it stays paused then, and starts after the call. `taken`: the [`audio_taken`]
/// of when the music was asked for. Call with no lock on the player held.
fn may_sound(uid: &str, taken: u64) -> bool {
    #[cfg(target_os = "android")]
    {
        let _ = taken;
        hifi_engine::net::is_network_uid(uid) || media::may_play()
    }
    #[cfg(target_os = "ios")]
    {
        hifi_engine::net::is_network_uid(uid) || ios_session::may_play(taken)
    }
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        let _ = (uid, taken);
        true
    }
}

/// iPhone: how many times a call or another app has taken the audio so far. A track asked for
/// before the last time doesn't take it back once its file is open: what the listener turned to
/// since goes first. 0 elsewhere.
fn audio_taken() -> u64 {
    #[cfg(target_os = "ios")]
    return hifi_engine::ios_out::times_taken();
    #[cfg(not(target_os = "ios"))]
    0
}

/// Make `current` what plays now: for the UI (a new `now_rev`) and the lock screen.
/// Call with `play_lock` held.
fn record_now(state: &AppState, current: Current, device_name: String, signal: SignalDto) -> NowPlayingDto {
    let (track, file) = (current.track.clone(), current.path.clone());
    let meta = track.meta.clone();
    let (channels, duration) = (track.channels, track.duration_secs());
    #[cfg(system_media)]
    let lock_screen = media::TrackInfo {
        title: meta.title.clone().unwrap_or_else(|| file.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default()),
        artist: meta.artist.clone(),
        album: meta.album.clone(),
        duration,
        cover: meta.cover.as_ref().map(|(_, b)| b.clone()),
        #[cfg(target_os = "android")]
        paused: state.player.lock().unwrap().as_ref().is_some_and(|p| p.is_paused()),
        #[cfg(target_os = "android")]
        network: hifi_engine::net::is_network_uid(&current.device_uid),
    };
    let path = file.to_string_lossy().into_owned();
    let file_stem = file.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    let device_uid = current.device_uid.clone();
    *state.current.lock().unwrap() = Some(current);
    let rev = state.now_rev.load(Ordering::Acquire) + 1;
    let now = NowPlayingDto {
        rev,
        title: meta.title.unwrap_or(file_stem),
        artist: meta.artist,
        album: meta.album,
        year: meta.year,
        cover: meta.cover.map(|(mime, bytes)| {
            format!("data:{mime};base64,{}", base64::engine::general_purpose::STANDARD.encode(bytes))
        }),
        channels,
        duration,
        device_name,
        device_uid,
        signal,
        path,
    };
    *state.now.lock().unwrap() = Some(now.clone());
    *state.advance_error.lock().unwrap() = None;
    // Under play_lock: nobody else bumps it between the load above and here.
    state.now_rev.store(rev, Ordering::Release);
    #[cfg(system_media)]
    if let Some(app) = APP.get() {
        state.media_rev.store(rev, Ordering::Release);
        let artless = lock_screen.cover.is_none();
        media::set_track(app, rev, lock_screen);
        if artless {
            add_album_cover(app, rev, now.path.clone());
        }
    }
    now
}

/// The system's player (notification, lock screen, Android's widgets) for a track without art
/// of its own, nor a cover.jpg beside it: the cover the library shows for its album added once
/// found, as the app's own player shows it (art inside another of the album's files, a
/// cover.jpg beside another of its discs). The track is given at once without it (on Android
/// that starts the service that keeps playback alive); the cover is looked up off `play_lock`,
/// as its small copy may have to be made first. One worker, on the newest track asked for: the
/// ones skipped past meanwhile are never looked up.
#[cfg(system_media)]
fn add_album_cover(app: &tauri::AppHandle, rev: u64, path: String) {
    use tauri::Manager;
    /// The track to look up next, and whether the worker runs.
    static WANTED: Mutex<(Option<(u64, String)>, bool)> = Mutex::new((None, false));
    let mut w = WANTED.lock().unwrap();
    w.0 = Some((rev, path));
    if std::mem::replace(&mut w.1, true) {
        return;
    }
    drop(w);
    let app = app.clone();
    let worker = move || loop {
        let Some((rev, path)) = ({
            let mut w = WANTED.lock().unwrap();
            let next = w.0.take();
            w.1 = next.is_some();
            next
        }) else {
            return;
        };
        let state = app.state::<AppState>();
        let current = || state.media_rev.load(Ordering::Acquire) == rev && state.now.lock().unwrap().is_some();
        if !current() {
            continue;
        }
        let Some(cover) = app.state::<library::Library>().album_cover_of(&app, &path) else { continue };
        // (As `record_now`: in turn with a start or a stop, so it can't land after one.)
        let _start = state.play_lock.lock().unwrap();
        if current() {
            media::set_cover(&app, rev, cover);
        }
    };
    if std::thread::Builder::new().name("album-cover".into()).spawn(worker).is_err() {
        WANTED.lock().unwrap().1 = false;
    }
}

/// The starts a UI numbers (`generation` on `play_file`, `stop`, `channel_test`,
/// `abx_start`: the Windows app numbers each thing it asks to play, in the order asked), and
/// whether one may still begin. Opening a file can take seconds (a disk spinning up, a share
/// that doesn't answer), and the start asked for next must neither wait for it nor be played
/// over by it once it has opened. A UI that numbers nothing (the web UI) is never told no.
#[derive(Default)]
struct PlayGenerations {
    /// The newest start that has arrived (still opening, maybe): those before it are overtaken.
    seen: AtomicU64,
    /// Something else took the player as start number `barrier` was the newest asked for (a
    /// stop, the channel check, a blind test): no start up to it begins any more.
    barrier: AtomicU64,
}

impl PlayGenerations {
    /// Start `g` arrived, before its file is opened.
    fn arrived(&self, g: u64) {
        self.seen.fetch_max(g, Ordering::AcqRel);
    }

    /// Something other than a track took the player at `g`.
    fn taken(&self, g: u64) {
        self.barrier.fetch_max(g, Ordering::AcqRel);
    }

    /// Start `g`, its file opened, may begin: nothing newer arrived meanwhile, and nothing took
    /// the player since it was asked for. Ask with `play_lock` held, and begin under it.
    fn may_begin(&self, g: u64) -> bool {
        g >= self.seen.load(Ordering::Acquire) && g > self.barrier.load(Ordering::Acquire)
    }
}

/// `generation`: the start's number, from a UI that numbers them ([`PlayGenerations`]). One
/// overtaken while its file opened doesn't begin: the answer is [`UserError::PlaySuperseded`].
/// `if_rev`: only if what is loaded is still what the UI saw as this `now_rev` (a track it loads
/// again by itself, paused): Play pressed while the file opened has started it already.
#[tauri::command]
#[allow(clippy::too_many_arguments)]
async fn play_file(
    state: State<'_, AppState>,
    path: String,
    device_uid: String,
    exclusive: bool,
    start_at: Option<f64>,
    dop: Option<bool>,
    index: Option<usize>,
    paused: Option<bool>,
    generation: Option<u64>,
    native: Option<bool>,
    if_rev: Option<u64>,
) -> CmdResult<NowPlayingDto> {
    if let Some(g) = generation {
        state.play_gens.arrived(g);
    }
    let taken = audio_taken();
    let (slept, word) = (state.slept.load(Ordering::Acquire), state.word.now());
    let device = find_device(&device_uid)?;
    let file = PathBuf::from(&path);
    // A file on the network that plays from a copy (DSD and the like): fetched first, so the
    // DSD mode below is worked out from the file itself.
    if network::needs_file(&path) {
        let p = path.clone();
        tauri::async_runtime::spawn_blocking(move || network::prepare(&p)).await.map_err(err)?.map_err(err)?;
    }
    let wire = DsdWire::of(dop.unwrap_or(false), native.unwrap_or(false));
    let (dsp, _) = dsp_for(&state, &device, exclusive, wire);
    let (mode, dsd_note) = dsd_mode(&file, &device, exclusive, wire, &dsp);
    // Only the headers are parsed here; the decoder keeps filling RAM in the background
    // while playback starts. Still off the UI/IPC threads: opening may touch a slow disk.
    let track = {
        let file = file.clone();
        // Resuming in the middle (another output): decode from there, not from the start.
        let at = start_at.unwrap_or(0.0);
        tauri::async_runtime::spawn_blocking(move || {
            let track = open_for_at(&file, mode, at)?;
            set_level(&dsp, &file, &track);
            Ok::<_, UserError>(track)
        })
        .await
        .map_err(err)??
    };
    let _one = state.play_lock.lock().unwrap();
    // Overtaken while it opened: what plays goes on, and the track opened is let go.
    // (Stopped meanwhile, nothing is loaded that could be loaded again.)
    let changed = if_rev.is_some_and(|rev| rev != state.now_rev.load(Ordering::Acquire) || state.current.lock().unwrap().is_none());
    if changed || generation.is_some_and(|g| !state.play_gens.may_begin(g)) {
        return Err(UserError::PlaySuperseded);
    }
    // The sleep timer's time came while it opened (a slow share), or Pause was pressed on the
    // lock screen or the keyboard: loaded, but not a sound.
    let paused = paused.unwrap_or(false) || state.slept.load(Ordering::Acquire) != slept || state.word.paused_since(word);
    let now = begin(&state, taken, &device, file, track, exclusive, start_at.unwrap_or(0.0), paused, wire, dsd_note)?;
    if let Some(i) = index {
        state.queue.lock().unwrap().index = Some(i);
    }
    Ok(now)
}

/// The UI's queue changed. `rev` is the `now_rev` the UI last saw: if a track has started
/// since (the queue moved on by itself), our index is newer than the UI's and stays.
#[tauri::command]
fn set_queue(state: State<'_, AppState>, paths: Vec<String>, index: Option<usize>, rev: u64) {
    let mut q = state.queue.lock().unwrap();
    q.paths = paths;
    if rev == state.now_rev.load(Ordering::Acquire) {
        q.index = index;
    }
    if q.index.is_some_and(|i| i >= q.paths.len()) {
        q.index = None;
    }
}

/// Shuffle and repeat, as the UI's keys stand. (Shuffling itself is the UI reordering the
/// queue; here it only changes how volume levelling treats albums.)
#[tauri::command]
fn set_play_modes(state: State<'_, AppState>, shuffle: bool, repeat: Repeat) {
    let mut q = state.queue.lock().unwrap();
    #[cfg(target_os = "linux")]
    let changed = (q.shuffle, q.repeat) != (shuffle, repeat);
    q.shuffle = shuffle;
    q.repeat = repeat;
    // (The other systems' players have no keys for them.)
    #[cfg(target_os = "linux")]
    if changed {
        drop(q);
        media::modes_changed();
    }
}

#[tauri::command]
fn now_playing(state: State<'_, AppState>) -> Option<NowPlayingDto> {
    state.now.lock().unwrap().clone()
}

/// Start queue entry `i` on the output the current track plays on (`paused`: only load it, for
/// Play to start). On failure the queue stops there, with the reason for the UI. `asked`: the
/// listener asked for it just now (Next on the lock screen), so it plays where Play would (see
/// [`find_device_to_play_on`]); the queue moving on by itself never turns to another output.
/// Call with `play_lock` held.
fn play_queue_at(state: &AppState, i: usize, paused: bool, asked: bool) {
    let taken = audio_taken();
    let Some((device_uid, exclusive, wire)) =
        state.current.lock().unwrap().as_ref().map(|c| (c.device_uid.clone(), c.exclusive, c.wire))
    else {
        return; // channel test, or stopped
    };
    let Some(path) = state.queue.lock().unwrap().paths.get(i).cloned() else { return };
    let file = PathBuf::from(&path);
    let ahead = take_lined_up(state, i, &path);
    let found = if asked { find_device_to_play_on(&device_uid, wire) } else { find_device(&device_uid).map(|device| (device, wire)) };
    let result = found.and_then(|(device, wire)| {
        let (dsp, _) = dsp_for(state, &device, exclusive, wire);
        let (mode, note) = dsd_mode(&file, &device, exclusive, wire, &dsp);
        // Opened ahead (and decoding already) — unless the settings changed how DSD goes out.
        let track = match ahead.filter(|t| t.is_dop() == (mode == DsdMode::Dop)) {
            // (Its level was set when it was lined up; again, in case more is known by now.)
            Some(t) => {
                set_level(&dsp, &file, &t);
                t
            }
            None => {
                let t = open_for(&file, mode)?;
                set_level(&dsp, &file, &t);
                t
            }
        };
        // (Opening can take a slow share a minute: the sleep timer's time may have come.)
        let paused = paused || sleep_is_due(state);
        begin(state, taken, &device, file.clone(), track, exclusive, 0.0, paused, wire, note)
    });
    state.queue.lock().unwrap().index = Some(i);
    if let Err(e) = result {
        drop(state.player.lock().unwrap().take());
        *state.current.lock().unwrap() = None;
        let name = file.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or(path);
        *state.advance_error.lock().unwrap() = Some(AdvanceError { name, error: e });
        state.now_rev.fetch_add(1, Ordering::AcqRel);
    }
}

/// At the end of a track, start the one that follows it in the queue (with repeat on, that
/// may be the first track, or the same one) on the same output. With the sleep timer at the end
/// of the track the next one is only loaded, paused: Play goes on from there. True when the last
/// track has played out and nothing follows (the player sits finished).
fn advance(state: &AppState) -> bool {
    let _one = state.play_lock.lock().unwrap();
    let Some(paused) = state.player.lock().unwrap().as_ref().filter(|p| p.is_finished()).map(|p| p.is_paused()) else {
        return false;
    };
    // (A channel check or a blind test has no `current`: its end isn't a track's.)
    let of_queue = state.current.lock().unwrap().is_some();
    let (next, ends) = {
        let mut q = state.queue.lock().unwrap();
        let ends = of_queue && q.sleep.take_if(|s| *s == Sleep::AfterTrack).is_some();
        (q.after(), ends)
    };
    if ends {
        log::info!("sleep timer: the track has ended, the music stays paused");
        fell_asleep(state);
    }
    // Paused by the timer as it ended?
    let asleep = paused && state.slept_in.load(Ordering::Acquire) == state.now_rev.load(Ordering::Acquire);
    match next {
        Some(i) => {
            play_queue_at(state, i, ends || asleep, false);
            false
        }
        None => true,
    }
}

/// The sleep timer has ended the music: nothing asked for before starts it again by itself, a
/// call's end or a track still opening. Call with `play_lock` held.
fn fell_asleep(state: &AppState) {
    // (First: a call that ended before this has asked for its music under the old count, one
    // that ends after it asks for nothing.)
    #[cfg(target_os = "android")]
    media::fell_asleep();
    #[cfg(target_os = "ios")]
    ios_session::stays_paused();
    state.slept.fetch_add(1, Ordering::AcqRel);
}

/// The listener presses Play: a timer whose minutes ran out while the app itself slept in a pause
/// (an iPhone stops it altogether, and wakes it for this) was for the listening before it. It
/// would pause the music a moment after it starts.
pub(crate) fn drop_overdue_sleep(state: &AppState) {
    state.queue.lock().unwrap().sleep.take_if(|s| s.due(boot_clock::now()));
}

/// A sleep timer by minutes is set, and they are over.
fn sleep_is_due(state: &AppState) -> bool {
    state.queue.lock().unwrap().sleep.is_some_and(|s| s.due(boot_clock::now()))
}

/// The sleep timer's time is up: pause what plays, and leave it paused (also after a call it
/// was paused for already, and what is still opening to play).
fn sleep_if_due(state: &AppState) {
    if !sleep_is_due(state) {
        return;
    }
    // In turn with a start: what is starting is loaded paused (`play_queue_at`), or paused once
    // it plays. It can take a slow share a minute to open: what plays until then is paused now.
    let _one = state.play_lock.try_lock().unwrap_or_else(|_| {
        let player = state.player.lock().unwrap();
        // (Taken off or set anew while a DAC started?)
        if sleep_is_due(state) && let Some(p) = player.as_ref().filter(|p| !p.is_finished()) {
            p.set_paused(true);
        }
        drop(player);
        state.play_lock.lock().unwrap()
    });
    let next = {
        let mut q = state.queue.lock().unwrap();
        // (Set anew while we waited?)
        if q.sleep.take_if(|s| s.due(boot_clock::now())).is_none() {
            return;
        }
        q.after()
    };
    log::info!("sleep timer: time is up, pausing");
    fell_asleep(state);
    state.slept_in.store(state.now_rev.load(Ordering::Acquire), Ordering::Release);
    let ended = {
        let player = state.player.lock().unwrap();
        let Some(p) = player.as_ref() else { return };
        if !p.is_finished() {
            p.set_paused(true);
        }
        p.is_finished()
    };
    // Between two tracks: the next one waits, instead of starting.
    if ended && let Some(i) = next {
        play_queue_at(state, i, true, false);
    }
}

/// Sees to `timer` beside the queue thread, which may be busy when its time comes: opening the
/// next track ahead from a slow share can take it a minute. Ends with the timer.
fn watch_sleep(app: tauri::AppHandle, timer: Sleep) {
    use tauri::Manager;
    let watch = move || {
        let state = app.state::<AppState>();
        while state.queue.lock().unwrap().sleep == Some(timer) {
            std::thread::sleep(Duration::from_millis(500));
            sleep_if_due(&state);
        }
    };
    // (Without it the queue thread's own look is what there is.)
    let _ = std::thread::Builder::new().name("hifi-sleep".into()).spawn(watch);
}

/// How long a finished queue keeps the DAC: a quick replay or a new track right after reuses
/// it as it is; after that, other apps get it back (exclusive mode, the sample rate we set).
const RELEASE_AFTER: Duration = Duration::from_secs(5);

/// The queue ended a while ago: let go of the output. The track stays shown; Play starts it
/// again on the same output.
fn release_if_still_finished(state: &AppState) {
    let _one = state.play_lock.lock().unwrap();
    let mut player = state.player.lock().unwrap();
    if player.as_ref().is_some_and(|p| p.is_finished()) {
        drop(player.take());
    }
}

/// How long a pause keeps the output. After that the output goes back to the system, where
/// the engine can do that. Mac, Windows, Linux, and Android's own USB driver: otherwise the DAC
/// stays taken from every other app for as long as the pause lasts (on a phone they then play
/// through its speaker), and the computer doesn't go to sleep while a stream runs, silent or
/// not. iPhone: otherwise iOS sees an app that plays, never lets it sleep, and the pause
/// drains the battery. It also goes by the output, not by what we tell it, for the button on
/// the lock screen and in Control Center: until the output stops that stays Pause, and pressing
/// it sends a Pause to a player paused already. So only long enough there for a pause and Play
/// in quick succession to do without a new start. Measured from the pause on: seeking or
/// anything else meanwhile doesn't count, playing again starts it over. Play then starts the
/// track anew where it stands. (A network player keeps what it was sent: nothing to give back.)
const PAUSE_RELEASE: Duration = Duration::from_secs(if cfg!(target_os = "ios") { 2 } else { 30 });

/// What is loaded sits paused holding its output: paused (not finished), the output working
/// and not given back yet, and a track Play can start anew (a track of the queue's or the
/// library's, which `current` describes: not a channel check or a listening test). None while
/// a track is starting. (iPhone: an output that failed counts too. With the headphones pulled
/// out it runs on, silent, and keeps the app awake as any other.)
fn paused_holding(state: &AppState) -> Option<bool> {
    // (A network player has nothing to give back: see [`PAUSE_RELEASE`].)
    let restartable = state.current.lock().unwrap().as_ref().is_some_and(|c| !hifi_engine::net::is_network_uid(&c.device_uid));
    let player = player_now(state)?;
    Some(restartable && player.as_ref().is_some_and(|p| p.is_paused() && !p.is_finished() && !p.output_released() && (cfg!(target_os = "ios") || p.output_error().is_none())))
}

/// The pause has lasted [`PAUSE_RELEASE`]: give the output back (see
/// `Player::release_output`). None when a track is starting or restarting (look again
/// later); otherwise whether it was given back.
fn release_paused_output(state: &AppState) -> Option<bool> {
    let _one = state.play_lock.try_lock().ok()?;
    // Still so, now that nothing can start meanwhile?
    if !paused_holding(state)? {
        return Some(false);
    }
    let mut player = state.player.lock().unwrap();
    // (Asked again under the lock the output goes under.)
    let Some(p) = player.as_mut().filter(|p| p.is_paused()) else { return Some(false) };
    state.releasing.store(true, Ordering::Release);
    let released = p.release_output();
    state.releasing.store(false, Ordering::Release);
    Some(released)
}

/// The phones: a call or another app is to be heard now (Android: the audio focus went to it).
/// Pause, and give the output back at once rather than after [`PAUSE_RELEASE`]: a USB DAC our own
/// driver holds, or that Android's bit-perfect mixer keeps for this app alone, would let nothing
/// else be heard on it; and iOS has stopped the output already, for good. Play, by the listener
/// or once the call is over, starts the track anew where it stands. A blind or channel test only
/// pauses: Play couldn't start it again. `was_playing` hears first whether a track was playing,
/// in turn with whatever starts or pauses one.
#[cfg(any(target_os = "android", target_os = "ios"))]
pub(crate) fn yield_output(state: &AppState, was_playing: impl FnOnce(bool)) {
    let _one = state.play_lock.lock().unwrap();
    let restartable = state.current.lock().unwrap().is_some();
    let released = {
        let mut player = state.player.lock().unwrap();
        let p = player.as_mut().filter(|p| !p.is_finished());
        was_playing(restartable && p.as_ref().is_some_and(|p| !p.is_paused() && p.output_error().is_none()));
        let Some(p) = p else { return };
        // (The fade reaches the output before the stream stops: no click.)
        #[cfg(target_os = "android")]
        p.fade_out();
        p.set_paused(true);
        #[cfg(target_os = "ios")]
        if !restartable {
            p.stop_output();
        }
        restartable && p.yield_output()
    };
    if released {
        outputs::release_outputs_now();
    }
    log::info!("another app is to be heard: paused{}", if released { ", the output given back" } else { "" });
}

/// iPhone: the route changed under what plays, and the music goes on there (see
/// `Player::output_moved`): started anew where it stands, as by Play after a long pause, with
/// that output's own settings. Paused, it only lets go of the output: Play goes to the route
/// there is by then. A blind or channel test can't be started anew: paused, as when its output
/// goes.
#[cfg(target_os = "ios")]
pub(crate) fn follow_route(state: &AppState) {
    let _one = state.play_lock.lock().unwrap();
    // (A call, which moves the route too: what it comes to is next in turn.)
    if hifi_engine::ios_out::audio_away() {
        return;
    }
    // (The player may just have gone on to the next track: that one is started anew.)
    took_over(state);
    let restartable = state.current.lock().unwrap().is_some();
    let (playing, there) = {
        let mut player = state.player.lock().unwrap();
        // (Started anew by something else meanwhile?)
        let Some((p, there)) = player.as_mut().and_then(|p| p.output_moved().map(|there| (p, there))) else { return };
        // (Gone again while this waited its turn: the music goes on nowhere else by itself, above
        // all not from the speaker.)
        if !restartable || hifi_engine::ios_out::route_uid().as_ref() != Some(&there) {
            return p.output_lost();
        }
        let playing = !p.is_paused() && !p.is_finished();
        p.release_output();
        (playing, there)
    };
    if playing {
        start_anew(state, Some(&there));
    }
}

/// iPhone: the system's audio service started over, and what the player held of it is dead. It is
/// paused without its output, as in a long pause: Play starts the track anew.
#[cfg(target_os = "ios")]
pub(crate) fn drop_output(state: &AppState) {
    let _one = state.play_lock.lock().unwrap();
    if let Some(p) = state.player.lock().unwrap().as_mut() {
        p.release_output();
    }
}

/// How long before the end of a track the next one in the queue is opened and lined up
/// (more behind a long upsampling filter: see [`line_up_before`]).
const LINE_UP_BEFORE: f64 = 20.0;

/// [`LINE_UP_BEFORE`] for what plays now: a long filter makes the render thread run ahead of
/// what is heard by the input it holds back, so the next track is wanted that much earlier.
fn line_up_before(state: &AppState) -> f64 {
    let playing = player_now(state).and_then(|g| g.as_ref().and_then(|p| p.path.upsample_filter.map(|f| (f, p.path.source_rate))));
    // (Without the player's lock: the filter's figures may have to be fetched.)
    let extra = playing.map_or(0.0, |(spec, rate)| upsampling::line_up_extra(Some(upsampling::startup_frames(spec)), rate));
    LINE_UP_BEFORE + extra
}

/// A DSD file the DAC doesn't carry natively, or turned down as native when it started: it
/// plays as PCM, not encoded back to DSD (see `begin`, `start_or_pcm`).
fn pcm_only(note: &Option<DsdNote>) -> bool {
    matches!(note, Some(DsdNote::NativeRate { .. } | DsdNote::NativeRefused { .. }))
}

/// The gapless half of the queue: notice when the player has moved on to a lined-up track by
/// itself (and show it), and line up the next one as the current track nears its end.
fn follow_queue(state: &AppState) {
    {
        let _one = state.play_lock.lock().unwrap();
        took_over(state);
    }
    // No crossfade into the next track on an output in Bit-perfect mode: gapless, untouched.
    let in_mode = state.current.lock().unwrap().as_ref().is_some_and(|c| in_bit_perfect_mode(state, &c.key));
    let crossfade = if in_mode { 0.0 } else { state.crossfade_secs.load(Ordering::Relaxed) as f64 };
    // (A crossfade starts that much before the end.)
    let before = line_up_before(state) + crossfade;
    let Some(want) = wanted_next(state, before) else { return };
    let known = state
        .lined_up
        .lock()
        .unwrap()
        .iter()
        .find(|l| l.index == want.index && l.path == want.path && l.wire == want.wire)
        .map(|l| (l.track.clone(), l.refused, l.dsd_note.clone(), l.encode, l.bit_perfect));
    let (track, dsd_note, encode, opened_in_mode) = match known {
        Some((_, true, _, _, _)) => return,
        Some((track, false, note, encode, bit_perfect)) => (track, note, encode, bit_perfect),
        None => {
            let key = (want.index, want.path.clone());
            if state.line_up_failed.lock().unwrap().as_ref() == Some(&key) {
                return;
            }
            // Opening may take a moment (a stream): no locks held meanwhile.
            let file = PathBuf::from(&want.path);
            let Ok(device) = find_device(&want.device_uid) else { return };
            // (Resolved as for the playback it joins on to: its gain is set by these.)
            // (The mode on both sides of the settings it chose: one change between makes them stale.)
            let bit_perfect = in_bit_perfect_mode(state, &device_key::of(&device));
            let (dsp, _) = dsp_for(state, &device, want.exclusive, want.wire);
            if in_bit_perfect_mode(state, &device_key::of(&device)) != bit_perfect {
                return;
            }
            let (mode, dsd_note) = dsd_mode(&file, &device, want.exclusive, want.wire, &dsp);
            let track = match open_for(&file, mode) {
                Ok(t) => t,
                Err(_) => {
                    // It fails again, with its reason shown, when its turn comes.
                    *state.line_up_failed.lock().unwrap() = Some(key);
                    return;
                }
            };
            set_level(&dsp, &file, &track);
            let mut l = state.lined_up.lock().unwrap();
            l.retain(|e| e.index == want.index);
            let encode = dsp.dsd_out.is_some() && !track.is_dop() && !pcm_only(&dsd_note);
            l.push(LinedUp {
                index: want.index,
                path: want.path.clone(),
                track: track.clone(),
                dsd_note: dsd_note.clone(),
                wire: want.wire,
                encode,
                refused: false,
                bit_perfect,
            });
            (track, dsd_note, encode, bit_perfect)
        }
    };
    let _one = state.play_lock.lock().unwrap();
    // Bit-perfect mode may have come or gone while it was opened: the restart that brought the
    // change dropped what was lined up, not a track still opening. Its gain is then the other
    // mode's (none in the mode, the levelling out of it): it is let go and opened again at the
    // next look. (Not given its gain here: the output's settings would have to be found again,
    // and a network player can take seconds to answer, under the lock.)
    let in_mode = state.current.lock().unwrap().as_ref().is_some_and(|c| in_bit_perfect_mode(state, &c.key));
    if in_mode != opened_in_mode {
        state.lined_up.lock().unwrap().retain(|e| !(e.index == want.index && e.path == want.path));
        return;
    }
    let player = state.player.lock().unwrap();
    let Some(p) = player.as_ref() else { return };
    // Still the same situation as when we looked (the DSD mode included)?
    let now = state.current.lock().unwrap().as_ref().filter(|c| Arc::ptr_eq(&c.track, &p.heard()) && c.wire == want.wire).map(|c| c.dsd_note.clone());
    let Some(now_note) = now else { return };
    let same = {
        let q = state.queue.lock().unwrap();
        q.following() == Some(want.index) && q.paths.get(want.index) == Some(&want.path)
    };
    if !same {
        return;
    }
    // A DSD file the DAC doesn't carry natively plays as PCM and isn't encoded back to DSD
    // (see `begin`): it can't join a player that encodes to DSD, nor can a track that would be
    // encoded join one whose encoder is off for that reason. Either starts anew instead.
    let encodes = p.path.dsd_out.is_some();
    if (encodes && pcm_only(&dsd_note)) || (encode && pcm_only(&now_note)) {
        let mut l = state.lined_up.lock().unwrap();
        if let Some(e) = l.iter_mut().find(|e| Arc::ptr_eq(&e.track, &track)) {
            e.refused = true;
        }
        return;
    }
    // Crossfade, unless the album just goes on (see `crossfade`), or the output went into
    // Bit-perfect mode while the track was being opened.
    let cross = crossfade > 0.0 && !in_mode && !crossfade::album_goes_on(&p.heard().meta, &track.meta);
    let joined = if cross { p.queue_next_crossfading(track.clone(), crossfade) } else { p.queue_next(track.clone()) };
    if !joined {
        let mut l = state.lined_up.lock().unwrap();
        if let Some(e) = l.iter_mut().find(|e| Arc::ptr_eq(&e.track, &track)) {
            e.refused = true;
        }
    }
}

/// The queue entry to line up now, when one should be and isn't yet.
struct WantNext {
    index: usize,
    path: String,
    device_uid: String,
    exclusive: bool,
    wire: DsdWire,
}

fn wanted_next(state: &AppState, before: f64) -> Option<WantNext> {
    // A track starting right now: look again next time.
    let _one = state.play_lock.try_lock().ok()?;
    let player = state.player.lock().unwrap();
    let p = player.as_ref()?;
    let (device_uid, exclusive, wire) = {
        let c = state.current.lock().unwrap();
        let c = c.as_ref()?;
        if !Arc::ptr_eq(&c.track, &p.heard()) {
            return None; // took_over hasn't caught up yet
        }
        (c.device_uid.clone(), c.exclusive, c.wire)
    };
    if p.is_finished() {
        return None;
    }
    let next = {
        let q = state.queue.lock().unwrap();
        q.following().and_then(|i| Some((i, q.paths.get(i)?.clone())))
    };
    let Some((index, path)) = next else {
        // Nothing follows any more (the sleep timer was set to this track's end, the rest of the
        // queue removed): one lined up already doesn't either, unless the player has taken it in.
        if p.upcoming().is_some() {
            p.clear_next();
        }
        return None;
    };
    // Forget what was lined up for a queue (or a DSD mode) that has changed since, but not
    // what the player has taken in already: that plays, and is shown when it does.
    let fits = |e: &LinedUp| e.index == index && e.path == path && e.wire == wire;
    // A successor that no longer fits is let go of first: `upcoming` gives the track in the
    // player's `next` slot as well as one already taken in, and only the latter must stay.
    if let Some(up) = p.upcoming() {
        if !state.lined_up.lock().unwrap().iter().any(|e| Arc::ptr_eq(&e.track, &up) && fits(e)) {
            p.clear_next();
        }
    }
    let up = p.upcoming();
    let taken = |e: &LinedUp| up.as_ref().is_some_and(|u| Arc::ptr_eq(u, &e.track));
    state.lined_up.lock().unwrap().retain(|e| fits(e) || taken(e));
    if let Some(up) = up {
        let ours = state.lined_up.lock().unwrap().iter().any(|e| Arc::ptr_eq(&e.track, &up));
        if ours {
            return None;
        }
        p.clear_next();
    }
    if p.duration_secs() - p.position_secs() > before {
        return None;
    }
    Some(WantNext { index, path, device_uid, exclusive, wire })
}

/// The player moved on to a lined-up track by itself: make it what plays now (title, signal
/// path, queue position, lock screen). Call with `play_lock` held.
fn took_over(state: &AppState) {
    let mut player = state.player.lock().unwrap();
    let Some(p) = player.as_mut() else { return };
    let heard = p.heard();
    let mut current = state.current.lock().unwrap();
    let Some(cur) = current.as_mut() else { return };
    if Arc::ptr_eq(&heard, &cur.track) {
        return;
    }
    let entry = {
        let mut l = state.lined_up.lock().unwrap();
        l.iter().position(|e| Arc::ptr_eq(&e.track, &heard)).map(|i| l.remove(i))
    };
    let Some(e) = entry else {
        // Not one of ours (can't happen): at least stop looking at it.
        cur.track = heard;
        return;
    };
    // The sleep timer was set to the end of the track before so near that end that the player
    // had taken this one in already: it stops where it has just begun, at its start.
    let ends = state.queue.lock().unwrap().sleep.take_if(|s| *s == Sleep::AfterTrack).is_some();
    if ends {
        log::info!("sleep timer: the track has ended, the next one pauses at its start");
        p.set_paused(true);
        p.seek(0.0);
    }
    p.path = p.path.for_next(&heard);
    let mut signal = SignalDto::from(&p.path);
    signal.dsd_note = e.dsd_note.clone();
    signal.dsd_native = cur.wire == DsdWire::Native;
    // The same player, so the same DSD output as before, and the same reason when there is
    // none (a refusal included).
    let dsd_out_note = if p.path.dsd_out.is_some() || heard.is_dop() { None } else { cur.dsd_out_note.clone() };
    signal.dsd_out_note = dsd_out_note.clone();
    drop(player);
    let next = Current {
        track: heard,
        path: PathBuf::from(&e.path),
        device_uid: cur.device_uid.clone(),
        key: cur.key.clone(),
        exclusive: cur.exclusive,
        wire: cur.wire,
        dsd_note: e.dsd_note,
        dsd_out_note,
    };
    drop(current);
    let device_name = state.now.lock().unwrap().as_ref().map(|n| n.device_name.clone()).unwrap_or_default();
    {
        // Its place in the queue: the entry it was lined up for, or else the one after the one
        // that played (an edit before it shifts its index), where either is still this track. One
        // the listener removed or moved after the player took it in plays all the same (it
        // can't be taken back), but names no place now: the queue goes on from where it stood.
        let mut q = state.queue.lock().unwrap();
        let place = Some(e.index).filter(|&i| q.paths.get(i) == Some(&e.path)).or(q.after().filter(|&i| q.paths.get(i) == Some(&e.path)));
        if place.is_some() {
            q.index = place;
        }
    }
    record_now(state, next, device_name, signal);
    if ends {
        fell_asleep(state);
    }
}

/// The lined-up track for queue entry `i`, if it was opened ahead.
fn take_lined_up(state: &AppState, i: usize, path: &str) -> Option<Arc<Track>> {
    let mut l = state.lined_up.lock().unwrap();
    let at = l.iter().position(|e| e.index == i && e.path == path)?;
    Some(l.remove(at).track)
}

/// Where what is loaded stands, in seconds (0 with nothing loaded). A player that gave its output
/// back in a pause may be due to start elsewhere than it stands itself (see `resume_at`).
pub(crate) fn position_now(state: &AppState) -> f64 {
    let resume_at = *state.resume_at.lock().unwrap();
    let player = state.player.lock().unwrap();
    player.as_ref().map_or(0.0, |p| resume_at.unwrap_or_else(|| p.position_secs()))
}

/// Next (+1) or previous (−1) track, for controls outside the UI (lock screen, headphones).
/// "Previous" more than 3 s into a track restarts it, like the UI's button.
/// `slept`: the sleep timer's count when it was asked for.
#[cfg_attr(desktop, allow(dead_code))]
pub(crate) fn jump(state: &AppState, delta: i64, slept: u64) {
    let _one = state.play_lock.lock().unwrap();
    if delta < 0 && position_now(state) > 3.0 {
        restart_from_top(state);
        return;
    }
    let Some(i) = state.queue.lock().unwrap().step(delta) else { return };
    // (Asked for before the sleep timer ended the music, and only now in turn: paused.)
    play_queue_at(state, i, state.slept.load(Ordering::Acquire) != slept, true);
}

/// iPhone: Play on the lock screen or headphones, with nothing loaded that could play on. The
/// queue has played to its end (its player may be gone since, see [`RELEASE_AFTER`]): the entry it
/// stands at starts again, as by the UI's own play key, where Play would go. False when the core
/// has nothing to go by (a track that didn't start, nothing played since the app came up): the
/// UI knows what waits then. `slept`: the sleep timer's count when it was pressed.
#[cfg_attr(not(target_os = "ios"), allow(dead_code))]
pub(crate) fn play_entry_again(state: &AppState, slept: u64) -> bool {
    let _one = state.play_lock.lock().unwrap();
    if state.current.lock().unwrap().is_none() {
        return false;
    }
    let entry = {
        let q = state.queue.lock().unwrap();
        q.index.filter(|&i| i < q.paths.len())
    };
    let Some(i) = entry else { return false };
    // (Something else was started meanwhile: that is what plays.)
    if state.player.lock().unwrap().as_ref().is_some_and(|p| !p.is_finished()) {
        set_playing_now(state, true, None);
        return true;
    }
    play_queue_at(state, i, state.slept.load(Ordering::Acquire) != slept, true);
    true
}

/// The previous queue entry, however far into the track (Android's long press of the volume
/// down key: "previous track", not the button's restart). Shuffle and repeat lead where the
/// buttons' previous does; at the first entry with nowhere before it the track starts over.
#[cfg_attr(not(target_os = "android"), allow(dead_code))]
pub(crate) fn previous_entry(state: &AppState) {
    let slept = state.slept.load(Ordering::Acquire);
    let _one = state.play_lock.lock().unwrap();
    let before = state.queue.lock().unwrap().step(-1);
    match before {
        Some(i) => play_queue_at(state, i, state.slept.load(Ordering::Acquire) != slept, true),
        None => restart_from_top(state),
    }
}

/// The track that plays starts over (in place if the player can, else anew at 0). Call with
/// `play_lock` held.
#[cfg_attr(desktop, allow(dead_code))]
fn restart_from_top(state: &AppState) {
    let seeked = seek_in_place(state, 0.0);
    match seeked {
        Some(true) => *state.resume_at.lock().unwrap() = None,
        Some(false) => {
            let _ = restart_locked(state, Some(0.0));
        }
        None => {}
    }
}

/// `generation`: the check's number, from a UI that numbers what it starts: a track still
/// opening that was asked for before it doesn't begin over it ([`PlayGenerations`]).
#[tauri::command(async)]
fn channel_test(state: State<'_, AppState>, device_uid: String, generation: Option<u64>) -> CmdResult<SignalDto> {
    if let Some(g) = generation {
        state.play_gens.taken(g);
    }
    let device = find_device(&device_uid)?;
    // Play at a rate the device already runs at, so the test itself switches nothing.
    // (A network player has no rate of its own: 48 kHz, which every one plays.)
    let rate = match device.nominal_rate().round() as u32 {
        0 => 48_000,
        r => r,
    };
    // The test bypasses processing: crossfeed would blur exactly what it checks.
    let _one = state.play_lock.lock().unwrap();
    *state.current.lock().unwrap() = None;
    start(&state, &device, Arc::new(testsignal::channel_test(rate)), PlayOptions::default(), None, false)
}

impl StatusDto {
    /// Nothing loaded.
    fn idle(
        queue_index: Option<usize>,
        now_rev: u64,
        advance_error: Option<AdvanceError>,
        system_volume: Option<f32>,
        wired_volume: Option<f32>,
        filter_step: Option<upsampling::FilterStep>,
        dsd_step: Option<dsd_out::DsdStep>,
        sleep: Option<SleepDto>,
    ) -> Self {
        Self {
            active: false,
            position: 0.0,
            duration: 0.0,
            paused: false,
            finished: false,
            peak_db: None,
            underruns: 0,
            buffering: false,
            buffered: 0.0,
            error: None,
            queue_index,
            now_rev,
            advance_error,
            system_volume,
            wired_volume,
            load: None,
            filter_step,
            dsd_step,
            crossfading: false,
            volume_db: None,
            level: None,
            bit_perfect: None,
            source_truncated: None,
            sleep,
        }
    }
}

#[tauri::command]
fn status(state: State<'_, AppState>) -> StatusDto {
    let (queue_index, sleep) = {
        let q = state.queue.lock().unwrap();
        (q.index, q.sleep.map(|s| SleepDto::at(s, boot_clock::now())))
    };
    let now_rev = state.now_rev.load(Ordering::Acquire);
    let advance_error = state.advance_error.lock().unwrap().clone();
    let system_volume = output::system_volume();
    let wired_volume = output::wired_slider_volume();
    let filter_step = state.filter_step.lock().unwrap().clone();
    let dsd_step = state.dsd_step.lock().unwrap().clone();
    let resume_at = *state.resume_at.lock().unwrap();
    let Some(player) = player_now(&state) else {
        // A track is starting: the last answer, as waiting for audio (and not finished: what
        // was finished is being replaced). Or a paused one gives its output back: nothing waits.
        let buffering = !state.releasing.load(Ordering::Acquire);
        let last = state.last_status.lock().unwrap().clone();
        return match last {
            // (Not its signal: that may be the track before's.)
            Some(s) => StatusDto { buffering, finished: false, queue_index, now_rev, advance_error, system_volume, wired_volume, filter_step, dsd_step, bit_perfect: None, source_truncated: None, sleep, ..s },
            None => StatusDto { buffering: true, ..StatusDto::idle(queue_index, now_rev, advance_error, system_volume, wired_volume, filter_step, dsd_step, sleep) },
        };
    };
    let mut heard = None;
    let mut s = match player.as_ref() {
        Some(p) => {
            // (First: on Android it pauses a player whose DAC was pulled out.)
            let output_error = p.output_error();
            let failed = output_error.is_some();
            let error = p.source_error().map(UserError::other).or(output_error);
            let track = p.heard();
            let (bit_perfect, source_truncated) = p.path.now(&track);
            let level = p.path.level_of(&track).map(|l| LevelDto { db: l.gain_db(), basis: l.basis, limited: l.limited });
            heard = Some(track);
            StatusDto {
                active: true,
                position: resume_at.unwrap_or_else(|| p.position_secs()),
                duration: p.duration_secs(),
                // A player whose output failed plays no more: Play is what it offers (and
                // starts the track anew, see `set_playing`). One whose output was given back
                // in a long pause is paused itself, and no error: nothing went wrong.
                paused: p.is_paused() || failed,
                finished: p.is_finished(),
                peak_db: p.output_peak().map(|v| 20.0 * (v.max(1e-9) as f64).log10()),
                underruns: p.underruns(),
                buffering: p.is_buffering(),
                buffered: p.buffered_secs(),
                error,
                queue_index,
                now_rev,
                advance_error,
                system_volume,
                wired_volume,
                load: p.load(),
                filter_step,
                dsd_step,
                crossfading: p.crossfading(),
                volume_db: p.volume_db(),
                level,
                bit_perfect: Some(bit_perfect),
                source_truncated: Some(source_truncated),
                sleep,
            }
        }
        None => StatusDto::idle(queue_index, now_rev, advance_error, system_volume, wired_volume, filter_step, dsd_step, sleep),
    };
    drop(player);
    // Only for the track `now_playing` names (one that just joined on isn't yet); then its
    // signal follows too, for whoever reads it next. A restart holds `current` while it finds
    // the device and starts it (seconds): no answer then, rather than a wait.
    let ours = heard.is_some_and(|h| current_is(&state, &h) == Some(true));
    if !ours {
        (s.bit_perfect, s.source_truncated) = (None, None);
    } else if let (Some(bit_perfect), Some(truncated)) = (s.bit_perfect, s.source_truncated)
        && let Some(n) = state.now.lock().unwrap().as_mut().filter(|n| n.rev == now_rev)
    {
        n.signal.bit_perfect = bit_perfect;
        n.signal.source_truncated = truncated;
    }
    *state.last_status.lock().unwrap() = Some(s.clone());
    s
}

/// Whether `track` is the one `current` holds; None while a restart holds `current` (see
/// `restart_with`), for callers that mustn't wait for it.
fn current_is(state: &AppState, track: &Arc<Track>) -> Option<bool> {
    let current = match state.current.try_lock() {
        Ok(g) => g,
        Err(TryLockError::WouldBlock) => return None,
        Err(TryLockError::Poisoned(p)) => p.into_inner(),
    };
    Some(current.as_ref().is_some_and(|c| Arc::ptr_eq(&c.track, track)))
}

/// Peak level per channel (dBFS, floored at −90) since the previous call.
#[tauri::command]
fn meter(state: State<'_, AppState>) -> [f64; 2] {
    let peaks = player_now(&state).and_then(|g| g.as_ref().map(|p| p.take_meter())).unwrap_or([0.0; 2]);
    peaks.map(|v| (20.0 * (v as f64).max(1e-9).log10()).max(-90.0))
}

#[tauri::command(async)]
fn set_paused(state: State<'_, AppState>, paused: bool) {
    set_playing(&state, !paused);
}

/// What Play or Pause does to a player.
#[derive(Debug, PartialEq)]
enum PlayAction {
    /// Pause it (true) or let it play on (false).
    Pause(bool),
    /// Its output failed, or was given back in a long pause: a new player, playing, where it
    /// stopped.
    StartAnew,
}

/// `output_gone`: the player's output failed, or was given back during a long pause.
fn play_action(play: bool, output_gone: bool) -> PlayAction {
    if play && output_gone { PlayAction::StartAnew } else { PlayAction::Pause(!play) }
}

/// Play (`play`) or pause what is loaded. A player whose output failed (the DAC was unplugged,
/// its stream died) can only stay paused: Play starts the track again where it stopped, on its
/// output looked up anew by uid (a USB DAC plugged in again is the same output), which clears
/// the error. When the output is still missing, the player and its error stay as they are;
/// when it is there and won't start, the reason shows as for a track that couldn't play.
/// A player whose output was given back during a long pause (see [`PAUSE_RELEASE`]) is
/// started anew the same way: it has no error to show, only no output any more. On a computer
/// and an iPhone it stays where it is should that fail (another app plays on the DAC by now, a
/// call has the audio), with the reason.
pub(crate) fn set_playing(state: &AppState, play: bool) {
    if play {
        drop_overdue_sleep(state);
    }
    set_playing_unless_asleep(state, play, state.slept.load(Ordering::Acquire));
}

/// [`set_playing`], but nothing plays when the sleep timer has ended the music since this was
/// asked for (`slept`: the count then): a Play that had to wait its turn, the end of a call.
pub(crate) fn set_playing_unless_asleep(state: &AppState, play: bool, slept: u64) {
    set_playing_if(state, play, slept, None, || true);
}

/// [`set_playing_unless_asleep`], and only if `still`, asked once nothing can start, pause or
/// load a track any more. `there`: what has to be started anew starts on this output or not at
/// all (see [`start_anew`]).
pub(crate) fn set_playing_if(state: &AppState, play: bool, slept: u64, there: Option<&str>, still: impl FnOnce() -> bool) {
    let _one = state.play_lock.lock().unwrap();
    if (play && state.slept.load(Ordering::Acquire) != slept) || !still() {
        return;
    }
    set_playing_now(state, play, there);
}

/// [`set_playing`], with `play_lock` held.
fn set_playing_now(state: &AppState, play: bool, there: Option<&str>) {
    #[cfg(target_os = "ios")]
    if !play {
        ios_session::stays_paused();
    }
    if play {
        // (A channel check has no `current`: it asks nothing, as at its start.)
        let uid = state.current.lock().unwrap().as_ref().map(|c| c.device_uid.clone());
        let loaded = state.player.lock().unwrap().as_ref().is_some_and(|p| !p.is_finished());
        if loaded && uid.is_some_and(|uid| !may_sound(&uid, audio_taken())) {
            return;
        }
    }
    {
        #[allow(unused_mut)] // (iPhone)
        let mut player = state.player.lock().unwrap();
        // (A test that was stopped for a call: iOS may still keep the audio.)
        #[cfg(target_os = "ios")]
        if play && player.as_mut().is_some_and(|p| p.start_output().is_err()) {
            return;
        }
        let Some(p) = player.as_ref() else { return };
        match play_action(play, p.output_error().is_some() || p.output_released()) {
            PlayAction::Pause(paused) => return p.set_paused(paused),
            PlayAction::StartAnew => {}
        }
    }
    start_anew(state, there);
}

/// What is loaded, whose player has no output any more, plays on from where it stands on a player
/// of its own: see [`set_playing`]. `there`: on this output or not at all; None: where Play goes
/// ([`find_device_to_play_on`]). Call with `play_lock` held.
fn start_anew(state: &AppState, there: Option<&str>) {
    // (Android only has `log` collected: logcat.)
    #[cfg(target_os = "android")]
    log::info!("playing again after an output error or a long pause: starting the track anew where it stopped");
    match restart_with(state, None, Some(false), there) {
        Ok(Some(_)) => {
            // The UI fetches what plays (its new signal path) when the revision moves.
            let rev = state.now_rev.load(Ordering::Acquire) + 1;
            if let Some(now) = state.now.lock().unwrap().as_mut() {
                now.rev = rev;
            }
            *state.advance_error.lock().unwrap() = None;
            state.now_rev.store(rev, Ordering::Release);
        }
        Ok(None) => {}
        Err(e) => {
            #[cfg(target_os = "android")]
            log::warn!("playing again after an output error: {e:?}");
            // Started and failed: say why, as for any track. The old player is gone, and what was
            // loaded with it; or it waits on where it stands, paused (see `start`).
            let gone = state.player.lock().unwrap().as_ref().map(|p| p.output_released() && p.output_error().is_none());
            let name = |c: &Current| c.path.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
            let name = match gone {
                None => state.current.lock().unwrap().take().as_ref().map(name),
                Some(true) if PLACE_STAYS => state.current.lock().unwrap().as_ref().map(name),
                Some(_) => return,
            };
            let rev = state.now_rev.load(Ordering::Acquire) + 1;
            if gone.is_some() && let Some(now) = state.now.lock().unwrap().as_mut() {
                now.rev = rev;
            }
            *state.advance_error.lock().unwrap() = Some(AdvanceError { name: name.unwrap_or_default(), error: e });
            state.now_rev.store(rev, Ordering::Release);
        }
    }
}

#[tauri::command(async)]
fn seek(state: State<'_, AppState>, seconds: f64) {
    seek_to(&state, seconds);
}

/// Jump within the current track. In its last half second, when processing, the next track
/// is already on its way to the device: then the track starts anew at that point.
pub(crate) fn seek_to(state: &AppState, seconds: f64) {
    seek_from(state, None, |_| seconds);
}

/// [`seek_to`] where `to` says, given where the track stands now. `rev`: only while what plays is
/// still the track the system's player was given under it (`media_rev`).
pub(crate) fn seek_from(state: &AppState, rev: Option<u64>, to: impl FnOnce(f64) -> f64) {
    let _one = state.play_lock.lock().unwrap();
    if rev.is_some_and(|rev| rev != state.media_rev.load(Ordering::Acquire)) {
        return;
    }
    let seconds = to(position_now(state));
    // (A seek done in place is where a player without its output resumes; one that can't be
    // notes it again: see `restart_with`.)
    *state.resume_at.lock().unwrap() = None;
    let done = seek_in_place(state, seconds);
    if done == Some(false) {
        let _ = restart_locked(state, Some(seconds));
    }
}

/// Seek the player itself; false when it can't, None with nothing loaded. One whose output was
/// given back in a long pause never can: no callback runs any more to take the seek up, and its
/// position would go wrong. `restart_with` notes where Play is to start instead.
fn seek_in_place(state: &AppState, seconds: f64) -> Option<bool> {
    state.player.lock().unwrap().as_ref().map(|p| !p.output_released() && p.seek(seconds))
}

/// `generation`: from a UI that numbers what it starts, the number this stop was asked at: a
/// track still opening that was asked for before it doesn't begin after it ([`PlayGenerations`]).
#[tauri::command]
fn stop(state: State<'_, AppState>, generation: Option<u64>) {
    let _one = state.play_lock.lock().unwrap();
    if let Some(g) = generation {
        state.play_gens.taken(g);
    }
    if let Some(p) = state.player.lock().unwrap().take() {
        p.fade_out();
    }
    state.lined_up.lock().unwrap().clear();
    // (A sleep timer for the end of the track: that track is gone. One by the clock goes on.)
    state.queue.lock().unwrap().sleep.take_if(|s| *s == Sleep::AfterTrack);
    *state.current.lock().unwrap() = None;
    *state.now.lock().unwrap() = None;
    #[cfg(target_os = "ios")]
    ios_session::stays_paused();
    #[cfg(system_media)]
    if let Some(app) = APP.get() {
        media::clear(app);
    }
}

/// The short fades at pause, seek, stop and a change of track, on or off. Takes hold on what
/// plays now, without a restart. Never touches a track playing through: bit-perfect stays.
/// (Never on an output in Bit-perfect mode: a seek there changes no sample either.)
#[tauri::command]
fn set_fades(state: State<'_, AppState>, on: bool) {
    // (In turn with a start: the player it reaches is the one `current` describes.)
    let _one = state.play_lock.lock().unwrap();
    state.fades_off.store(!on, Ordering::Relaxed);
    let in_mode = state.current.lock().unwrap().as_ref().is_some_and(|c| in_bit_perfect_mode(&state, &c.key));
    if let Some(p) = state.player.lock().unwrap().as_ref() {
        p.set_fades(on && !in_mode);
    }
}

/// Crossfades between tracks of different albums: `secs` long (taken to the nearest length the
/// setting offers), 0 = off. From the next join on; what is lined up already keeps its own.
#[tauri::command]
fn set_crossfade(state: State<'_, AppState>, secs: f64) {
    state.crossfade_secs.store(crossfade::secs_from(secs), Ordering::Relaxed);
}

/// The sleep timer: the music pauses `minutes` from now, or when the track that plays ends
/// (`end_of_track`); neither takes it off. Setting it again starts it over. It shows in
/// `status`, and is over once it has paused the music.
#[tauri::command]
fn set_sleep_timer(state: State<'_, AppState>, minutes: Option<u32>, end_of_track: Option<bool>) {
    let sleep = match minutes {
        _ if end_of_track == Some(true) => Some(Sleep::AfterTrack),
        Some(m) if m > 0 => Some(Sleep::after(m, boot_clock::now())),
        _ => None,
    };
    state.queue.lock().unwrap().sleep = sleep;
    if let (Some(timer @ Sleep::At(_)), Some(app)) = (sleep, APP.get()) {
        watch_sleep(app.clone(), timer);
    }
}

/// Replace the processing settings of the output `device_uid`. Everything off = bit-perfect.
/// If a track is loaded on that output it continues from the same position (and pause state)
/// with the new chain. Settings for another output are only kept, for when it plays: the UI
/// sends the new output's settings on a switch while the old one still plays, and that one
/// must not restart with them.
#[tauri::command]
async fn set_dsp(
    app: tauri::AppHandle,
    device_uid: String,
    upsample_khz: Option<f64>,
    crossfeed: Option<String>,
    convolution: Option<String>,
    headroom: Option<bool>,
    restore_highs: Option<bool>,
    level: Option<String>,
    peak_headroom: Option<bool>,
    upsample_filter: Option<String>,
    upsample_taps: Option<u32>,
    dsd_out: Option<u32>,
    dsd_order: Option<u32>,
    dop: Option<bool>,
    native: Option<bool>,
) -> CmdResult<DspResult> {
    use tauri::Manager;
    let state = app.state::<AppState>();
    // Reading and decoding an impulse response can take a moment: off the IPC thread.
    let ir = match convolution {
        Some(path) => {
            let cached = state.ir.lock().unwrap().as_ref().filter(|(p, _)| *p == path).map(|(_, r)| r.clone());
            match cached {
                Some(r) => Some(r),
                None => {
                    let p = PathBuf::from(&path);
                    let r = tauri::async_runtime::spawn_blocking(move || ImpulseResponse::load(&p)).await.map_err(err)?.map_err(err)?;
                    *state.ir.lock().unwrap() = Some((path, r.clone()));
                    Some(r)
                }
            }
        }
        None => None,
    };
    // A long filter is designed once and kept; the longest minimum-phase one takes about half a
    // second the first time: that too off the IPC thread, before the restart needs it. It runs
    // when upsampling is on, and with DSD output (which always upsamples to the wire rate, see
    // `dsp::long_filter`) even when "upsample to" is off.
    let filter = upsampling::parse(upsample_filter.as_deref(), upsample_taps);
    let dsd_out = dsd_out::parse(dsd_out, dsd_order);
    if let Some(spec) = filter.filter(|_| upsample_khz.is_some() || dsd_out.is_some()) {
        tauri::async_runtime::spawn_blocking(move || drop(upsample::filter(spec))).await.map_err(err)?;
    }
    let ir_dto = ir.as_ref().map(|r| IrDto {
        name: r.name.clone(),
        channels: r.channels.len(),
        rate: r.rate,
        seconds: r.len() as f64 / r.rate as f64,
    });
    let settings = DspSettings {
        upsample: upsample_khz.map_or(Upsample::Off, |k| Upsample::UpTo(k * 1000.0)),
        upsample_filter: filter,
        eq: None,
        eq_bypass: false,
        convolution: ir.map(Convolution),
        crossfeed: crossfeed
            .and_then(|k| CROSSFEED_LEVELS.iter().find(|(key, _)| *key == k).map(|(_, l)| *l)),
        lossy: LossySettings { headroom: headroom.unwrap_or(false), restore_highs: restore_highs.unwrap_or(false) },
        level: LevelSettings {
            mode: match level.as_deref() {
                Some("track") => LevelMode::Track,
                Some("album") => LevelMode::Album,
                _ => LevelMode::Off,
            },
            headroom: peak_headroom.unwrap_or(false),
        },
        // What the user wants: each playback runs what its device can take of it (`dsp_for`).
        dsd_out,
    };
    let key = settings_key_of_uid(&state, &device_uid);
    state.dsp.lock().unwrap().insert(key.clone(), settings);
    // (Under play_lock: what plays can't change between the look and the restart.)
    let _one = state.play_lock.lock().unwrap();
    {
        let mut current = state.current.lock().unwrap();
        let Some(cur) = current.as_mut().filter(|c| c.key == key) else {
            return Ok(DspResult { signal: None, convolution: ir_dto });
        };
        // The device's DSD mode may have changed while a PCM track was loaded.
        if dop.is_some() || native.is_some() {
            cur.wire = DsdWire::of(dop.unwrap_or(cur.wire == DsdWire::Dop), native.unwrap_or(cur.wire == DsdWire::Native));
        }
    }
    // The UI's own choice now: an earlier automatic step is no longer news.
    *state.filter_step.lock().unwrap() = None;
    *state.dsd_step.lock().unwrap() = None;
    // What was lined up carries a gain from the old settings: it is opened again.
    state.lined_up.lock().unwrap().clear();
    let signal = restart_locked(&state, None)?;
    Ok(DspResult { signal, convolution: ir_dto })
}

/// The outputs in the listener's Bit-perfect mode, by settings key (all of them: those not
/// named leave it). An output in it plays with no processing and no EQ, whatever is kept for
/// it, and on Android's own outputs (speaker, wired, line out) at the track's own rate where
/// Android takes it (`native_rate::Mode::Always` for it, whatever `set_native_rate` says).
/// What plays restarts in place if its output came in or left. Returns the new signal path
/// then, else None. `restart: false` leaves that restart to the caller, who is about to restart
/// it anyway (Android: switching a USB DAC onto our own driver as its mode comes on).
#[tauri::command(async)]
fn set_bit_perfect_outputs(app: tauri::AppHandle, keys: Vec<String>, restart: Option<bool>) -> CmdResult<Option<SignalDto>> {
    use tauri::Manager;
    let state = app.state::<AppState>();
    let next: std::collections::HashSet<String> = keys.into_iter().collect();
    let _one = state.play_lock.lock().unwrap();
    // The player may have moved on to a lined-up track that `current` doesn't show yet: the
    // restart below must start that one, where it plays, not the one before it.
    took_over(&state);
    let before = std::mem::replace(&mut *state.bit_perfect.lock().unwrap(), next.clone());
    let Some(key) = state.current.lock().unwrap().as_ref().map(|c| c.key.clone()) else {
        return Ok(None);
    };
    if before.contains(&key) == next.contains(&key) {
        return Ok(None);
    }
    // The caller restarts it: what was lined up stays while the old player goes on (it may
    // already be playing into it, and `took_over` must find it). Its gain is the old mode's:
    // `follow_queue` lets it go by its `bit_perfect`, and the restart drops it.
    if restart == Some(false) {
        return Ok(None);
    }
    // What was lined up carries a gain from the old settings: it is opened again.
    state.lined_up.lock().unwrap().clear();
    restart_locked(&state, None)
}

/// Whether `text` reads as the store `name` ("eq.json", "playlists.json") does at a start, by
/// the reader that loads it: a settings backup's file (Android) is checked so before it replaces
/// a working one (a file that doesn't read is set aside, and the settings it held are gone).
/// Any other name: true, not a store of the core's.
#[tauri::command]
fn store_reads(name: String, text: String) -> bool {
    match name.as_str() {
        "eq.json" => eq::file_reads(&text),
        "playlists.json" => playlists::file_reads(&text),
        _ => true,
    }
}

/// The settings key of the output `uid`. On Android that takes the device itself; one that
/// has just gone away is known still if it is what plays. Failing that, the uid: settings kept
/// under it are never read (a playback looks its device's key up), and no error spoils the
/// rest of what the UI sent.
fn settings_key_of_uid(state: &AppState, uid: &str) -> String {
    if let Some(key) = device_key::of_uid(uid) {
        return key;
    }
    if let Ok(device) = find_device(uid) {
        return device_key::of(&device);
    }
    let playing = state.current.lock().unwrap().as_ref().filter(|c| c.device_uid == uid).map(|c| c.key.clone());
    playing.unwrap_or_else(|| uid.to_string())
}

/// Restart what plays in place (same position and pause state) with the current settings.
/// Returns the new signal path, or None when nothing is loaded.
fn restart(state: &AppState) -> CmdResult<Option<SignalDto>> {
    let _one = state.play_lock.lock().unwrap();
    restart_locked(state, None)
}

/// [`restart`], at `at` seconds instead of where it plays. Call with `play_lock` held.
fn restart_locked(state: &AppState, at: Option<f64>) -> CmdResult<Option<SignalDto>> {
    restart_with(state, at, None, None)
}

/// [`restart_locked`], playing (`Some(false)`) or paused (`Some(true)`) rather than as it was.
///
/// A player whose output was given back during a long pause (see [`PAUSE_RELEASE`]) stays
/// without one until Play: a restart that would leave it paused (new settings, a seek it
/// couldn't do in place, a step down) starts nothing, so the DAC stays with the system; it only
/// notes where to start (`resume_at`). Play then starts it there with the settings as they are
/// by then (`set_playing`).
fn restart_with(state: &AppState, at: Option<f64>, paused: Option<bool>, there: Option<&str>) -> CmdResult<Option<SignalDto>> {
    let play = paused == Some(false);
    let resume = {
        let player = state.player.lock().unwrap();
        player.as_ref().map(|p| (p.position_secs(), paused.unwrap_or_else(|| p.is_paused()), p.is_finished(), p.output_released(), p.crossfade_rest()))
    };
    let Some((heard_at, paused, false, released, crossfade)) = resume else { return Ok(None) };
    if released && paused {
        if let Some(at) = at {
            // (Within the track, as the player keeps a jump of its own.)
            let end = state.current.lock().unwrap().as_ref().map(|c| c.track.duration_secs()).filter(|s| *s > 0.0);
            *state.resume_at.lock().unwrap() = Some(at.clamp(0.0, end.unwrap_or(f64::MAX)));
        }
        return Ok(None);
    }
    let elsewhere = at.or(*state.resume_at.lock().unwrap());
    let pos = elsewhere.unwrap_or(heard_at);
    // The long pause came in the middle of a crossfade: it goes on where it was. (Somewhere else
    // only this track plays on, as after any jump.)
    let crossfade = crossfade.filter(|_| released && elsewhere.is_none());
    let mut current = state.current.lock().unwrap();
    let Some(cur) = current.as_mut() else { return Ok(None) };
    let (device, wire) = match there {
        Some(uid) => (find_device(uid)?, wire_on(uid, &cur.device_uid, cur.wire)),
        None if play => find_device_to_play_on(&cur.device_uid, cur.wire)?,
        None => (find_device(&cur.device_uid)?, cur.wire),
    };
    // (Another one: iPhone, the route changed in a long pause. Its own settings from here on;
    // `current` names it once the track plays there.)
    let moved = device.uid() != cur.device_uid;
    let key = if moved { device_key::of(&device) } else { cur.key.clone() };
    if moved {
        // What was lined up was opened for the other one: it is opened again.
        state.lined_up.lock().unwrap().clear();
    }
    let (mut settings, mut dsd_out_note) = dsp_for(state, &device, cur.exclusive, wire);
    let dsd_out_wanted = settings.dsd_out.is_some();
    // A DSD file may have to switch between DoP and PCM (the EQ and friends need PCM).
    let mut mode = DsdMode::Pcm;
    if is_dsd_track(&cur.path) {
        let (m, note) = dsd_mode(&cur.path, &device, cur.exclusive, wire, &settings);
        mode = m;
        if (mode == DsdMode::Dop) != cur.track.is_dop() {
            cur.track = open_for_at(&cur.path, mode, pos)?;
        }
        cur.dsd_note = note;
    } else if cur.track.is_dop() && !wire.dsd() {
        // Its file can't be looked at any more (its copy left the cache), but what is loaded is
        // DoP: noise on an output it wasn't chosen for. Opened again as PCM, or not played.
        cur.track = open_for_at(&cur.path, mode, pos)?;
        cur.dsd_note = None;
    }
    // (A DSD file the DAC doesn't carry natively: PCM, not encoded back to DSD; see `begin`.)
    if matches!(cur.dsd_note, Some(DsdNote::NativeRate { .. })) {
        settings.dsd_out = None;
        dsd_out_note = None;
    }
    // A long file holds only part of itself in memory: far from it, open it anew there.
    let frame = (pos.max(0.0) * cur.track.sample_rate as f64) as usize;
    if !cur.track.can_seek_to(frame) {
        cur.track = open_for_at(&cur.path, mode, pos)?;
    }
    // The settings may be new, or the track just opened: its gain under them.
    set_level(&settings, &cur.path, &cur.track);
    // So does what is lined up to follow it: it joins the new player as it is, if that player
    // takes it (asked again: a refusal was the old player's, under the old settings).
    for next in state.lined_up.lock().unwrap().iter_mut() {
        set_level(&settings, std::path::Path::new(&next.path), &next.track);
        next.refused = false;
        next.encode = dsd_out_wanted && !next.track.is_dop() && !pcm_only(&next.dsd_note);
    }
    let bit_perfect_mode = in_bit_perfect_mode(state, &key);
    let opts = PlayOptions {
        exclusive: cur.exclusive,
        dsp: settings,
        start_at: pos,
        start_paused: paused,
        fades: !state.fades_off.load(Ordering::Relaxed) && !bit_perfect_mode,
        native_dsd: wire == DsdWire::Native,
        bit_perfect_mode,
        // (Nothing is mixed on an output in Bit-perfect mode, which may be new since the pause.)
        crossfade: crossfade.filter(|_| !bit_perfect_mode),
        no_output: false,
    };
    let (track, mut signal, note) = start_or_pcm(state, &device, &cur.path, cur.track.clone(), opts, dsd_out_note, cur.dsd_note.clone(), play)?;
    cur.track = track;
    cur.device_uid = device.uid().to_string();
    cur.key = key;
    cur.wire = wire;
    cur.dsd_note = note;
    signal.dsd_note = cur.dsd_note.clone();
    signal.dsd_native = cur.wire == DsdWire::Native;
    cur.dsd_out_note = signal.dsd_out_note.clone();
    if let Some(now) = state.now.lock().unwrap().as_mut() {
        now.signal = signal.clone();
        if moved {
            now.device_name = device.name().trim().to_string();
            now.device_uid = device.uid().to_string();
        }
    }
    Ok(Some(signal))
}

/// How often the queue thread asks whether the processing is too heavy.
const STEP_CHECK_EVERY: Duration = Duration::from_secs(3);

/// The processor can't keep up with what plays: put the next cheaper setting in the settings
/// (see `dsd_out::next_step`: a lighter DSD output, a shorter upsampling filter — 2^20 → 2^16
/// taps → the standard resampler — or no DSD output), restart in place with it, and record the
/// step for the UI to show and adopt. Runs on the queue thread, so it works with no window to
/// ask; never while a track is starting or restarting.
fn step_down(state: &AppState) {
    let playing = {
        let Ok(_one) = state.play_lock.try_lock() else { return };
        let player = state.player.lock().unwrap();
        let Some(p) = player.as_ref() else { return };
        // A debug build run with BITSPRING_TRACE says what the filter and the encoder are doing.
        if cfg!(debug_assertions) && std::env::var_os("BITSPRING_TRACE").is_some() {
            eprintln!(
                "filter {:?}, dsd out {:?}, {} → {} Hz, load {:?}, underruns {}, at {:.1} s",
                p.path.upsample_filter,
                p.path.dsd_out,
                p.path.source_rate,
                p.path.device_rate,
                p.load(),
                p.underruns(),
                p.position_secs()
            );
        }
        let heavy = p.path.upsample_filter.is_some() || p.path.dsd_out.is_some();
        // What the heavy processing costs on this phone, now and then, for whoever reads logcat.
        #[cfg(target_os = "android")]
        if heavy {
            static CALLS: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
            if CALLS.fetch_add(1, Ordering::Relaxed) % 20 == 0 {
                log::info!("processing load {:?}, buffer {:?}, {} dropouts", p.load(), p.buffer_fill(), p.underruns());
            }
        }
        // (Nor one whose output was given back in a pause: it processes nothing.)
        if p.is_finished() || p.output_released() || !upsampling::should_step_down(p.load(), p.underruns(), heavy, p.buffer_fill()) {
            return;
        }
        #[cfg(target_os = "android")]
        log::info!("the processor can't keep up: load {:?}, buffer {:?}, {} dropouts", p.load(), p.buffer_fill(), p.underruns());
        (p.path.upsample_filter, p.path.dsd_out)
    };
    let (filter, out) = playing;
    // From what plays: the device may run a lower DSD rate than the one asked for.
    let Some(step) = dsd_out::next_step(out, filter) else { return };
    // A filter is designed (or fetched) with no lock held.
    if let dsd_out::Step::Filter(Some(spec)) = step {
        drop(upsample::filter(spec));
    }
    let Ok(_one) = state.play_lock.try_lock() else { return };
    // Still the same playing, and still what the settings ask for? Settings sent meanwhile
    // restart playback themselves.
    let same = state.player.lock().unwrap().as_ref().is_some_and(|p| (p.path.upsample_filter, p.path.dsd_out) == playing);
    // The step goes into the settings of the output that plays, and only its.
    let Some(device_key) = state.current.lock().unwrap().as_ref().map(|c| c.key.clone()) else { return };
    {
        let mut all = state.dsp.lock().unwrap();
        // (No settings of its own: it plays the defaults, which have nothing to step down.)
        let Some(dsp) = all.get_mut(&device_key).filter(|_| same) else { return };
        match step {
            dsd_out::Step::Filter(next) => {
                if dsp.upsample_filter.map(|f| f.effective()) != filter {
                    return;
                }
                dsp.upsample_filter = next;
            }
            dsd_out::Step::Dsd(next) => {
                if !out.is_some_and(|o| dsd_out::asks_for(dsp.dsd_out, o)) {
                    return;
                }
                dsp.dsd_out = next;
            }
        }
    }
    match step {
        dsd_out::Step::Filter(next) => {
            let (filter, taps) = upsampling::names(next);
            let seq = state.filter_step_seq.fetch_add(1, Ordering::AcqRel) + 1;
            *state.filter_step.lock().unwrap() = Some(upsampling::FilterStep { seq, filter, taps, device_key });
        }
        dsd_out::Step::Dsd(next) => {
            let (dsd_out, order) = dsd_out::names(next);
            let seq = state.dsd_step_seq.fetch_add(1, Ordering::AcqRel) + 1;
            *state.dsd_step.lock().unwrap() = Some(dsd_out::DsdStep { seq, dsd_out, order, device_key });
        }
    }
    #[cfg(target_os = "android")]
    log::info!("the processor can't keep up: stepping down to {step:?}");
    // (A failure shows as the next status's error, as for any restart.)
    let _ = restart_locked(state, None);
}

/// The EQ settings changed: apply them to what plays — live when the engine can take them
/// (the usual case: an edit, another preset of the same kind, compare), else by a restart.
/// Returns the new signal path when it changed.
fn apply_eq(state: &AppState) -> CmdResult<Option<SignalDto>> {
    let Some(key) = state.current.lock().unwrap().as_ref().map(|c| c.key.clone()) else {
        return Ok(None);
    };
    let passed_by = in_bit_perfect_mode(state, &key);
    let (want, bypass) = {
        let s = state.eq.lock().unwrap();
        (if passed_by { None } else { s.effective(&key) }, s.bypass)
    };
    {
        let mut player = state.player.lock().unwrap();
        let Some(p) = player.as_mut() else { return Ok(None) };
        match &want {
            None if p.path.eq.is_none() => return Ok(None),
            Some(eq) if p.path.eq.is_some() && p.update_eq(eq, bypass) => {
                // Same chain, new settings: only the name shown can change.
                if p.path.eq.as_deref() == Some(eq.name.as_str()) {
                    return Ok(None);
                }
                p.path.eq = Some(eq.name.clone());
                let mut signal = SignalDto::from(&p.path);
                drop(player);
                let mut now = state.now.lock().unwrap();
                if let Some(now) = now.as_mut() {
                    signal.dsd_note = now.signal.dsd_note.clone();
                    signal.dsd_out_note = now.signal.dsd_out_note.clone();
                    signal.dsd_native = now.signal.dsd_native;
                    now.signal = signal.clone();
                }
                return Ok(Some(signal));
            }
            _ => {}
        }
    }
    restart(state)
}

/// iPhone: let the page run under the status bar and home indicator (it pads itself with
/// env(safe-area-inset-*)), and keep the page itself still — only its panels scroll.
#[cfg(all(target_os = "ios", not(native_shell)))]
fn ios_edge_to_edge(webview: *mut std::ffi::c_void) {
    use objc2::msg_send;
    use objc2::runtime::AnyObject;
    const NEVER: isize = 2; // UIScrollViewContentInsetAdjustmentNever
    // SAFETY: `webview` is the live WKWebView of the main window, used on the main thread.
    unsafe {
        let wk = webview as *mut AnyObject;
        if wk.is_null() {
            return;
        }
        let scroll: *mut AnyObject = msg_send![wk, scrollView];
        if scroll.is_null() {
            return;
        }
        let _: () = msg_send![scroll, setContentInsetAdjustmentBehavior: NEVER];
        let _: () = msg_send![scroll, setScrollEnabled: false];
        let _: () = msg_send![scroll, setBounces: false];
    }
}

/// Everything the app sets up at launch short of its windows, once `AppState` is managed: the
/// same for the Tauri app (`run`'s setup) and for a native UI (`native::start`).
fn start_up(app: &tauri::AppHandle) -> std::io::Result<()> {
    use tauri::Manager;
    // Android: `log` messages to logcat (elsewhere nothing collects them).
    #[cfg(target_os = "android")]
    android_media::init_logging();
    // Android: what our USB Audio driver learns of a DAC model (rates, DoP), so the
    // output list has them before the DAC is first opened at the next plug-in.
    #[cfg(target_os = "android")]
    if let Ok(dir) = app.path().app_data_dir() {
        hifi_engine::android_out::remember_dacs_in(dir.join("usb-dacs.json"));
    }
    // First: whatever breaks from here on leaves a report (on this device only).
    crash::install(app);
    // Before anything reads a password or a sign-in (the remote, streaming, the network).
    secrets::init(app.path().app_data_dir().ok().as_deref());
    // (Before the library: its first scan looks the favourite albums up when it ends, and
    // drops what was measured of files that play as something else now.)
    app.manage(marks::Marks::load(app));
    app.manage(quality::Quality::load(app));
    app.manage(loudness::Loudness::load(app));
    let lib = library::Library::load(app);
    app.manage(lib);
    app.manage(playlists::Playlists::default());
    app.manage(remote::Remote::load(app));
    app.manage(abx::Abx::default());
    app.manage(ripcheck::RipCheck::load(app));
    *app.state::<AppState>().eq.lock().unwrap() = eq::EqStore::load(app);
    stream::init(app);
    network::init(app);
    let _ = APP.set(app.clone());
    #[cfg(system_media)]
    media::install(app);
    #[cfg(target_os = "ios")]
    ios_session::install(app);
    #[cfg(target_os = "linux")]
    pad::install(app);
    // The Mac's and the Windows app's own UIs move the music to a DAC or headphones plugged in
    // (native.rs has the event), and so does the web page on Linux. (Android's hears of them from
    // Android; for the iPhone's see ios_session.rs. The Tauri app for macOS 12 and 13 isn't told:
    // the page's rules are Linux', where headphones and Bluetooth are no outputs of their own.)
    #[cfg(any(target_os = "linux", all(native_shell, any(target_os = "macos", windows))))]
    {
        use tauri::Emitter;
        let handle = app.clone();
        hifi_engine::output_watch::start(move |arrived| {
            let _ = handle.emit("outputs", serde_json::json!({ "arrived": arrived }));
        })?;
    }
    let handle = app.clone();
    std::thread::Builder::new().name("hifi-queue".into()).spawn(move || {
        use tauri::Emitter;
        let mut ended: Option<std::time::Instant> = None;
        let mut load_checked = std::time::Instant::now();
        let mut told = Pulse::default();
        // Since when what is loaded has sat paused holding its output, and whether it
        // was asked to let go of it in this pause yet (see PAUSE_RELEASE).
        let mut paused_since: Option<std::time::Instant> = None;
        let mut release_asked = false;
        #[cfg(target_os = "linux")]
        let mut awake = awake::Awake::default();
        loop {
            std::thread::sleep(Duration::from_millis(40));
            let state = handle.state::<AppState>();
            if load_checked.elapsed() >= STEP_CHECK_EVERY {
                load_checked = std::time::Instant::now();
                step_down(&state);
            }
            match paused_holding(&state) {
                Some(true) => {
                    let since = *paused_since.get_or_insert_with(std::time::Instant::now);
                    if !release_asked && since.elapsed() >= PAUSE_RELEASE {
                        release_asked = release_paused_output(&state).is_some();
                    }
                }
                Some(false) => {
                    paused_since = None;
                    release_asked = false;
                }
                // A track is starting: the pause goes on as far as we know.
                None => {}
            }
            sleep_if_due(&state);
            follow_queue(&state);
            if advance(&state) {
                let since = *ended.get_or_insert_with(std::time::Instant::now);
                if since.elapsed() >= RELEASE_AFTER {
                    release_if_still_finished(&state);
                    ended = None;
                }
            } else {
                ended = None;
            }
            if let Some(now) = pulse(&state)
                && now != told
            {
                told = now;
                let _ = handle.emit("player", ());
            }
            #[cfg(system_media)]
            {
                let rev = state.media_rev.load(Ordering::Acquire);
                let resume_at = *state.resume_at.lock().unwrap();
                let now = state
                    .player
                    .lock()
                    .unwrap()
                    .as_ref()
                    // (A computer's output that failed plays no more, though nobody paused it: see
                    // `status`. On a phone it is paused with it.)
                    .map(|p| (resume_at.unwrap_or_else(|| p.position_secs()), p.is_paused() || p.is_finished() || (cfg!(desktop) && p.output_error().is_some())));
                if let Some((position, paused)) = now {
                    media::sync(&handle, rev, position, paused);
                }
                #[cfg(target_os = "linux")]
                if let Some(keep) = awake.look(now.is_some_and(|(_, paused)| !paused), std::time::Instant::now()) {
                    awake::keep(keep);
                }
                // No player, and none on its way: a track that didn't start. Without a word of
                // it the session would go on "playing", with the audio focus held for nothing.
                #[cfg(target_os = "android")]
                if now.is_none()
                    && let Ok(_one) = state.play_lock.try_lock()
                    && state.player.lock().unwrap().is_none()
                {
                    media::stopped(rev);
                }
            }
        }
    })?;
    Ok(())
}

/// Release the DAC (hog mode, rate, format) before the process goes away.
fn shut_down(app: &tauri::AppHandle) {
    use tauri::Manager;
    drop(app.state::<AppState>().player.lock().unwrap().take());
    // (Android: the DAC our own driver keeps for the next playback goes back to
    // the system now; its release timer dies with the process.)
    outputs::release_outputs_now();
}

/// Every command the UI can call, in one list for both shells: `with_commands!([m])` is
/// `m![list_devices, ...]`, and `with_commands!([m] a, b)` adds a shell's own commands. `run`
/// hands it to `tauri::generate_handler`, the build without Tauri to the shim's (native.rs).
macro_rules! with_commands {
    ([$($m:tt)*] $($extra:tt)*) => {
        $($m)*![
            list_devices,
            system_locales,
            set_menu_labels,
            update::update_check,
            update::update_install,
            update::update_progress,
            expand_paths,
            play_file,
            dac_report,
            set_native_heard,
            set_dsd_wire,
            set_listening_cap,
            set_queue,
            set_play_modes,
            now_playing,
            channel_test,
            status,
            meter,
            set_paused,
            seek,
            stop,
            set_fades,
            set_crossfade,
            set_sleep_timer,
            set_dsp,
            set_bit_perfect_outputs,
            store_reads,
            settings_backup::settings_backup_available,
            settings_backup::settings_backup_save,
            settings_backup::settings_backup_open,
            settings_backup::settings_backup_restore,
            settings_backup::settings_backup_pending_ui,
            settings_backup::settings_backup_ui_done,
            eq::eq_state,
            eq::eq_save,
            eq::eq_delete,
            eq::eq_adopt,
            eq::eq_set_bypass,
            eq::eq_bind_device,
            eq::eq_import_file,
            eq::eq_import_text,
            eq::eq_headphones,
            eq::eq_add_headphone,
            eq::eq_catalog,
            eq::eq_add_catalog,
            eq::eq_suggest,
            eq::eq_export,
            eq::eq_export_text,
            library::library_status,
            library::library_albums,
            library::library_tracks,
            library::library_add_folder,
            library::library_remove_folder,
            library::library_pick_folder,
            library::library_allow_folder,
            library::library_skip_folder,
            library::library_unskip_folder,
            library::library_subfolders,
            library::library_rescan,
            library::import_files,
            library::edit_tags,
            lyrics::lyrics,
            output_volume,
            set_output_volume,
            set_fixed_volume_outputs,
            remote::remote_status,
            remote::remote_enable,
            remote::remote_new_address,
            quality::quality_cached,
            quality::quality_check,
            loudness::loudness_status,
            loudness::loudness_analyze,
            loudness::loudness_write_tags,
            loudness::dynamics,
            marks::marks,
            marks::mark_favorite,
            marks::mark_rating,
            marks::mark_album,
            ripcheck::rip_cached,
            ripcheck::rip_progress,
            ripcheck::rip_check,
            abx::abx_start,
            abx::abx_listen,
            abx::abx_set_trials,
            abx::abx_answer,
            abx::abx_again,
            abx::abx_stop,
            crash::crash_report,
            crash::crash_dismiss,
            playlists::playlists_list,
            playlists::playlist_get,
            playlists::playlist_create,
            playlists::playlist_update,
            playlists::playlist_add,
            playlists::playlists_with,
            playlists::playlist_remove_uri,
            playlists::playlist_delete,
            playlists::playlist_import_file,
            playlists::playlist_import_text,
            playlists::playlist_export,
            stream::streaming_status,
            stream::streaming_set_quality,
            stream::streaming_login,
            stream::streaming_logout,
            stream::streaming_search,
            stream::streaming_album,
            stream::streaming_favorites,
            stream::streaming_playlists,
            stream::streaming_playlist,
            stream::streaming_import_playlist,
            stream::streaming_find_missing,
            network::network_servers,
            network::network_discover,
            network::network_browse,
            network::network_add_smb,
            network::network_forget,
            network::network_found_smb,
            network::network_art,
            $($extra)*
        ]
    };
}
#[cfg(native_shell)]
pub(crate) use with_commands;

#[cfg(not(native_shell))]
#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let builder = tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        // The website link in Settings opens in the browser (capabilities allow bitspring.app only).
        .plugin(tauri_plugin_opener::init());
    #[cfg(all(feature = "updater", desktop))]
    let builder = builder.plugin(tauri_plugin_updater::Builder::new().build());
    builder
        .manage(AppState::default())
        .setup(|app| {
            // A settings backup the listener chose to restore, put in place before anything
            // loads the settings it replaces (Linux; the phones' apps restore their own).
            #[cfg(desktop)]
            settings_backup::apply_at_start(app.handle());
            start_up(app.handle())?;
            // Android: the main window is made here rather than from the config (see
            // tauri.android.conf.json), so a streaming sign-in can run in it.
            #[cfg(target_os = "android")]
            {
                let config = app.config().app.windows.iter().find(|w| w.label == "main").cloned();
                if let Some(config) = config {
                    let builder = tauri::WebviewWindowBuilder::from_config(app.handle(), &config)?;
                    #[cfg(feature = "streaming")]
                    let builder = builder.on_navigation(|u| stream::main_navigation(u));
                    builder.build()?;
                }
            }
            #[cfg(target_os = "ios")]
            {
                use tauri::Manager;
                if let Some(w) = app.get_webview_window("main") {
                    let _ = w.with_webview(|wv| ios_edge_to_edge(wv.inner()));
                }
            }
            Ok(())
        })
        // Album art for the library grid: cover://localhost/<album id>[/small]. Off the thread
        // that asks (the Mac's main thread): reading a cover, or making its small copy the first
        // time, would stall the window.
        .register_asynchronous_uri_scheme_protocol("cover", |ctx, request, responder| {
            use tauri::Manager;
            let app = ctx.app_handle().clone();
            let path = request.uri().path().to_owned();
            tauri::async_runtime::spawn_blocking(move || {
                responder.respond(app.state::<library::Library>().cover_response(&app, &path));
            });
        })
        .invoke_handler(with_commands!([tauri::generate_handler]))
        .build(tauri::generate_context!())
        .expect("error while building tauri application")
        .run(|app, event| {
            if let tauri::RunEvent::Exit = event {
                shut_down(app);
            }
        });
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A backup's store is taken only as its reader takes it: a playlist missing what the
    /// store keeps of it, or an EQ preset's bands that aren't a list, would be set aside.
    #[test]
    fn a_store_is_checked_by_its_own_reader() {
        let ok = |n: &str, t: &str| store_reads(n.into(), t.into());
        assert!(ok("playlists.json", r#"[{"id":"p1","name":"Road","created":1,"updated":2,"entries":[{"uri":"/a.flac","title":"A"}]}]"#));
        assert!(ok("playlists.json", "[]"));
        assert!(!ok("playlists.json", r#"[{"id":"p1","name":"Road","entries":[]}]"#));
        assert!(!ok("playlists.json", "{}"));
        assert!(ok("eq.json", r#"{"presets":[{"id":"x","name":"Flat","bands":[]}]}"#));
        assert!(ok("eq.json", "{}"));
        assert!(!ok("eq.json", r#"{"presets":[{"id":"x","name":"Flat","bands":"none"}]}"#));
        assert!(!ok("eq.json", r#"{"presets":[{"name":"No id"}]}"#));
        assert!(ok("ui-settings.json", "anything"));
    }

    /// Play takes off a sleep timer that ran out unseen, and only that one.
    #[test]
    fn play_drops_an_overdue_sleep_timer() {
        let state = AppState::default();
        let set = |timer| state.queue.lock().unwrap().sleep = timer;
        let left = || state.queue.lock().unwrap().sleep;
        set(Some(Sleep::At(Duration::ZERO)));
        set_playing(&state, false);
        assert!(left().is_some());
        set_playing(&state, true);
        assert_eq!(left(), None);
        assert_eq!(state.slept.load(Ordering::Acquire), 0);
        for timer in [Sleep::after(15, boot_clock::now()), Sleep::AfterTrack] {
            set(Some(timer));
            set_playing(&state, true);
            assert_eq!(left(), Some(timer));
        }
    }

    /// The DSD mode chosen for one DAC never goes with the music to another: one that knows
    /// nothing of DoP plays it as loud noise.
    #[test]
    fn a_dsd_mode_stays_with_its_dac() {
        for wire in [DsdWire::Pcm, DsdWire::Dop, DsdWire::Native] {
            assert_eq!(wire_on("dac", "dac", wire), wire);
            assert_eq!(wire_on("other", "dac", wire), DsdWire::Pcm);
        }
    }

    /// An output the UI has sent nothing for plays as the UI shows a new one: the two headroom
    /// switches on, nothing that changes the signal (bit-perfect where the source allows).
    #[test]
    fn an_output_without_settings_plays_the_uis_defaults() {
        let d = default_dsp();
        assert!(d.lossy.headroom && !d.lossy.restore_highs);
        assert!(d.level.headroom);
        assert_eq!(d.level.mode, LevelMode::Off);
        assert!(!d.reshapes() && !d.is_active());
        assert_eq!((d.upsample_filter, d.dsd_out, d.crossfeed), (None, None, None));
        assert!(AppState::default().dsp.lock().unwrap().is_empty());
    }

    /// Play on a player whose output failed (a DAC pulled out) or was given back in a long
    /// pause (`set_playing` passes either as gone) starts it anew; Pause, and Play on a
    /// working one, only flip its pause.
    #[test]
    fn play_after_an_output_error_or_a_long_pause_starts_anew() {
        assert_eq!(play_action(true, true), PlayAction::StartAnew);
        assert_eq!(play_action(true, false), PlayAction::Pause(false));
        assert_eq!(play_action(false, true), PlayAction::Pause(true));
        assert_eq!(play_action(false, false), PlayAction::Pause(true));
        // Nothing loaded: nothing to do, and nothing waits to resume.
        let state = AppState::default();
        set_playing(&state, true);
        assert!(state.player.lock().unwrap().is_none() && state.advance_error.lock().unwrap().is_none());
        assert_eq!(paused_holding(&state), Some(false));
        assert_eq!(release_paused_output(&state), Some(false));
        assert!(matches!(restart_with(&state, Some(12.0), None, None), Ok(None)));
        assert_eq!(seek_in_place(&state, 12.0), None);
        assert_eq!(*state.resume_at.lock().unwrap(), None);
    }

    /// A track that opens while the keys are pressed goes by the last of them.
    #[test]
    fn the_last_key_pressed_has_the_word() {
        let word = LastWord::default();
        let asked = word.now();
        assert!(!word.paused_since(asked));
        word.said(false);
        assert!(word.paused_since(asked));
        word.said(true);
        assert!(!word.paused_since(asked));
        word.said(false);
        // Asked for after the Pause: it plays.
        assert!(word.paused_since(asked) && !word.paused_since(word.now()));
        // With nothing loaded the one key means Play.
        let state = AppState::default();
        assert_eq!((key_pressed(&state, None), key_pressed(&state, Some(false))), (Some(true), Some(false)));
        assert!(state.word.paused_since(0));
    }

    /// Play on an iPhone's lock screen with nothing played since the app came up, or after a
    /// track that didn't start: not the core's to start, even with a queue. The UI is asked.
    #[test]
    fn play_with_nothing_played_yet_is_the_uis() {
        let state = AppState::default();
        assert!(!play_entry_again(&state, 0));
        *state.queue.lock().unwrap() = Queue { paths: vec!["a.flac".into()], index: Some(0), ..Default::default() };
        assert!(!play_entry_again(&state, 0));
        assert!(state.player.lock().unwrap().is_none() && state.advance_error.lock().unwrap().is_none());
    }

    /// The whole round on this Mac's default output, with silence (and left alone if anything
    /// plays there): a long pause, seeks and new settings meanwhile, another app on the device
    /// when Play is pressed, Play, a crossfade due and one under way, and another track straight
    /// from a long pause.
    /// `cargo test -p hifi-desktop --lib a_long_pause -- --ignored --nocapture`
    #[cfg(target_os = "macos")]
    #[test]
    #[ignore = "needs this Mac's audio devices"]
    fn a_long_pause_on_a_real_output() {
        use std::io::{BufRead, Read};
        const HOLD: &str = "BITSPRING_TEST_HOLD";
        let default = hifi_engine::coreaudio::Device::default_output().unwrap();
        if std::env::var_os(HOLD).is_some() {
            // The other app: it has the device for itself until its input ends.
            let _hog = default.hog().unwrap();
            println!("\nheld");
            let _ = std::io::stdin().read(&mut [0]);
            return;
        }
        if default.is_running() {
            return println!("something plays there: nothing checked");
        }
        let dir = std::env::temp_dir().join(format!("bitspring-long-pause-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let files = ["1.wav", "2.wav"].map(|name| dir.join(name));
        for file in &files {
            // 30 s of silence, 44.1 kHz, 16 bits, stereo.
            let data = vec![0u8; 44_100 * 4 * 30];
            let mut wav = b"RIFF".to_vec();
            wav.extend((36 + data.len() as u32).to_le_bytes());
            wav.extend(b"WAVEfmt \x10\0\0\0\x01\0\x02\0");
            wav.extend([44_100u32, 44_100 * 4].iter().flat_map(|v| v.to_le_bytes()));
            wav.extend(b"\x04\0\x10\0data");
            wav.extend((data.len() as u32).to_le_bytes());
            wav.extend(data);
            std::fs::write(file, wav).unwrap();
        }
        let state = AppState::default();
        state.queue.lock().unwrap().paths = files.iter().map(|f| f.to_string_lossy().into_owned()).collect();
        state.queue.lock().unwrap().index = Some(0);
        let device = find_device(&default.uid().unwrap()).unwrap();
        let track = open_for(&files[0], DsdMode::Pcm).unwrap();
        begin(&state, 0, &device, files[0].clone(), track, true, 0.0, false, DsdWire::Pcm, None).unwrap();
        let is = |what: fn(&Player) -> bool| state.player.lock().unwrap().as_ref().is_some_and(what);
        let moves = || {
            let from = position_now(&state);
            std::thread::sleep(Duration::from_millis(400));
            position_now(&state) > from + 0.1
        };
        assert!(moves() && default.is_running());
        assert_eq!(paused_holding(&state), Some(false));

        set_playing(&state, false);
        assert_eq!(paused_holding(&state), Some(true));
        assert_eq!(release_paused_output(&state), Some(true));
        assert_eq!((paused_holding(&state), release_paused_output(&state)), (Some(false), Some(false)));
        assert!(is(|p| p.output_released() && p.is_paused() && p.output_error().is_none()));
        assert!(!default.is_running() && !moves());
        // New settings and a seek: nothing starts, and Play goes there.
        assert!(matches!(restart(&state), Ok(None)));
        seek_to(&state, 12.0);
        assert!(!default.is_running() && is(|p| p.output_released()));
        assert_eq!(position_now(&state), 12.0);

        // Another app has the device: it says so, and the place stays.
        let mut other = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--ignored", "--nocapture", "--exact", "tests::a_long_pause_on_a_real_output"])
            .env(HOLD, "1")
            .stdin(std::process::Stdio::piped())
            .stdout(std::process::Stdio::piped())
            .spawn()
            .unwrap();
        let mut said = std::io::BufReader::new(other.stdout.take().unwrap());
        assert!(said.by_ref().lines().any(|l| l.unwrap() == "held"));
        let rev = state.now_rev.load(Ordering::Acquire);
        set_playing(&state, true);
        let error = state.advance_error.lock().unwrap().take().unwrap();
        assert_eq!((error.name.as_str(), error.error), ("1", UserError::DeviceBusy));
        assert!(state.now_rev.load(Ordering::Acquire) > rev && is(|p| p.output_released() && p.is_paused()));
        assert_eq!(position_now(&state), 12.0);
        drop(other.stdin.take());
        other.wait().unwrap();

        set_playing(&state, true);
        assert!(moves() && default.is_running() && is(|p| !p.output_released()));
        assert!((12.0..14.0).contains(&position_now(&state)), "at {}", position_now(&state));
        assert!(state.advance_error.lock().unwrap().is_none() && state.resume_at.lock().unwrap().is_none());

        // The next track lined up to cross over, and then in the middle of that.
        let pause_long_and_play = || {
            set_playing(&state, false);
            assert_eq!(release_paused_output(&state), Some(true));
            set_playing(&state, true);
        };
        state.crossfade_secs.store(4, Ordering::Relaxed);
        seek_to(&state, 25.0);
        follow_queue(&state);
        assert!(is(|p| p.upcoming().is_some()));
        pause_long_and_play();
        assert!(is(|p| p.upcoming().is_none()));
        let until = std::time::Instant::now() + Duration::from_secs(5);
        while state.queue.lock().unwrap().index != Some(1) {
            assert!(std::time::Instant::now() < until);
            follow_queue(&state);
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(is(|p| p.crossfading()));
        pause_long_and_play();
        assert!(moves() && is(|p| p.crossfading()) && position_now(&state) < 3.0);

        set_playing(&state, false);
        assert_eq!(release_paused_output(&state), Some(true));
        jump(&state, -1, state.slept.load(Ordering::Acquire));
        assert!(moves() && position_now(&state) < 2.0);
        assert_eq!(state.queue.lock().unwrap().index, Some(0));
        drop(state.player.lock().unwrap().take());
        assert!(!default.is_running());
        std::fs::remove_dir_all(dir).unwrap();
    }

    /// `status` asks whether the heard track is the current one without waiting for a
    /// restart that holds `current` (it finds the device and starts it, seconds).
    #[test]
    fn status_does_not_wait_for_a_restart() {
        let state = AppState::default();
        let track = Arc::new(Track::from_samples(48_000, 2, Some(24), &[0.0; 96], Default::default()));
        assert_eq!(current_is(&state, &track), Some(false));
        let held = state.current.lock().unwrap();
        assert_eq!(current_is(&state, &track), None);
        drop(held);
        assert_eq!(current_is(&state, &track), Some(false));
    }

    /// Levelling by album holds while albums play through; a shuffled queue is levelled
    /// track by track. Nothing else in the settings moves, and "by track" and "off" stay.
    #[test]
    fn a_shuffled_queue_is_levelled_by_track() {
        let with = |mode| DspSettings { level: LevelSettings { mode, headroom: true }, ..Default::default() };
        let album = with(LevelMode::Album);
        assert_eq!(level_for(&album, false).level.mode, LevelMode::Album);
        let shuffled = level_for(&album, true);
        assert_eq!(shuffled.level.mode, LevelMode::Track);
        assert!(shuffled.level.headroom);
        assert_eq!(level_for(&with(LevelMode::Track), true).level.mode, LevelMode::Track);
        assert_eq!(level_for(&with(LevelMode::Off), true).level.mode, LevelMode::Off);
    }

    /// A numbered start overtaken while its file opened doesn't begin: by a newer start that
    /// arrived (whichever opens first), or by a stop, the channel check or a blind test asked
    /// for after it, in whatever order their calls come in. What is asked for after those begins.
    #[test]
    fn an_overtaken_start_does_not_begin() {
        let g = PlayGenerations::default();
        // A slow share (1), then a local album (2): the local one begins, the share's never.
        g.arrived(1);
        g.arrived(2);
        assert!(g.may_begin(2));
        assert!(!g.may_begin(1));
        // The queue cleared at 3, and start 4 asked for after it: its call can come in before the
        // stop's and it still begins.
        g.arrived(4);
        g.taken(3);
        assert!(g.may_begin(4));
        // A blind test at 5 while start 4 still opens: 4 doesn't begin; 6, asked after, does.
        g.taken(5);
        assert!(!g.may_begin(4));
        g.arrived(6);
        assert!(g.may_begin(6));
        // A stop numbered older than the newest start (it was sent first, came in late) holds
        // back nothing newer.
        g.taken(2);
        assert!(g.may_begin(6));
    }
}
